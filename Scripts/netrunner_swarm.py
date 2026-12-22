#!/usr/bin/env python3
"""NetRunner headless validation swarm.

Runs every automated lane against the exact HEAD commit and writes one report:
  reports/netrunner/<commit>/{summary.json, summary.html, test-results.log, security-scan.log,
                              gateway.log, simulator.log, lanes/*.log, xcresult/, screenshots/, videos/,
                              acceptance-ledger.json, mcp-coordination.json, netrunner-simulator.json}

acceptance-ledger.json sets the owner's completion criteria for Stella against this commit's own
results: PASS, FAILED or INCOMPLETE per criterion, with the checks behind each and what no
unattended run can show. Lanes run in separate invocations at the same clean commit are combined
into the one summary; every row keeps its own time and the summary lists each invocation.

Lanes (bounded parallelism; an 8 GB Mac):
  phase 1 (parallel)  security, core, gateway       security failure aborts the run (fail-fast)
  phase 2 (alone)     build                         iOS simulator build-for-testing
  phase 3 (serial)    sim-a (Face ID simulator):    UI journeys + Developer Mode fixture gateway
                      sim-b (Touch ID simulator):   host-driven biometric match/nonmatch journeys
                      (--sim-b may name the sim-a simulator: the lane then uses its Face ID sensor
                      in the same boot)

Result categories (never inferred from a push, assignment or earlier run):
  AUTOMATED PASS, SIMULATOR PASS, FIXTURE PASS, LIVE GATEWAY PASS,
  (FIXTURE: the journey launches with injected state, a stand-in endpoint or a simulated
  approval, read from its own source; SIMULATOR: the app's real path on a simulator)
  BLOCKED: PHYSICAL DEVICE, BLOCKED: PRODUCTION AUTHORIZATION, BLOCKED: OWNER DECISION,
  FAILED: CURRENT COMMIT, NOT RUN: HOST NOT READY (a simulator never settled; says nothing
  about the commit, and nothing in that lane was verified)

Simulators: each simulator lane boots its simulator once, waits until iOS's own start-up work
has finished (three quiet samples in a row of simulator CPU and of the Mac's own load, none in
the first two minutes after a boot; NR_SIM_QUIET_CAP seconds at most), then runs all
of its journeys in that one boot. A simulator that has never finished NetRunner's first run is
taken through it first, on its own on-device model. Every unattended journey is pinned to that
on-device model for its launch, so none can send a question to an account. Each xcodebuild run
starts only on a quiet simulator. A simulator that was already booted is left booted at the end.

Never touches production credentials: live journeys (real ARC / Mac gateway / owner tokens) are
listed as BLOCKED: PRODUCTION AUTHORIZATION unless --live is given AND the owner has configured
them; physical Duo checks are always BLOCKED: PHYSICAL DEVICE.

Exit code: 0 only when no lane or journey FAILED or was NOT RUN, and the tree matches the commit.

Shared Macs: where ~/reports/mac-heavy-lock/heavy-lock exists, any run with a lane other than
"security" is executed as one holder of that lock (owner NR_SWARM_OWNER, default nr-swarm). It
waits its turn behind other sessions and the lock refuses to start under its free-disk floor.
Exit code 75 means the lock refused: no lane ran and nothing was verified. The swarm never
removes a lock.
"""
from __future__ import annotations

import argparse
import concurrent.futures as cf
import datetime as dt
import html
import json
import os
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DERIVED = Path(os.environ.get("NR_DERIVED", str(Path.home() / "NetRunnerRelease/sim-dd")))
BUNDLE = "com.coinclubquincy.netrunner"
DEV_PORT = int(os.environ.get("NR_DEVELOPER_GATEWAY_PORT", "18081"))
# The host's lock for heavy work (builds, package tests, simulators), shared with other sessions.
HEAVY_LOCK = Path(os.environ.get("NR_HEAVY_LOCK", str(Path.home() / "reports/mac-heavy-lock/heavy-lock")))
LIGHT_LANES = {"security"}
HOST_LOCK_REFUSED = 75
# Local edits the owner keeps out of commits on purpose; they do not count as a dirty tree.
ALLOWED_DIRTY = {"Docs/NETRUNNER_DEPLOYMENT.md"}

PHYSICAL_DUO_CHECKS = [
    "Duo: install the OTA build",
    "Duo: rejected fingerprint keeps NetRunner locked",
    "Duo: accepted fingerprint unlocks and approves",
    "Duo: spoken input reaches Stella",
    "Duo: Stella's spoken reply is audible",
    "Duo: conversation continues within the Duo's persisted session after relaunch",
    "Duo: recovery after app restart / network loss",
    "Duo: ARC execution approved with the physical fingerprint",
]

# Journeys driven by the host's simulated biometric sensor, grouped by sensor phase.
BIO_UNENROLLED = ["testUnavailableBiometricsFailClosed"]
BIO_MODALITY = ["testLockReflectsDeviceBiometricModality"]
BIO_NOMATCH = ["testRealBiometricCancelStaysLocked", "testAuthenticationHandoffRealBiometricCancel",
               "testRealBiometricMismatchStaysLocked"]
BIO_MATCH = ["testRealBiometricMatchUnlocks", "testAuthenticationHandoffRealBiometricResume"]
BIOMETRIC = set(BIO_UNENROLLED + BIO_MODALITY + BIO_NOMATCH + BIO_MATCH)
FIXTURE_GATEWAY = ["testDeveloperModeConnectsUnattended"]
# Need the owner at the Mac (real pairing approval) or real accounts / tokens.
OWNER_REQUIRED_CLASSES = {"PairMacTests"}
# Journeys that talk to the model provider selected in the app (a real account, e.g. Claude Code
# on the paired Mac) or need the real Face ID sensor: owner-run, never run unattended.
LIVE_MODEL = {"testFirstRunSelectsSystemModelAndReplies", "testGoldenSubset", "testStellaJourney"}
# The one of those the swarm does run, and only on a simulator that has never been set up: it
# selects the simulator's own on-device model, which needs no account.
FIRST_RUN = "NRSmokeJourneyTests/testFirstRunSelectsSystemModelAndReplies"
# Ring journeys that hold a state with the Debug-simulator fixture (-NRRingDemo).
RING_FIXTURE = "testRingShows"
# Launch arguments that put injected state, a stand-in endpoint or a simulated approval in place
# of the real thing. A journey that passes one of them is FIXTURE evidence, never SIMULATOR.
FIXTURE_MARK = re.compile(r'"-NR\w*Fixture\w*"|"-NRRingDemo"|"-NRDeveloperGateway"|"-NRTestBiometricConfirm"'
                          r"|DEVELOPER_VALIDATION_MODE")
# Result-row lanes each lane of this script writes (the core lane reports three suites).
ROW_LANES = {"core": {"core", "continuity", "wearables"}}
ALL_LANES = ["security", "core", "gateway", "release", "build", "sim-a", "sim-b"]
# A booted simulator is ready when all simulator processes together use less than this (percent
# of one core) in two samples in a row; it is given this long to get there.
SIM_QUIET_CPU = int(os.environ.get("NR_SIM_QUIET_CPU", "100"))
SIM_QUIET_STEP = int(os.environ.get("NR_SIM_QUIET_STEP", "30"))
SIM_QUIET_CAP = int(os.environ.get("NR_SIM_QUIET_CAP", "2700"))
SIM_QUIET_LOAD = int(os.environ.get("NR_SIM_QUIET_LOAD", "25"))
# Free disk a simulator lane needs before it starts. A boot's start-up work makes an 8 GB Mac
# swap: free disk fell 2.3 GB for ten minutes on 2026-12-22 10:00 and came back by itself. A lane
# also writes about 2 GB (video, result bundles). The default leaves 10 GB clear for the rest of
# the Mac. With less, no simulator is booted and the lane is NOT RUN: HOST NOT READY.
SIM_MIN_FREE_MB = int(os.environ.get("NR_SIM_MIN_FREE_MB", "15000"))
SIM_BOOT_SWAP_MB = 2500


