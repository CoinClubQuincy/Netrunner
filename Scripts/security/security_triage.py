#!/usr/bin/env python3
"""Security gate triage: fail on any scanner finding that is not a reviewed occurrence.

    security_triage.py --baseline .security-baseline.json \
        --gitleaks gitleaks.json --trufflehog trufflehog.jsonl [--trufflehog-log trufflehog.err]

Each finding is reduced to (scanner, rule, commit, file, line). A reviewed entry in the
baseline matches exactly one such occurrence, so a new finding in the same file, the same
rule on another line, or the same text in a later commit still fails. There are no path or
detector wildcards.

Fails closed: a missing or unreadable report, a scanner error in the log, or a baseline
entry without a reason exits 2. Unreviewed findings exit 1. Values are never printed:
only the rule, location and a short SHA-256 fingerprint of the match.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import sys
from pathlib import Path


def fingerprint(value: str) -> str:
    return "sha256:" + hashlib.sha256(value.encode("utf-8", "replace")).hexdigest()[:12]


def gitleaks(path: Path) -> list[dict]:
    rows = json.loads(path.read_text() or "[]")
    if not isinstance(rows, list):
        raise ValueError("gitleaks report is not a list")
    return [{
        "scanner": "gitleaks", "rule": r["RuleID"], "commit": r.get("Commit", "")[:40],
        "file": r["File"], "line": int(r.get("StartLine") or 0),
        "fp": fingerprint(r.get("Secret") or r.get("Match") or ""),
    } for r in rows]


def trufflehog(path: Path) -> list[dict]:
    out = []
    for line in path.read_text().splitlines():
        line = line.strip()
        if not line.startswith("{"):
            continue
        r = json.loads(line)
        if "DetectorName" not in r:
            continue
        data = r.get("SourceMetadata", {}).get("Data", {})
        loc = data.get("Git") or data.get("Filesystem") or {}
        out.append({
            "scanner": "trufflehog", "rule": r["DetectorName"], "commit": loc.get("commit", "")[:40],
            "file": loc.get("file", ""), "line": int(loc.get("line") or 0),
            "fp": fingerprint(r.get("Raw") or ""), "verified": bool(r.get("Verified")),
        })
    return out


def key(f: dict) -> tuple:
    return (f["scanner"], f["rule"], f["commit"][:10], f["file"], f["line"])


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--baseline", type=Path, required=True)
    ap.add_argument("--gitleaks", type=Path)
    ap.add_argument("--trufflehog", type=Path)
    ap.add_argument("--trufflehog-log", type=Path)
    a = ap.parse_args()
    if not (a.gitleaks or a.trufflehog):
        print("security gate: no reports given", file=sys.stderr)
        return 2

    try:
        reviewed = json.loads(a.baseline.read_text())["reviewed"]
        for entry in reviewed:
            if not entry.get("reason") or not entry.get("classification"):
                raise ValueError(f"baseline entry without reason/classification: {entry.get('file')}")
        allowed = {(e["scanner"], e["rule"], e["commit"][:10], e["file"], int(e["line"])) for e in reviewed}
        findings: list[dict] = []
        if a.gitleaks:
            findings += gitleaks(a.gitleaks)
        if a.trufflehog:
            findings += trufflehog(a.trufflehog)
        if a.trufflehog_log and a.trufflehog_log.exists():
            for line in a.trufflehog_log.read_text().splitlines():
                if '"level":"error"' in line and "error running scan" in line:
                    raise ValueError("trufflehog reported a scan error")
    except (OSError, ValueError, KeyError, json.JSONDecodeError) as exc:
        print(f"security gate: FAIL CLOSED ({exc})", file=sys.stderr)
        return 2

    seen = {key(f) for f in findings}
    new = [f for f in findings if key(f) not in allowed]
    stale = [e for e in reviewed if (e["scanner"], e["rule"], e["commit"][:10], e["file"], int(e["line"])) not in seen]
    for f in new:
        tag = " VERIFIED" if f.get("verified") else ""
        print(f"UNREVIEWED{tag}: {f['scanner']} {f['rule']} {f['file']}:{f['line']} @{f['commit'][:10]} {f['fp']}")
    for e in stale:
        print(f"note: reviewed entry no longer reported: {e['scanner']} {e['rule']} {e['file']}:{e['line']}")
    print(f"security gate: {len(findings)} finding(s), {len(findings) - len(new)} reviewed, {len(new)} unreviewed")
    return 1 if new else 0


if __name__ == "__main__":
    sys.exit(main())
