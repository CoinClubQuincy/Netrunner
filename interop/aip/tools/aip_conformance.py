#!/usr/bin/env python3
"""AIP 0.1 black-box conformance suite. Standard library only.

Runs against any runtime's base URL and checks what the protocol's rules make observable from
outside. A check that a runtime cannot be driven to exercise is reported as SKIP with the reason,
never counted as a pass.

    python3 aip_conformance.py --base http://127.0.0.1:8790 --token-file token.txt
    python3 aip_conformance.py --base ... --objective my-objective.json --approval-probe probe.json

--objective        an objective request this runtime can verify (default: a generic Markdown
                   report, which the reference runtime verifies).
--approval-probe   an objective request this runtime will hold for approval (default: the
                   reference runtime's publish check).
"""
from __future__ import annotations

import argparse
import copy
import hashlib
import json
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path
from uuid import uuid4

sys.path.insert(0, str(Path(__file__).resolve().parent))
from aip_validate import validate  # noqa: E402

TERMINAL = {"verified", "failed", "cancelled", "outcome_unknown"}
WAITING = {"awaiting_approval", "blocked"}


def sha(value) -> str:
    data = value if isinstance(value, bytes) else json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode()
    return "sha256:" + hashlib.sha256(data).hexdigest()


def default_objective() -> dict:
    return {"client_request_id": "conf-" + uuid4().hex, "title": "Conformance report",
            "intent": "Write a short Markdown report.",
            "acceptance": [{"id": "marker", "description": "The report contains the conformance marker.",
                            "check": {"kind": "artifact", "media_type": "text/markdown", "contains": "AIP-CONFORMANCE-MARKER"}}],
            "authority": {"max_effect": "record"}, "constraints": {"max_iterations": 4}}


def default_probe() -> dict:
    o = default_objective()
    o["acceptance"].append({"id": "published", "description": "The report is published.",
                            "check": {"kind": "capability", "capability": "files.publish"}})
    o["authority"] = {"max_effect": "consequential"}
    return o


class Client:
    def __init__(self, base: str, token: str | None, timeout: float):
        self.base, self.token, self.timeout = base.rstrip("/"), token, timeout

    def call(self, method: str, path: str, body=None, auth=True, raw=False):
        req = urllib.request.Request(self.base + path, method=method,
                                     data=None if body is None else json.dumps(body).encode())
        req.add_header("Accept", "application/json")
        if body is not None:
            req.add_header("Content-Type", "application/json")
        if auth and self.token:
            req.add_header("Authorization", f"Bearer {self.token}")
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as r:
                data = r.read()
                return r.status, (data if raw else json.loads(data or b"null"))
        except urllib.error.HTTPError as e:
            with e:
                data = e.read()
            try:
                return e.code, json.loads(data or b"null")
            except ValueError:
                return e.code, None


