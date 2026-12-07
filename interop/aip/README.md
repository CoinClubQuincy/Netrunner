# Augmentation Interop Protocol (AIP) 0.1

**Status: draft.** Version `0.1`. Breaking changes are possible before 1.0; each one bumps the version.

AIP is how a **client** (a personal interface, a desktop, a script, an agent) hands an **objective** to a **runtime** (an environment that can do persistent, governed work), follows its progress, answers its approval requests, and collects the artifacts and evidence it produces.

AIP is deliberately neutral:

- **Product-neutral.** NetRunner and ARC both implement it, and neither owns it. A client written against AIP works with any conforming runtime, and a runtime serves any conforming client. Neither side may change its behaviour based on which product is on the other end.
- **Provider-neutral.** Nothing in AIP names an AI company, model or agent. Intelligence is described by what it can do (roles and capabilities) and by its constraints (locality, cost, privacy, context size). A provider name may appear as information, never as a requirement.
- **Transport-plain.** JSON over HTTPS. Event polling is required; server-sent events are optional.

This directory is the whole protocol: this specification, JSON Schemas in `schemas/`, valid and invalid examples in `fixtures/`, and three tools that use only the Python standard library:

| Tool | What it does |
| --- | --- |
| `tools/aip_validate.py` | Validates a JSON document against an AIP schema; with `--fixtures`, checks every fixture (valid ones pass, invalid ones fail). |
| `tools/aip_conformance.py` | Black-box conformance suite. Point it at any runtime's base URL. |
| `tools/aip_reference_runtime.py` | A small, deterministic runtime with no AI at all. Clients test against it, so no client needs a particular product or provider to be tested. |

`CHECKSUMS.sha256` records the hash of every file here. Each repository that carries a copy tests that its copy is unchanged; a change to the protocol is made in every copy in the same release.

## 1. Concepts

| Term | Meaning |
| --- | --- |
| Runtime | A service that accepts objectives and advances them: plans, allocates capabilities, executes, evaluates, corrects, preserves state. |
| Client | Anything that submits objectives and reads their state. |
| Capability | Something a runtime can use: a tool, a factory, an intelligence provider, an agent, another runtime. Described by a capability descriptor. |
| Role | What an intelligence or agent capability can do: `planner`, `executor`, `evaluator`, `researcher`, `orchestrator`. |
| Objective | A unit of work with a start condition and fixed acceptance criteria. The route can change; the definition of success cannot. |
| Acceptance criterion | One observable condition that must hold for the objective to be verified. |
| Evidence | A record of how a criterion was checked and what was observed. |
| Artifact | A real output (file, report, build) with a content hash. |
| Approval | A decision by an authorized human on one exact proposed action, bound to that action's hash. |

## 2. Discovery

`GET /.well-known/aip.json` returns a **manifest** (`schemas/manifest.schema.json`):

```json
{
  "protocol": "aip",
  "version": "0.1",
  "runtime": { "name": "example", "version": "1.2.0", "profile": "native" },
  "auth": { "schemes": ["bearer"] },
  "endpoints": { "capabilities": "/aip/v0.1/capabilities", "objectives": "/aip/v0.1/objectives" },
  "features": ["objectives", "events", "approvals", "artifacts", "evidence", "cancel"]
}
```

`runtime.profile` is how a runtime declares what it really executes: `native` (real capabilities on its host), `fixture` (deterministic demonstrations only) or `reference` (the reference runtime). Clients must show the profile to users; a `fixture` runtime must never be presented as doing real work.

`auth.schemes` lists accepted schemes. `bearer` means `Authorization: Bearer <token>`. `none` is allowed only on a loopback address. Token issuance is out of scope for 0.1; a runtime documents how its operator issues tokens.

Paths in `endpoints` are relative to the origin that served the manifest. All other paths below are relative to `endpoints.objectives` or `endpoints.capabilities`.

## 3. Capabilities

`GET {capabilities}` returns `{"capabilities": [descriptor, ...], "next": null}` (`schemas/capability.schema.json` for each descriptor).

```json
{
  "id": "software.test",
  "kind": "tool",
  "title": "Run a repository's test suite",
  "effect": "observe",
  "availability": "available",
  "locality": "local",
  "evidence": ["test-report"]
}
```

An intelligence or agent capability adds `roles` and `constraints`:

```json
{
  "id": "intel.local-small",
  "kind": "intelligence",
  "title": "On-host small model",
  "effect": "observe",
  "roles": ["planner", "evaluator"],
  "skills": ["reasoning", "summarization"],
  "availability": "available",
  "locality": "local",
  "constraints": { "cost_class": "free", "privacy": "runtime-host", "context_tokens": 32768 }
}
```

`effect` is the strongest effect the capability can have, in increasing order: `observe`, `record`, `mutate`, `consequential`, `destructive`. `provider`, if present, is informational. **Selection must use roles, skills, constraints and availability, never `provider`.**

## 4. Objectives

`POST {objectives}` with an **objective request** (`schemas/objective-request.schema.json`):

```json
{
  "client_request_id": "0b9c7e2a-6a51-4d3e-9a8a-3f1d2c4b5a69",
  "title": "Weekly spending report",
  "intent": "Produce a weekly report of federal spending changes.",
  "start_condition": "No report exists.",
  "acceptance": [
    { "id": "report", "description": "A Markdown report exists and names at least one agency.",
      "check": { "kind": "artifact", "media_type": "text/markdown", "contains": "Agency" } }
  ],
  "authority": { "max_effect": "record" },
  "constraints": { "max_iterations": 4 },
  "roles": { "executor": { "skills": ["writing"] } }
}
```

The response is `201` with the **objective** (`schemas/objective.schema.json`), or `200` with the existing objective if the same `client_request_id` was already submitted with an identical body. The same `client_request_id` with a different body is `409 conflict`.

