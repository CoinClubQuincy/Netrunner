//! The device side of nr-gateway/1: the Rust port of `LLM/Backends/Remote/GatewayClient.swift`
//! and the pairing/verification rules of `LANBinding.swift`. Mirrors the tested TypeScript
//! reference `src/contracts/gatewayClient.ts` function for function.
//!
//! STATUS: UNCOMPILED (see channel.rs). Not yet run against a live gateway.
//!
//! Invariants (CHANNEL-V1-REVIEW.md, 2026-12-07):
//! - H1: `commands::gateway_pair_confirm` saves a pairing only after the owner typed, on this
//!   computer, the code their Mac showed. A sealed hello proves only that the responder holds
//!   the key it sent.
//! - H2: only a sealed inner 401 from the paired Mac, or an expired credential, removes a
//!   pairing (`should_remove`). An unsealed 401/403/426 never does.
//! - M1: rotate only in the last 7 days, only while valid, through the current key; save at once.
//! - Legacy: only `CHANNEL_PATHS` are ever requested, never with an Authorization header; a
//!   pre-v1 secret is refused before anything is sent.

use crate::channel::{self, Credentials, FrameOpener, ResponseHead};
use futures_util::StreamExt;
use serde_json::Value;
use std::time::Duration;

/// The only gateway paths NetRunner Desktop ever requests.
pub const CHANNEL_PATHS: [&str; 3] = ["/pair/start", "/pair/finish", "/v1/sealed"];

const MAX_WHOLE_RESPONSE: usize = 1024 * 1024;
const MAX_STREAM_RESPONSE: usize = 64 * 1024 * 1024;
const MAX_PAIR_RESPONSE: usize = 16 * 1024;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum GatewayError {
    /// The paired Mac refused in a sealed, authenticated answer.
    Rejected(u16, String),
    /// Something at the Mac's address refused in an UNSEALED reply: reported, never acted on.
    RefusedUnverified(u16, String),
    Unreachable(String),
    /// The answer was not a valid sealed response from the paired Mac.
    Untrusted(String),
    Pairing(Option<u16>, String),
    /// A pre-v1 (bearer) pairing or request: refused before anything is sent.
    Legacy(String),
}

impl std::fmt::Display for GatewayError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            GatewayError::Rejected(code, m) => write!(f, "The Mac refused this computer ({code}): {m}"),
            GatewayError::RefusedUnverified(code, _) => {
                write!(f, "Something at the Mac's address refused this computer ({code}), but it could not prove it is your Mac. The pairing is kept.")
            }
            GatewayError::Unreachable(d) => write!(f, "The Mac is unreachable: {d}"),
            GatewayError::Untrusted(d) => write!(f, "The answer did not come from the paired Mac: {d}"),
            GatewayError::Pairing(_, d) => write!(f, "Pairing failed: {d}"),
            GatewayError::Legacy(d) => f.write_str(d),
        }
    }
}

impl From<GatewayError> for String {
    fn from(e: GatewayError) -> String {
        e.to_string()
    }
}

/// Fail-closed request guard: any path outside the channel, any Authorization header, or an
/// unsealed /v1/sealed is refused before a connection is made.
pub fn assert_channel_request(path: &str, headers: &[(&str, &str)]) -> Result<(), GatewayError> {
    if !CHANNEL_PATHS.contains(&path) {
        return Err(GatewayError::Legacy(format!("refused: {path} is not a nr-gateway/1 path")));
    }
    if headers.iter().any(|(k, _)| k.eq_ignore_ascii_case("authorization")) {
        return Err(GatewayError::Legacy("refused: no bearer token is ever sent to a gateway".into()));
    }
    if path == "/v1/sealed" {
        let get = |name: &str| headers.iter().find(|(k, _)| k.eq_ignore_ascii_case(name)).map(|(_, v)| *v);
        if get("content-type") != Some(channel::SEALED_CONTENT_TYPE) || get("x-netrunner-device").map_or(true, str::is_empty) {
            return Err(GatewayError::Legacy("refused: /v1/sealed carries sealed bodies only".into()));
        }
    }
    Ok(())
}

