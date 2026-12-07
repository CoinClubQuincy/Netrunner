#!/usr/bin/env python3
"""AIP 0.1 reference runtime: deterministic, standard library only, no AI and no external effects.

It exists so that any AIP client can be tested without a particular runtime product or AI provider.
Its capabilities are rule-based stand-ins that exercise every state a client must handle:

* Correction loop. The writer's first draft contains only the objective's title and intent. If an
  `artifact` acceptance check requires text that is not there, evaluation fails, a correction is
  planned, and the next draft adds the missing text. `constraints.max_iterations` bounds this.
* Approval. An acceptance check `{"kind": "capability", "capability": "files.publish"}` adds a
  consequential publish step. It waits for an approval bound to the exact request hash, or is
  refused (blocked, kind `authority`) if `authority.max_effect` is below `consequential`.
* Unknown outcome. With `"expect": {"simulate": "lost-acknowledgement"}` on that check, the
  simulated publish loses its acknowledgement and the objective enters `outcome_unknown`; it is
  never retried.
* Missing capability. A role requirement no capability satisfies blocks the objective (kind
  `capability`). Nothing is silently routed elsewhere.

Profile is `reference`: nothing here touches the outside world.

    python3 aip_reference_runtime.py --port 8790 --token-file token.txt
    python3 aip_reference_runtime.py --port 8790 --no-auth          # loopback only
"""
from __future__ import annotations

import argparse
import hashlib
import hmac
import json
import os
import re
import threading
import time
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit
from uuid import uuid4

import sys
sys.path.insert(0, str(Path(__file__).resolve().parent))
from aip_validate import validate  # noqa: E402

BASE = "/aip/v0.1"
MAX_BODY = 65536
EFFECTS = ["observe", "record", "mutate", "consequential", "destructive"]
COST = ["free", "metered", "subscription"]
TERMINAL = {"verified", "failed", "cancelled", "outcome_unknown"}

CAPABILITIES = [
    {"id": "intel.rule-planner", "kind": "intelligence", "title": "Rule-based planner (no model)", "effect": "observe",
     "roles": ["planner", "orchestrator"], "skills": ["planning"], "availability": "available", "locality": "local",
     "constraints": {"cost_class": "free", "privacy": "runtime-host", "context_tokens": 4096}},
    {"id": "agent.template-writer", "kind": "agent", "title": "Template writer (no model)", "effect": "record",
     "roles": ["executor"], "skills": ["writing"], "availability": "available", "locality": "local",
     "constraints": {"cost_class": "free", "privacy": "runtime-host"}},
    {"id": "intel.rule-reviewer", "kind": "intelligence", "title": "Rule-based reviewer (no model)", "effect": "observe",
     "roles": ["evaluator", "researcher"], "skills": ["reasoning"], "availability": "available", "locality": "local",
     "constraints": {"cost_class": "free", "privacy": "runtime-host"}},
    {"id": "check.artifact", "kind": "tool", "title": "Deterministic artifact check", "effect": "observe",
     "availability": "available", "locality": "local", "evidence": ["content-match", "content-hash"]},
    {"id": "files.publish", "kind": "tool", "title": "Simulated publish (nothing leaves the runtime)", "effect": "consequential",
     "availability": "available", "locality": "local", "evidence": ["receipt"]},
]
DEFAULT_ROLES = ("planner", "executor", "evaluator")


def canonical(value) -> str:
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False)


def sha(value) -> str:
    data = value if isinstance(value, bytes) else canonical(value).encode()
    return "sha256:" + hashlib.sha256(data).hexdigest()


def now() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"


class Refused(Exception):
    def __init__(self, status: int, code: str, message: str):
        super().__init__(message)
        self.status, self.code, self.message = status, code, message


def select(role: str, need: dict) -> dict | None:
    """The first available capability that fills `role` with every required skill and constraint."""
    skills = set(need.get("skills", []))
    limits = need.get("constraints", {})
    for cap in CAPABILITIES:
        c = cap.get("constraints", {})
        if cap["availability"] != "available" or role not in cap.get("roles", []) or not skills <= set(cap.get("skills", [])):
            continue
        if "max_cost_class" in limits and COST.index(c.get("cost_class", "subscription")) > COST.index(limits["max_cost_class"]):
            continue
        if "allowed_privacy" in limits and c.get("privacy") not in limits["allowed_privacy"]:
            continue
        if "context_tokens" in limits and c.get("context_tokens", 0) < limits["context_tokens"]:
            continue
        return cap
    return None