class Suite:
    def __init__(self, client: Client, objective: dict, probe: dict, wait: float, approver: Client | None = None,
                 approve_objective: bool = False):
        self.c, self.objective, self.probe, self.wait = client, objective, probe, wait
        self.approver = approver or client
        self.approve_objective = approve_objective
        self.results: list[tuple[str, str, str]] = []

    def record(self, check: str, status: str, detail: str = "") -> None:
        self.results.append((check, status, detail))

    def expect(self, check: str, ok: bool, detail: str = "") -> bool:
        self.record(check, "PASS" if ok else "FAIL", "" if ok else detail)
        return ok

    def fresh(self, template: dict) -> dict:
        o = copy.deepcopy(template)
        o["client_request_id"] = "conf-" + uuid4().hex
        return o

    def poll(self, objectives: str, oid: str, stop: set[str]) -> tuple[dict, set[str]]:
        """Poll until a state in `stop`; also returns every acceptance_digest seen (R1)."""
        digests, deadline = set(), time.time() + self.wait
        while True:
            _, o = self.c.call("GET", f"{objectives}/{oid}")
            digests.add(o.get("acceptance_digest"))
            if o.get("state") in stop or time.time() > deadline:
                return o, digests
            time.sleep(0.05)

    def run(self) -> int:
        status, m = self.c.call("GET", "/.well-known/aip.json", auth=False)
        if not self.expect("C01 manifest is served and valid", status == 200 and not validate("manifest", m), f"{status} {m}"):
            return self.report()
        caps_path, obj_path = m["endpoints"]["capabilities"], m["endpoints"]["objectives"]
        self.record("C00 runtime profile", "INFO", f"{m['runtime']['name']} {m['runtime']['version']} profile={m['runtime']['profile']}")

        if "none" not in m["auth"]["schemes"]:
            status, body = self.c.call("GET", caps_path, auth=False)
            self.expect("C02 requests without credentials are refused", status == 401 and not validate("error", body), f"{status} {body}")
        else:
            self.record("C02 requests without credentials are refused", "SKIP", "runtime declares auth scheme none")

        status, body = self.c.call("GET", caps_path)
        caps = body.get("capabilities", []) if isinstance(body, dict) else []
        problems = [p for cap in caps for p in validate("capability", cap)]
        ids = [cap.get("id") for cap in caps]
        self.expect("C03 capability descriptors are valid and unique", status == 200 and not problems and len(ids) == len(set(ids)), f"{status} {problems[:3]}")

        bad = self.fresh(self.objective)
        bad["acceptance"] = []
        status, body = self.c.call("POST", obj_path, bad)
        self.expect("C04 an invalid objective is refused with an error body", status == 400 and not validate("error", body), f"{status} {body}")

        req = self.fresh(self.objective)
        status, o = self.c.call("POST", obj_path, req)
        if not self.expect("C05 a valid objective is accepted", status == 201 and not validate("objective", o), f"{status} {o}"):
            return self.report()
        oid = o["id"]
        self.expect("R1 acceptance_digest is the hash of the submitted acceptance", o["acceptance_digest"] == sha(req["acceptance"]),
                    f"{o['acceptance_digest']} != {sha(req['acceptance'])}")
        status, again = self.c.call("POST", obj_path, req)
        self.expect("R5 resubmitting the same request returns the same objective", status == 200 and again.get("id") == oid, f"{status} {again}")
        changed = copy.deepcopy(req)
        changed["title"] += " (changed)"
        status, body = self.c.call("POST", obj_path, changed)
        self.expect("R5 reusing client_request_id with a different body is a conflict", status == 409, f"{status} {body}")

        final, digests = self.poll(obj_path, oid, TERMINAL | WAITING)
        approvals = 0
        while self.approve_objective and final["state"] == "awaiting_approval" and approvals < 5:
            # Only with --approve-objective: approve exactly what the runtime asked for, to drive the test objective.
            b = next(x for x in final["blockers"] if x["kind"] == "approval")
            self.approver.call("POST", f"{obj_path}/{oid}/approvals/{b['approval_id']}", {"decision": "approve", "request_hash": b["action"]["request_hash"]})
            approvals += 1
            final, more = self.poll(obj_path, oid, TERMINAL | WAITING)
            digests |= more
        self.expect("R1 acceptance_digest never changes while the objective runs", digests == {o["acceptance_digest"]}, str(digests))
        self.expect("C06 objective states are valid throughout", not validate("objective", final), str(validate("objective", final)[:3]))
        if final["state"] != "verified":
            self.record("C07 the default objective is verified", "SKIP" if final["state"] in WAITING else "FAIL",
                        f"ended {final['state']}: {final.get('blockers')}")
        else:
            self.record("C07 the default objective is verified", "PASS")

        events, after = [], ""
        for _ in range(100):
            status, page = self.c.call("GET", f"{obj_path}/{oid}/events?limit=3" + (f"&after={after}" if after else ""))
            if status != 200 or not page.get("events"):
                break
            events += page["events"]
            after = page["next"]
        problems = [p for e in events for p in validate("event", e)]
        self.expect("R8 events are valid, paged, and numbered 1..n without gaps",
                    bool(events) and not problems and [e["seq"] for e in events] == list(range(1, len(events) + 1)),
                    f"{problems[:3]} seqs={[e['seq'] for e in events][:20]}")

        status, ev = self.c.call("GET", f"{obj_path}/{oid}/evidence")
        evidence = ev.get("evidence", []) if isinstance(ev, dict) else []
        self.expect("C08 evidence records are valid", status == 200 and not [p for e in evidence for p in validate("evidence", e)], f"{status}")
        if final["state"] == "verified":
            passed = {e["acceptance_id"] for e in evidence if e["result"] == "pass"}
            self.expect("R2 a verified objective has pass evidence for every criterion",
                        all(c["id"] in passed for c in final["acceptance"]), f"passed={passed}")
        else:
            self.record("R2 a verified objective has pass evidence for every criterion", "SKIP", "default objective was not verified")

        status, arts = self.c.call("GET", f"{obj_path}/{oid}/artifacts")
        artifacts = arts.get("artifacts", []) if isinstance(arts, dict) else []
        ok = status == 200 and not [p for a in artifacts for p in validate("artifact", a)]
        for a in artifacts:
            s, data = self.c.call("GET", a["href"], raw=True)
            ok = ok and s == 200 and sha(data) == a["sha256"] and len(data) == a["bytes"]
        if artifacts:
            self.expect("R9 artifact bytes match their hash and size", ok)
        else:
            self.record("R9 artifact bytes match their hash and size", "SKIP", "the default objective produced no artifacts")

        if final["state"] in TERMINAL - {"cancelled"}:
            status, _ = self.c.call("POST", f"{obj_path}/{oid}/cancel", {})
            self.expect("C09 cancelling a finished objective is a conflict", status == 409, str(status))
        other = self.fresh(self.objective)
        _, o2 = self.c.call("POST", obj_path, other)
        s1, c1 = self.c.call("POST", f"{obj_path}/{o2['id']}/cancel", {})
        s2, c2 = self.c.call("POST", f"{obj_path}/{o2['id']}/cancel", {})
        if s1 == 409:
            self.record("C10 cancel is idempotent", "SKIP", "the objective finished before it could be cancelled")
        else:
            self.expect("C10 cancel is idempotent", s1 == 200 and c1.get("state") == "cancelled" and s2 == 200 and c2.get("state") == "cancelled", f"{s1} {c1} {s2} {c2}")

        status, body = self.c.call("GET", f"{obj_path}/no-such-objective")
        self.expect("C11 an unknown objective is not found", status == 404 and not validate("error", body), f"{status}")

        if self.probe is None:
            self.record("R4 approval binds to the exact request hash", "SKIP", "no approval probe for this runtime")
        else:
            probe = self.fresh(self.probe)
            status, p = self.c.call("POST", obj_path, probe)
            held, _ = self.poll(obj_path, p["id"], TERMINAL | WAITING) if status == 201 else ({}, set())
            blocker = next((b for b in held.get("blockers", []) if b["kind"] == "approval"), None)
            if held.get("state") != "awaiting_approval" or not blocker:
                self.record("R4 approval binds to the exact request hash", "SKIP", f"probe ended {held.get('state')}, not awaiting_approval")
            else:
                wrong = "sha256:" + "0" * 64
                if self.approver is not self.c:
                    s, _ = self.c.call("POST", f"{obj_path}/{p['id']}/approvals/{blocker['approval_id']}",
                                       {"decision": "approve", "request_hash": blocker["action"]["request_hash"]})
                    self.expect("R4 a credential that may not approve is refused", s == 403, str(s))
                s, _ = self.approver.call("POST", f"{obj_path}/{p['id']}/approvals/{blocker['approval_id']}", {"decision": "approve", "request_hash": wrong})
                self.expect("R4 an approval naming a different request is refused", s == 409, str(s))
                s, _ = self.approver.call("POST", f"{obj_path}/{p['id']}/approvals/{blocker['approval_id']}",
                                   {"decision": "deny", "request_hash": blocker["action"]["request_hash"]})
                after_deny, _ = self.poll(obj_path, p["id"], TERMINAL)
                self.expect("R4 a denied approval stops the action", s == 200 and after_deny.get("state") == "failed", f"{s} {after_deny.get('state')}")
        return self.report()

    def report(self) -> int:
        width = max(len(c) for c, _, _ in self.results)
        for check, status, detail in self.results:
            print(f"{status:5} {check:{width}}  {detail}".rstrip())
        counts = {s: sum(1 for _, x, _ in self.results if x == s) for s in ("PASS", "FAIL", "SKIP")}
        print(f"\n{counts['PASS']} passed, {counts['FAIL']} failed, {counts['SKIP']} skipped")
        return 1 if counts["FAIL"] else 0


