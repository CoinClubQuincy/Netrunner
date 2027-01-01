//! Commands the web view may call. This is the whole native surface of NetRunner Desktop:
//! there is no shell, filesystem or opener plugin. Every network command validates its
//! endpoint in `endpoints`, takes credentials from `secrets` (never from the caller, except
//! when the owner stores a new one), refuses redirects and caps response sizes. The paired
//! Mac is reached over nr-gateway/1 only (gateway.rs); the web view never sees a device key.
//!
//! STATUS of the gateway commands: UNCOMPILED (no Rust toolchain on the authoring Mac).

use crate::channel::{self, Credentials};
use crate::{endpoints, gateway, secrets, store};
use futures_util::StreamExt;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tauri::ipc::Channel;
use tauri::{AppHandle, Manager, State};

const MAX_CHAT_BODY: usize = 512 * 1024;
const MAX_STREAM_BYTES: usize = 64 * 1024 * 1024;
const MAX_JSON_RESPONSE: usize = 1024 * 1024;
const MAX_ARC_RESPONSE: usize = 256 * 1024;
const MAX_CONCURRENT_STREAMS: usize = 16;

fn client(timeout: Option<Duration>) -> Result<reqwest::Client, String> {
    let mut b = reqwest::Client::builder()
        .redirect(reqwest::redirect::Policy::none())
        .connect_timeout(Duration::from_secs(10))
        .user_agent(concat!("NetRunnerDesktop/", env!("CARGO_PKG_VERSION")));
    if let Some(t) = timeout {
        b = b.timeout(t);
    }
    b.build().map_err(|e| format!("Network setup failed: {e}"))
}

async fn read_capped(resp: reqwest::Response, cap: usize) -> Result<Vec<u8>, String> {
    let mut out = Vec::new();
    let mut s = resp.bytes_stream();
    while let Some(chunk) = s.next().await {
        let chunk = chunk.map_err(|e| format!("The connection dropped: {e}"))?;
        if out.len() + chunk.len() > cap {
            return Err("The response was larger than allowed.".into());
        }
        out.extend_from_slice(&chunk);
    }
    Ok(out)
}

async fn error_text(resp: reqwest::Response) -> String {
    let status = resp.status();
    let body = read_capped(resp, 4096).await.unwrap_or_default();
    let text: String = String::from_utf8_lossy(&body).chars().take(300).collect();
    let text = text.trim();
    if text.is_empty() {
        format!("The server answered {status}.")
    } else {
        format!("The server answered {status}: {text}")
    }
}

// ---------------------------------------------------------------------------------------
// App and local documents

#[derive(Serialize)]
pub struct AppInfo {
    version: &'static str,
    os: &'static str,
    arch: &'static str,
}

#[tauri::command]
pub fn app_info() -> AppInfo {
    AppInfo { version: env!("CARGO_PKG_VERSION"), os: std::env::consts::OS, arch: std::env::consts::ARCH }
}

fn data_dir(app: &AppHandle) -> Result<std::path::PathBuf, String> {
    app.path().app_data_dir().map_err(|e| format!("No data folder: {e}"))
}

#[tauri::command]
pub async fn store_read(app: AppHandle, name: String) -> Result<Option<String>, String> {
    store::read(&data_dir(&app)?, &name)
}

#[tauri::command]
pub async fn store_write(app: AppHandle, name: String, json: String) -> Result<(), String> {
    store::write(&data_dir(&app)?, &name, &json)
}

// ---------------------------------------------------------------------------------------
// NetRunner Gateway (a paired Mac), over nr-gateway/1 only. See gateway.rs and channel.rs.
// There is no bearer-token path: every request after pairing is HPKE-sealed, and a saved
// pre-v1 token is refused without being sent.

const PAIRING_TTL: Duration = Duration::from_secs(5 * 60);
const MAX_CODE_ATTEMPTS: u8 = 3;

/// A pairing in progress. Held in memory only: nothing is written to the credential store
/// until `gateway_pair_confirm` gets the code the owner's Mac showed (H1).
struct PendingPair {
    origin: String,
    start: gateway::PairingStart,
    /// Set once the Mac approved and answered a sealed hello. Still not saved.
    credentials: Option<Credentials>,
    attempts: u8,
    created: std::time::Instant,
}

#[derive(Default)]
pub struct Pairings(Mutex<HashMap<String, PendingPair>>);

impl Pairings {
    fn take_expired(&self) {
        if let Ok(mut g) = self.0.lock() {
            g.retain(|_, p| p.created.elapsed() < PAIRING_TTL);
        }
    }
}

