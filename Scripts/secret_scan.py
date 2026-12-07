#!/usr/bin/env python3
"""Repository secret and exposure gate. Standard library only; no network.

Fails (exit 1) when tracked files contain anything that must never be public: credentials and
API keys, private keys, wallet seeds and keys, secret-bearing file types, personal home-directory
paths, private network addresses or tailnet host names.

    python3 secret_scan.py                 # tracked files in the working tree (CI gate)
    python3 secret_scan.py --history       # every blob reachable from any ref (periodic audit)
    python3 secret_scan.py --artifacts F…  # build outputs before upload, zip/tar members included
    python3 secret_scan.py --self-test

Findings print with the value masked, so the report itself exposes nothing. A line that must keep
a deliberate example (for instance a redaction test) carries the marker "secret-scan: allow" with
a reason. Whole files that must keep such examples (vendored third-party docs, validation tests
of private-address handling) are listed in .secret-scan-allow, one "<path-glob> <rule> <reason>"
per line. Neither mechanism ever exempts private keys or secret-bearing file types.
"""
from __future__ import annotations

import argparse
import fnmatch
import io
import math
import re
import subprocess
import sys
import tarfile
import zipfile
from collections import Counter
from pathlib import Path

MAX_BYTES = 4 * 1024 * 1024
ALLOW = "secret-scan: allow"
ALLOW_FILE = ".secret-scan-allow"
NEVER_ALLOWED = {"private-key", "secret-bearing-file"}
# Values published by vendors as non-working documentation examples.
DOC_EXAMPLES = {"AKIAIOSFODNN7EXAMPLE", "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"}

