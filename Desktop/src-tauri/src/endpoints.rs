//! Where NetRunner Desktop is allowed to connect, and what it is allowed to ask for.
//!
//! The web view never makes network requests itself (the CSP allows IPC only). Every request
//! goes through a command in this crate, and every command checks its endpoint here first.
//!
//! * NetRunner Gateway (a paired Mac): plain HTTP with a bearer token, so it must be on this
//!   machine, the local network, a link-local address, a `.local` name or a tailnet.
//! * Ollama on this computer: loopback only.
//! * ARC: https only, no credentials, path, query or fragment in the address, read-only paths.

use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};
use url::{Host, Url};

pub const ARC_OBSERVATIONS: [&str; 12] = [
    "system.status",
    "system.inventory",
    "storage.status",
    "service.list",
    "vm.list",
    "container.list",
    "toolchain.status",
    "security.status",
    "backup.status",
    "storage.mounts",
    "storage.devices",
    "package.list",
];

fn parse_origin(input: &str, allow_http: bool) -> Result<Url, String> {
    let url = Url::parse(input.trim()).map_err(|_| "That is not a valid address.".to_string())?;
    match url.scheme() {
        "https" => {}
        "http" if allow_http => {}
        _ => {
            return Err(if allow_http {
                "Use an http:// or https:// address.".into()
            } else {
                "This connection is https only.".into()
            })
        }
    }
    if !url.username().is_empty() || url.password().is_some() {
        return Err("Do not put credentials in the address.".into());
    }
    if url.query().is_some() || url.fragment().is_some() {
        return Err("The address cannot carry a query or fragment.".into());
    }
    if !(url.path().is_empty() || url.path() == "/") {
        return Err("Give the server address only, without a path.".into());
    }
    if url.host().is_none() {
        return Err("The address needs a host.".into());
    }
    Ok(url)
}

fn origin_string(url: &Url) -> String {
    url.origin().ascii_serialization()
}

fn is_loopback_host(host: &Host<&str>) -> bool {
    match host {
        Host::Domain(d) => d.eq_ignore_ascii_case("localhost"),
        Host::Ipv4(ip) => ip.is_loopback(),
        Host::Ipv6(ip) => ip.is_loopback(),
    }
}

fn is_private_v4(ip: &Ipv4Addr) -> bool {
    let o = ip.octets();
    ip.is_loopback()
        || ip.is_private()
        || ip.is_link_local()
        // 100.64.0.0/10: carrier-grade NAT, used by tailnets.
        || (o[0] == 100 && (o[1] & 0b1100_0000) == 64)
}

fn is_private_v6(ip: &Ipv6Addr) -> bool {
    let first = ip.segments()[0];
    ip.is_loopback()
        // fc00::/7 unique local
        || (first & 0xfe00) == 0xfc00
        // fe80::/10 link-local
        || (first & 0xffc0) == 0xfe80
}

fn is_local_network_host(host: &Host<&str>) -> bool {
    match host {
        Host::Domain(d) => {
            let d = d.to_ascii_lowercase();
            d == "localhost" || d.ends_with(".local") || d.ends_with(".ts.net")
        }
        Host::Ipv4(ip) => is_private_v4(ip),
        Host::Ipv6(ip) => is_private_v6(ip),
    }
}

/// A NetRunner Gateway address, normalised to its origin (`http://192.168.1.20:18080`).
pub fn gateway_origin(input: &str) -> Result<String, String> {
    let url = parse_origin(input, true)?;
    let host = url.host().ok_or("The address needs a host.")?;
    if !is_local_network_host(&host) {
        return Err("NetRunner Gateway is reached on this computer, the local network or a tailnet only.".into());
    }
    Ok(origin_string(&url))
}

/// An Ollama address on this computer.
pub fn ollama_origin(input: &str) -> Result<String, String> {
    let url = parse_origin(input, true)?;
    let host = url.host().ok_or("The address needs a host.")?;
    if !is_loopback_host(&host) {
        return Err("Ollama is used on this computer only (localhost).".into());
    }
    Ok(origin_string(&url))
}

/// An ARC gateway address: https only, as on the phone.
pub fn arc_origin(input: &str) -> Result<String, String> {
    let url = parse_origin(input, false)?;
    Ok(origin_string(&url))
}

/// The read-only ARC paths the desktop may request.
pub fn arc_path(path: &str) -> Result<&str, String> {
    let ok = match path {
        "/v1/status" | "/v1/capabilities" | "/v1/jobs" => true,
        p if p.starts_with("/v1/observe/") => ARC_OBSERVATIONS.contains(&&p["/v1/observe/".len()..]),
        p if p.starts_with("/v1/events/") => {
            let cursor = &p["/v1/events/".len()..];
            !cursor.is_empty() && cursor.len() <= 19 && cursor.bytes().all(|b| b.is_ascii_digit())
        }
        _ => false,
    };
    if ok {
        Ok(path)
    } else {
        Err("That ARC request is not one NetRunner Desktop makes.".into())
    }
}