def now() -> str:
    return dt.datetime.now().astimezone().isoformat(timespec="seconds")


def sh(cmd: list[str] | str, log: Path, cwd: Path = ROOT, env: dict | None = None, timeout: int = 3600) -> int:
    log.parent.mkdir(parents=True, exist_ok=True)
    with open(log, "a") as f:
        f.write(f"\n$ {cmd if isinstance(cmd, str) else ' '.join(cmd)}\n[{now()}]\n")
        f.flush()
        try:
            p = subprocess.run(cmd, cwd=cwd, stdout=f, stderr=subprocess.STDOUT, env=env,
                               shell=isinstance(cmd, str), timeout=timeout)
            rc = p.returncode
        except subprocess.TimeoutExpired:
            f.write(f"TIMEOUT after {timeout}s\n")
            rc = 124
        f.write(f"[{now()}] exit {rc}\n")
        return rc


def out(cmd: list[str], cwd: Path = ROOT) -> str:
    return subprocess.run(cmd, cwd=cwd, capture_output=True, text=True).stdout.strip()


# ---------------------------------------------------------------------------- results

class Report:
    def __init__(self, commit: str, dirty: list[str], outdir: Path, host: str):
        self.commit, self.dirty, self.out, self.host = commit, dirty, outdir, host
        self.started = now()
        self.rows: list[dict] = []
        self.lanes: dict[str, dict] = {}
        self.aborted: str | None = None
        self.asked: list[str] = []
        self.earlier: list[dict] = []

    def carry_over(self, lanes: set[str]) -> list[str]:
        """Keep what an earlier run of this exact commit found in the lanes this run does not repeat.

        Only when both trees matched the commit. Each kept row keeps its own timestamp, and the
        summary lists every invocation, so one commit has one summary however its lanes were run.
        """
        self.asked = sorted(lanes)
        prior = self.out / "summary.json"
        if self.dirty or not prior.exists():
            return []
        try:
            old = json.loads(prior.read_text())
        except ValueError:
            return []
        if old.get("commit") != self.commit or not old.get("tree_matches_commit"):
            return []
        again = {"live", "device"}.union(*(ROW_LANES.get(x, {x}) for x in lanes))
        kept = [row for row in old.get("results", []) if row.get("lane") not in again]
        self.rows.extend(kept)
        self.lanes.update({k: v for k, v in old.get("lanes", {}).items() if k not in lanes})
        self.earlier = old.get("invocations") or [dict(started=old.get("started"), finished=old.get("finished"),
                                                       lanes=sorted(old.get("lanes", {})))]
        return sorted({row["lane"] for row in kept})

    def add(self, requirement: str, category: str, lane: str, device: str, evidence: str, detail: str = "",
            duration: float | None = None):
        self.rows.append(dict(requirement=requirement, category=category, lane=lane, device=device,
                              evidence=evidence, detail=detail, duration_s=duration, timestamp=now(),
                              commit=self.commit, verifier="netrunner-swarm (automated)"))

    def failed(self) -> bool:
        return any(r["category"].startswith(("FAILED", "NOT RUN")) for r in self.rows) or bool(self.aborted)

    def write(self):
        self.out.mkdir(parents=True, exist_ok=True)
        counts: dict[str, int] = {}
        for r in self.rows:
            counts[r["category"]] = counts.get(r["category"], 0) + 1
        summary = dict(commit=self.commit, tree_matches_commit=not self.dirty, dirty_files=self.dirty,
                       host=self.host, started=self.started, finished=now(), aborted=self.aborted,
                       exit_code=1 if (self.failed() or self.dirty) else 0, counts=counts,
                       invocations=self.earlier + [dict(started=self.started, finished=now(), lanes=self.asked)],
                       lanes=self.lanes, results=self.rows)
        (self.out / "summary.json").write_text(json.dumps(summary, indent=2))
        (self.out / "test-results.log").write_text("\n".join(
            f"{r['timestamp']}  {r['category']:<34} {r['lane']:<9} {r['requirement']}  ({r['evidence']})"
            for r in self.rows) + "\n")
        self._html(summary)
        return summary

    def _html(self, s: dict):
        color = {"AUTOMATED PASS": "#80BBA4", "SIMULATOR PASS": "#80BBA4", "FIXTURE PASS": "#80BBA4",
                 "LIVE GATEWAY PASS": "#2BD9E8", "BLOCKED: PHYSICAL DEVICE": "#D8AC75",
                 "BLOCKED: PRODUCTION AUTHORIZATION": "#D8AC75", "BLOCKED: OWNER DECISION": "#D8AC75", "FAILED: CURRENT COMMIT": "#FF4D4F",
                 "NOT RUN: HOST NOT READY": "#FF4D4F"}
        e = html.escape
        rows = "\n".join(
            f"<tr><td style='color:{color.get(r['category'], '#EEE')}'>{e(r['category'])}</td><td>{e(r['requirement'])}</td>"
            f"<td>{e(r['lane'])}</td><td>{e(r['device'])}</td><td>{'' if r['duration_s'] is None else f'{r['duration_s']:.1f}s'}</td>"
            f"<td><code>{e(r['evidence'])}</code>{('<br>' + e(r['detail'])) if r['detail'] else ''}</td></tr>"
            for r in self.rows)
        shots = sorted((self.out / "screenshots").glob("**/*.png")) if (self.out / "screenshots").exists() else []
        gallery = "".join(f"<figure><img src='{e(str(p.relative_to(self.out)))}' loading=lazy><figcaption>{e(p.parent.name)}/{e(p.name)}</figcaption></figure>"
                          for p in shots[:240])
        counts = " · ".join(f"{e(k)}: {v}" for k, v in sorted(s["counts"].items()))
        lanes = "".join(f"<li>{e(k)}: {e(v.get('status', ''))} ({v.get('seconds', 0):.0f}s)</li>" for k, v in s["lanes"].items())
        verdict = "FAIL" if s["exit_code"] else "PASS"
        doc = f"""<!DOCTYPE html><html><head><meta charset=utf-8><title>NetRunner swarm {e(self.commit[:9])}</title>
<style>body{{background:#08090B;color:#EEEEEF;font:14px -apple-system,system-ui;margin:24px}}
table{{border-collapse:collapse;width:100%}}td,th{{border-bottom:1px solid #1C1E23;padding:6px 8px;text-align:left;vertical-align:top}}
th{{color:#A0A2AB;font-weight:500}}code{{color:#A0A2AB;font-size:12px}}h1{{color:#F34B65}}
figure{{display:inline-block;margin:6px;width:180px}}img{{width:180px;border:1px solid #292B31}}figcaption{{font-size:11px;color:#63636B;word-break:break-all}}</style></head><body>
<h1>NetRunner validation · {verdict}</h1>
<p>Commit <code>{e(self.commit)}</code> · tree matches commit: <b>{'yes' if not self.dirty else 'NO (' + e(', '.join(self.dirty)) + ')'}</b> · host {e(self.host)}<br>
Started {e(s['started'])} · finished {e(s['finished'])}{' · ABORTED: ' + e(s['aborted']) if s['aborted'] else ''}</p>
<p>{counts}</p><ul>{lanes}</ul>
<table><tr><th>Result</th><th>Requirement</th><th>Lane</th><th>Device / host</th><th>Time</th><th>Evidence</th></tr>{rows}</table>
<h2>Screenshots</h2>{gallery or '<p>none</p>'}</body></html>"""
        (self.out / "summary.html").write_text(doc)


