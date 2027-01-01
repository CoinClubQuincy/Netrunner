//! Credentials live in the operating system's credential store (macOS Keychain, Windows
//! Credential Manager, the Secret Service on Linux), never in the web view, local storage,
//! graph files or model messages. The web view can ask whether a credential exists, store a
//! new one or forget one; it can never read one back.
//!
//! This is NetRunner Desktop's key service. Besides the values held by the OS store, it keeps a
//! metadata index (version, created, rotated) and an append-only audit log chained by SHA-256,
//! both in the app data folder and both free of values. It is independent of ARC's key service.

use sha2::{Digest, Sha256};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

static KEY_DIR: OnceLock<PathBuf> = OnceLock::new();
static KEY_LOCK: Mutex<()> = Mutex::new(());

/// Where the index and audit log live. Called once at startup.
pub fn init(dir: PathBuf) {
    let _ = KEY_DIR.set(dir);
}

fn record(action: &str, service: &str, account: &str, result: &str) {
    if let Some(dir) = KEY_DIR.get() {
        let _guard = KEY_LOCK.lock();
        let _ = keylog::record(dir, action, &format!("{service}/{account}"), result);
    }
}

const SERVICE_GATEWAY: &str = "NetRunner.Desktop.Gateway";
const SERVICE_ARC: &str = "NetRunner.Desktop.ArcGateway";
const ARC_ACCOUNT: &str = "gateway";

fn entry(service: &str, account: &str) -> Result<keyring::Entry, String> {
    keyring::Entry::new(service, account).map_err(|e| format!("The system credential store is unavailable: {e}"))
}

fn get(service: &str, account: &str) -> Result<Option<String>, String> {
    match entry(service, account)?.get_password() {
        Ok(v) => Ok(Some(v)),
        Err(keyring::Error::NoEntry) => Ok(None),
        Err(e) => {
            record("reveal", service, account, "error");
            Err(format!("Could not read the credential: {e}"))
        }
    }
}

fn set(service: &str, account: &str, secret: &str) -> Result<(), String> {
    if secret.is_empty() || secret.len() > 64 * 1024 {
        return Err("Credential is empty or too large.".into());
    }
    let saved = entry(service, account)?
        .set_password(secret)
        .map_err(|e| format!("Could not save the credential: {e}"));
    record("store", service, account, if saved.is_ok() { "ok" } else { "error" });
    saved
}

fn forget(service: &str, account: &str) -> Result<(), String> {
    let removed = match entry(service, account)?.delete_credential() {
        Ok(()) | Err(keyring::Error::NoEntry) => Ok(()),
        Err(e) => Err(format!("Could not remove the credential: {e}")),
    };
    record("forget", service, account, if removed.is_ok() { "ok" } else { "error" });
    removed
}

/// Gateway ids are UUIDs this app generates; refuse anything else as an account name.
fn gateway_account(gateway_id: &str) -> Result<&str, String> {
    if uuid::Uuid::parse_str(gateway_id).is_ok() {
        Ok(gateway_id)
    } else {
        Err("Unknown gateway.".into())
    }
}

/// The nr-gateway/1 credential for one paired Mac (`Credentials::encoded()`, "nrk1:..."): this
/// computer's device private key, the Mac's public key, both ids and the expiry. A value saved
/// by a pre-v1 build (a bearer token) is still returned here so it can be refused, never sent.
pub fn gateway_credential(gateway_id: &str) -> Result<Option<String>, String> {
    get(SERVICE_GATEWAY, gateway_account(gateway_id)?)
}

pub fn set_gateway_credential(gateway_id: &str, encoded: &str) -> Result<(), String> {
    if !encoded.starts_with(crate::channel::CREDENTIAL_PREFIX) {
        return Err("Only an nr-gateway/1 credential can be saved for a Mac.".into());
    }
    set(SERVICE_GATEWAY, gateway_account(gateway_id)?, encoded)
}

pub fn forget_gateway_credential(gateway_id: &str) -> Result<(), String> {
    forget(SERVICE_GATEWAY, gateway_account(gateway_id)?)
}

pub fn arc_token() -> Result<Option<String>, String> {
    get(SERVICE_ARC, ARC_ACCOUNT)
}

pub fn set_arc_token(token: &str) -> Result<(), String> {
    set(SERVICE_ARC, ARC_ACCOUNT, token)
}

pub fn forget_arc_token() -> Result<(), String> {
    forget(SERVICE_ARC, ARC_ACCOUNT)
}

/// Index and audit log. Takes slot names and results only; there is no parameter for a value.
pub mod keylog {
    use super::*;
    use std::collections::BTreeMap;
    use std::fs::{self, OpenOptions};
    use std::io::{self, Write};

    pub const GENESIS: &str = "0000000000000000000000000000000000000000000000000000000000000000";

    #[derive(serde::Serialize, serde::Deserialize, Clone, Debug, PartialEq)]
    pub struct Entry {
        pub version: u64,
        pub created: u64,
        pub rotated: Option<u64>,
    }

    fn now() -> u64 {
        SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
    }