/// An HTTP client that follows no redirects, uses no proxy and keeps no cookies.
fn http(timeout: Duration) -> Result<reqwest::Client, GatewayError> {
    reqwest::Client::builder()
        .redirect(reqwest::redirect::Policy::none())
        .no_proxy()
        .connect_timeout(Duration::from_secs(10))
        .timeout(timeout)
        .user_agent(concat!("NetRunnerDesktop/", env!("CARGO_PKG_VERSION")))
        .build()
        .map_err(|e| GatewayError::Unreachable(format!("network setup failed: {e}")))
}

async fn guarded_post(origin: &str, path: &str, headers: &[(&str, &str)], body: Vec<u8>, timeout: Duration) -> Result<reqwest::Response, GatewayError> {
    assert_channel_request(path, headers)?;
    let mut req = http(timeout)?.post(format!("{origin}{path}"));
    for (k, v) in headers {
        req = req.header(*k, *v);
    }
    req.body(body).send().await.map_err(|e| GatewayError::Unreachable(e.to_string()))
}

async fn read_capped(resp: reqwest::Response, cap: usize) -> Result<Vec<u8>, GatewayError> {
    let mut out = Vec::new();
    let mut s = resp.bytes_stream();
    while let Some(chunk) = s.next().await {
        let chunk = chunk.map_err(|e| GatewayError::Unreachable(format!("the connection dropped: {e}")))?;
        if out.len() + chunk.len() > cap {
            return Err(GatewayError::Untrusted("the answer was larger than allowed".into()));
        }
        out.extend_from_slice(&chunk);
    }
    Ok(out)
}

fn json_of(bytes: &[u8]) -> Value {
    serde_json::from_slice::<Value>(bytes).ok().filter(Value::is_object).unwrap_or(Value::Null)
}

fn error_field(v: &Value) -> String {
    v.get("error").and_then(Value::as_str).unwrap_or("").chars().take(200).collect()
}

/// `GatewayClient.outerFailure`: an unsealed reply is reported, never trusted.
pub fn outer_failure(status: u16, body: &[u8]) -> GatewayError {
    let message = error_field(&json_of(body));
    match status {
        401 | 403 | 426 => GatewayError::RefusedUnverified(status, message),
        _ => GatewayError::Unreachable(format!("HTTP {status}")),
    }
}

fn parse_head(frame: Option<&Vec<u8>>) -> Result<ResponseHead, GatewayError> {
    frame
        .and_then(|f| serde_json::from_slice::<ResponseHead>(f).ok())
        .ok_or_else(|| GatewayError::Untrusted("missing response head".into()))
}

pub struct GatewayResponse {
    pub status: u16,
    #[allow(dead_code)]
    pub content_type: String,
    pub body: Vec<u8>,
}

impl GatewayResponse {
    pub fn json(&self) -> Value {
        json_of(&self.body)
    }
}

async fn sealed_post(origin: &str, creds: &Credentials, method: &str, path: &str, body: Option<&[u8]>, timeout: Duration)
    -> Result<(reqwest::Response, FrameOpener), GatewayError> {
    let envelope = channel::make_envelope(method, path, body, channel::now_seconds());
    let sealed = channel::seal(&envelope, &creds.mac_public_key, &creds.device_key, &creds.mac_id, &creds.device_id)
        .map_err(|e| GatewayError::Untrusted(e.to_string()))?;
    let headers = [("Content-Type", channel::SEALED_CONTENT_TYPE), ("X-NetRunner-Device", creds.device_id.as_str())];
    let resp = guarded_post(origin, "/v1/sealed", &headers, sealed.wire, timeout).await?;
    let status = resp.status().as_u16();
    if status != 200 {
        let body = read_capped(resp, 4096).await.unwrap_or_default();
        return Err(outer_failure(status, &body));
    }
    Ok((resp, FrameOpener::new(&sealed.response_key)))
}