# ---------------------------------------------------------------------------- lanes

def lane_security(r: Report) -> bool:
    log = r.out / "security-scan.log"
    ok = True
    for name, cmd in [("secret scan of the exact commit", ["python3", "Scripts/secret_scan.py", "--commit", r.commit]),
                      ("secret scanner self-test (marker precision)", ["python3", "Scripts/secret_scan.py", "--self-test"]),
                      ("license map", ["python3", "Scripts/netrunner_license_map.py", "--check"]),
                      ("preflight", ["python3", "Scripts/netrunner_preflight.py"]),
                      ("OTA pipeline tests", ["python3", "-I", "Scripts/ota/test_ota_pipeline.py"])]:
        t = time.time()
        rc = sh(cmd, log)
        detail = ""
        r.add(name, "AUTOMATED PASS" if rc == 0 else "FAILED: CURRENT COMMIT", "security", r.host,
              f"security-scan.log (exit {rc})", detail, time.time() - t)
        ok &= rc == 0
    # The working tree can hold uncommitted owner edits that are not part of the commit. They are
    # never a pass: any finding there is reported as an owner decision before that file is committed.
    wt = subprocess.run(["python3", "Scripts/secret_scan.py"], cwd=ROOT, capture_output=True, text=True)
    with open(log, "a") as f:
        f.write("\n$ secret_scan.py (working tree, informational)\n" + wt.stdout)
    pending = [l for l in wt.stdout.splitlines() if re.match(r"^\S+:\d+: ", l)]
    if pending:
        files = sorted({l.split(":")[0] for l in pending})
        r.add("uncommitted edits pass the secret scan", "BLOCKED: OWNER DECISION", "security", r.host,
              "security-scan.log (working tree)",
              f"{len(pending)} finding(s) in uncommitted edits to {', '.join(files)}: redact before committing those edits")
    return ok


def swift_suite(r: Report, lane: str, pkg: str, label: str) -> bool:
    log = r.out / "lanes" / f"{lane}.log"
    t = time.time()
    rc = sh(["swift", "test"], log, cwd=ROOT / pkg, timeout=2400)
    text = log.read_text()
    passed = len(re.findall(r"Test Case .* passed", text))
    failed = re.findall(r"Test Case '-\[(\S+) (\S+)\]' failed", text)
    skipped = len(re.findall(r"Test Case .* skipped", text))
    detail = f"{passed} passed, {len(failed)} failed, {skipped} skipped"
    if failed:
        detail += ": " + ", ".join(f"{c}.{m}" for c, m in failed[:10])
    r.add(label, "AUTOMATED PASS" if rc == 0 and not failed else "FAILED: CURRENT COMMIT", lane, r.host,
          f"lanes/{lane}.log (exit {rc})", detail, time.time() - t)
    return rc == 0 and not failed


def lane_continuity(r: Report) -> bool:
    """StellaContextBench against the shipping Swift core; writes stella-context-bench.json."""
    log = r.out / "lanes" / "continuity.log"
    binary = r.out / "lanes" / "stella-context-bench"
    t = time.time()
    sources = ["Tools/StellaTruth.swift", "Tools/StellaCoordinator.swift", "Tools/StellaMCPCoordination.swift", "Tools/StellaMCPProfiles.swift",
               "Tools/StellaAuthorityLedger.swift", "Tools/StellaCapabilityDirectory.swift", "Tools/StellaContinuityContext.swift",
               "Tools/StellaDelegatedStreams.swift", "Tools/StellaMCPDirectoryAdapter.swift", "Tools/StellaHTTPSAdapters.swift",
               "Tools/StellaNativeRegistrySource.swift"]
    rc = sh(["swiftc", "-swift-version", "6", *sources, "Tests/NetRunnerStandalone/StellaContextBench.swift", "-o", str(binary)],
            log, timeout=1200)
    if rc == 0:
        rc = sh([str(binary), "--out", str(r.out / "stella-context-bench.json"), "--commit", r.commit], log)
    detail = ""
    try:
        doc = json.loads((r.out / "stella-context-bench.json").read_text())
        detail = f"{doc['passed']}/{doc['total']} scenarios"
        for x in doc["results"]:
            if not x["pass"]:
                r.add(f"StellaContextBench: {x['scenario']}", "FAILED: CURRENT COMMIT", "continuity", r.host,
                      "stella-context-bench.json", f"expected {x['expected']}; actual {x['actual']}")
    except (OSError, KeyError, json.JSONDecodeError):
        detail = "no benchmark output"
    r.add("StellaContextBench (continuity, deterministic)", "AUTOMATED PASS" if rc == 0 else "FAILED: CURRENT COMMIT",
          "continuity", r.host, f"stella-context-bench.json (exit {rc})", detail, time.time() - t)
    return rc == 0


def lane_core(r: Report) -> bool:
    lane_continuity(r)
    a = swift_suite(r, "core", "Tests", "Core Swift suite (PhoneClawCore)")
    b = swift_suite(r, "wearables", "Wearables", "Wearables Swift suite") if (ROOT / "Wearables/Package.swift").exists() else True
    return a and b


def lane_gateway(r: Report) -> bool:
    ok = swift_suite(r, "gateway", "MacGateway", "Mac gateway suite (incl. Developer Mode isolation)")
    # Release binary must not contain Developer Mode at all.
    log = r.out / "gateway.log"
    rc = sh(["swift", "build", "-c", "release"], log, cwd=ROOT / "MacGateway", timeout=2400)
    binary = ROOT / "MacGateway/.build/release/PhoneClawGateway"
    clean = rc == 0 and binary.exists() and b"AUTO-APPROVED" not in binary.read_bytes() and b"--developer-mode" not in binary.read_bytes()
    r.add("Release gateway excludes Developer Mode", "AUTOMATED PASS" if clean else "FAILED: CURRENT COMMIT", "gateway",
          r.host, "gateway.log + strings check of .build/release/PhoneClawGateway")
    rc = sh(["swift", "build"], log, cwd=ROOT / "MacGateway", timeout=2400)  # debug binary for the fixture gateway
    return ok and clean and rc == 0


RELEASE_FORBIDDEN = [b"NRTestBiometricConfirm", b"NRTestUnlock", b"NRTruthFixture", b"NRVoiceBenchmark",
                     b"NRDeveloperGateway", b"DEVELOPER_VALIDATION_MODE", b"StellaVoiceBenchmark", b"AUTO-APPROVED",
                     b"NRMCPFixture", b"StellaFixtureExchange", b"NRRingDemo"]
RELEASE_CONTROL = [b"What Stella knows", b"Intelligence Object: "]


def lane_release(r: Report) -> bool:
    """Release iOS build (unsigned): test hooks and Developer Mode must be absent from the binary."""
    t = time.time()
    dd = Path.home() / "NetRunnerRelease/rel-check-dd"
    rc = sh(["xcodebuild", "-workspace", "NetRunner.xcworkspace", "-scheme", "NetRunner", "-configuration", "Release",
             "-destination", "generic/platform=iOS", "-derivedDataPath", str(dd), "-disableAutomaticPackageResolution",
             "COMPILER_INDEX_STORE_ENABLE=NO",
             "CODE_SIGNING_ALLOWED=NO", "build"], r.out / "lanes" / "release.log", timeout=3600)
    apps = sorted((dd / "Build/Products/Release-iphoneos").glob("*.app"))
    found: dict[str, list[str]] = {}
    for app in apps:
        for f in app.rglob("*"):
            if f.is_file() and not f.is_symlink() and f.stat().st_size > 0:
                data = f.read_bytes()
                for m in RELEASE_FORBIDDEN:
                    if m in data:
                        found.setdefault(m.decode(), []).append(str(f.relative_to(app.parent)))
    # Positive control: strings known to ship must be found, or the search itself is broken.
    main = apps[0] / apps[0].stem if apps else None
    control = {c.decode(): bool(main and main.exists() and c in main.read_bytes()) for c in RELEASE_CONTROL}
    (r.out / "release-isolation.json").write_text(json.dumps({"apps": [a.name for a in apps], "forbidden": [m.decode() for m in RELEASE_FORBIDDEN],
                                                               "found": found, "positive_control": control, "build_exit": rc}, indent=2))
    ok = rc == 0 and bool(apps) and not found and all(control.values())
    r.add("Release app excludes test hooks and Developer Mode", "AUTOMATED PASS" if ok else "FAILED: CURRENT COMMIT", "release",
          "generic iOS (Release, unsigned)", f"release-isolation.json; lanes/release.log (exit {rc})",
          "" if ok else f"found: {found}" if found else "build failed", time.time() - t)
    return ok


