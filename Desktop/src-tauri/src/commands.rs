//! Commands the web view may call. This is the whole native surface of NetRunner Desktop:
//! there is no shell, filesystem or opener plugin. Every network command validates its
//! endpoint in `endpoints`, takes credentials from `secrets` (never from the caller, except
//! when the owner stores a new one), refuses redirects and caps response sizes.

use crate::{endpoints, secrets, store};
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
const MAX_PAIR_RESPONSE: usize = 16 * 1024;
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
// NetRunner Gateway (a paired Mac)

#[derive(Serialize)]
pub struct Paired {
    gateway_id: String,
    origin: String,
}

/// Asks the Mac to pair. NetRunner Gateway shows the owner an approval prompt and answers
/// only after they decide, so this waits up to three minutes.
#[tauri::command]
pub async fn gateway_pair(base: String, device_name: String) -> Result<Paired, String> {
    let origin = endpoints::gateway_origin(&base)?;
    let name: String = device_name.trim().chars().filter(|c| !c.is_control()).take(64).collect();
    let name = if name.is_empty() { "NetRunner Desktop".to_string() } else { name };
    let resp = client(Some(Duration::from_secs(180)))?
        .post(format!("{origin}/pair"))
        .json(&serde_json::json!({ "name": name }))
        .send()
        .await
        .map_err(|e| format!("Could not reach NetRunner Gateway: {e}"))?;
    if !resp.status().is_success() {
        return Err(error_text(resp).await);
    }
    let body = read_capped(resp, MAX_PAIR_RESPONSE).await?;
    let json: Value = serde_json::from_slice(&body).map_err(|_| "The gateway's answer was not JSON.".to_string())?;
    let token = json.get("token").and_then(Value::as_str).ok_or("The gateway did not return a pairing token.")?;
    if !endpoints::gateway_token_ok(token) {
        return Err("The gateway returned an unusable pairing token.".into());
    }
    let gateway_id = uuid::Uuid::new_v4().to_string().to_uppercase();
    secrets::set_gateway_token(&gateway_id, token)?;
    Ok(Paired { gateway_id, origin })
}

#[tauri::command]
pub async fn gateway_forget(gateway_id: String) -> Result<(), String> {
    secrets::forget_gateway_token(&gateway_id)
}

#[tauri::command]
pub async fn gateway_has_token(gateway_id: String) -> Result<bool, String> {
    Ok(secrets::gateway_token(&gateway_id)?.is_some())
}

fn models_from(json: &Value) -> Value {
    json.get("data").cloned().filter(Value::is_array).unwrap_or_else(|| Value::Array(vec![]))
}

#[tauri::command]
pub async fn gateway_models(base: String, gateway_id: String) -> Result<Value, String> {
    let origin = endpoints::gateway_origin(&base)?;
    let token = secrets::gateway_token(&gateway_id)?.ok_or("This gateway is not paired. Pair it again.")?;
    let resp = client(Some(Duration::from_secs(20)))?
        .get(format!("{origin}/v1/models"))
        .bearer_auth(token)
        .send()
        .await
        .map_err(|e| format!("Could not reach NetRunner Gateway: {e}"))?;
    if !resp.status().is_success() {
        return Err(error_text(resp).await);
    }
    let body = read_capped(resp, MAX_JSON_RESPONSE).await?;
    let json: Value = serde_json::from_slice(&body).map_err(|_| "The gateway's answer was not JSON.".to_string())?;
    Ok(models_from(&json))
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
    let http = client(None)?;
    let request = match target {
        ChatTarget::Ollama { base } => {
            let origin = endpoints::ollama_origin(&base)?;
            http.post(format!("{origin}/v1/chat/completions"))
        }
        ChatTarget::Gateway { base, gateway_id } => {
            let origin = endpoints::gateway_origin(&base)?;
            let token = secrets::gateway_token(&gateway_id)?.ok_or("This gateway is not paired. Pair it again.")?;
            http.post(format!("{origin}/v1/chat/completions")).bearer_auth(token)
        }
    }
    .header("Content-Type", "application/json")
    .header("Accept", "text/event-stream")
    .body(encoded);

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
        run_stream(request, on_event).await;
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