_R = [
    ("aws-access-key-id", r"\b(?:AKIA|ASIA|ABIA|ACCA)[0-9A-Z]{16}\b"),
    ("aws-secret-key", r"(?i)aws.{0,25}(?:secret|private).{0,10}[=:]\s*['\"]?([A-Za-z0-9/+]{40})\b"),
    ("github-token", r"\b(?:gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{50,})"),
    ("openai-key", r"\bsk-(?:proj-|svcacct-|admin-)?[A-Za-z0-9_-]{32,}"),
    ("anthropic-key", r"\bsk-ant-[A-Za-z0-9_-]{20,}"),
    ("google-api-key", r"\bAIza[0-9A-Za-z_-]{35}\b"),
    ("google-oauth-secret", r"\bGOCSPX-[A-Za-z0-9_-]{20,}"),
    ("gcp-service-account", r"\"type\"\s*:\s*\"service_account\""),
    ("slack-token", r"\bxox[abposr]-[A-Za-z0-9-]{10,}"),
    ("slack-webhook", r"hooks\.slack\.com/services/T[A-Z0-9]+/B[A-Z0-9]+/[A-Za-z0-9]+"),
    ("discord-webhook", r"discord(?:app)?\.com/api/webhooks/\d+/[A-Za-z0-9_-]{20,}"),
    ("stripe-key", r"\b(?:sk|rk)_(?:live|test)_[A-Za-z0-9]{20,}"),
    ("huggingface-token", r"\bhf_[A-Za-z0-9]{30,}"),
    ("npm-token", r"\bnpm_[A-Za-z0-9]{36}\b"),
    ("pypi-token", r"\bpypi-AgE[A-Za-z0-9_-]{50,}"),
    ("sendgrid-key", r"\bSG\.[A-Za-z0-9_-]{22}\.[A-Za-z0-9_-]{43}\b"),
    ("telegram-bot-token", r"\b\d{8,10}:AA[A-Za-z0-9_-]{33}\b"),
    ("gitlab-token", r"\bglpat-[A-Za-z0-9_-]{20,}"),
    ("tailscale-key", r"\btskey-(?:auth|api|client)-[A-Za-z0-9-]{20,}"),
    ("jwt", r"\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"),
    ("url-credentials", r"\b[a-z][a-z0-9+.-]{1,15}://[^/\s:@'\"<>{}$]{1,64}:[^/\s@'\"<>{}$]{3,128}@[A-Za-z0-9.-]+"),
    ("crypto-extended-key", r"\b[xyzt]prv[1-9A-HJ-NP-Za-km-z]{100,}"),
    ("crypto-wif-key", r"(?<![A-Za-z0-9])[5KL][1-9A-HJ-NP-Za-km-z]{50,51}(?![A-Za-z0-9])"),
    ("crypto-hex-key", r"(?i)(?:priv(?:ate)?[_ -]?key|secret[_ -]?key|signing[_ -]?key|wallet|mnemonic|seed).{0,30}?['\"=:]\s*['\"]?(?:0x)?([0-9a-f]{64})\b"),
    ("crypto-keypair-bytes", r"\[\s*\d{1,3}(?:\s*,\s*\d{1,3}){63}\s*\]"),
    ("seed-phrase", r"[\"'`](?:[a-z]{3,8} ){11,23}[a-z]{3,8}[\"'`]"),
    ("assigned-secret", r"(?i)\b[a-z0-9_.-]*(?:api[_-]?key|apikey|secret|passwd|password|access[_-]?token|auth[_-]?token|client[_-]?secret)[a-z0-9_.-]*\b['\"]?\s*[:=]\s*['\"]([^'\"\s]{16,200})['\"]"),
    ("home-directory-path", r"(?<![\w.-])/(?:home|Users)/(?!(?:runner|user|username|you|me|name|example|alice|bob|USER|\$USER|<[^>]+>)/)[A-Za-z0-9_.-]+/"),
    ("private-address", r"\b(?:10\.\d{1,3}|192\.168|172\.(?:1[6-9]|2\d|3[01])|100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7]))\.\d{1,3}\.\d{1,3}\b"),
    ("tailnet-host", r"\b[a-z0-9-]+\.[a-z0-9-]+\.ts\.net\b"),
]
RULES = [(n, re.compile(p)) for n, p in _R]
BINARY_STRINGS = re.compile(rb"[\x20-\x7e]{6,}")
PRIVATE_KEY = re.compile(r"-----BEGIN (?:RSA |EC |DSA |OPENSSH |ENCRYPTED |PGP )?PRIVATE KEY(?: BLOCK)?-----")
SECRET_FILE = re.compile(r"(?i)(^|/)(\.env(\.[^/]*)?|[^/]*\.(pem|key|p12|pfx|jks|keystore|mobileprovision|provisionprofile|ppk|kdbx|tfvars|signing-key|token)|id_(rsa|dsa|ecdsa|ed25519)|credentials(\.json)?|[^/]*service[-_]?account[^/]*\.json|GoogleService-Info\.plist|google-services\.json|\.npmrc|\.netrc|\.pypirc|terraform\.tfstate(\.backup)?|keystore\.properties|local\.properties|[^/]*\.pyc|[^/]*\.sqlite3?(-wal|-shm)?|[^/]*\.db)$")
# Example networks used in tests and docs of endpoint validation stay allowed by the marker.
PLACEHOLDER = re.compile(r"(?i)(x{4,}|\*{3,}|\.\.\.|<[^>]+>|\$\{|\{\{|example|placeholder|your[_-]|changeme|dummy|redacted|sample|fake|not-a-|replace|pending|process\.env|os\.environ|getenv|keychain)")


def entropy(s: str) -> float:
    n = len(s)
    return -sum(c / n * math.log2(c / n) for c in Counter(s).values()) if n else 0.0


def mask(v: str) -> str:
    v = v.strip()
    return (v[:4] + "…" + v[-2:] if len(v) > 8 else "…") + f" (len {len(v)})"


def scan_text(path: str, text: str) -> list[tuple[str, str, int, str]]:
    found = []
    for i, line in enumerate(text.splitlines(), 1):
        line = line[:5000]
        if PRIVATE_KEY.search(line):
            found.append((path, "private-key", i, "-----BEGIN … PRIVATE KEY-----"))
            continue
        if ALLOW in line:
            continue
        for name, rx in RULES:
            for m in rx.finditer(line):
                value = m.group(m.lastindex) if m.lastindex else m.group(0)
                if value in DOC_EXAMPLES:
                    continue
                if name in ("assigned-secret", "aws-secret-key", "crypto-hex-key") and (
                        PLACEHOLDER.search(value) or entropy(value) < 3.5):
                    continue
                if name == "url-credentials" and PLACEHOLDER.search(m.group(0)):
                    continue
                found.append((path, name, i, value if name in ("home-directory-path", "private-address", "tailnet-host") else mask(value)))
    return found


