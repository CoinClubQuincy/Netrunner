//! Local documents: the shared conversation, planning graphs, agent sessions and settings.
//! Each is one JSON file in the app's data directory, written atomically (temporary file,
//! then rename) so a crash never leaves half a document. Names are a fixed allowlist.

use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};

pub const MAX_DOCUMENT_BYTES: usize = 8 * 1024 * 1024;
const NAMES: [&str; 4] = ["conversation", "graphs", "sessions", "settings"];

pub fn document_path(dir: &Path, name: &str) -> Result<PathBuf, String> {
    if NAMES.contains(&name) {
        Ok(dir.join(format!("{name}.json")))
    } else {
        Err("Unknown document.".into())
    }
}

pub fn read(dir: &Path, name: &str) -> Result<Option<String>, String> {
    let path = document_path(dir, name)?;
    match fs::metadata(&path) {
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(format!("Could not read {name}: {e}")),
        Ok(m) if m.len() as usize > MAX_DOCUMENT_BYTES => return Err(format!("{name} is larger than allowed.")),
        Ok(_) => {}
    }
    fs::read_to_string(&path).map(Some).map_err(|e| format!("Could not read {name}: {e}"))
}

pub fn write(dir: &Path, name: &str, json: &str) -> Result<(), String> {
    let path = document_path(dir, name)?;
    if json.len() > MAX_DOCUMENT_BYTES {
        return Err(format!("{name} is larger than allowed."));
    }
    serde_json::from_str::<serde_json::Value>(json).map_err(|_| format!("{name} is not valid JSON."))?;
    fs::create_dir_all(dir).map_err(|e| format!("Could not create the data folder: {e}"))?;
    let tmp = dir.join(format!(".{name}.json.tmp"));
    {
        let mut f = fs::File::create(&tmp).map_err(|e| format!("Could not write {name}: {e}"))?;
        f.write_all(json.as_bytes()).map_err(|e| format!("Could not write {name}: {e}"))?;
        f.sync_all().map_err(|e| format!("Could not write {name}: {e}"))?;
    }
    fs::rename(&tmp, &path).map_err(|e| format!("Could not save {name}: {e}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_dir(tag: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("netrunner-store-test-{tag}-{}", uuid::Uuid::new_v4()));
        fs::create_dir_all(&d).unwrap();
        d
    }

    #[test]
    fn round_trip_and_missing() {
        let d = temp_dir("rt");
        assert_eq!(read(&d, "graphs").unwrap(), None);
        write(&d, "graphs", "{\"a\":1}").unwrap();
        assert_eq!(read(&d, "graphs").unwrap().as_deref(), Some("{\"a\":1}"));
        fs::remove_dir_all(d).ok();
    }

    #[test]
    fn refuses_unknown_names_and_bad_json() {
        let d = temp_dir("bad");
        assert!(write(&d, "../escape", "{}").is_err());
        assert!(write(&d, "graphs.json", "{}").is_err());
        assert!(read(&d, "secrets").is_err());
        assert!(write(&d, "graphs", "{not json").is_err());
        assert_eq!(read(&d, "graphs").unwrap(), None);
        fs::remove_dir_all(d).ok();
    }
}