class Runtime:
    """All objective state. One lock; a worker thread advances objectives one step at a time."""

    def __init__(self, state_file: Path | None = None):
        self.lock = threading.RLock()
        self.objectives: dict[str, dict] = {}
        self.state_file = state_file
        if state_file and state_file.exists():
            self.objectives = json.loads(state_file.read_text(encoding="utf-8"))

    # ---- persistence -------------------------------------------------------------------
    def _save(self) -> None:
        if not self.state_file:
            return
        tmp = self.state_file.with_suffix(".tmp")
        tmp.write_text(canonical(self.objectives), encoding="utf-8")
        os.replace(tmp, self.state_file)

    # ---- helpers -----------------------------------------------------------------------
    def _event(self, o: dict, kind: str, data: dict | None = None) -> None:
        o["events"].append({"objective_id": o["id"], "seq": len(o["events"]) + 1, "at": now(), "type": kind, "data": data or {}})
        o["public"]["updated_at"] = now()

    def _set(self, o: dict, state: str) -> None:
        o["public"]["state"] = state

    def public(self, o: dict) -> dict:
        return json.loads(canonical(o["public"]))

    def get(self, oid: str) -> dict:
        o = self.objectives.get(oid)
        if not o:
            raise Refused(404, "not_found", "No objective with that id.")
        return o

    # ---- client operations ---------------------------------------------------------------
    def submit(self, request: dict) -> tuple[int, dict]:
        problems = validate("objective-request", request)
        if problems:
            raise Refused(400, "invalid", "; ".join(problems[:5]))
        with self.lock:
            for o in self.objectives.values():
                if o["request"]["client_request_id"] == request["client_request_id"]:
                    if canonical(o["request"]) != canonical(request):
                        raise Refused(409, "conflict", "client_request_id was already used with a different request.")
                    return 200, self.public(o)
            oid = "ob-" + uuid4().hex[:16]
            stamp = now()
            o = {"id": oid, "request": request, "events": [], "artifacts": [], "evidence": [], "bytes": {},
                 "phase": "plan", "draft": 0, "approval": None,
                 "public": {"id": oid, "client_request_id": request["client_request_id"], "title": request["title"],
                            "state": "accepted", "acceptance": request["acceptance"], "acceptance_digest": sha(request["acceptance"]),
                            "iterations": 0, "blockers": [], "created_at": stamp, "updated_at": stamp}}
            self.objectives[oid] = o
            self._event(o, "objective.accepted", {"acceptance_digest": o["public"]["acceptance_digest"]})
            self._save()
            return 201, self.public(o)

    def cancel(self, oid: str) -> dict:
        with self.lock:
            o = self.get(oid)
            state = o["public"]["state"]
            if state == "cancelled":
                return self.public(o)
            if state in TERMINAL:
                raise Refused(409, "conflict", f"The objective is already {state}.")
            self._set(o, "cancelled")
            o["public"]["blockers"] = []
            self._event(o, "objective.cancelled")
            self._save()
            return self.public(o)

    def decide(self, oid: str, approval_id: str, decision: dict) -> dict:
        problems = validate("approval-decision", decision)
        if problems:
            raise Refused(400, "invalid", "; ".join(problems[:5]))
        with self.lock:
            o = self.get(oid)
            pending = o["approval"]
            if o["public"]["state"] != "awaiting_approval" or not pending or pending["approval_id"] != approval_id:
                raise Refused(409, "conflict", "That approval is not pending.")
            if not hmac.compare_digest(decision["request_hash"], pending["action"]["request_hash"]):
                raise Refused(409, "conflict", "The decision names a different request than the one awaiting approval.")
            o["approval"] = dict(pending, decision=decision["decision"])
            o["public"]["blockers"] = []
            self._event(o, "approval.decided", {"approval_id": approval_id, "decision": decision["decision"]})
            if decision["decision"] == "deny":
                self._set(o, "failed")
                self._event(o, "objective.failed", {"reason": "The required approval was denied."})
            else:
                self._set(o, "running")
            self._save()
            return self.public(o)

    # ---- the loop: plan → execute → evaluate → correct → (approve → publish) → verify -----
    def step(self) -> bool:
        with self.lock:
            for o in self.objectives.values():
                if o["public"]["state"] in TERMINAL | {"awaiting_approval", "blocked"}:
                    continue
                self._advance(o)
                self._save()
                return True
        return False

    def _advance(self, o: dict) -> None:
        req, pub = o["request"], o["public"]
        if o["phase"] == "plan":
            self._set(o, "planning")
            roles = {r: req.get("roles", {}).get(r, {}) for r in set(DEFAULT_ROLES) | set(req.get("roles", {}))}
            chosen = {}
            for role, need in sorted(roles.items()):
                cap = select(role, need)
                if not cap:
                    pub["blockers"] = [{"kind": "capability", "detail": f"No available capability can fill the {role} role with {need or 'the default requirements'}."}]
                    self._set(o, "blocked")
                    self._event(o, "blocked", {"kind": "capability", "role": role})
                    return
                chosen[role] = cap["id"]
            o["chosen"] = chosen
            steps = [{"id": "plan", "title": "Plan the work", "state": "done", "role": "planner", "capability": chosen["planner"]},
                     {"id": "produce", "title": "Produce the candidate", "state": "pending", "role": "executor", "capability": chosen["executor"]},
                     {"id": "evaluate", "title": "Evaluate against the acceptance criteria", "state": "pending", "role": "evaluator", "capability": chosen["evaluator"]}]
            if self._publish_check(req):
                steps.append({"id": "publish", "title": "Publish the result", "state": "pending", "capability": "files.publish"})
            pub["plan"] = {"revision": 1, "steps": steps}
            self._event(o, "plan.revised", {"revision": 1, "roles": chosen})
            o["phase"] = "produce"
            self._set(o, "running")
            return
        if o["phase"] == "produce":
            limit = req.get("constraints", {}).get("max_iterations", 5)
            if pub["iterations"] >= limit:
                self._set(o, "failed")
                self._event(o, "objective.failed", {"reason": f"Iteration limit {limit} reached without verification."})
                return
            pub["iterations"] += 1
            self._step_state(o, "produce", "running")
            self._event(o, "step.started", {"step": "produce", "iteration": pub["iterations"]})
            text = f"# {req['title']}\n\n{req['intent']}\n"
            for missing in o.get("missing", []):
                text += f"\nCorrection: {missing}\n"
            data = text.encode()
            aid = f"ar-{pub['iterations']}"
            href = f"{BASE}/objectives/{o['id']}/artifacts/{aid}"
            art = {"id": aid, "objective_id": o["id"], "name": "result.md", "media_type": "text/markdown", "bytes": len(data),
                   "sha256": sha(data), "created_at": now(), "href": href}
            o["artifacts"].append(art)
            o["bytes"][aid] = data.decode()
            self._event(o, "artifact.created", {"artifact_id": aid, "sha256": art["sha256"]})
            self._step_state(o, "produce", "done")
            self._event(o, "step.finished", {"step": "produce", "iteration": pub["iterations"]})
            o["phase"] = "evaluate"
            return
        if o["phase"] == "evaluate":
            self._set(o, "verifying")
            art = o["artifacts"][-1]
            text = o["bytes"][art["id"]]
            missing = []
            for crit in req["acceptance"]:
                check = crit["check"]
                if check["kind"] != "artifact":
                    continue
                ok = (check.get("media_type", art["media_type"]) == art["media_type"]) and check.get("contains", "") in text
                self._evidence(o, crit["id"], "pass" if ok else "fail", "deterministic", "check.artifact", art["id"],
                               {"contains": check.get("contains"), "found": ok})
                if not ok:
                    missing.append(check.get("contains", ""))
            if missing:
                o["missing"] = missing
                self._event(o, "evaluation.failed", {"iteration": pub["iterations"], "missing": missing})
                pub["plan"]["revision"] += 1
                for s in pub["plan"]["steps"]:
                    if s["id"] in ("produce", "evaluate"):
                        s["state"] = "pending"
                self._event(o, "correction.planned", {"revision": pub["plan"]["revision"], "add": missing})
                o["phase"] = "produce"
                self._set(o, "running")
                return
            self._step_state(o, "evaluate", "done")
            self._event(o, "evaluation.passed", {"iteration": pub["iterations"]})
            o["phase"] = "publish" if self._publish_check(req) else "finish"
            self._set(o, "running")
            return
        if o["phase"] == "publish":
            crit = self._publish_check(req)
            if EFFECTS.index(req["authority"]["max_effect"]) < EFFECTS.index("consequential"):
                pub["blockers"] = [{"kind": "authority", "detail": "Publishing is consequential, above this objective's max_effect. It was refused, not offered for approval."}]
                self._set(o, "blocked")
                self._event(o, "blocked", {"kind": "authority"})
                return
            art = o["artifacts"][-1]
            action = {"capability": "files.publish", "effect": "consequential", "summary": f"Publish {art['name']}",
                      "request_hash": sha({"capability": "files.publish", "objective": o["id"], "artifact": art["sha256"]})}
            if not o["approval"]:
                o["approval"] = {"approval_id": f"ap-{pub['iterations']}", "action": action}
                pub["blockers"] = [{"kind": "approval", "approval_id": o["approval"]["approval_id"], "detail": "Publishing needs your approval.", "action": action}]
                self._set(o, "awaiting_approval")
                self._event(o, "approval.requested", {"approval_id": o["approval"]["approval_id"], "request_hash": action["request_hash"]})
                return
            self._step_state(o, "publish", "running")
            self._event(o, "step.started", {"step": "publish"})
            if crit["check"].get("expect", {}).get("simulate") == "lost-acknowledgement":
                pub["blockers"] = [{"kind": "unknown-outcome", "detail": "The publish acknowledgement was lost. It is not retried until the real outcome is reconciled."}]
                self._set(o, "outcome_unknown")
                self._evidence(o, crit["id"], "unknown", "observation", "files.publish", art["id"], {"acknowledged": False})
                self._event(o, "outcome.unknown", {"step": "publish"})
                return
            self._step_state(o, "publish", "done")
            self._evidence(o, crit["id"], "pass", "observation", "files.publish", art["id"], {"receipt": sha([o["id"], art["sha256"]])})
            self._event(o, "step.finished", {"step": "publish"})
            o["phase"] = "finish"
            return
        if o["phase"] == "finish":
            passed = {e["acceptance_id"] for e in o["evidence"] if e["result"] == "pass"}
            if all(c["id"] in passed for c in req["acceptance"]):
                self._set(o, "verified")
                self._event(o, "objective.verified", {"iterations": pub["iterations"]})
            else:
                self._set(o, "failed")
                self._event(o, "objective.failed", {"reason": "Some acceptance criteria have no passing evidence."})

    def _publish_check(self, req: dict) -> dict | None:
        return next((c for c in req["acceptance"] if c["check"]["kind"] == "capability" and c["check"].get("capability") == "files.publish"), None)

    def _step_state(self, o: dict, step: str, state: str) -> None:
        for s in o["public"]["plan"]["steps"]:
            if s["id"] == step:
                s["state"] = state

    def _evidence(self, o, acceptance_id, result, method, producer, candidate, observed) -> None:
        ev = {"id": f"ev-{len(o['evidence']) + 1}", "objective_id": o["id"], "acceptance_id": acceptance_id, "result": result,
              "method": method, "producer": producer, "candidate": candidate, "observed": observed,
              "iteration": o["public"]["iterations"], "recorded_at": now()}
        o["evidence"].append(ev)
        self._event(o, "evidence.recorded", {"evidence_id": ev["id"], "acceptance_id": acceptance_id, "result": result})