/// Same rule as `ArcBridge.storeCredential` on the phone.
pub fn arc_token_ok(token: &str) -> bool {
    (32..=4096).contains(&token.len()) && token.bytes().all(|b| (33..=126).contains(&b))
}

/// Gateway pairing tokens are opaque, but never control characters or whitespace.
pub fn gateway_token_ok(token: &str) -> bool {
    (16..=4096).contains(&token.len()) && token.bytes().all(|b| (33..=126).contains(&b))
}

#[allow(dead_code)]
pub fn is_ip_private(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => is_private_v4(&v4),
        IpAddr::V6(v6) => is_private_v6(&v6),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn gateway_accepts_local_network_and_tailnet() {
        assert_eq!(gateway_origin("http://192.168.1.20:18080").unwrap(), "http://192.168.1.20:18080");
        assert_eq!(gateway_origin("http://10.0.0.5:18080/").unwrap(), "http://10.0.0.5:18080");
        assert!(gateway_origin("http://172.20.1.1:18080").is_ok());
        assert!(gateway_origin("http://127.0.0.1:18080").is_ok());
        assert!(gateway_origin("http://localhost:18080").is_ok());
        assert!(gateway_origin("http://studio.local:18080").is_ok());
        assert!(gateway_origin("http://100.101.1.2:18080").is_ok());
        assert!(gateway_origin("http://mac.tailnet-name.ts.net:18080").is_ok());
        assert!(gateway_origin("http://[fd00::1]:18080").is_ok());
        assert!(gateway_origin("http://[fe80::1]:18080").is_ok());
    }

    #[test]
    fn gateway_refuses_public_and_malformed() {
        assert!(gateway_origin("http://8.8.8.8:18080").is_err());
        assert!(gateway_origin("http://example.com:18080").is_err());
        assert!(gateway_origin("http://172.32.0.1:18080").is_err());
        assert!(gateway_origin("http://100.128.0.1:18080").is_err());
        assert!(gateway_origin("ftp://192.168.1.2").is_err());
        assert!(gateway_origin("http://user:pw@192.168.1.2").is_err());
        assert!(gateway_origin("http://192.168.1.2/v1").is_err());
        assert!(gateway_origin("http://192.168.1.2/?q=1").is_err());
        assert!(gateway_origin("http://192.168.1.2/#x").is_err());
        assert!(gateway_origin("not a url").is_err());
        assert!(gateway_origin("http://[2001:db8::1]:18080").is_err());
    }

    #[test]
    fn ollama_is_loopback_only() {
        assert_eq!(ollama_origin("http://127.0.0.1:11434").unwrap(), "http://127.0.0.1:11434");
        assert!(ollama_origin("http://localhost:11434").is_ok());
        assert!(ollama_origin("http://[::1]:11434").is_ok());
        assert!(ollama_origin("http://192.168.1.5:11434").is_err());
        assert!(ollama_origin("http://example.com:11434").is_err());
    }

    #[test]
    fn arc_is_https_only() {
        assert_eq!(arc_origin("https://arc.example.net").unwrap(), "https://arc.example.net");
        assert_eq!(arc_origin("https://arc.example.net:8443/").unwrap(), "https://arc.example.net:8443");
        assert!(arc_origin("http://arc.example.net").is_err());
        assert!(arc_origin("https://arc.example.net/v1/status").is_err());
        assert!(arc_origin("https://u:p@arc.example.net").is_err());
    }

    #[test]
    fn arc_paths_are_read_only_allowlist() {
        for p in ["/v1/status", "/v1/capabilities", "/v1/jobs", "/v1/observe/vm.list", "/v1/events/0", "/v1/events/1234567890123456789"] {
            assert!(arc_path(p).is_ok(), "{p}");
        }
        for p in [
            "/v1/observe/unknown",
            "/v1/observe/",
            "/v1/events/",
            "/v1/events/-1",
            "/v1/events/12345678901234567890",
            "/v1/jobs/cancel",
            "/v1/jobs/abc",
            "/v1/status/../jobs",
            "/admin",
        ] {
            assert!(arc_path(p).is_err(), "{p}");
        }
    }

    #[test]
    fn token_rules() {
        assert!(arc_token_ok(&"a".repeat(32)));
        assert!(!arc_token_ok(&"a".repeat(31)));
        assert!(!arc_token_ok(&format!("{} ", "a".repeat(40))));
        assert!(gateway_token_ok("0123456789abcdef"));
        assert!(!gateway_token_ok("short"));
        assert!(!gateway_token_ok("has space in it ok"));
    }
}
