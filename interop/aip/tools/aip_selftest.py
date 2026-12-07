#!/usr/bin/env python3
"""Self-test of the AIP 0.1 package: fixtures, checksums, and the conformance suite run against the
reference runtime (in-process, loopback, random port), plus the reference runtime's own paths that
the generic suite cannot force: correction, iteration limit, approval, refusal above authority,
unknown outcome, missing capability, and persistence across a restart.

    python3 aip_selftest.py
    python3 aip_selftest.py --write-checksums     # after an intended protocol change
"""
from __future__ import annotations

import hashlib
import json
import secrets
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import aip_conformance as conf  # noqa: E402
import aip_reference_runtime as ref  # noqa: E402
from aip_validate import check_fixtures  # noqa: E402

ROOT = HERE.parent


def current_checksums() -> dict[str, str]:
    return {p.relative_to(ROOT).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in sorted(ROOT.rglob("*")) if p.is_file() and p.name != "CHECKSUMS.sha256" and "__pycache__" not in p.parts}


def write_checksums() -> None:
    lines = [f"{digest}  {name}" for name, digest in current_checksums().items()]
    (ROOT / "CHECKSUMS.sha256").write_text("\n".join(lines) + "\n", encoding="utf-8")


def checksums_ok() -> bool:
    lines = (ROOT / "CHECKSUMS.sha256").read_text(encoding="utf-8").splitlines()
    listed = {}
    for line in lines:
        digest, name = line.split("  ", 1)
        listed[name] = digest
    actual = current_checksums()
    if listed != actual:
        for name in sorted(set(listed) | set(actual)):
            if listed.get(name) != actual.get(name):
                print(f"checksum mismatch: {name}")
        return False
    return True


def settle(client, path, oid, states, wait=10.0):
    deadline = time.time() + wait
    while True:
        _, o = client.call("GET", f"{path}/{oid}")
        if o["state"] in states or time.time() > deadline:
            return o
        time.sleep(0.02)


def scenarios(client) -> list[tuple[str, bool, str]]:
    P = "/aip/v0.1/objectives"
    out = []
    end = conf.TERMINAL | conf.WAITING

    def submit(extra=None, **changes):
        req = conf.default_objective()
        req.update(changes)
        if extra:
            req["acceptance"].append(extra)
        status, o = client.call("POST", P, req)
        assert status == 201, (status, o)
        return o["id"]

    oid = submit()
    o = settle(client, P, oid, end)
    _, events = client.call("GET", f"{P}/{oid}/events")
    kinds = [e["type"] for e in events["events"]]
    out.append(("correction loop: fail, correct, verify", o["state"] == "verified" and o["iterations"] == 2
                and "evaluation.failed" in kinds and "correction.planned" in kinds, f"{o['state']} {o['iterations']}"))

    oid = submit(constraints={"max_iterations": 1})
    o = settle(client, P, oid, end)
    out.append(("iteration limit stops without verifying", o["state"] == "failed", o["state"]))

    publish = {"id": "published", "description": "Published.", "check": {"kind": "capability", "capability": "files.publish"}}
    oid = submit(publish, authority={"max_effect": "consequential"})
    o = settle(client, P, oid, end)
    b = o["blockers"][0] if o["blockers"] else {}
    s, _ = client.call("POST", f"{P}/{oid}/approvals/{b.get('approval_id')}", {"decision": "approve", "request_hash": b.get("action", {}).get("request_hash")})
    o = settle(client, P, oid, end)
    _, ev = client.call("GET", f"{P}/{oid}/evidence")
    out.append(("exact approval lets the action run to verification", s == 200 and o["state"] == "verified"
                and any(e["acceptance_id"] == "published" and e["result"] == "pass" for e in ev["evidence"]), f"{s} {o['state']}"))

    oid = submit(publish, authority={"max_effect": "record"})
    o = settle(client, P, oid, end)
    out.append(("an action above max_effect is refused, not offered for approval",
                o["state"] == "blocked" and o["blockers"][0]["kind"] == "authority", f"{o['state']} {o['blockers']}"))

    lost = {"id": "published", "description": "Published.", "check": {"kind": "capability", "capability": "files.publish", "expect": {"simulate": "lost-acknowledgement"}}}
    oid = submit(lost, authority={"max_effect": "consequential"})
    o = settle(client, P, oid, end)
    b = o["blockers"][0]
    client.call("POST", f"{P}/{oid}/approvals/{b['approval_id']}", {"decision": "approve", "request_hash": b["action"]["request_hash"]})
    o = settle(client, P, oid, end)
    time.sleep(0.2)
    _, events = client.call("GET", f"{P}/{oid}/events")
    starts = sum(1 for e in events["events"] if e["type"] == "step.started" and e["data"].get("step") == "publish")
    out.append(("an unknown outcome is held, never retried", o["state"] == "outcome_unknown" and starts == 1, f"{o['state']} publish starts={starts}"))

    oid = submit(roles={"executor": {"skills": ["software-engineering"]}})
    o = settle(client, P, oid, end)
    out.append(("a role no capability can fill blocks; nothing is rerouted",
                o["state"] == "blocked" and o["blockers"][0]["kind"] == "capability", f"{o['state']}"))

    oid = submit(roles={"evaluator": {"constraints": {"allowed_privacy": ["on-device"]}}})
    o = settle(client, P, oid, end)
    out.append(("a privacy constraint is honoured in role selection", o["state"] == "blocked", o["state"]))
    return out


def main() -> int:
    if "--write-checksums" in sys.argv[1:]:
        write_checksums()
        print("wrote CHECKSUMS.sha256")
        return 0
    ok = True
    print("fixtures:", end=" ", flush=True)
    ok &= check_fixtures() == 0
    if (ROOT / "CHECKSUMS.sha256").exists():
        c = checksums_ok()
        print("checksums:", "ok" if c else "MISMATCH")
        ok &= c
    token = secrets.token_urlsafe(32)
    server, _, stop = ref.serve(0, token)
    base = f"http://127.0.0.1:{server.server_address[1]}"
    try:
        client = conf.Client(base, token, 10.0)
        print("\nconformance (reference runtime):")
        ok &= conf.Suite(client, conf.default_objective(), conf.default_probe(), 15.0).run() == 0
        print("\nreference runtime scenarios:")
        for name, passed, detail in scenarios(client):
            print(f"{'PASS' if passed else 'FAIL':5} {name}  {'' if passed else detail}")
            ok &= passed
    finally:
        stop()
    with tempfile.TemporaryDirectory() as tmp:
        state = Path(tmp) / "state.json"
        server, _, stop = ref.serve(0, token, state)
        client = conf.Client(f"http://127.0.0.1:{server.server_address[1]}", token, 10.0)
        req = conf.default_objective()
        _, o = client.call("POST", "/aip/v0.1/objectives", req)
        settle(client, "/aip/v0.1/objectives", o["id"], conf.TERMINAL)
        stop()
        server, _, stop = ref.serve(0, token, state)
        client = conf.Client(f"http://127.0.0.1:{server.server_address[1]}", token, 10.0)
        s, again = client.call("GET", f"/aip/v0.1/objectives/{o['id']}")
        stop()
        restart = s == 200 and again["state"] == "verified"
        print(f"{'PASS' if restart else 'FAIL':5} state survives a runtime restart")
        ok &= restart
    print("\nSELF-TEST", "PASSED" if ok else "FAILED")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