`GET {objectives}/{id}` returns the objective. `GET {objectives}` lists objectives, newest first, `{"objectives": [...], "next": null}`.

### States

```
accepted → planning → running ⇄ verifying → verified
                         │  ↘ awaiting_approval ↗
                         │  ↘ blocked ↗
                         ↘ failed | cancelled | outcome_unknown
```

| State | Meaning |
| --- | --- |
| `accepted` | Stored durably; not yet planned. |
| `planning` | The runtime is building or revising the plan. |
| `running` | Work is executing. |
| `awaiting_approval` | An action needs a human decision; see `blockers`. |
| `blocked` | A dependency, resource, capability or authority is missing; see `blockers`. |
| `verifying` | Evaluating the candidate against the acceptance criteria. |
| `verified` | Every acceptance criterion has `pass` evidence. Terminal. |
| `failed` | The runtime stopped without verification (budget, iteration limit, unrecoverable error). Terminal. |
| `cancelled` | Cancelled by the client. Terminal. |
| `outcome_unknown` | An external effect may or may not have happened. Needs reconciliation before anything is retried. |

## 5. Events

`GET {objectives}/{id}/events?after=<cursor>&limit=<n>` returns `{"events": [event, ...], "next": "<cursor>"}` (`schemas/event.schema.json`). `next` is opaque; pass it as `after` to continue. `seq` increases by one per event within an objective. A runtime that lists `events.sse` in `features` also serves the same events as `text/event-stream` when the client sends `Accept: text/event-stream`.

Event types: `objective.accepted`, `plan.revised`, `step.started`, `step.finished`, `evaluation.passed`, `evaluation.failed`, `correction.planned`, `approval.requested`, `approval.decided`, `blocked`, `unblocked`, `artifact.created`, `evidence.recorded`, `objective.verified`, `objective.failed`, `objective.cancelled`, `outcome.unknown`.

## 6. Approvals

When a step needs authorization, the objective enters `awaiting_approval` and `blockers` holds an approval request:

```json
{ "kind": "approval", "approval_id": "ap-1", "detail": "Write the report to the shared folder.",
  "action": { "capability": "files.write", "effect": "record", "summary": "Write report.md", "request_hash": "sha256:9f2c..." } }
```

`POST {objectives}/{id}/approvals/{approval_id}` with `{"decision": "approve" | "deny", "request_hash": "sha256:..."}` (`schemas/approval-decision.schema.json`).

A runtime may require a different credential for approval decisions than for submitting and reading objectives, so that a client able to request work cannot also authorize it. A decision made with a credential that may not approve is `403 forbidden`. A denied approval ends the objective as `failed`.

## 7. Artifacts and evidence

`GET {objectives}/{id}/artifacts` returns `{"artifacts": [...]}` (`schemas/artifact.schema.json`); each artifact's `href` returns its bytes, which must hash to its `sha256`.

`GET {objectives}/{id}/evidence` returns `{"evidence": [...]}` (`schemas/evidence.schema.json`).

## 8. Cancellation

`POST {objectives}/{id}/cancel` with an empty JSON object. Cancelling a non-terminal objective moves it to `cancelled`; cancelling a cancelled objective returns it unchanged; cancelling any other terminal objective is `409`.

## 9. Errors

Errors use HTTP status codes and the body `{"error": {"code": "...", "message": "..."}}` (`schemas/error.schema.json`). Codes: `invalid` (400), `unauthorized` (401), `forbidden` (403), `not_found` (404), `conflict` (409), `too_large` (413), `unsupported` (501).

## 10. Rules

These are the protocol's guarantees. The conformance suite tests each one it can observe from outside.

| Rule | Requirement |
| --- | --- |
| R1 Fixed success | The acceptance criteria are fixed when an objective is accepted. `acceptance_digest` (SHA-256 of the canonical JSON of `acceptance`) never changes. No endpoint changes acceptance; a different definition of success is a new objective. |
| R2 Evidence before success | An objective is `verified` only if every acceptance criterion has at least one `pass` evidence record. |
| R3 Unknown is not failure | If an external effect may or may not have happened, the objective enters `outcome_unknown` and the runtime does not retry that effect until the real outcome has been reconciled. |
| R4 Exact approval | An approval decision applies only to the `request_hash` it names. A decision with any other hash is `409`. Approval never raises `authority.max_effect`; an action above it is refused, not offered for approval. |
| R5 Idempotent submission | Resubmitting the same body with the same `client_request_id` returns the same objective. |
| R6 Roles, not providers | Role requirements name skills and constraints, never a provider. If no available capability can fill a required role, the objective is `blocked` with kind `capability`; the runtime does not silently send work to an unauthorized provider. |
| R7 Counterparty-neutral | A runtime does not change behaviour based on which client product calls it, and a client does not depend on which runtime product serves it, beyond what the manifest and capability descriptors declare. |
| R8 Ordered events | Within an objective, `seq` starts at 1 and increases by exactly 1. Events are never rewritten. |
| R9 Real artifacts | An artifact's bytes hash to its `sha256`. |
| R10 Honest profile | A runtime declares `profile` truthfully; `fixture` and `reference` runtimes never claim real external effects. |

## 11. Canonical JSON and hashes

Hashes are `sha256:` followed by 64 lowercase hex digits, computed over canonical JSON: keys sorted, no insignificant whitespace, UTF-8, non-ASCII characters not escaped. In Python, `json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False)`.

## 12. What 0.1 does not cover

Token issuance and identity federation, multi-tenant isolation, artifact upload by clients, partial plan editing by clients, cross-runtime delegation, and a standard mapping to MCP. These are candidates for later versions. An MCP server may expose AIP operations as tools; that mapping is not normative yet.
