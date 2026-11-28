#!/usr/bin/env python3
"""Read-only inventory of network, logging and identity boundaries in tracked source.

This is an audit aid, not a proof of offline behavior. It emits locations only,
not source lines, credentials, URLs, or app data. Run on the owner-controlled Mac.
"""
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
PATTERNS = {
    "network": re.compile(r"\b(URLSession|NWConnection|NWBrowser|NetService|URLRequest|WKWebView|CFStream|socket)\b"),
    "external_urls": re.compile(r'https?://'),
    "remote_inference": re.compile(r"remote::|remoteInferenceAllowed|RemoteInferenceService"),
    "diagnostics": re.compile(r"\b(analytics|telemetry|MetricKit|Logger|os_log|diagnostic|crashlytics)\b", re.I),
    "public_log": re.compile(r"privacy:\s*\.public"),
    "old_app_identity": re.compile(r'com\.kellyvv\.phoneclaw|phoneclaw://'),
    "identity": re.compile(r"PRODUCT_BUNDLE_IDENTIFIER|DEVELOPMENT_TEAM|BGTaskSchedulerPermittedIdentifiers|group\."),
    "persistent_storage": re.compile(r"\b(UserDefaults|FileManager|SecItemAdd|SecItemUpdate|sqlite3|write\(to:)\b"),
}
SOURCE_SUFFIXES = {".swift", ".m", ".mm", ".h", ".c", ".cpp", ".plist", ".pbxproj", ".entitlements", ".xcprivacy", ".sh", ".py"}

def main():
    paths = subprocess.check_output(["git", "ls-files", "-z"], cwd=ROOT).decode("utf-8", "surrogateescape").split("\0")
    matches = {name: [] for name in PATTERNS}
    skipped = []
    count = 0
    for raw in paths:
        if not raw:
            continue
        rel = Path(raw)
        if rel.suffix not in SOURCE_SUFFIXES or rel.parts[0] in {"Pods", "Vendor", ".git", "Tests", "Docs"}:
            continue
        path = ROOT / rel
        if path.is_symlink() or not path.is_file() or path.stat().st_size > 2 * 1024 * 1024:
            skipped.append(raw)
            continue
        count += 1
        for number, line in enumerate(path.read_text(encoding="utf-8", errors="replace").splitlines(), start=1):
            for name, pattern in PATTERNS.items():
                if pattern.search(line):
                    matches[name].append({"file": raw, "line": number})
    print(json.dumps({
        "files_reviewed": count, "skipped": skipped,
        "counts": {name: len(rows) for name, rows in matches.items()},
        "locations": matches,
        "limitations": "Text-pattern inventory only; transitive SDKs, runtime requests, OS providers, generated code and model artifacts require separate review."
    }, indent=2))
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