def lane_build(r: Report) -> bool:
    t = time.time()
    rc = sh(["xcodebuild", "-workspace", "NetRunner.xcworkspace", "-scheme", "NetRunner", "-configuration", "Debug",
             "-destination", "generic/platform=iOS Simulator", "-derivedDataPath", str(DERIVED),
             "-disableAutomaticPackageResolution", "COMPILER_INDEX_STORE_ENABLE=NO", "build-for-testing"], r.out / "lanes" / "build.log", timeout=3600)
    r.add("iOS simulator build (Debug, build-for-testing)", "AUTOMATED PASS" if rc == 0 else "FAILED: CURRENT COMMIT",
          "build", "generic iOS Simulator", f"lanes/build.log (exit {rc})", "", time.time() - t)
    return rc == 0


def xctestrun() -> Path:
    runs = sorted((DERIVED / "Build/Products").glob("NetRunner_NetRunner_iphonesimulator*.xctestrun"))
    if not runs:
        raise RuntimeError("no .xctestrun; build lane did not produce one")
    return runs[-1]


def resolve_sim(want: str) -> str:
    """A simulator's UDID from its UDID or its exact name. Simulators are named, not pinned by UDID,
    so a recreated device needs no change here."""
    data = json.loads(out(["xcrun", "simctl", "list", "devices", "-j"]))
    devices = [d for v in data["devices"].values() for d in v if d.get("isAvailable", True)]
    for d in devices:
        if d["udid"] == want:
            return want
    named = [d["udid"] for d in devices if d["name"] == want]
    if len(named) == 1:
        return named[0]
    if named:
        raise RuntimeError(f'{len(named)} simulators are named "{want}"; pass the UDID of one')
    raise RuntimeError(f'no simulator named "{want}"; create it: xcrun simctl create "{want}" <device type> <runtime>')


def device_name(udid: str) -> str:
    data = json.loads(out(["xcrun", "simctl", "list", "devices", "-j"]))
    for devs in data["devices"].values():
        for d in devs:
            if d["udid"] == udid:
                return f"{d['name']} simulator ({udid[:8]})"
    raise RuntimeError(f"simulator {udid} not found")


def run_tests(r: Report, lane: str, udid: str, tests: list[str], label: str, category: str,
              env_extra: dict | None = None) -> bool:
    if not tests:
        return True
    xr = r.out / "xcresult" / f"{lane}-{label}.xcresult"
    if xr.exists():
        shutil.rmtree(xr)
    log = r.out / "lanes" / f"{lane}.log"
    env = dict(os.environ, **(env_extra or {}))
    t = time.time()
    # Unattended journeys never use an account: NRJourney pins the simulator's own on-device
    # model for each launch when this is set. One hung journey is stopped by its own allowance
    # and cannot hold the lane for hours.
    env.setdefault("TEST_RUNNER_NR_ON_DEVICE_MODEL", "1")
    # xcodebuild boots a simulator that is shut down, and journeys started in that start-up
    # work stall; every run starts from a quiet simulator.
    wait_quiet(r.out / "simulator.log", f"before {lane} {label}")
    sh(["xcodebuild", "test-without-building", "-xctestrun", str(xctestrun()),
        "-destination", f"platform=iOS Simulator,id={udid}", "-resultBundlePath", str(xr),
        "-test-timeouts-enabled", "YES", "-default-test-execution-time-allowance", "900",
        "-maximum-test-execution-time-allowance", "1800"]
       + [f"-only-testing:NetRunnerUITests/{x}" for x in tests], log, env=env, timeout=7200)
    results = parse_xcresult(xr)
    dev = device_name(udid)
    ok = True
    for t_id in tests:
        name = t_id.split("/")[-1]
        res = results.get(name)
        if res is None:
            r.add(name, "FAILED: CURRENT COMMIT", lane, dev, f"xcresult/{xr.name}", "no result recorded")
            ok = False
            continue
        if res["result"] == "Skipped":
            r.add(name, "SKIPPED: NOT CONFIGURED", lane, dev, f"xcresult/{xr.name}", res.get("failure") or "skipped by the test", res.get("duration"))
            continue
        passed = res["result"] == "Passed"
        ok &= passed
        fixture = fixture_arguments().get(name)
        if not passed:
            r.add(name, "FAILED: CURRENT COMMIT", lane, dev, f"xcresult/{xr.name}", res.get("failure", res["result"]),
                  res.get("duration"))
        elif fixture:
            r.add(name, "FIXTURE PASS", lane, dev, f"xcresult/{xr.name}", "fixture: " + ", ".join(fixture), res.get("duration"))
        else:
            r.add(name, category, lane, dev, f"xcresult/{xr.name}", "", res.get("duration"))
    export_attachments(r, xr, f"{lane}-{label}")
    r.lanes.setdefault(lane, {}).setdefault("phases", []).append(dict(label=label, seconds=time.time() - t))
    return ok


