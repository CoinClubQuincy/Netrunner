//! Credentials live in the operating system's credential store (macOS Keychain, Windows
//! Credential Manager, the Secret Service on Linux), never in the web view, local storage,
//! graph files or model messages. The web view can ask whether a credential exists, store a
//! new one or forget one; it can never read one back.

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
        Err(e) => Err(format!("Could not read the credential: {e}")),
    }
}

fn set(service: &str, account: &str, secret: &str) -> Result<(), String> {
    entry(service, account)?
        .set_password(secret)
        .map_err(|e| format!("Could not save the credential: {e}"))
}

fn forget(service: &str, account: &str) -> Result<(), String> {
    match entry(service, account)?.delete_credential() {
        Ok(()) | Err(keyring::Error::NoEntry) => Ok(()),
        Err(e) => Err(format!("Could not remove the credential: {e}")),
    }
}

/// Gateway ids are UUIDs this app generates; refuse anything else as an account name.
fn gateway_account(gateway_id: &str) -> Result<&str, String> {
    if uuid::Uuid::parse_str(gateway_id).is_ok() {
        Ok(gateway_id)
    } else {
        Err("Unknown gateway.".into())
    }
}

pub fn gateway_token(gateway_id: &str) -> Result<Option<String>, String> {
    get(SERVICE_GATEWAY, gateway_account(gateway_id)?)
}

pub fn set_gateway_token(gateway_id: &str, token: &str) -> Result<(), String> {
    set(SERVICE_GATEWAY, gateway_account(gateway_id)?, token)
}

pub fn forget_gateway_token(gateway_id: &str) -> Result<(), String> {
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