#[derive(Serialize)]
pub struct PairBegun {
    handle: String,
    code: String,
    mac_id: String,
}

#[derive(Serialize)]
pub struct Paired {
    gateway_id: String,
    origin: String,
    mac_id: String,
}

/// Step 1: key commitment and the Mac's key. Returns the code to show while the owner approves.
#[tauri::command]
pub async fn gateway_pair_begin(base: String, device_name: String, pairings: State<'_, Pairings>) -> Result<PairBegun, String> {
    let origin = endpoints::gateway_origin(&base)?;
    let name: String = device_name.trim().chars().filter(|c| !c.is_control()).take(64).collect();
    let name = if name.is_empty() { "NetRunner Desktop".to_string() } else { name };
    let start = gateway::begin_pairing(&origin, &name).await?;
    let handle = uuid::Uuid::new_v4().to_string();
    let out = PairBegun { handle: handle.clone(), code: start.code.clone(), mac_id: start.mac_id.clone() };
    pairings.take_expired();
    pairings
        .0
        .lock()
        .map_err(|_| "Internal state error.".to_string())?
        .insert(handle, PendingPair { origin, start, credentials: None, attempts: 0, created: std::time::Instant::now() });
    Ok(out)
}

/// Step 2: waits (up to 150 s) for the owner to approve on the Mac, then proves the keys with a
/// sealed hello. Saves nothing.
#[tauri::command]
pub async fn gateway_pair_finish(handle: String, pairings: State<'_, Pairings>) -> Result<(), String> {
    let (origin, start) = {
        let g = pairings.0.lock().map_err(|_| "Internal state error.".to_string())?;
        let p = g.get(&handle).ok_or("This pairing attempt has ended. Start again.")?;
        (p.origin.clone(), p.start.clone())
    };
    match gateway::finish_pairing(&origin, &start).await {
        Ok(creds) => {
            // Cancelled (or timed out) while the owner was deciding: ask the Mac to forget us.
            let unwanted = match pairings.0.lock() {
                Ok(mut g) => match g.get_mut(&handle) {
                    Some(p) => {
                        p.credentials = Some(creds);
                        None
                    }
                    None => Some(creds),
                },
                Err(_) => Some(creds),
            };
            if let Some(creds) = unwanted {
                gateway::unpair(&origin, &creds).await;
                return Err("This pairing attempt has ended. Nothing was saved.".into());
            }
            Ok(())
        }
        Err(e) => {
            if let Ok(mut g) = pairings.0.lock() {
                g.remove(&handle);
            }
            Err(e.into())
        }
    }
}

/// Step 3 (H1): saves the pairing only when `typed_code` is the code this computer computed,
/// typed by the owner from their Mac's prompt. Three wrong codes end the attempt, and the Mac
/// is asked (sealed, best effort) to forget this computer.
#[tauri::command]
pub async fn gateway_pair_confirm(handle: String, typed_code: String, pairings: State<'_, Pairings>) -> Result<Paired, String> {
    enum Outcome {
        Confirmed(String, Credentials),
        TryAgain,
        Ended(Option<(String, Credentials)>),
    }
    // Decide under the lock, with no await inside it.
    let outcome = {
        let mut g = pairings.0.lock().map_err(|_| "Internal state error.".to_string())?;
        let p = g.get_mut(&handle).ok_or("This pairing attempt has ended. Start again.")?;
        if p.created.elapsed() >= PAIRING_TTL {
            let ended = g.remove(&handle).and_then(|p| p.credentials.map(|c| (p.origin, c)));
            Outcome::Ended(ended)
        } else if p.credentials.is_none() {
            return Err("The Mac has not approved this pairing yet.".into());
        } else if channel::code_confirmed(&p.start.code, &typed_code) {
            let p = g.remove(&handle).ok_or("Internal state error.")?;
            let creds = p.credentials.ok_or("Internal state error.")?;
            Outcome::Confirmed(p.origin, creds)
        } else {
            p.attempts += 1;
            if p.attempts < MAX_CODE_ATTEMPTS {
                Outcome::TryAgain
            } else {
                Outcome::Ended(g.remove(&handle).and_then(|p| p.credentials.map(|c| (p.origin, c))))
            }
        }
    };
    match outcome {
        Outcome::TryAgain => Err("That is not the code this computer shows. Check the Mac's prompt and type its code.".into()),
        Outcome::Ended(approved) => {
            if let Some((origin, creds)) = approved {
                gateway::unpair(&origin, &creds).await;
            }
            Err("The codes did not match, or the attempt took too long. Nothing was saved.".into())
        }
        Outcome::Confirmed(origin, creds) => {
            let gateway_id = uuid::Uuid::new_v4().to_string().to_uppercase();
            secrets::set_gateway_credential(&gateway_id, &creds.encoded())?;
            Ok(Paired { gateway_id, origin, mac_id: creds.mac_id })
        }
    }
}