def manifest(auth: bool) -> dict:
    return {"protocol": "aip", "version": "0.1",
            "runtime": {"name": "aip-reference", "version": "0.1.0", "profile": "reference",
                        "description": "Deterministic reference runtime. No AI, no external effects."},
            "auth": {"schemes": ["bearer"] if auth else ["none"]},
            "endpoints": {"capabilities": f"{BASE}/capabilities", "objectives": f"{BASE}/objectives"},
            "features": ["objectives", "events", "approvals", "artifacts", "evidence", "cancel"],
            "limits": {"max_body_bytes": MAX_BODY, "max_page": 200}}


OBJ = re.compile(rf"^{BASE}/objectives/([A-Za-z0-9._:-]+)(?:/(events|artifacts|evidence|cancel)(?:/([A-Za-z0-9._:-]+))?|/approvals/([A-Za-z0-9._:-]+))?$")


def make_handler(runtime: Runtime, token: str | None):
    class Handler(BaseHTTPRequestHandler):
        server_version = "aip-reference/0.1"

        def log_message(self, *args):  # quiet by default
            pass

        def _send(self, status: int, body, content_type="application/json") -> None:
            data = body if isinstance(body, bytes) else (json.dumps(body, ensure_ascii=False) + "\n").encode()
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(data)

        def _error(self, e: Refused) -> None:
            self._send(e.status, {"error": {"code": e.code, "message": e.message}})

        def _authorized(self) -> bool:
            if token is None:
                return True
            header = self.headers.get("Authorization", "")
            return header.startswith("Bearer ") and hmac.compare_digest(header[7:].encode(), token.encode())

        def _body(self) -> dict:
            length = int(self.headers.get("Content-Length") or 0)
            if length > MAX_BODY:
                raise Refused(413, "too_large", f"Bodies are limited to {MAX_BODY} bytes.")
            try:
                value = json.loads(self.rfile.read(length) or b"{}")
            except ValueError:
                raise Refused(400, "invalid", "The body is not JSON.")
            if not isinstance(value, dict):
                raise Refused(400, "invalid", "The body must be a JSON object.")
            return value

        def do_GET(self):
            url = urlsplit(self.path)
            try:
                if url.path == "/.well-known/aip.json":
                    return self._send(200, manifest(token is not None))
                if not self._authorized():
                    raise Refused(401, "unauthorized", "A valid bearer token is required.")
                if url.path == f"{BASE}/capabilities":
                    return self._send(200, {"capabilities": CAPABILITIES, "next": None})
                if url.path == f"{BASE}/objectives":
                    with runtime.lock:
                        items = [runtime.public(o) for o in runtime.objectives.values()]
                    return self._send(200, {"objectives": sorted(items, key=lambda x: x["created_at"], reverse=True), "next": None})
                m = OBJ.match(url.path)
                if not m or m.group(4):
                    raise Refused(404, "not_found", "Unknown path.")
                oid, sub, item = m.group(1), m.group(2), m.group(3)
                with runtime.lock:
                    o = runtime.get(oid)
                    if sub is None:
                        return self._send(200, runtime.public(o))
                    if sub == "events" and item is None:
                        q = parse_qs(url.query)
                        after = int((q.get("after") or ["0"])[0] or 0)
                        limit = max(1, min(200, int((q.get("limit") or ["200"])[0])))
                        page = o["events"][after:after + limit]
                        return self._send(200, {"events": page, "next": str(after + len(page))})
                    if sub == "artifacts" and item is None:
                        return self._send(200, {"artifacts": o["artifacts"]})
                    if sub == "artifacts":
                        art = next((a for a in o["artifacts"] if a["id"] == item), None)
                        if not art:
                            raise Refused(404, "not_found", "No artifact with that id.")
                        return self._send(200, o["bytes"][item].encode(), art["media_type"])
                    if sub == "evidence" and item is None:
                        return self._send(200, {"evidence": o["evidence"]})
                raise Refused(404, "not_found", "Unknown path.")
            except Refused as e:
                self._error(e)
            except ValueError:
                self._error(Refused(400, "invalid", "Bad query parameter."))

        def do_POST(self):
            url = urlsplit(self.path)
            try:
                if not self._authorized():
                    raise Refused(401, "unauthorized", "A valid bearer token is required.")
                body = self._body()
                if url.path == f"{BASE}/objectives":
                    status, out = runtime.submit(body)
                    return self._send(status, out)
                m = OBJ.match(url.path)
                if m and m.group(2) == "cancel" and m.group(3) is None:
                    return self._send(200, runtime.cancel(m.group(1)))
                if m and m.group(4):
                    return self._send(200, runtime.decide(m.group(1), m.group(4), body))
                raise Refused(404, "not_found", "Unknown path.")
            except Refused as e:
                self._error(e)

    return Handler