def git(*args: str, data: bytes | None = None) -> bytes:
    return subprocess.run(["git", *args], input=data, capture_output=True, check=True).stdout


def tracked() -> list[tuple[str, bytes]]:
    out = []
    for name in git("ls-files", "-z").decode().split("\0"):
        p = Path(name)
        if name and p.is_file() and not p.is_symlink():
            out.append((name, p.read_bytes()[:MAX_BYTES] if p.stat().st_size <= MAX_BYTES else b""))
    return out


def history() -> list[tuple[str, bytes]]:
    seen: dict[str, str] = {}
    for line in git("rev-list", "--objects", "--all").decode().splitlines():
        oid, _, path = line.partition(" ")
        if path and oid not in seen:
            seen[oid] = path
    checks = git("cat-file", "--batch-check=%(objectname) %(objecttype) %(objectsize)",
                 data="\n".join(seen).encode()).decode().split("\n")
    out = []
    for row in checks:
        parts = row.split()
        if len(parts) == 3 and parts[1] == "blob":
            body = git("cat-file", "blob", parts[0]) if int(parts[2]) <= MAX_BYTES else b""
            out.append((f"{seen[parts[0]]}@{parts[0][:10]}", body))
    return out


def load_allowlist(path: Path) -> list[tuple[str, str]]:
    entries = []
    if path.is_file():
        for n, raw in enumerate(path.read_text().splitlines(), 1):
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            parts = line.split(None, 2)
            if len(parts) < 3:
                raise SystemExit(f"{path}:{n}: needs '<path-glob> <rule> <reason>'")
            if parts[1] in NEVER_ALLOWED or parts[1] == "*":
                raise SystemExit(f"{path}:{n}: rule {parts[1]!r} cannot be allowlisted")
            entries.append((parts[0], parts[1]))
    return entries


def allowed(finding: tuple[str, str, int, str], allowlist: list[tuple[str, str]]) -> bool:
    path = finding[0].split("@", 1)[0]
    return finding[1] not in NEVER_ALLOWED and any(
        rule == finding[1] and fnmatch.fnmatchcase(path, glob) for glob, rule in allowlist)


def run(files: list[tuple[str, bytes]]) -> list[tuple[str, str, int, str]]:
    findings = []
    for name, data in files:
        base = name.split("@", 1)[0]
        if SECRET_FILE.search(base):
            findings.append((name, "secret-bearing-file", 0, f"{len(data)} bytes"))
        if b"\x00" in data[:8000]:
            # Binary: scan printable runs, which is where compiled bytecode, archives and
            # databases keep string constants and embedded source paths.
            text = "\n".join(r.decode("ascii") for r in BINARY_STRINGS.findall(data))
            findings += [(f, r, 0, v) for f, r, _l, v in scan_text(name, text)]
            continue
        findings += scan_text(name, data.decode("utf-8", "replace"))
    return findings


# In build artifacts these describe the build machine, not a secret: reported, never fatal.
ADVISORY = {"home-directory-path", "private-address", "tailnet-host"}


def unpack(label: str, data: bytes, depth: int = 0) -> list[tuple[str, bytes]]:
    """A build output and, recursively, every member of a zip (apk, jar, wheel) or tar inside it."""
    if depth < 4 and data[:4] == b"PK\x03\x04":
        try:
            with zipfile.ZipFile(io.BytesIO(data)) as z:
                return [m for n in z.namelist() if not n.endswith("/")
                        for m in unpack(f"{label}!{n}", z.read(n), depth + 1)]
        except zipfile.BadZipFile:
            pass
    if depth < 4 and (data[:2] == b"\x1f\x8b" or data[257:262] == b"ustar"):
        try:
            with tarfile.open(fileobj=io.BytesIO(data)) as t:
                return [m for x in t if x.isfile()
                        for m in unpack(f"{label}!{x.name}", t.extractfile(x).read(), depth + 1)]
        except tarfile.TarError:
            pass
    return [(label, data)]