/// One sealed request, whole response. The inner status is returned, not thrown.
pub async fn send(origin: &str, creds: &Credentials, method: &str, path: &str, body: Option<&[u8]>, timeout: Duration) -> Result<GatewayResponse, GatewayError> {
    let (resp, mut opener) = sealed_post(origin, creds, method, path, body, timeout).await?;
    let data = read_capped(resp, MAX_WHOLE_RESPONSE).await?;
    let frames = opener.feed(&data).map_err(|e| GatewayError::Untrusted(e.to_string()))?;
    opener.finish().map_err(|e| GatewayError::Untrusted(e.to_string()))?;
    let head = parse_head(frames.first())?;
    Ok(GatewayResponse { status: head.status, content_type: head.content_type, body: frames.into_iter().skip(1).flatten().collect() })
}

/// One sealed request whose body arrives in frames (chat). `on_frame` gets each frame's bytes.
/// A sealed non-200 status ends with `Rejected`.
pub async fn stream(
    origin: &str,
    creds: &Credentials,
    method: &str,
    path: &str,
    body: &[u8],
    mut on_frame: impl FnMut(Vec<u8>),
) -> Result<(), GatewayError> {
    let (resp, mut opener) = sealed_post(origin, creds, method, path, Some(body), Duration::from_secs(24 * 3600)).await?;
    let mut head: Option<ResponseHead> = None;
    let mut error_body = Vec::new();
    let mut total = 0usize;
    let mut s = resp.bytes_stream();
    while let Some(chunk) = s.next().await {
        let chunk = chunk.map_err(|e| GatewayError::Unreachable(format!("the connection dropped: {e}")))?;
        total += chunk.len();
        if total > MAX_STREAM_RESPONSE {
            return Err(GatewayError::Untrusted("the answer was larger than allowed".into()));
        }
        for frame in opener.feed(&chunk).map_err(|e| GatewayError::Untrusted(e.to_string()))? {
            match &head {
                None => head = Some(parse_head(Some(&frame))?),
                Some(h) if h.status == 200 => {
                    if !frame.is_empty() {
                        on_frame(frame)
                    }
                }
                Some(_) => error_body.extend_from_slice(&frame),
            }
        }
    }
    opener.finish().map_err(|e| GatewayError::Untrusted(e.to_string()))?;
    match head {
        None => Err(GatewayError::Untrusted("missing response head".into())),
        Some(h) if h.status != 200 => Err(GatewayError::Rejected(h.status, error_field(&json_of(&error_body)))),
        Some(_) => Ok(()),
    }
}

/// Confirms that the paired Mac answers and still accepts this device; returns the expiry.
pub async fn hello(origin: &str, creds: &Credentials) -> Result<i64, GatewayError> {
    let r = send(origin, creds, "GET", "/v1/hello", None, Duration::from_secs(10)).await?;
    let j = r.json();
    if r.status != 200 {
        return Err(GatewayError::Rejected(r.status, error_field(&j)));
    }
    // Sealed by the paired key, yet naming another pairing: not verified, and not a refusal.
    if j.get("mac_id").and_then(Value::as_str) != Some(creds.mac_id.as_str()) || j.get("device_id").and_then(Value::as_str) != Some(creds.device_id.as_str()) {
        return Err(GatewayError::Untrusted("the Mac answered for another pairing".into()));
    }
    Ok(j.get("expires_at").and_then(Value::as_f64).map(|v| v as i64).unwrap_or(creds.expires_at))
}

/// Replaces this device's key (review M1). Refused locally unless due and still valid. The
/// caller must save the returned credentials at once.
pub async fn rotate(origin: &str, creds: &Credentials) -> Result<Credentials, GatewayError> {
    let now = channel::now_seconds();
    if creds.expired(now) {
        return Err(GatewayError::Rejected(401, "credential expired; pair again".into()));
    }
    if !creds.needs_rotation(now) {
        return Err(GatewayError::Pairing(None, "rotation is not due yet".into()));
    }
    let (next, next_pub) = channel::generate_private_key();
    let body = serde_json::to_vec(&serde_json::json!({ "device_public_key": channel::encode_public_key(&next_pub) })).unwrap_or_default();
    let r = send(origin, creds, "POST", "/v1/device/rotate", Some(&body), Duration::from_secs(10)).await?;
    let j = r.json();
    match (r.status, j.get("expires_at").and_then(Value::as_f64)) {
        (200, Some(expires)) => Ok(Credentials { device_key: next, expires_at: expires as i64, ..creds.clone() }),
        _ => Err(GatewayError::Rejected(r.status, error_field(&j))),
    }
}