def main(argv=None) -> int:
    p = argparse.ArgumentParser(description="AIP 0.1 black-box conformance suite.")
    p.add_argument("--base", required=True, help="runtime origin, e.g. http://127.0.0.1:8790")
    p.add_argument("--token-file", type=Path)
    p.add_argument("--objective", type=Path, help="objective request this runtime can verify")
    p.add_argument("--approval-probe", type=Path, help="objective request this runtime holds for approval")
    p.add_argument("--no-approval-probe", action="store_true", help="skip the approval checks")
    p.add_argument("--approver-token-file", type=Path, help="credential for approval decisions, if the runtime separates it")
    p.add_argument("--approve-objective", action="store_true",
                   help="approve the test objective's own requests (exact hash) so it can reach verification")
    p.add_argument("--wait", type=float, default=30.0, help="seconds to wait for an objective to settle")
    args = p.parse_args(argv)
    token = args.token_file.read_text(encoding="utf-8").strip() if args.token_file else None
    objective = json.loads(args.objective.read_text(encoding="utf-8")) if args.objective else default_objective()
    probe = None if args.no_approval_probe else (json.loads(args.approval_probe.read_text(encoding="utf-8")) if args.approval_probe else default_probe())
    approver = Client(args.base, args.approver_token_file.read_text(encoding="utf-8").strip(), 10.0) if args.approver_token_file else None
    return Suite(Client(args.base, token, 10.0), objective, probe, args.wait, approver, args.approve_objective).run()


if __name__ == "__main__":
    sys.exit(main())