/// Ends a pairing attempt without saving. If the Mac already approved, it is asked (sealed,
/// best effort) to forget this computer.
#[tauri::command]
pub async fn gateway_pair_cancel(handle: String, pairings: State<'_, Pairings>) -> Result<(), String> {
    let ended = pairings.0.lock().map_err(|_| "Internal state error.".to_string())?.remove(&handle);
    if let Some(PendingPair { origin, credentials: Some(creds), .. }) = ended {
        gateway::unpair(&origin, &creds).await;
    }
    Ok(())
}

/// Loads this Mac's credential for a request: refuses a pre-v1 token without sending it,
/// removes an expired credential (H2), and rotates a credential in its last week (M1).
async fn usable_credentials(origin: &str, gateway_id: &str) -> Result<Credentials, String> {
    let creds = gateway::credentials_or_refuse(secrets::gateway_credential(gateway_id)?)?;
    let now = channel::now_seconds();
    if creds.expired(now) {
        secrets::forget_gateway_credential(gateway_id)?;
        return Err("This computer's key for that Mac expired. Pair again.".into());
    }
    if creds.needs_rotation(now) {
        if let Ok(rotated) = gateway::rotate(origin, &creds).await {
            secrets::set_gateway_credential(gateway_id, &rotated.encoded())?;
            return Ok(rotated);
        }
        // A failed rotation keeps the old key, which works until it expires.
    }
    Ok(creds)
}

/// Removes the saved pairing only when the paired Mac refused this computer in a sealed answer
/// (H2). Every other failure is reported and the pairing is kept.
fn apply_h2(gateway_id: &str, e: &gateway::GatewayError) {
    if gateway::should_remove(gateway::pair_check_of(&Err(e.clone()))) {
        let _ = secrets::forget_gateway_credential(gateway_id);
    }
}

/// Asks the Mac, sealed, whether it still accepts this computer.
#[tauri::command]
pub async fn gateway_check(base: String, gateway_id: String) -> Result<gateway::PairCheck, String> {
    let origin = endpoints::gateway_origin(&base)?;
    let creds = gateway::credentials_or_refuse(secrets::gateway_credential(&gateway_id)?)?;
    let result = gateway::check(&origin, &creds).await;
    if gateway::should_remove(result) {
        secrets::forget_gateway_credential(&gateway_id)?;
    } else if result == gateway::PairCheck::Verified {
        let _ = usable_credentials(&origin, &gateway_id).await;
    }
    Ok(result)
}

/// Forgets a Mac: asks it (sealed, best effort) to forget this computer, then deletes the key.
#[tauri::command]
pub async fn gateway_forget(base: Option<String>, gateway_id: String) -> Result<(), String> {
    if let (Some(base), Ok(Some(secret))) = (base, secrets::gateway_credential(&gateway_id)) {
        if let (Ok(origin), Some(creds)) = (endpoints::gateway_origin(&base), Credentials::decode(&secret)) {
            gateway::unpair(&origin, &creds).await;
        }
    }
    secrets::forget_gateway_credential(&gateway_id)
}

#[tauri::command]
pub async fn gateway_has_credential(gateway_id: String) -> Result<bool, String> {
    Ok(secrets::gateway_credential(&gateway_id)?.is_some_and(|s| Credentials::decode(&s).is_some()))
}

fn models_from(json: &Value) -> Value {
    json.get("data").cloned().filter(Value::is_array).unwrap_or_else(|| Value::Array(vec![]))
}

#[tauri::command]
pub async fn gateway_models(base: String, gateway_id: String) -> Result<Value, String> {
    let origin = endpoints::gateway_origin(&base)?;
    let creds = usable_credentials(&origin, &gateway_id).await?;
    let r = gateway::send(&origin, &creds, "GET", "/v1/models", None, Duration::from_secs(20)).await.map_err(|e| {
        apply_h2(&gateway_id, &e);
        String::from(e)
    })?;
    if r.status != 200 {
        let e = gateway::GatewayError::Rejected(r.status, r.json().get("error").and_then(Value::as_str).unwrap_or("").to_string());
        apply_h2(&gateway_id, &e);
        return Err(e.into());
    }
    Ok(models_from(&r.json()))
}

