#!/usr/bin/env python3
"""Verify NetRunner's per-file license map (Docs/licensing/cpal-paths.txt).

NetRunner is a fork of PhoneClaw. PhoneClaw's files keep their Apache-2.0 license and
authorship; NetRunner's original files are CPAL-1.0. This check keeps that boundary
honest using git history:

  * every entry matches at least one tracked file;
  * no `cpal` entry covers a file that existed at the PhoneClaw fork point
    (only `cpal-replaced` may, for work that replaced a PhoneClaw file outright);
  * every file added since the fork point is classified, so a new file cannot
    silently fall under the wrong license;
  * the Exhibit B attribution is identical in the license, NOTICE and the apps.

Needs the fork commit locally (a full clone, or actions/checkout with fetch-depth: 0).
"""
from __future__ import annotations

import argparse
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MAP = ROOT / "Docs" / "licensing" / "cpal-paths.txt"
FORK = "31bf61d3219f597f62b7672f94475148bca5de19"  # kellyvv/PhoneClaw main when NetRunner forked
KINDS = {"cpal", "cpal-replaced", "other"}

PHRASE = "NetRunner — Developed by R. Quincy Jones."
COPYRIGHT = "Copyright (c) 2026 R. Quincy Jones"
URL = "https://github.com/CoinClubQuincy/Netrunner"
# Files that must state the attribution verbatim. Desktop/ and Android/ are checked when present.
ATTRIBUTION_SOURCES = ["NOTICE", "UI/NetRunnerLockTerminal.swift", "Desktop/src/lib/attribution.ts",
                       "Android/app/src/main/kotlin/io/github/coinclubquincy/netrunner/Attribution.kt"]


def git(*args: str) -> str:
    return subprocess.run(["git", *args], cwd=ROOT, check=True, capture_output=True, text=True).stdout


def pattern(glob: str) -> re.Pattern[str]:
    out, i = "", 0
    while i < len(glob):
        if glob.startswith("**", i):
            out += ".*"; i += 2
        elif glob[i] == "*":
            out += "[^/]*"; i += 1
        else:
            out += re.escape(glob[i]); i += 1
    return re.compile(out + r"\Z")


def load() -> list[tuple[str, str, re.Pattern[str]]]:
    entries = []
    for number, raw in enumerate(MAP.read_text(encoding="utf-8").splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split()
        if len(parts) < 2 or parts[0] not in KINDS:
            raise SystemExit(f"{MAP.name}:{number}: expected '<cpal|cpal-replaced|other> <path>'")
        entries.append((parts[0], parts[1], pattern(parts[1])))
    return entries


def classify(path: str, entries) -> str | None:
    for kind, _glob, rx in entries:
        if rx.match(path):
            return kind
    return None


def check() -> list[str]:
    problems: list[str] = []
    entries = load()
    try:
        git("cat-file", "-e", FORK + "^{commit}")
    except subprocess.CalledProcessError:
        return [f"fork commit {FORK[:9]} is not available; use a full clone (fetch-depth: 0)"]
    tracked = [p for p in git("ls-files", "-z").split("\0") if p]
    at_fork = set(git("ls-tree", "-r", "-z", "--name-only", FORK).split("\0"))

    for kind, glob, rx in entries:
        hits = [p for p in tracked if rx.match(p)]
        if not hits:
            problems.append(f"{glob}: matches no tracked file")
        if kind == "cpal":
            problems += [f"{p}: existed in PhoneClaw, so it stays Apache-2.0 (use cpal-replaced only for outright replacements)"
                         for p in hits if p in at_fork]
        if kind == "cpal-replaced" and any(ch in glob for ch in "*?"):
            problems.append(f"{glob}: cpal-replaced must name one file")

    for p in tracked:
        if p not in at_fork and classify(p, entries) is None:
            problems.append(f"{p}: added since the fork but not classified in {MAP.relative_to(ROOT)}")

    for name in ATTRIBUTION_SOURCES:
        f = ROOT / name
        if name.split("/")[0] in ("Desktop", "Android") and not (ROOT / name.split("/")[0]).exists():
            continue
        text = f.read_text(encoding="utf-8") if f.exists() else ""
        for value in (PHRASE, COPYRIGHT, URL):
            if value not in text:
                problems.append(f"{name}: missing attribution text {value!r}")
    cpal = (ROOT / "LICENSES" / "CPAL-1.0.txt").read_text(encoding="utf-8")
    for line in (f"Attribution Copyright Notice: {COPYRIGHT}\n",
                 f"Attribution Phrase (not exceeding 10 words): {PHRASE}\n",
                 f"Attribution URL: {URL}\n",
                 "Display of Attribution Information is required in Larger Works"):
        if line not in cpal:
            problems.append(f"LICENSES/CPAL-1.0.txt: Exhibit B is missing {line.strip()!r}")
    if (ROOT / "LICENSE").read_text(encoding="utf-8") != (ROOT / "LICENSES" / "Apache-2.0.txt").read_text(encoding="utf-8"):
        problems.append("LICENSES/Apache-2.0.txt must be identical to PhoneClaw's LICENSE")
    return problems


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--check", action="store_true", help="verify the map (default)")
    parser.add_argument("--which", metavar="PATH", help="print the license that applies to PATH")
    args = parser.parse_args(argv)
    if args.which:
        kind = classify(args.which, load())
        print("CPAL-1.0" if kind in ("cpal", "cpal-replaced") else
              "see LICENSING.md (not NetRunner original work)" if kind == "other" else
              "Apache-2.0 (PhoneClaw) or the third-party license in its directory")
        return 0
    problems = check()
    for problem in problems:
        print("license map:", problem, file=sys.stderr)
    if problems:
        return 1
    print("License map OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
