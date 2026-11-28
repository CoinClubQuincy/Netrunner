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


## Founder UX correction — 2026-11-28 (supersedes earlier navigation)

Authoritative interactive reference: [netrunner-ux-reference-v2.html](netrunner-ux-reference-v2.html). Earlier ten-workspace-first design is superseded. There are three primary projections of one persistent conversational, planning, execution and evidence state: Stella Chat, Multi-Terminal and Cyberdeck Map. Internet, Devices, Screen View, Infrastructure, direct Shell, Knowledge and Settings are supporting surfaces, not equal primary tabs.

Stella Chat is a simple conversational interface to all authorized capabilities, with contextual widgets inline (status, correspondence, charts, evidence, proposals, approvals). On entry show real local or authorized remote briefing, meaningful question and freshness, even when no material update exists. No empty orb-only home.

Multi-Terminal: shared Stella conversation and project/chat directory at left; 2–4 independent full-height vertically oriented terminal panes side by side, never a grid of project cards. Each displays bounded actual transcript, execution identity, scoped progress/evidence widgets, state and blockers. Each header switches that pane between Terminal and Map without resetting its session, graph, or conversation. Different panes may show different representations simultaneously. Wide/landscape layouts show as many columns as fit; portrait provides horizontal pane paging and persistent shared-chat access; no tiny squeezed text. Native implementation must add resizable/collapsible panes, accessibility, scroll/cursor restoration and secure session integration. Directory selection focuses a project but does not split the shared conversation or silently change authorization.

Cyberdeck Map: same project/session state as terminal, with starting baseline, mutable nested middle plans, immutable approved end criteria, dependencies, explicit conditional feedback and independent verification. Select nodes to inspect plan/acceptance/evidence, use shared Stella voice to propose graph edits, touch to manipulate structure. Show project and cross-project dependencies. Draft changes are not execution.

Human Node: private local deliberation by default. Stella and owner explore, challenge, solidify, compare counterfactual scenarios, test assumptions and refine. Hypothetical analysis never initiates a side effect. External model or source disclosure requires appropriate authorization. Project-separated proposals bind exact actions, scope, target, revision, budget and acceptance gates; approval before eligible dispatch, evidence before claiming success. Changes after approval require fresh authorization when material. No auto-approval from conversation. Preserve one shared dialogue while keeping projects and execution authorities isolated.

Locked screen: technical monospaced quickhack aesthetic with real owner-permitted redacted operational status, pending counts and freshness, biometric authentication. Unlocked: premium minimalist conversational design, black #08090B, surface #111216, elevated #191B20, border #292B31, accent #F34B65, success #80BBA4, warning #D8AC75. No keyboard anywhere in owned UI. One contextual mic and transcript review; secret entry only explicit paste or dedicated secure import. No fabricated status.

HTML is a visual/interaction prototype; all data, speech, approval and authentication are simulated. It is not a native implementation or certification. Device agent should use the v2 reference, not rebuild from the obsolete ten-workspace prototype. Coordinate shared SwiftUI edits with GitHub lane; keep current installed build and ARC hold intact.