#[tauri::command]
pub async fn ollama_models(base: String) -> Result<Value, String> {
    let origin = endpoints::ollama_origin(&base)?;
    let resp = client(Some(Duration::from_secs(10)))?
        .get(format!("{origin}/v1/models"))
        .send()
        .await
        .map_err(|_| "Ollama is not running on this computer.".to_string())?;
    if !resp.status().is_success() {
        return Err(error_text(resp).await);
    }
    let body = read_capped(resp, MAX_JSON_RESPONSE).await?;
    let json: Value = serde_json::from_slice(&body).map_err(|_| "Ollama's answer was not JSON.".to_string())?;
    Ok(models_from(&json))
}

// ---------------------------------------------------------------------------------------
// Streaming chat (Ollama on this computer, or a paired gateway)

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "lowercase")]
pub enum ChatTarget {
    Ollama { base: String },
    Gateway { base: String, gateway_id: String },
}

#[derive(Clone, Serialize)]
#[serde(tag = "type", rename_all = "lowercase")]
pub enum StreamEvent {
    /// Raw server-sent-events text, always ending on a line boundary.
    Chunk { text: String },
    Done,
    Error { message: String },
}

#[derive(Default)]
pub struct Streams(Arc<Mutex<HashMap<String, tauri::async_runtime::JoinHandle<()>>>>);

async fn run_stream(request: reqwest::RequestBuilder, events: Channel<StreamEvent>) {
    let fail = |message: String| {
        let _ = events.send(StreamEvent::Error { message });
    };
    let resp = match request.send().await {
        Ok(r) => r,
        Err(e) => return fail(format!("Could not connect: {e}")),
    };
    if !resp.status().is_success() {
        return fail(error_text(resp).await);
    }
    let mut stream = resp.bytes_stream();
    let mut pending: Vec<u8> = Vec::new();
    let mut total = 0usize;
    while let Some(chunk) = stream.next().await {
        let bytes = match chunk {
            Ok(b) => b,
            Err(e) => return fail(format!("The connection dropped: {e}")),
        };
        total += bytes.len();
        if total > MAX_STREAM_BYTES {
            return fail("The reply was larger than allowed.".into());
        }
        pending.extend_from_slice(&bytes);
        // Newline is ASCII, so splitting after the last one never cuts a UTF-8 character.
        if let Some(pos) = pending.iter().rposition(|b| *b == b'\n') {
            let rest = pending.split_off(pos + 1);
            let text = String::from_utf8_lossy(&pending).into_owned();
            pending = rest;
            let _ = events.send(StreamEvent::Chunk { text });
        }
    }
    if !pending.is_empty() {
        let _ = events.send(StreamEvent::Chunk { text: String::from_utf8_lossy(&pending).into_owned() });
    }
    let _ = events.send(StreamEvent::Done);
}

/// A sealed chat stream from the paired Mac. Each authenticated frame is provider SSE text; it is
/// forwarded cut on line boundaries, like `run_stream`.
async fn run_sealed_stream(origin: &str, gateway_id: &str, creds: &Credentials, body: &[u8], events: Channel<StreamEvent>) {
    let mut pending: Vec<u8> = Vec::new();
    let result = gateway::stream(origin, creds, "POST", "/v1/chat/completions", body, |frame| {
        pending.extend_from_slice(&frame);
        if let Some(pos) = pending.iter().rposition(|b| *b == b'\n') {
            let rest = pending.split_off(pos + 1);
            let text = String::from_utf8_lossy(&pending).into_owned();
            pending = rest;
            let _ = events.send(StreamEvent::Chunk { text });
        }
    })
    .await;
    match result {
        Ok(()) => {
            if !pending.is_empty() {
                let _ = events.send(StreamEvent::Chunk { text: String::from_utf8_lossy(&pending).into_owned() });
            }
            let _ = events.send(StreamEvent::Done);
        }
        Err(e) => {
            apply_h2(gateway_id, &e);
            let _ = events.send(StreamEvent::Error { message: e.to_string() });
        }
    }
}

