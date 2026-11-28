# NetRunner command center — product architecture and acceptance gates

Status: first local Graph Studio implementation; remote session and screen modes are a new implementation track, not present in the existing read-only Arc gateway. Keep the current device certification branch stable.

## Role separation
- NetRunner is the owner's unified mobile interface, graph editor, session inbox and evidence browser.
- Stella is the on-device helper, local tools, memory, graph authoring assistance and optional remote dispatch request interface. Local chat and graph editing remain usable with no network.
- ChatGPT is the external planning/review role, through a supported owner-authorized OpenAI or existing ARC session adapter. Never imply that an API session imports a ChatGPT desktop conversation or consumes a ChatGPT subscription.
- Claude is the execution role, through an authorized Claude Code or supported Anthropic adapter on an explicitly configured ARC host. Do not scrape or silently control arbitrary terminal sessions.
- ARC is the durable orchestration, policy, workspace and execution-event service; no Stella model residency required. ARC owns remote credentials, job execution, approvals, workspace isolation and durable state.

## Modes
1. Local Stella conversation and tools (existing).
2. Graph Studio: create stable starting and end plans, add/edit nested intermediate plans, assign roles, and create directed conditional links including cycles. The end-to-start edge is a reassessment relationship, not automatic infinite execution. Each node records plan text, acceptance criteria, and manually edited state. Local graphs are protected files and cannot themselves dispatch operations.
3. Remote session console: list explicitly registered planner/executor sessions by project and host; select session, read bounded transcript/event stream, send approved instructions and inspect approvals. Show session IDs, role, workspace, connection and execution state. Never expose other account conversations automatically.
4. Screen mode: explicitly authorized Mac/ARC screen sharing via an owner-installed agent and native screen capture permission, read-only selected display/window by default, visible session indicator, pause/revoke on host, encrypted transport and short-lived grants. Distinguish selected terminal transcript feeds from pixel screen capture. No ambient capture, hidden surveillance, automatic forwarding or remote input by default. iOS cannot inspect arbitrary other apps' screens on demand.
5. Unified project inbox: blockers, agent decisions, graph node progress, evidence, approvals and recent events across registered projects. Reconnect and resume without blindly resubmitting work.

## Execution graph semantics
Separate mutable cyclic planning graphs from executable work DAGs and ARC jobs. Start captures reality and constraints; end captures immutable owner-approved acceptance revision, mandatory gates and delivery evidence. Middle plans can be split, nested, replaced and conditionally linked. Each execution attempt has immutable version, worker, dependency snapshot, evidence and idempotency key. Independent evaluator compares evidence against the approved end plan. Success advances; mismatch generates a bounded refinement proposal; unknown stops or investigates; resource/authorization blocker escalates without blocking independent work. End verification stops a finite objective; maintenance requires its own explicit budget. Agents cannot weaken acceptance criteria, grant themselves authority, or silently modify the end revision.

## Proposed ARC contracts (not currently implemented)
Authenticated, versioned capability discovery must identify supported provider and session operations. Session list/open, send approved message, incremental bounded transcript events, job/approval query and resolve, graph revisions and evidence, and screen session negotiation are distinct contracts. Each requires explicit workspace/host scope and stable identity, session revocation, cursor recovery and an idempotency mechanism for side effects. Use existing official provider APIs/SDKs or explicitly registered CLI adapters with supported account authentication; do not assume access to the user's ChatGPT desktop UI or Claude terminals. Credentials stay outside model messages and graph JSON. Never fall back to a different provider or workspace after an authorization failure. No remote connection in offline mode.

## Acceptance
- Graph Studio works with radios off; starting/end anchors are protected, conditional cycles and parent hierarchy roundtrip, invalid edges and corrupted storage fail closed, edits persist explicitly.
- Remote session capability is only advertised when a real authorized adapter is configured; three concurrent sessions can be observed independently, messages go to the exact reviewed target, reconnect resumes from cursor without duplicate send.
- Planner can propose a graph revision, executor can run a bounded approved task, independent evaluation can create a new middle plan, and the owner can see evidence and terminate the job. No silent goal revision.
- Screen sharing exposes only an explicitly selected source, revocation works, no screen data is recorded or passed to any model without a separate owner decision.
- Device acceptance, API/provider interoperability, ARC implementation and privacy/security review are separate from local source verification.

## E13 — application-wide keyboard prohibition

All NetRunner-owned input surfaces, including inherited chat, graph editing, settings, search, terminal, memory, and remote session composers, must use speech and touch, never summon the software keyboard. Selection, explicit paste and touch controls are retained. Spoken corrections and reviewed transcriptions are required; speech recognition must remain local when offline. System-controlled authorization and permission screens are exempt. The local device lane reports a baseline of 40 text inputs in 12 files before the graph feature expansion; re-inventory the combined candidate, including new graph fields, before certification.

Credential policy: never dictate secret tokens, passwords or credentials or send them through model context. Explicit paste-only masked controls are now source implemented for ARC, configured API and MCP bearer credentials. QR import of secrets is not implemented; it must use a dedicated local protected path, never ordinary OCR, chat or knowledge indexing. Public OAuth client IDs and trusted endpoint URLs are not secrets but still need exact review. Preserve existing validation and device-only Keychain storage. No runtime claims until device acceptance.

Terminal mode must distinguish Stella's natural-language assistance from reviewed exact command input to an authorized remote host; stock iOS has no unrestricted local shell. Do not activate any ARC execution expansion while its hold applies.