    fn private_dir(dir: &Path) -> io::Result<()> {
        fs::create_dir_all(dir)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(dir, fs::Permissions::from_mode(0o700))?;
        }
        Ok(())
    }

    fn open_private(path: &Path, append: bool) -> io::Result<fs::File> {
        let mut options = OpenOptions::new();
        options.create(true);
        if append { options.append(true); } else { options.write(true).truncate(true); }
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        options.open(path)
    }

    fn sha256(line: &[u8]) -> String {
        Sha256::digest(line).iter().map(|b| format!("{b:02x}")).collect()
    }

    pub fn index(dir: &Path) -> BTreeMap<String, Entry> {
        fs::read(dir.join("index.json")).ok()
            .and_then(|data| serde_json::from_slice(&data).ok())
            .unwrap_or_default()
    }

    fn lines(dir: &Path) -> Vec<Vec<u8>> {
        fs::read(dir.join("audit.jsonl")).unwrap_or_default()
            .split(|b| *b == b'\n').filter(|l| !l.is_empty()).map(|l| l.to_vec()).collect()
    }

    /// Updates the index (store bumps the version, forget removes it) and appends one audit line.
    pub fn record(dir: &Path, action: &str, slot: &str, result: &str) -> io::Result<()> {
        private_dir(dir)?;
        let mut idx = index(dir);
        let mut version = None;
        if result == "ok" {
            match action {
                "store" => {
                    let at = now();
                    let e = idx.entry(slot.to_string()).or_insert(Entry { version: 0, created: at, rotated: None });
                    e.version += 1;
                    if e.version > 1 { e.rotated = Some(at); }
                    version = Some(e.version);
                }
                "forget" => { idx.remove(slot); }
                _ => {}
            }
            let mut f = open_private(&dir.join("index.json"), false)?;
            f.write_all(&serde_json::to_vec(&idx).map_err(io::Error::other)?)?;
        }
        let prev = lines(dir).last().map(|l| sha256(l)).unwrap_or_else(|| GENESIS.to_string());
        let action = if action == "store" && version.unwrap_or(1) > 1 { "rotate" } else { action };
        let mut line = serde_json::to_vec(&serde_json::json!({
            "time": now(), "action": action, "slot": slot, "result": result, "version": version, "prev": prev,
        })).map_err(io::Error::other)?;
        line.push(b'\n');
        open_private(&dir.join("audit.jsonl"), true)?.write_all(&line)
    }

    /// (intact, entries checked)
    pub fn verify(dir: &Path) -> (bool, usize) {
        let mut prev = GENESIS.to_string();
        let all = lines(dir);
        for (n, line) in all.iter().enumerate() {
            let ok = serde_json::from_slice::<serde_json::Value>(line).ok()
                .and_then(|v| v.get("prev").and_then(|p| p.as_str()).map(|p| p == prev))
                .unwrap_or(false);
            if !ok { return (false, n + 1); }
            prev = sha256(line);
        }
        (true, all.len())
    }
}

#[cfg(test)]
mod tests {
    use super::keylog;
    use std::path::PathBuf;

    fn temp_dir(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("netrunner-keylog-{tag}-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn index_versions_and_audit_chain() {
        let dir = temp_dir("chain");
        keylog::record(&dir, "store", "NetRunner.Desktop.Gateway/g1", "ok").unwrap();
        keylog::record(&dir, "store", "NetRunner.Desktop.Gateway/g1", "ok").unwrap();
        keylog::record(&dir, "reveal", "NetRunner.Desktop.Gateway/g1", "error").unwrap();
        let idx = keylog::index(&dir);
        assert_eq!(2, idx["NetRunner.Desktop.Gateway/g1"].version);
        assert!(idx["NetRunner.Desktop.Gateway/g1"].rotated.is_some());
        assert_eq!((true, 3), keylog::verify(&dir));
        let log = std::fs::read_to_string(dir.join("audit.jsonl")).unwrap();
        assert!(log.contains("\"rotate\""));
        keylog::record(&dir, "forget", "NetRunner.Desktop.Gateway/g1", "ok").unwrap();
        assert!(keylog::index(&dir).is_empty());
        std::fs::remove_dir_all(dir).ok();
    }

    #[test]
    fn tampering_is_detected() {
        let dir = temp_dir("tamper");
        keylog::record(&dir, "store", "a/b", "ok").unwrap();
        keylog::record(&dir, "store", "a/c", "ok").unwrap();
        let path = dir.join("audit.jsonl");
        let edited = std::fs::read_to_string(&path).unwrap().replacen("a/b", "a/x", 1);
        std::fs::write(&path, edited).unwrap();
        assert_eq!((false, 2), keylog::verify(&dir));
        std::fs::remove_dir_all(dir).ok();
    }

    #[cfg(unix)]
    #[test]
    fn files_are_owner_only() {
        use std::os::unix::fs::PermissionsExt;
        let dir = temp_dir("perms");
        keylog::record(&dir, "store", "a/b", "ok").unwrap();
        for name in ["audit.jsonl", "index.json"] {
            let mode = std::fs::metadata(dir.join(name)).unwrap().permissions().mode();
            assert_eq!(0, mode & 0o077, "{name}");
        }
        assert_eq!(0, std::fs::metadata(&dir).unwrap().permissions().mode() & 0o077);
        std::fs::remove_dir_all(dir).ok();
    }
}