/// Tells the Mac to forget this device. Best effort: the caller deletes its key either way.
pub async fn unpair(origin: &str, creds: &Credentials) {
    let _ = send(origin, creds, "POST", "/v1/device/revoke", None, Duration::from_secs(5)).await;
}

// ---------------------------------------------------------------------------------------
// Verification decisions (H2)

#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "snake_case")]
pub enum PairCheck {
    Verified,
    Rejected,
    RefusedUnverified,
    Unreachable,
}

/// Maps one hello attempt to a check result. Only a SEALED inner 401 reads as rejected.
pub fn pair_check_of(result: &Result<i64, GatewayError>) -> PairCheck {
    match result {
        Ok(_) => PairCheck::Verified,
        Err(GatewayError::Rejected(401, _)) => PairCheck::Rejected,
        Err(GatewayError::RefusedUnverified(..)) => PairCheck::RefusedUnverified,
        Err(_) => PairCheck::Unreachable,
    }
}

/// H2: the one rule for deleting a saved pairing.
pub fn should_remove(check: PairCheck) -> bool {
    check == PairCheck::Rejected
}

pub async fn check(origin: &str, creds: &Credentials) -> PairCheck {
    if creds.expired(channel::now_seconds()) {
        return PairCheck::Rejected;
    }
    pair_check_of(&hello(origin, creds).await)
}

/// A saved secret that is not an nrk1 credential is a pre-v1 bearer token: refuse, never send.
pub fn credentials_or_refuse(secret: Option<String>) -> Result<Credentials, GatewayError> {
    secret
        .as_deref()
        .and_then(Credentials::decode)
        .ok_or_else(|| GatewayError::Legacy("This pairing is from an older NetRunner version or is missing. Forget the Mac and pair again.".into()))
}

// ---------------------------------------------------------------------------------------
// Pairing (`GatewayPairing`)

#[derive(Clone)]
pub struct PairingStart {
    pub mac_id: String,
    pub pairing_id: String,
    pub code: String,
    pub mac_public_key: channel::PublicKey,
    pub device_key: channel::PrivateKey,
    pub device_nonce: [u8; 16],
}

async fn post_json(origin: &str, path: &str, body: Value, timeout: Duration) -> Result<Value, GatewayError> {
    let bytes = serde_json::to_vec(&body).unwrap_or_default();
    let resp = guarded_post(origin, path, &[("Content-Type", "application/json")], bytes, timeout).await?;
    let status = resp.status().as_u16();
    let j = json_of(&read_capped(resp, MAX_PAIR_RESPONSE).await.unwrap_or_default());
    if status != 200 {
        let detail = if status == 403 { "the Mac's owner declined".to_string() } else { format!("HTTP {status} {}", error_field(&j)) };
        return Err(GatewayError::Pairing(Some(status), detail));
    }
    Ok(j)
}

/// Step 1: commit to a fresh key, learn the Mac's key and nonce, compute the code.
pub async fn begin_pairing(origin: &str, device_name: &str) -> Result<PairingStart, GatewayError> {
    let (device_key, device_pub) = channel::generate_private_key();
    let device_nonce = channel::random_bytes::<16>();
    let commitment = channel::commitment(&channel::public_raw(&device_pub), &device_nonce);
    let j = post_json(origin, "/pair/start", serde_json::json!({ "name": device_name, "commitment": commitment }), Duration::from_secs(10)).await?;
    let incomplete = || GatewayError::Pairing(None, "the Mac's answer was incomplete".into());
    let mac_id = j.get("mac_id").and_then(Value::as_str).ok_or_else(incomplete)?.to_string();
    let pairing_id = j.get("pairing_id").and_then(Value::as_str).ok_or_else(incomplete)?.to_string();
    let mac_public_key = j.get("mac_public_key").and_then(Value::as_str).and_then(|t| channel::decode_public_key(t).ok()).ok_or_else(incomplete)?;
    use base64::Engine;
    let mac_nonce = j
        .get("mac_nonce")
        .and_then(Value::as_str)
        .and_then(|t| base64::engine::general_purpose::STANDARD.decode(t).ok())
        .filter(|n| n.len() >= 16)
        .ok_or_else(incomplete)?;
    let code = channel::comparison_code(&mac_id, &channel::public_raw(&mac_public_key), &channel::public_raw(&device_pub), &device_nonce, &mac_nonce);
    Ok(PairingStart { mac_id, pairing_id, code, mac_public_key, device_key, device_nonce })
}