/// Starts a streaming chat request and returns its id at once; events arrive on `on_event`.
#[tauri::command]
pub async fn chat_start(
    target: ChatTarget,
    body: Value,
    on_event: Channel<StreamEvent>,
    streams: State<'_, Streams>,
) -> Result<String, String> {
    if !body.is_object() || body.get("stream") != Some(&Value::Bool(true)) || !body.get("model").is_some_and(Value::is_string) {
        return Err("A chat request needs a model and stream: true.".into());
    }
    let encoded = serde_json::to_vec(&body).map_err(|_| "Could not encode the request.".to_string())?;
    if encoded.len() > MAX_CHAT_BODY {
        return Err("That request is too large.".into());
    }
    // Ollama: plain HTTP on this computer only. Gateway: one HPKE-sealed request; prompts and
    // agent requests never travel in the clear and never carry a bearer token.
    enum Job {
        Ollama(reqwest::RequestBuilder),
        Gateway { origin: String, gateway_id: String, creds: Credentials, body: Vec<u8> },
    }
    let job = match target {
        ChatTarget::Ollama { base } => {
            let origin = endpoints::ollama_origin(&base)?;
            Job::Ollama(
                client(None)?
                    .post(format!("{origin}/v1/chat/completions"))
                    .header("Content-Type", "application/json")
                    .header("Accept", "text/event-stream")
                    .body(encoded),
            )
        }
        ChatTarget::Gateway { base, gateway_id } => {
            let origin = endpoints::gateway_origin(&base)?;
            let creds = usable_credentials(&origin, &gateway_id).await?;
            Job::Gateway { origin, gateway_id, creds, body: encoded }
        }
    };

    let id = uuid::Uuid::new_v4().to_string();
    let map = streams.0.clone();
    {
        let guard = map.lock().map_err(|_| "Internal state error.".to_string())?;
        if guard.len() >= MAX_CONCURRENT_STREAMS {
            return Err("Too many replies are streaming at once. Stop one first.".into());
        }
    }
    let task_map = map.clone();
    let task_id = id.clone();
    let handle = tauri::async_runtime::spawn(async move {
        match job {
            Job::Ollama(request) => run_stream(request, on_event).await,
            Job::Gateway { origin, gateway_id, creds, body } => run_sealed_stream(&origin, &gateway_id, &creds, &body, on_event).await,
        }
        if let Ok(mut g) = task_map.lock() {
            g.remove(&task_id);
        }
    });
    if let Ok(mut g) = map.lock() {
        g.insert(id.clone(), handle);
    }
    Ok(id)
}

/// Stops a stream. Dropping the connection makes the gateway end the Claude Code process.
#[tauri::command]
pub async fn chat_cancel(stream_id: String, streams: State<'_, Streams>) -> Result<(), String> {
    let handle = streams.0.lock().map_err(|_| "Internal state error.".to_string())?.remove(&stream_id);
    if let Some(h) = handle {
        h.abort();
    }
    Ok(())
}

// ---------------------------------------------------------------------------------------
// ARC (read-only)

#[tauri::command]
pub async fn arc_set_token(token: String) -> Result<(), String> {
    if !endpoints::arc_token_ok(&token) {
        return Err("The ARC token must be 32 to 4096 printable characters without spaces.".into());
    }
    secrets::set_arc_token(&token)
}

#[tauri::command]
pub async fn arc_forget() -> Result<(), String> {
    secrets::forget_arc_token()
}

#[tauri::command]
pub async fn arc_has_token() -> Result<bool, String> {
    Ok(secrets::arc_token()?.is_some())
}

#[tauri::command]
pub async fn arc_get(base: String, path: String) -> Result<Value, String> {
    let origin = endpoints::arc_origin(&base)?;
    let path = endpoints::arc_path(&path)?;
    let token = secrets::arc_token()?.ok_or("Add the ARC token first.")?;
    let resp = client(Some(Duration::from_secs(30)))?
        .get(format!("{origin}{path}"))
        .bearer_auth(token)
        .header("Accept", "application/json")
        .send()
        .await
        .map_err(|e| format!("Could not reach ARC: {e}"))?;
    if resp.status() != reqwest::StatusCode::OK {
        return Err(error_text(resp).await);
    }
    let body = read_capped(resp, MAX_ARC_RESPONSE).await?;
    let json: Value = serde_json::from_slice(&body).map_err(|_| "ARC's answer was not JSON.".to_string())?;
    if json.get("schema").and_then(Value::as_str) != Some("netrunner.arc/v1") || json.get("ok") != Some(&Value::Bool(true)) {
        return Err("ARC returned an unexpected or unsuccessful response.".into());
    }
    Ok(json)
}