def artifacts(paths: list[str]) -> list[tuple[str, bytes]]:
    files: list[tuple[str, bytes]] = []
    for p in paths:
        path = Path(p)
        for f in sorted(path.rglob("*")) if path.is_dir() else [path]:
            if f.is_file() and not f.is_symlink():
                files += unpack(f.as_posix(), f.read_bytes())
    if not files:
        raise SystemExit("secret scan: no artifact files found (fail closed)")
    return files


def self_test() -> int:
    k = "AKIA" + "Q" * 16
    cases = {
        "aws-access-key-id": f"key = '{k}'",
        "github-token": "t = 'ghp_" + "a1B2" * 9 + "'",
        "private-key": "-----BEGIN " + "OPENSSH PRIVATE KEY-----",
        "seed-phrase": '"' + " ".join(["abandon"] * 11 + ["about"]) + '"',
        "home-directory-path": "path = '/home/" + "alex/projects'",
        "private-address": "host = '192.168." + "4.20'",
        "assigned-secret": 'api_key = "' + "Zq8#vT2!pL9@wR4$" + '"',
    }
    ok = True
    for rule, text in cases.items():
        hit = {f[1] for f in scan_text("t", text)}
        if rule not in hit:
            print(f"self-test: {rule} NOT detected"); ok = False
    for text in ['("AKIAIOSFODNN7EXAMPLE", "x")', 'api_key = "your-api-key-here-please"',
                 "path = '/home/runner/work'", f"k = '{k}'  # {ALLOW}: test fixture"]:
        if scan_text("t", text):
            print(f"self-test: false positive on {text!r}"); ok = False
    inner = io.BytesIO()
    with tarfile.open(fileobj=inner, mode="w:gz") as t:
        blob = cases["github-token"].encode()
        info = tarfile.TarInfo("app/config.py"); info.size = len(blob); t.addfile(info, io.BytesIO(blob))
    outer = io.BytesIO()
    with zipfile.ZipFile(outer, "w") as z:
        z.writestr("bundle.tar.gz", inner.getvalue())
    if {f[1] for f in run(unpack("a.zip", outer.getvalue()))} != {"github-token"}:
        print("self-test: nested artifact member not scanned"); ok = False
    if not allowed(("vendor/a.md", "private-address", 1, ""), [("vendor/*", "private-address")]) \
            or allowed(("vendor/a.pem", "secret-bearing-file", 0, ""), [("vendor/*", "secret-bearing-file")]):
        print("self-test: allowlist"); ok = False
    print("self-test", "passed" if ok else "FAILED")
    return 0 if ok else 1


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--history", action="store_true", help="scan every blob reachable from any ref")
    ap.add_argument("--artifacts", nargs="+", metavar="PATH", help="scan build outputs (files or directories)")
    ap.add_argument("--self-test", action="store_true")
    a = ap.parse_args()
    if a.self_test:
        return self_test()
    allowlist = load_allowlist(Path(ALLOW_FILE))
    if a.artifacts:
        found = [f for f in run(artifacts(a.artifacts)) if not allowed(f, allowlist)
                 # compiled bytecode is expected inside a bundle; its strings are still scanned
                 and not (f[1] == "secret-bearing-file" and f[0].endswith(".pyc"))]
        advisory = [f for f in found if f[1] in ADVISORY]
        findings = [f for f in found if f[1] not in ADVISORY]
        if advisory:
            print(f"advisory: {len(advisory)} build-machine path(s) or address(es) in artifacts")
    else:
        findings = [f for f in run(history() if a.history else tracked()) if not allowed(f, allowlist)]
    for path, rule, line, value in findings:
        print(f"{path}:{line}: {rule}: {value}")
    print(f"secret scan: {len(findings)} finding(s)")
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main())