def parse_xcresult(xr: Path) -> dict:
    if not xr.exists():
        return {}
    raw = out(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", str(xr)])
    try:
        data = json.loads(raw)
    except json.JSONDecodeError:
        return {}
    found: dict = {}

    def walk(n):
        if n.get("nodeType") == "Test Case":
            name = n["name"].removesuffix("()")
            fail = [c.get("name", "") for c in n.get("children", []) if c.get("nodeType") == "Failure Message"]
            found[name] = dict(result=n.get("result"), duration=n.get("durationInSeconds"),
                               failure="; ".join(fail)[:400])
        for c in n.get("children", []):
            walk(c)
    for n in data.get("testNodes", []):
        walk(n)
    return found


def export_attachments(r: Report, xr: Path, label: str):
    dest = r.out / "screenshots" / label
    dest.mkdir(parents=True, exist_ok=True)
    subprocess.run(["xcrun", "xcresulttool", "export", "attachments", "--path", str(xr), "--output-path", str(dest)],
                   capture_output=True)
    manifest = dest / "manifest.json"
    if manifest.exists():  # give exported files readable names
        try:
            for test in json.loads(manifest.read_text()):
                tname = test.get("testIdentifier", "test").split("/")[-1].removesuffix("()")
                for a in test.get("attachments", []):
                    src = dest / a["exportedFileName"]
                    nice = re.sub(r"[^A-Za-z0-9._-]+", "_", f"{tname}-{a.get('suggestedHumanReadableName', src.name)}")
                    if src.exists() and not (dest / nice).exists():
                        src.rename(dest / nice)
        except (json.JSONDecodeError, KeyError, OSError):
            pass


def collect_voice(r: Report, udid: str):
    """Copy the voice benchmark's JSON and audio out of the app container into the report."""
    data = out(["xcrun", "simctl", "get_app_container", udid, BUNDLE, "data"])
    src = Path(data) / "Documents/voice-benchmark" if data else None
    if not src or not src.is_dir():
        # CoreSimulatorService sometimes drops the connection right after a test run; the
        # container is still on disk. Take the most recently written benchmark folder.
        root = Path.home() / "Library/Developer/CoreSimulator/Devices" / udid / "data/Containers/Data/Application"
        found = sorted(root.glob("*/Documents/voice-benchmark/voice-benchmark.json"), key=lambda f: f.stat().st_mtime)
        src = found[-1].parent if found else None
    if not src or not src.is_dir():
        return
    dest = r.out / "audio"
    dest.mkdir(parents=True, exist_ok=True)
    for f in src.iterdir():
        if f.suffix in (".caf", ".json") and f.stat().st_mtime >= time.mktime(time.strptime(r.started[:19], "%Y-%m-%dT%H:%M:%S")):
            shutil.copy2(f, dest / f.name)
    if (dest / "voice-benchmark.json").exists():
        shutil.copy2(dest / "voice-benchmark.json", r.out / "voice-benchmark.json")


class Recorder:
    """Screen recording of one simulator lane. NR_SWARM_VIDEO names the lanes to record
    ("sim-b", "sim-a,sim-b"; default all, "0" for none): a full sim-a pass is about 1.5 GB of
    video, which a host close to its disk floor cannot hold. A lane that is not recorded says so
    in videos/; its result bundle and exported screenshots are still collected."""

    def __init__(self, udid: str, path: Path):
        path.parent.mkdir(parents=True, exist_ok=True)
        self.p = None
        want = os.environ.get("NR_SWARM_VIDEO", "all")
        if want != "all" and path.stem not in want.split(","):
            path.with_name(path.stem + ".not-recorded.txt").write_text(
                f"No screen recording was made of this lane: the run was started with NR_SWARM_VIDEO={want}.\n"
                "The result bundle (xcresult/) and the exported screenshots are this lane's visual evidence.\n")
            return
        self.p = subprocess.Popen(["xcrun", "simctl", "io", udid, "recordVideo", "--codec=h264", "--force", str(path)],
                                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def stop(self):
        if self.p is None:
            return
        self.p.send_signal(signal.SIGINT)
        try:
            self.p.wait(timeout=30)
        except subprocess.TimeoutExpired:
            self.p.kill()


# Simulators this run booted itself. Only these are shut down when their lane ends.
BOOTED_HERE: set[str] = set()


class HostNotReady(RuntimeError):
    """The simulator could not be used. Nothing was verified; the commit is not at fault."""


def sim_cpu() -> float:
    """CPU used by every simulator process on this Mac, in percent of one core."""
    total = 0.0
    for line in out(["ps", "-axo", "pcpu=,comm="]).splitlines():
        cpu, _, comm = line.strip().partition(" ")
        if "CoreSimulator" in comm:
            try:
                total += float(cpu)
            except ValueError:
                pass
    return total


def boot(udid: str, log: Path):
    """Boot, then wait until the simulator has finished its own start-up work.

    After a boot (above all a first boot) iOS runs background set-up at several hundred percent
    CPU: measured on this 8 GB Mac on 2026-12-22 at 14, 19 and 27 minutes, and once over 46.
    Journeys started in that window stall or lose their taps, and `simctl spawn` hangs. Pausing
    stock services did not shorten it and starting at once did not work. So: boot once, wait
    for two quiet samples in a row, and run everything in that boot.
    """
    devices = json.loads(out(["xcrun", "simctl", "list", "devices", "-j"]))["devices"].values()
    others = [d["name"] for v in devices for d in v if d.get("state") == "Booted" and d["udid"] != udid]
    if others:
        raise HostNotReady(f"another simulator is already booted ({', '.join(others)}): two at once exhaust "
                           "this Mac, and it is not this run's to shut down")
    # A simulator that is already booted belongs to whoever booted it and is left running.
    # (`simctl boot` exits 0 for one that is already booted, so its exit code cannot tell; on
    # 2026-12-22 that shut down another session's quiet simulator at the end of a run.)
    booted = any(d.get("state") == "Booted" for v in devices for d in v if d["udid"] == udid)
    free, need = shutil.disk_usage(Path.home()).free // (1 << 20), SIM_MIN_FREE_MB - (SIM_BOOT_SWAP_MB if booted else 0)
    if free < need:
        raise HostNotReady(f"{free} MB of disk is free and this lane needs {need} MB "
                           f"({'the simulator is already booted' if booted else 'start-up swap, then'} "
                           "about 2 GB of results, with 10 GB left clear); no simulator was started")
    if not booted and sh(["xcrun", "simctl", "boot", udid], log) == 0:
        BOOTED_HERE.add(udid)
    sh(["xcrun", "simctl", "bootstatus", udid, "-b"], log, timeout=600)
    wait_quiet(log, "after boot", settle=120 if udid in BOOTED_HERE else 0)


def wait_quiet(log: Path, what: str, settle: int = 0):
    """Three quiet samples in a row, or HostNotReady once SIM_QUIET_CAP has passed.

    Quiet means the simulator's processes AND the Mac itself: for the first minute after a boot
    the simulator's CPU reads low while the Mac's load is over 100 (2026-12-22 09:58: 37% at
    31 s, 585% a minute later). `settle` seconds must pass before a sample can count.
    """
    start, quiet = time.time(), 0
    while True:
        cpu, load, waited = sim_cpu(), os.getloadavg()[0], int(time.time() - start)
        with open(log, "a") as f:
            f.write(f"[{now()}] simulator cpu {cpu:.0f}% load {load:.0f} {waited}s {what} "
                    f"(quiet is under {SIM_QUIET_CPU}% and load {SIM_QUIET_LOAD})\n")
        quiet = quiet + 1 if cpu < SIM_QUIET_CPU and load < SIM_QUIET_LOAD and waited >= settle else 0
        if quiet >= 3:
            return
        if waited >= SIM_QUIET_CAP:
            raise HostNotReady(f"the simulator was still busy ({cpu:.0f}% CPU, load {load:.0f}) {waited}s {what}; "
                               "no journey was started")
        time.sleep(SIM_QUIET_STEP)


def app_prefs(udid: str) -> dict:
    """NetRunner's saved settings on a simulator ({} when it is not installed or never ran)."""
    root = Path.home() / "Library/Developer/CoreSimulator/Devices" / udid / "data/Containers/Data/Application"
    found = sorted(root.glob(f"*/Library/Preferences/{BUNDLE}.plist"), key=lambda f: f.stat().st_mtime)
    if not found:
        return {}
    try:
        with open(found[-1], "rb") as f:
            return plistlib.load(f)
    except (OSError, plistlib.InvalidFileException):
        return {}


def set_up(r: Report, lane: str, udid: str) -> bool:
    """Take a simulator that has never finished NetRunner's first run through it once, on its own
    on-device model (no account; nothing leaves the Mac). The journeys need the main interface."""
    if app_prefs(udid).get("netrunner.setup.completed"):
        return True
    return run_tests(r, lane, udid, [FIRST_RUN], "first-run", "SIMULATOR PASS")


def journeys() -> list[tuple[str, str]]:
    """(class, test) for every UI journey in UITests/."""
    found = []
    for f in sorted((ROOT / "UITests").glob("*.swift")):
        cls = None
        for m in re.finditer(r"(?m)^(?:final )?class (\w+)\s*:|^\s*func (test\w+)\s*\(", f.read_text()):
            if m.group(1):
                cls = m.group(1)
            elif cls:
                found.append((cls, m.group(2)))
    return found


def fixture_arguments() -> dict[str, list[str]]:
    """Journey -> the fixture arguments it launches with, its own or those of a helper it calls.

    Read from the journeys' source with comments left out. A function nested in a journey counts
    as part of that journey.
    """
    global _FIXTURES
    if _FIXTURES is None:
        _FIXTURES = {}
        for f in sorted((ROOT / "UITests").glob("*.swift")):
            text = "\n".join(line for line in f.read_text().splitlines() if not line.lstrip().startswith("//"))
            funcs = [(len(m.group(1).expandtabs(4)), m.group(2), m.start(), m.end()) for m in re.finditer(
                r"(?m)^([ \t]*)(?:(?:private|fileprivate|static|@MainActor)\s+)*func (\w+)\s*[(<]", text)]
            if not funcs:
                continue
            level = min(indent for indent, *_ in funcs)
            members = [x for x in funcs if x[0] == level]
            body = {name: text[end:(members[i + 1][2] if i + 1 < len(members) else len(text))]
                    for i, (_, name, _, end) in enumerate(members)}
            own = {name: {m.strip('"') for m in FIXTURE_MARK.findall(b)} for name, b in body.items()}
            for name, b in body.items():
                if not name.startswith("test"):
                    continue
                marks = set(own[name])
                for helper, hm in own.items():
                    if hm and not helper.startswith("test") and re.search(rf"\b{helper}\(", b):
                        marks |= hm
                if marks:
                    _FIXTURES[name] = sorted(marks)
    return _FIXTURES


_FIXTURES: dict[str, list[str]] | None = None


def lane_sim_a(r: Report, udid: str, live: bool) -> bool:
    log = r.out / "simulator.log"
    boot(udid, log)
    rec = Recorder(udid, r.out / "videos" / "sim-a.mp4")
    ok = True
    try:
        ok &= set_up(r, "sim-a", udid)
        plain, ring, fixture = [], [], []
        for cls, t in journeys():
            if t in BIOMETRIC or cls in OWNER_REQUIRED_CLASSES or "Live" in t or t in LIVE_MODEL:
                continue
            (fixture if t in FIXTURE_GATEWAY else ring if t.startswith(RING_FIXTURE) else plain).append(f"{cls}/{t}")
        ok &= run_tests(r, "sim-a", udid, plain, "journeys", "SIMULATOR PASS")
        collect_voice(r, udid)
        # Stella's ring held in each state by the Debug-simulator fixture: these prove iOS draws
        # each state on each surface, not that the app reaches it (the real-turn journey, in
        # the set above, has no fixture).
        ok &= run_tests(r, "sim-a", udid, ring, "ring-fixture", "FIXTURE PASS")
        # Developer Mode fixture gateway: loopback, ephemeral, echo provider, auto-approves only this UDID.
        gw_log = open(r.out / "gateway.log", "a")
        gw_log.write(f"\n[{now()}] starting Developer Mode gateway for {udid}\n")
        gw_log.flush()
        gw = subprocess.Popen([str(ROOT / "MacGateway/.build/debug/PhoneClawGateway"), "--developer-mode",
                               "--auto-pair-simulator", udid, "--port", str(DEV_PORT), "--ephemeral-session"],
                              stdout=gw_log, stderr=subprocess.STDOUT)
        try:
            time.sleep(4)
            ok &= run_tests(r, "sim-a", udid, fixture, "fixture-gateway", "FIXTURE PASS",
                            {"TEST_RUNNER_NR_DEVELOPER_GATEWAY_PORT": str(DEV_PORT)})
        finally:
            gw.terminate()
            gw.wait(timeout=20)
            gw_log.close()
    finally:
        rec.stop()
    return ok


def lane_sim_b(r: Report, udid: str) -> bool:
    log = r.out / "simulator.log"
    boot(udid, log)
    dtype = json.dumps(json.loads(out(["xcrun", "simctl", "list", "devices", "-j"])))
    sensor, modality = ("fingerTouch", "Touch ID") if re.search(rf'"udid": "{udid}"', dtype) and "iPhone-SE" in \
        next((d["deviceTypeIdentifier"] for v in json.loads(dtype)["devices"].values() for d in v if d["udid"] == udid), "") \
        else ("pearl", "Face ID")
    env = {"TEST_RUNNER_NR_EXPECT_BIOMETRIC": modality}
    cls = "NRSmokeJourneyTests"

    def enroll(v: int):
        sh(["xcrun", "simctl", "spawn", udid, "notifyutil", "-s", "com.apple.BiometricKit.enrollmentChanged", str(v)], log)
        sh(["xcrun", "simctl", "spawn", udid, "notifyutil", "-p", "com.apple.BiometricKit.enrollmentChanged"], log)

    def signaller(kind: str) -> subprocess.Popen:
        loop = f"while true; do xcrun simctl spawn {udid} notifyutil -p com.apple.BiometricKit_Sim.{sensor}.{kind} >/dev/null 2>&1; sleep 2; done"
        return subprocess.Popen(["/bin/sh", "-c", loop], start_new_session=True)

    def stop(p: subprocess.Popen):
        os.killpg(p.pid, signal.SIGTERM)
        p.wait(timeout=10)

    rec = Recorder(udid, r.out / "videos" / "sim-b.mp4")
    ok = True
    try:
        ok &= set_up(r, "sim-b", udid)
        enroll(0)
        ok &= run_tests(r, "sim-b", udid, [f"{cls}/{t}" for t in BIO_UNENROLLED], "unenrolled", "SIMULATOR PASS", env)
        enroll(1)
        ok &= run_tests(r, "sim-b", udid, [f"{cls}/{t}" for t in BIO_MODALITY], "modality", "SIMULATOR PASS", env)
        s = signaller("nomatch")
        try:
            ok &= run_tests(r, "sim-b", udid, [f"{cls}/{t}" for t in BIO_NOMATCH], "nonmatch", "SIMULATOR PASS", env)
        finally:
            stop(s)
        s = signaller("match")
        try:
            ok &= run_tests(r, "sim-b", udid, [f"{cls}/{t}" for t in BIO_MATCH], "match", "SIMULATOR PASS", env)
        finally:
            stop(s)
    finally:
        rec.stop()
    return ok


def timed(r: Report, name: str, fn, *a) -> bool:
    t = time.time()
    try:
        ok = fn(r, *a)
    except HostNotReady as e:  # nothing ran: not a verdict on the commit, and never a pass
        r.add(f"{name} lane", "NOT RUN: HOST NOT READY", name, r.host, "simulator.log", str(e))
        ok = False
    except Exception as e:  # a lane crash is a failure of this commit's run, recorded, never hidden
        r.add(f"{name} lane", "FAILED: CURRENT COMMIT", name, r.host, f"lanes/{name}.log", f"lane error: {e}")
        ok = False
    r.lanes[name] = dict(r.lanes.get(name, {}), status="ok" if ok else "failed", seconds=time.time() - t)
    r.write()
    return ok


def run_under_host_lock(lanes: set[str], argv: list[str]) -> int | None:
    """Hand the whole run to the host's heavy-work lock when one exists and this run needs it.

    Returns the locked run's exit code, or None when this process should run the lanes itself:
    it is already inside the lock, the host has no such lock, or only light lanes were asked for.
    """
    if os.environ.get("HEAVY_LOCK_HELD") or lanes <= LIGHT_LANES or not os.access(HEAVY_LOCK, os.X_OK):
        return None
    owner = os.environ.get("NR_SWARM_OWNER", "nr-swarm")
    rc = subprocess.run([str(HEAVY_LOCK), "run", owner, "--", sys.executable, "-I",
                         str(Path(__file__).resolve()), *argv]).returncode
    if rc == HOST_LOCK_REFUSED:
        print("not run: the host lock refused to start this run (free disk under its floor, or the host "
              "stayed short of memory). No lane ran; nothing was verified for this commit.")
    return rc


# The owner's completion criteria for Stella, each with the checks of a run that bear on it:
# ("bench", category) = every StellaContextBench scenario of that category, ("row", name) = one
# result row, ("lanes", None) = every lane of this script ran. `owed` names what no unattended
# run can show (owner-run live journeys, the physical Duo, work that waits on an owner decision).
ACCEPTANCE = [
    ("coordination", "Connects the planning system, Intelligence Object, supervisor and execution agents",
     [("bench", "mcp coordination"), ("bench", "mcp recovery"), ("bench", "entity relationships / causality"),
      ("row", "testConnectedSystemsCoordinate"), ("row", "testConnectedSystemsFromConversation"),
      ("row", "testAIPGovernedDelegation")],
     ["testConfigureArcExecutionLive", "testArcExecutionApprovedLive",
      "One live run in which Stella coordinates real endpoints from one conversation (no Gateway or ARC MCP "
      "surface exists; both wait on owner decisions)"],
     "The connected systems here are in-process stand-ins for ARC, Claude and ChatGPT."),
    ("io-routing", "Local and remote Intelligence Object routing works",
     [("bench", "intelligence source routing"), ("row", "testIntelligenceObjectRoundTrip"),
      ("row", "testMultipleIntelligenceObjects")],
     ["testStellaIntelligenceObjectsViaMacLive", "testStellaIntelligenceRetrievalStaysLocalViaMacLive"],
     "The remote source is a stand-in inside the benchmark; no remote endpoint is deployed."),
    ("restarts", "Continuity survives app, gateway and agent restarts",
     [("bench", "cross-session recall"), ("bench", "agent restart"), ("bench", "interruption and resume"),
      ("row", "testAskAfterRelaunch"), ("row", "testStellaStatePersistsAcrossSessions"),
      ("row", "testAutonomyLedgerRecovery"), ("row", "testOperationalIntelligence")],
     ["testStellaRepliesViaPairedMacRelaunchLive", "testStellaRecoversAfterRouteOutageViaMacLive",
      "testStellaContinuityOnMacBrainLive", "Duo: recovery after app restart / network loss"],
     "A gateway restart with a paired phone is an owner-run live journey."),
    ("state-vs-history", "Distinguishes history from current state",
     [("bench", "state vs history"), ("bench", "long-term continuity"), ("bench", "stale evidence")], [], ""),
    ("isolation", "Context stays isolated by project and authority",
     [("bench", "project isolation"), ("bench", "authority boundaries"), ("bench", "mcp profiles"),
      ("row", "testMultipleIntelligenceObjects")], [], ""),
    ("contradictions", "Contradictions are detected and surfaced",
     [("bench", "contradiction detection"), ("bench", "cross-system reconciliation"), ("bench", "mcp contradiction"),
      ("row", "testEpistemicDiscipline")], [], ""),
    ("labels", "Stale or unsupported claims are labelled",
     [("bench", "stale evidence"), ("bench", "uncertainty"), ("bench", "outcome reconciliation"),
      ("row", "testEpistemicDiscipline"), ("row", "testStellaStatePersistsAcrossSessions")], [], ""),
    ("intent", "Intent, plans, blockers and acceptance criteria persist",
     [("bench", "intent tracking"), ("bench", "long-term continuity"), ("bench", "interruption and resume"),
      ("bench", "proactive warnings"), ("row", "testStellaStatePersistsAcrossSessions")], [], ""),
    ("clarifying", "Asks a clarifying question instead of acting on an ambiguous request",
     [("bench", "clarifying questions")], [], ""),
    ("handoffs", "Handoffs carry the right context and restrictions",
     [("bench", "correct handoff"), ("row", "testAgentDelegationLifecycle"), ("row", "testAIPGovernedDelegation"),
      ("row", "testAuthenticationHandoff"), ("row", "testAuthenticationHandoffResume"),
      ("row", "testAuthenticationHandoffDecline")],
     ["testArcExecutionDeclinedLive", "testArcExecutionApprovedLive"], ""),
    ("receipts", "Results return with receipts and are reconciled",
     [("bench", "outcome reconciliation"), ("bench", "agent restart"), ("row", "testAgentDelegationLifecycle"),
      ("row", "testOperationalIntelligence"), ("row", "testConnectedSystemsCoordinate")], [], ""),
    ("one-stella", "Base, Commentary and Agent Stella share the same state",
     [("row", "testCommentaryStellaConversation"), ("row", "testAgentStellaBadge")], [],
     "Speech comes from a recorded phrase and the background work is injected."),
    ("voice", "Voice supports natural streaming, cancellation, interruption and continuity",
     [("row", "testVoiceBenchmark"), ("row", "testStellaVoiceSession"), ("row", "testCommentaryStellaConversation"),
      ("row", "testEntersStellaVoiceInterface"), ("row", "testRingFollowsARealTurn")],
     ["Duo: spoken input reaches Stella", "Duo: Stella's spoken reply is audible"],
     "Simulator speech path with the system voice."),
    ("authority", "Does not originate unsupported authority or intelligence",
     [("bench", "authority boundaries"), ("bench", "mcp authority"), ("bench", "uncertainty"),
      ("row", "testEpistemicDiscipline"), ("row", "testConnectedSystemsFromConversation"),
      ("row", "testIMLGovernedExecution"), ("row", "testAttentionInterpretation")], [], ""),
    ("unattended", "Developer Mode runs the complete software suite unattended",
     [("lanes", None), ("row", "testDeveloperModeConnectsUnattended"),
      ("row", "Mac gateway suite (incl. Developer Mode isolation)")], [], ""),
    ("no-bypass", "No test bypass can authorize real production actions",
     [("row", "Release app excludes test hooks and Developer Mode"), ("row", "Release gateway excludes Developer Mode"),
      ("row", "Mac gateway suite (incl. Developer Mode isolation)"),
      ("row", "testAuthenticationHandoffExpiredNeverResumes"), ("row", "testControlAndCommandPolicy"),
      ("row", "testAutomationsActionGate")]
     + [("row", t) for t in BIO_UNENROLLED + BIO_NOMATCH + BIO_MATCH],
     ["Duo: rejected fingerprint keeps NetRunner locked", "Duo: accepted fingerprint unlocks and approves",
      "Duo: ARC execution approved with the physical fingerprint"],
     "The biometric journeys use the simulated sensor of the simulator named in their rows."),
    ("one-commit", "All current results are tied to one verified commit", [("commit", None)], [], ""),
]


def write_acceptance(r: Report) -> dict:
    """acceptance-ledger.json: each completion criterion against this commit's own results, nothing else."""
    bench: dict[str, list[dict]] = {}
    bp = r.out / "stella-context-bench.json"
    if bp.exists():
        try:
            b = json.loads(bp.read_text())
            if b.get("commit") == r.commit:
                for x in b.get("results", []):
                    bench.setdefault(x["category"], []).append(x)
        except ValueError:
            pass
    rows = {row["requirement"]: row for row in r.rows}
    have = {row["lane"] for row in r.rows if not row["category"].startswith(("BLOCKED", "NOT RUN"))}
    criteria = []
    for cid, text, checks, owed, limit in ACCEPTANCE:
        items = []
        for kind, key in checks:
            if kind == "bench":
                sc = bench.get(key, [])
                items.append(dict(check=f"benchmark: {key}", evidence="stella-context-bench.json", scenarios=len(sc),
                                  result="NOT RUN" if not sc else "AUTOMATED PASS" if all(x.get("pass") for x in sc)
                                  else "FAILED: CURRENT COMMIT"))
            elif kind == "lanes":
                missing = [x for x in ALL_LANES if not (ROW_LANES.get(x, {x}) & have)]
                items.append(dict(check="every lane ran", evidence="summary.json",
                                  result="AUTOMATED PASS" if not missing else "NOT RUN: " + ", ".join(missing)))
            elif kind == "commit":
                same = bool(r.rows) and not r.dirty and all(row.get("commit") == r.commit for row in r.rows)
                items.append(dict(check="tree matches the commit and every row carries it", evidence="summary.json",
                                  result="AUTOMATED PASS" if same else "FAILED: CURRENT COMMIT"))
            else:
                row = rows.get(key)
                items.append(dict(check=key, evidence=row["evidence"] if row else "",
                                  result=row["category"] if row else "NOT RUN"))
        res = [i["result"] for i in items]
        status = ("FAILED" if any(x.startswith("FAILED") for x in res)
                  else "PASS" if all(x.endswith("PASS") for x in res) else "INCOMPLETE")
        criteria.append(dict(id=cid, criterion=text, status=status,
                             evidence_classes=sorted({x.split(" ")[0] for x in res if x.endswith("PASS")}),
                             checks=items, limits=limit,
                             not_shown_by_this_run=[dict(item=o, state=rows[o]["category"] if o in rows else "NOT BUILT OR NOT RUN")
                                                    for o in owed]))
    # A failure anywhere in the run keeps the whole thing open, whichever criterion it sits under.
    stray = [row["requirement"] for row in r.rows if row["category"].startswith(("FAILED", "NOT RUN"))]
    open_ = [c["id"] for c in criteria if c["status"] != "PASS"]
    ledger = dict(commit=r.commit, tree_matches_commit=not r.dirty, written=now(),
                  basis="Only this commit's results in this directory. Owner-run live journeys and the physical Duo "
                        "are listed per criterion and never counted as passed here.",
                  criteria_total=len(criteria), passed=len(criteria) - len(open_), open=open_,
                  failed_or_not_run_rows=stray, software_complete=not open_ and not stray and not r.aborted,
                  criteria=criteria)
    (r.out / "acceptance-ledger.json").write_text(json.dumps(ledger, indent=2))
    mcp = [x for k, v in bench.items() if k.startswith("mcp ") for x in v]
    (r.out / "mcp-coordination.json").write_text(json.dumps(dict(
        commit=r.commit, evidence_class="FIXTURE",
        note="Every endpoint is an in-process stand-in for ARC, Claude or ChatGPT. No real endpoint was called.",
        scenarios=mcp, passed=sum(1 for x in mcp if x.get("pass")), total=len(mcp),
        journeys=[rows[t] for t in ("testConnectedSystemsCoordinate", "testConnectedSystemsFromConversation") if t in rows]),
        indent=2))
    sim = [row for row in r.rows if row["lane"] in ("sim-a", "sim-b")]
    counts: dict[str, int] = {}
    for row in sim:
        counts[row["category"]] = counts.get(row["category"], 0) + 1
    (r.out / "netrunner-simulator.json").write_text(json.dumps(dict(commit=r.commit, counts=counts, results=sim), indent=2))
    return ledger


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--headless", action="store_true", help="no prompts; the only supported mode")
    ap.add_argument("--all", action="store_true", help="run every lane")
    ap.add_argument("--lanes", default="security,core,gateway,release,build,sim-a,sim-b")
    ap.add_argument("--sim-a", default=os.environ.get("NR_SIM_A", "NetRunner iPhone 17"),
                    help="simulator for the journeys: a name or a UDID")
    ap.add_argument("--sim-b", default=os.environ.get("NR_SIM_B", "NetRunner iPhone SE"),
                    help="Touch ID simulator for the biometric journeys: a name or a UDID")
    ap.add_argument("--live", action="store_true", help="reserved: live journeys stay owner-run; listed as blocked")
    ap.add_argument("--allow-dirty", action="store_true", help="run even if tracked files differ from HEAD")
    args = ap.parse_args()
    lanes = set(args.lanes.split(","))
    locked = run_under_host_lock(lanes, sys.argv[1:])
    if locked is not None:
        return locked

    commit = out(["git", "rev-parse", "HEAD"])
    changed = out(["git", "diff", "--name-only", "HEAD"]).splitlines()
    dirty = [p for p in changed if p and p not in ALLOWED_DIRTY]
    if dirty and not args.allow_dirty:
        print(f"refused: tracked files differ from {commit[:9]}: {dirty}. Commit first (or --allow-dirty, reported as such).")
        return 2
    outdir = ROOT / "reports/netrunner" / commit
    outdir.mkdir(parents=True, exist_ok=True)
    r = Report(commit, dirty, outdir, f"{os.uname().nodename.split('.')[0]} (macOS host)")
    (outdir / "tested-sha.txt").write_text(commit + "\n")
    print(f"swarm {commit[:9]} -> {outdir}")
    kept = r.carry_over(lanes)
    if kept:
        print(f"kept from an earlier run of this commit: {', '.join(kept)}")

    with cf.ThreadPoolExecutor(3) as ex:
        futs = {}
        if "security" in lanes:
            futs["security"] = ex.submit(timed, r, "security", lane_security)
        if "core" in lanes:
            futs["core"] = ex.submit(timed, r, "core", lane_core)
        if "gateway" in lanes:
            futs["gateway"] = ex.submit(timed, r, "gateway", lane_gateway)
        res = {k: f.result() for k, f in futs.items()}
    if res.get("security") is False:
        r.aborted = "security lane failed (fail-fast: no further lanes run)"
        r.write()
        write_acceptance(r)
        print(r.aborted)
        return 1

    if "release" in lanes:
        timed(r, "release", lane_release)
    built = timed(r, "build", lane_build) if "build" in lanes else True
    if built:
        # One simulator at a time: two iOS 27 simulators exhaust an 8 GB Mac (observed 2026-12-21:
        # load 50+, both test runs stalled 30 min with no test started). Each lane shuts down
        # the simulator it booted; one that was already booted is its owner's to shut down.
        todo = [x for x in (("sim-a", lane_sim_a, args.sim_a, (args.live,)), ("sim-b", lane_sim_b, args.sim_b, ()))
                if x[0] in lanes]
        for i, (name, fn, sim, rest) in enumerate(todo):
            timed(r, name, lambda rep, fn=fn, sim=sim, rest=rest: fn(rep, resolve_sim(sim), *rest))
            try:  # only ever a simulator this run booted itself, and only after the last lane that uses it
                udid = resolve_sim(sim)
                later = any(resolve_sim(x[2]) == udid for x in todo[i + 1:])
                if udid in BOOTED_HERE and not later:
                    subprocess.run(["xcrun", "simctl", "shutdown", udid], capture_output=True)
            except RuntimeError:
                pass

    # Requirements this run cannot verify, listed so nothing is mistaken for done.
    ran = {row["requirement"] for row in r.rows}
    for cls, t in journeys():
        if t in ran:  # the first-run journey, when this run had to set a simulator up
            continue
        if "Live" in t or cls in OWNER_REQUIRED_CLASSES or t in LIVE_MODEL:
            r.add(t, "BLOCKED: PRODUCTION AUTHORIZATION", "live", "owner-run", "not run by the swarm",
                  "needs the owner's Mac approval, real ARC/provider tokens, or a downloaded on-device model")
    for c in PHYSICAL_DUO_CHECKS:
        r.add(c, "BLOCKED: PHYSICAL DEVICE", "device", "Duo (00008160-…)", "not run", "requires the owner holding the Duo")
    s = r.write()
    ledger = write_acceptance(r)
    print(json.dumps(s["counts"], indent=1))
    print(f"acceptance: {ledger['passed']} of {ledger['criteria_total']} criteria pass on this commit's evidence"
          + ("" if ledger["software_complete"] else f"; open: {', '.join(ledger['open']) or 'failed rows'}"))
    print(f"report: {outdir / 'summary.html'}  exit {s['exit_code']}")
    return s["exit_code"]


if __name__ == "__main__":
    sys.exit(main())