/// Step 2: reveal the key (the Mac checks the commitment and asks its owner), then prove the
/// keys with a sealed hello. The credentials returned are NOT saved: the caller holds them in
/// memory until the owner confirms the code (H1).
pub async fn finish_pairing(origin: &str, p: &PairingStart) -> Result<Credentials, GatewayError> {
    use base64::Engine;
    let device_pub = channel::public_of(&p.device_key);
    let j = post_json(
        origin,
        "/pair/finish",
        serde_json::json!({
            "pairing_id": p.pairing_id,
            "device_public_key": channel::encode_public_key(&device_pub),
            "device_nonce": base64::engine::general_purpose::STANDARD.encode(p.device_nonce),
        }),
        Duration::from_secs(150),
    )
    .await?;
    let device_id = j.get("device_id").and_then(Value::as_str).filter(|s| !s.is_empty() && s.len() <= 128);
    let expires = j.get("expires_at").and_then(Value::as_f64);
    let (Some(device_id), Some(expires)) = (device_id, expires) else {
        return Err(GatewayError::Pairing(None, "the Mac's answer was incomplete".into()));
    };
    let mut creds = Credentials {
        mac_id: p.mac_id.clone(),
        device_id: device_id.to_string(),
        mac_public_key: p.mac_public_key.clone(),
        device_key: p.device_key.clone(),
        expires_at: expires as i64,
    };
    creds.expires_at = hello(origin, &creds).await?;
    Ok(creds)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn legacy_paths_fail_closed() {
        for p in ["/pair", "/v1/models", "/v1/chat/completions", "/v1/model/prepare", "/health"] {
            assert!(matches!(assert_channel_request(p, &[]), Err(GatewayError::Legacy(_))), "{p}");
        }
        assert!(assert_channel_request("/pair/start", &[("Authorization", "Bearer x")]).is_err());
        assert!(assert_channel_request("/v1/sealed", &[("Content-Type", "application/json"), ("X-NetRunner-Device", "d")]).is_err());
        assert!(assert_channel_request("/v1/sealed", &[("Content-Type", channel::SEALED_CONTENT_TYPE)]).is_err());
        assert!(assert_channel_request("/v1/sealed", &[("Content-Type", channel::SEALED_CONTENT_TYPE), ("X-NetRunner-Device", "d")]).is_ok());
        assert!(matches!(credentials_or_refuse(Some("0123456789abcdef0123456789abcdef".into())), Err(GatewayError::Legacy(_))));
        assert!(matches!(credentials_or_refuse(None), Err(GatewayError::Legacy(_))));
    }

    #[test]
    fn h2_decision_table() {
        assert_eq!(pair_check_of(&Ok(0)), PairCheck::Verified);
        assert_eq!(pair_check_of(&Err(GatewayError::Rejected(401, String::new()))), PairCheck::Rejected);
        assert_eq!(pair_check_of(&Err(GatewayError::Rejected(403, String::new()))), PairCheck::Unreachable);
        for s in [401, 403, 426] {
            let e = outer_failure(s, b"{}");
            assert_eq!(pair_check_of(&Err(e)), PairCheck::RefusedUnverified);
        }
        assert_eq!(pair_check_of(&Err(outer_failure(500, b""))), PairCheck::Unreachable);
        assert_eq!(pair_check_of(&Err(GatewayError::Untrusted(String::new()))), PairCheck::Unreachable);
        assert!(should_remove(PairCheck::Rejected));
        assert!(!should_remove(PairCheck::RefusedUnverified));
        assert!(!should_remove(PairCheck::Unreachable));
        assert!(!should_remove(PairCheck::Verified));
    }
}