def serve(port: int, token: str | None, state_file: Path | None = None, host: str = "127.0.0.1", interval: float = 0.02):
    """Start the runtime; returns (server, runtime, stop). Used by the CLI and by client tests."""
    runtime = Runtime(state_file)
    server = ThreadingHTTPServer((host, port), make_handler(runtime, token))
    stop = threading.Event()

    def work():
        while not stop.is_set():
            if not runtime.step():
                stop.wait(interval)

    threading.Thread(target=work, daemon=True).start()
    threading.Thread(target=server.serve_forever, daemon=True).start()

    def shutdown():
        stop.set()
        server.shutdown()
        server.server_close()

    return server, runtime, shutdown


def main(argv=None) -> int:
    p = argparse.ArgumentParser(description="AIP 0.1 reference runtime (deterministic; no AI; no external effects).")
    p.add_argument("--port", type=int, default=8790)
    p.add_argument("--token-file", type=Path, help="file holding the bearer token")
    p.add_argument("--no-auth", action="store_true", help="accept requests without a token (loopback only)")
    p.add_argument("--state", type=Path, help="persist objectives to this JSON file across restarts")
    args = p.parse_args(argv)
    if args.no_auth == bool(args.token_file):
        p.error("give exactly one of --token-file or --no-auth")
    token = args.token_file.read_text(encoding="utf-8").strip() if args.token_file else None
    if token is not None and len(token) < 32:
        p.error("the token must be at least 32 characters")
    server, _, shutdown = serve(args.port, token, args.state)
    print(f"AIP reference runtime on http://127.0.0.1:{server.server_address[1]}  (manifest: /.well-known/aip.json)", flush=True)
    try:
        threading.Event().wait()
    except KeyboardInterrupt:
        shutdown()
    return 0


if __name__ == "__main__":
    sys.exit(main())
