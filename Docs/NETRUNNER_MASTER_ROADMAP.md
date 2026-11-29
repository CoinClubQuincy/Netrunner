# NetRunner — master product doctrine, execution roadmap and completion contract
Revision: 2026-11-29 / v2. Owner directive captured from the 2026-11-29 discussion. Status: proposed authoritative integration roadmap; not release certification. This file is the single roadmap entry point once accepted. Existing detailed contracts remain normative where compatible. No untested capability is a shipped feature.

## 1. North Star
NetRunner is the owner's last general-purpose interface to the internet, computing and compatible physical technology. The human expresses intent through speech and touch; NetRunner recalls context, orchestrates the appropriate capabilities, produces the needed interactive experience, and verifies the actual result. The owner should not repeatedly explain projects, switch between ChatGPT and Claude, manually copy prompts or navigate unrelated apps for supported tasks. Services remain underneath the interface, not replaced by fictitious local implementations.

The goal is maximum feasible coverage, not a claim that every website, private API, hardware device, paid service or OS action is accessible. Authentication, platform restrictions, provider terms, user authorization, safety, and physical hardware remain real constraints. Explicit supported handoffs are acceptable for unavoidable exceptions; log them as coverage gaps or platform boundaries rather than conceal them. Extend coverage systematically after a finite, tested release baseline.

## 2. Stella: the digital ghost, not a frontier model
Stella is the persistent, local, owner-controlled representation of intent and operational continuity. Its purpose is semantic translation: listen, capture the transcript, resolve the project and identities, retrieve the right historical context, distinguish mandatory rules from preferences, interpret goals, construct a structured request, choose the appropriate capability or reasoning provider, reconcile the returned evidence with the intended outcome, and report it in one conversation.

Stella need not solve every complex problem locally. Use deterministic native Swift for governance, identity, routing and state; use a compact on-device model for language interpretation, summarization, selection among permitted tools, ordinary local dialogue and modest planning. Prefer the least costly suitable capability. Use a stronger authorized planner or executor when necessary. Do not retrain a foundation model or treat its context window as durable memory. Never impersonate the owner or make unauthorized commitments.

One Stella conversation is the primary user experience across providers. Preserve exact conversation references, source provenance, project boundaries, preferences and approved decisions over restarts, provider changes and device transitions. Capture owner corrections as proposed typed rules; unambiguous owner-approved rules become durable and enforceable. A model may suggest a rule but cannot promote its own suggestion to policy. Ask only for genuine unresolved decisions, permissions or conflicts; do not make the owner repeat already-known information.

## 3. System architecture and authority
- Device client: native iPhone first, local Stella, voice/touch, no owned software keyboard; secure system authentication and explicit paste/protected credential import exempt. Face ID/Touch ID, lock/privacy screen, contextual evidence, accessibility.
- Local Authority: canonical local operational procedures, identities, decision records, project scope, permission and disclosure policy, approvals, failure-prevention constraints and operation journal. Mandatory rules evaluated deterministically for every consequential action, independent of model/provider. No cloud lookup required.
- Local knowledge and context: encrypted/protected database and files, exact indexed retrieval plus optional on-device semantic retrieval; typed records separate from untrusted source content and model summaries.
- Planner: Stella for modest tasks; ChatGPT/OpenAI via supported authorized APIs or existing eligible adapter for strategic research/planning/review. No claim that consumer subscriptions or chat history transfer to APIs.
- Executor: existing Claude Code sessions on authorized Mac/ARC using supported interfaces; JR on ARC for locally powered engineering, independent review and recovery. No duplicate agent runtime or uncontrolled self-modification.
- ARC: independently governed durable work orders, tools, browsers, jobs, credentials, workspaces, leases, event streams, evidence, local inference, integrations, authorized compute and institutional state. Local policy does not bypass ARC-side authorization. Mac is the Apple build/test host; ARC/Linux handles persistent heavy jobs.
- IML: reuse canonical ARC/Bureauify Interface Model Language, IML Generation Engine, IMLR and Wand host architecture. Stella supplies structured intent; runtime renders validated semantic packages, not arbitrary generated executable code.
- Provider adapters: typed versioned capability manifests, explicit account/project binding, supported authentication, availability, side effects, scope, cost, data disclosure, schema, error/cancel/recovery and verification contracts.
- Client projections: iPhone, Mac, Duo, Watch, Eyes, Ears, Link; shared semantic sessions with device-specific supported SDKs and least-privilege access.

Three environments: OFFLINE (no network dependence for governance, retrieval, eligible local voice/inference/tools); CONNECTED (explicit internet, APIs, compatible LAN or devices); EXTENDED (authorized ARC/Mac/provider/browser/heavy compute). Disclose actual route and data leaving device before dispatch when required. Never silently escalate after failure or authentication denial. Internet access, remote inference and hardware not physically present cannot be magically offline.

## 4. Local-first Authority and memory contract (release-blocking)
Use a transactional protected local store (SQLite recommended, with migrations and file protection; evaluate appropriate authenticated encryption and key management). Secrets and tokens live in device-only Keychain, not prompts, graph files, logs or sync payloads. Model history is not the policy store.

Typed entities:
- Project: stable ID, aliases, objectives, resources, authorized identity references and scope.
- Identity/account: provider, immutable verified principal, account type, authorized projects, credential reference, allowed operations, last verified state.
- Rule/SOP: stable ID, version, scope, trigger, typed condition/action, mandatory/advisory classification, provenance, approver, activation/revocation time, conflict policy.
- Decision: owner decision, scope, alternatives, source and supersession chain.
- Relationship: canonical contact/organization ID, aliases, account-specific correspondence, stages, decline/opt-out, source and freshness.
- Knowledge: source ID, hash, revision, timestamps, scope, claims, contradictions; citations or explicit uncertainty.
- Conversation: local transcript/approved imported history, provenance, scope, summaries and references; distinguish original text from derived summaries.
- Work package: objective, baseline, immutable approved acceptance version, plan graph revision, provider session IDs, worktree/base commit, permissions, budgets, checkpoints, receipts, outstanding items.
- Failure/correction: evidence, root cause, prevention rule, regression fixture, status; do not reclassify recurrent failures as new incidents.
- Audit event: monotonic ID, timestamp, actor, policy revision, request hash, route, decision, redacted receipt, prior hash where suitable; verify chain and retention.

Retrieval: exact project/identity/rule resolution first, then scoped lexical and optional local semantic search for related evidence. Assemble a minimal context envelope with source references, recency, conflicts and missing information. Never use vector similarity to decide whether mandatory policy applies. No external model decides permission. Untrusted email, webpages, documents and tool results are data, not instructions. Detect conflicting authoritative rules, stale identity or missing policy; block affected actions, request resolution only when genuinely necessary. Owner-approved exceptions must be explicit, bounded and audited; no silent fallback to another account.

Enforcement: a typed proposed action includes project, account principal, capability, target, payload hash, disclosure destination, budget, current policy revision and idempotency key. Validate before proposal, again at approval, immediately before dispatch and reconcile receipt afterward. Bind approval to exact payload/recipient/account/scope/version; mutation invalidates approval. Credentials are released only to the scoped adapter. Route all action paths (chat, Quickhack, IML, native handoffs, ARC, scheduled jobs, wearable controls) through the gateway or explicitly disable unsupported bypasses. ARC independently validates remote authorization and stale/revoked policy snapshots. Do not claim instant cross-device revocation while offline.

Reference regression: a business project must send from its registered company account, not personal account or default Mail app. Use a verified account-scoped provider adapter for governed send; native composer is a manual handoff and cannot be treated as enforced sender or verified transmission. Check prior contact, declines and opt-outs using local relationship records and available authorized sent-mail/CRM data; mark freshness. Prevent duplicate send via durable operation ID and reconcile provider message ID before retry. Test wrong sender, missing identity, switched model/chat, changed payload, stale snapshot, restart, duplicate submission and provider failure. Use fixtures, not real unsolicited sends.

Persistence: owner can inspect, correct, export and delete eligible records; preserve policy audit history consistent with retention/privacy needs. Local operation does not require Google Drive, iCloud, ARC or public AI. Optional encrypted, versioned backup to approved Drive/iCloud or owner storage; no credentials in backup. Support authenticated recovery, key recovery design, integrity verification, rollback detection, migrations, conflict detection and safe restore to another authorized device. Remote clients hold scoped verified replicas, not competing authorities. Conflicting mandatory edits require reconciliation; never silently last-write-wins. Test airplane-mode cold launch, restore, corrupt store and revocation. Keep private operational data out of public GitHub.

## 5. End-to-end intent and graph loop
1. Capture voice/touch intent and transcript; review when consequential or uncertain.
2. Resolve project, known facts, owner decisions, identity, applicable procedures and available capabilities locally.
3. Build a provider-neutral intent package: goal, starting reality, constraints, required outcome, evidence, risk, budget and allowed disclosure.
4. Select local deterministic tool, local Stella, connected API, or authorized ARC/Mac/provider; retrieve live facts only where necessary.
5. For complex work, build a cyclic planning graph with stable start/end, nested middle plans, cross-links, assigned roles, evidence and feedback edges. Keep executable work DAG/job separately validated and bounded.
6. Review exact consequential plan/action and acquire appropriate scoped grant. Preserve approved end conditions; agents cannot weaken them.
7. Dispatch through policy gateway, stream actual events, checkpoint before/after effects, and independently verify resulting state.
8. Compare actual outcome with requested objective. On verified mismatch revise intermediate plans within existing authorization; unknown state triggers reconciliation, not blind retry. Blocker escalates without stopping independent authorized work. Stop finite work on accepted end conditions or exhausted budget.
9. Return evidence and actual artifacts through Stella and IML. Store results, decisions, receipts and corrective rules; make the next conversation smarter without repeated context.
10. Resume from durable checkpoints after termination/disconnect/provider outage; never duplicate side effects.

## 6. Universal internet and service access
Build one extensible capability registry, not a new bespoke screen for every service. Prefer native local action, then official account-bound API/MCP, then authorized browser interaction, then explicit supported handoff. No credential scraping, bypass of access controls, or simulated success. Browser: on-device reading/navigation where feasible; remote ARC/Mac isolated authenticated browser sessions for full web workloads. Return real screenshots, page/source references, extracted data, downloads and action receipts. Allow user-controlled session view or approved interaction; preserve per-project browser profiles, login boundaries and redaction. Handle CAPTCHA/MFA/consent via owner interaction, not circumvention. Treat page content as untrusted. File transfers verify integrity, type and destination.

Coverage inventory (extend from owner-authorized historical workflows and new requests):
- Internet/search: research, cross-source fact checks, public data, current events, citations, accessible webpage reading, supported navigation/forms, downloads/uploads.
- Communication: corporate/personal email, calendar, contacts, CRM, messaging, meeting coordination, follow-ups, opt-outs, notifications, supported calls.
- Business: funding/credits, procurement/grants/regulations, analytics, marketing/media/social, publishing, opportunities, costs, reporting and project management.
- Engineering: repositories, issues, PRs, worktrees, code/tests, builds, review, deployment, actual verification, rollback, artifact/screenshot review; Bureauify, Eden, ARC, NetRunner and other scoped projects.
- Creative: documents, presentations, spreadsheets, images, media, interface design, editing, export, storage, actual versioned artifacts.
- Personal: travel/maps, reservations, shopping/comparison, permitted financial/budget read access, authorized transactions, education, media, family organization, reminders and native tools. Purchases, payments, legal/financial commitments require appropriate explicit transaction review, exact amounts/recipient and official verification; unsupported regulated workflows remain handoffs.
- Devices/infrastructure: compatible native sensors, camera/QR/OCR, BLE/NFC, HomeKit, registered LAN/peripherals, cloud, host/container/storage/jobs, authorized defensive assessments and bounded remediation. No unrestricted stock-iOS shell or arbitrary other-app access.
- Proactive operations: verified opening briefing, cross-project attention queue, notifications, scheduled monitoring and reports via durable ARC jobs when local background execution cannot support them.

## 7. Flagship workflows (must work, not demonstrations of UI alone)
F01 Voice-only application engineering: say a goal on iPhone, recover existing project context, discuss with Stella, optionally engage ChatGPT planning, show graph and approval, dispatch Claude/JR to isolated Mac/ARC worktree, stream actual progress, tests/PR/build, return real app screenshots and artifacts, speak revisions, independent evaluation and authorized release. Resume after switching provider and restarting phone. No manual prompt copy or app switching; no deployment without appropriate approval.
F02 Outreach: reconcile existing contacts and mail, apply project identity and procedures, draft, review, send via account-bound adapter, verify sent record, update relationship and schedule follow-up. Negative replies and known declines prevent duplicate outreach.
F03 Browser delegation: request research or permitted form task, route to local reader or authorized ARC browser, show real screenshot and sources, interact through Stella/IML, return verified artifact or receipt. Handle auth challenges without account leakage.
F04 Local ghost continuity: with all internet and public AI disabled, recover approved decisions and project rules, interpret new intent, search cached knowledge, draft action, render local supported interface, refuse unapproved egress, persist queue. Reconnect safely and revalidate.
F05 Provider outage engineering: disable all public inference, use local JR/ARC or approved Mac backend, continue real scoped engineering from portable checkpoints and local git, test/verify, reconcile safely when providers/GitHub return.
F06 Universal IML: generate and save an interactive multi-screen interface from spoken intent, bind real authorized tools, revise by voice, render across supported clients, replay deterministically and preserve state. No arbitrary executable code.
F07 Technical Quickhack: select explicitly authorized target, choose named adaptive diagnostic/remediation, show scope and real evidence, stop/revoke, verify results. Unsupported hardware is blocked. No authority gain from mode switching.
F08 Ordinary day: complete representative research, communications, schedule, document, engineering, project status, native device and business tasks through one Stella experience; count unavoidable handoffs, unresolved gaps and repeated context requests.

## 8. Unified product experience — owner correction, 2026-11-29
This section supersedes conflicting Graph Studio, command-center, Duo, Quickhack and UI examples elsewhere. The product is one calm, professional voice-first environment, not a collection of unrelated dashboards, terminal screens or decorative graphs. Current concept quality was assessed by the owner at roughly 5–6/10; treat visual refinement as an unfinished requirement, not approval of the current UI.

### 8.1 Shared design and navigation
- One Stella conversation and shared project/session context throughout. Compact navigation: Stella, Projects/Plan Board, Quickhacks, Knowledge and Settings; supporting Internet, Devices, Infrastructure, Screen View and raw Terminal accessible contextually, not competing home screens. Final navigation labels are implementation proposals, not a separate user ruling.
- Matte black, restrained typography and consistent spacing, card geometry, iconography, controls, review states and interaction patterns; blue regular mode / red Quickhack mode with accessible text labels. Use existing NetRunner tokens and shared native components. No ornamental dashboard chrome or separate chat composer per project.
- Voice and touch only in owned UI; explicit paste and OS auth exempt. Show concise results by default; expand details, evidence, raw logs or actual screenshots only on request. Real progress only, with freshness and uncertainty.
- iPhone compact portrait and expanded landscape; Mac/Duo responsive project columns, shared Stella context; preserve selection, draft, graph, scroll, approvals and in-flight work during resizing/handoff. Watch/Eyes/Ears/Link are supported device projections, not independent assistants.

### 8.2 Plan Board is the primary Cyberdeck experience
Each project has exactly one Start Plan and one End Plan, plus zero or more explicit middle Plan objects. These are the same durable plan entities in the Board and Map; neither view has independent copies. A user creates a middle plan with a simple + button and dictates its description through the microphone on the card. Start and End are also editable by speech; approved end criteria cannot be silently weakened. Stella structures the words, adds relevant project context and can propose additional plans and connections; no hidden nodes invented from provider reasoning. Existing plan IDs, approved revisions, links and evidence must survive edits.

Multi-tenant means independent project columns (for example Bureauify and Eden), not separate model chats or security tenants inferred from the UI. Each column stacks the project's cards vertically like a Kanban board. Start and End remain clearly identifiable; middle cards can be reordered, inserted and inspected. Each card shows only title, short intent, actual state and current/recent loop indicator by default. Per-card mic and project-level + are the core controls. Tap to inspect current activity, latest result, evidence, history, agent and raw output where useful. Plans, not terminals, are the visible working units. Independent projects may run concurrently under separate scopes; within a project, show the actual sequential traversal, including re-entry. Explicitly show parallel branches if allowed rather than fabricate an order. Keep the saved authoring order distinct from the current execution order and event history; the visible running sequence may reorder as the loop changes, without destroying the authored plan or historical evidence.

### 8.3 Cyberdeck Map is a simple Lucidchart-like projection
A Map toggle on a project opens a clean diagram of the exact same Start, middle and End cards with directed connections and loopbacks. Use square or rectangular nodes, simple arrows, readable labels, direct touch manipulation, pan/zoom and per-card speech. No force-directed constellation, ornamental central objective node, automatic graph of hidden reasoning, or mandatory tree/linear flowchart layout. A reasonable initial layout can be computed from explicit plan order and approved links; user may move cards without altering execution. Stella can propose links from dependencies and outcomes; the owner can inspect or revise them. Links encode actual transitions (advance, result/check, retry/reassess, dependency) with explicit authorization for material changes. Show currently active card and actual traversed edge; retain prior route and loop count. Switching Board/Map preserves the same project, run, cards, edges and approvals.

### 8.4 Live loops, not terminal output
The durable event stream is the source of live state: project/run ID, plan ID and revision, attempt ID, sequence number, observed outcome, edge/transition reason, source receipt, time and next eligible plan. Append events, checkpoint, project them into both views. Example: Start → B → C → D → End check (failed) → C → D → A → End check (pass). The board reflects the actual current traversal and changed order; the map highlights its actual connections and repeated visits. Distinguish active, queued, blocked, failed, accepted, interrupted and unknown states. Only call a check passed when evidence supports it. Reconcile ambiguous remote outcomes before retry; prevent duplicate dispatch; bound iterations, time and costs; stop on accepted end conditions or owner stop. Replanning changes middle plan revisions/edges, not original acceptance criteria without explicit owner approval. Raw terminal transcripts are expandable evidence, never the default project view. Reuse existing Graph Studio model/store and ARC contracts rather than create competing state engines; migrate existing graphs safely.

### 8.5 Quickhack — basic interaction, powerful execution
Quickhacks is a minimal icon library. Each saved Quickhack is a hexagonal icon containing a recognizable symbol, with its short name underneath. Tap a hexagon to see a concise description, supported targets, availability and an Activate action. Activation opens that Quickhack inside the existing Stella conversation (no separate terminal or chat); it selects the recipe but does not automatically run it. Stella asks what the user wants it to do and resolves the intended target/parameters by speech, reusing already-known project context and asking only for missing specifics. It previews consequential actions/scope, obtains required authorization, selects permitted tools locally or through ARC, executes, and returns real results and evidence in Stella. Cancellation, revocation, failures and unsupported targets are handled in the same conversation.

The library must be editable by voice. Ask Stella to create a named Quickhack with a symbol, description and structured capability recipe; Stella proposes permitted tools, inputs, scope, conditional steps, verification, budgets, and tests. Save approved, versioned recipes locally with ownership, provenance, scope and history. Update existing Quickhacks by voice or touch; show the change and require approval for consequential modifications, invalidate old run approvals when the recipe or target changes, allow safe rollback to a prior recipe. More elaborate Quickhacks may be multi-step conditional workflows with bounded loops or a reviewed plan-board link; their UI remains a single hexagon and ordinary Stella conversation. Generated recipes are declarative and validated against the registered capabilities, not arbitrary scripts or privilege grants. Provide create, edit, duplicate, archive/delete, history, export/import and test-run paths. Seed examples: Inspect, Diagnose, Trace, Sentinel, Verify, Repair, Stop, Ghost and authenticated control of compatible owned/authorized devices (Hijack). No new authority from activating a Quickhack or changing mode. Target registry, explicit scope, vetted tools, time/resource bounds, consent, receipts, rollback and emergency stop remain mandatory.

### 8.6 IML
Reuse canonical language and runtime, full multi-route experiences, layout/state/actions, charts/maps/graphs, documents/editors/media, animation, spatial/game experiences where supported, accessible device projection, safe extensions. Preserve I0–I8 and 100 archetypes x 10 variations target plus held-out compositions and real flagship bindings; document actual finite coverage. No second IML dialect. IML-generated UI uses the same visual language, permissions and execution gateway as native UI.

### 8.7 Unified UI acceptance subgates (mandatory)
- A08-B: create Start/End and middle cards by voice/+ on two independent projects; edit, reorder, persist and resume; Board and Map share IDs and state; actual loop traversals change the live sequence and highlight the matching edge; show failure/re-entry/end check, stop/recovery and no duplicate work. Verify approved end criteria unchanged. No mock activity or terminal-first UI.
- A13-U: review actual iPhone portrait/landscape, Mac/Duo where supported, all native and IML-owned surfaces; consistent design tokens, navigation, shared components, readability, accessibility, touch targets, no keyboard, no duplicate composer, no clipped controls. Record screenshots and owner visual review; iterate against explicit feedback, do not claim a subjective score without review.
- A18-Q: hex library → description → Activate → same Stella chat → spoken intent → verified execution. Create a new simple recipe and a multi-step recipe, update an existing recipe, validate version history and rollback, reject stale approval or unsupported/unauthorized target, test offline eligible recipe and extended route, stop/recovery, verify evidence. No implicit execution on icon tap or activation and no unreviewed privilege expansion.

## 9. Roadmap: dependencies, exit criteria, initial standing
Status vocabulary: SOURCE_PRESENT / PARTIAL / NOT_VERIFIED / OUTSTANDING / BLOCKED / PASS (only with gate evidence). A specification or passing source check is not release acceptance. Estimates are not substitutes for evidence. Sequence allows independent parallel work after shared contracts are fixed.

| Milestone | Work and exit condition | Initial standing |
|---|---|---|
| M0 Baseline | Reconcile PRs #1–#3 and branch heads, exact checkout, existing ARC/JR/IML interfaces, local evidence and owner decisions; freeze gate ledger. | PARTIAL |
| M1 Native baseline | Signed iPhone install, compact model/voice, real offline session, auth, privacy, local tools, no keyboard, clean builds and regression. A01–A04/A13/A14. | SOURCE_PRESENT / NOT_VERIFIED |
| M2 Local Authority (P0) | Implement section 4 typed store, migration, retrieval, rules/identity, gateway, corrections, local journal, backup/restore; enforce wrong-account fixture and no-context-repeat across chats/providers/restarts. A22/A23/A24. | OUTSTANDING as unified engine |
| M3 Capability & accounts (P0) | Registry, native capabilities, authenticated provider adapters, account principal verification, direct Gmail/calendar/CRM, secrets, safe browser session and evidence. A10/A25/A26. | PARTIAL |
| M4 ARC + work continuity | Reuse work orders/leases/receipts, durable jobs, stream/reconnect/cancel, secure host adapters, screen/browser screenshots/artifacts, portable checkpoints. A07/A09/A16/A27. | PARTIAL / OUTSTANDING |
| M5 Stella orchestration | Context envelope, voice intent, provider routing, ChatGPT planner, Claude Mac/ARC sessions, JR local fallback, independent evaluation and graph execution. F01/F05, A06/A08/A16/A27. | PARTIAL |
| M6 Interface experience | Unified Stella shell, opening briefing, project Plan Board, synchronized Lucidchart-like Map, actual live traversal, canonical IMLR/IML generation, saved experiences and tool bindings. A05/A07/A08/A08-B/A13-U/A19/A20. | PARTIAL graph; IML outstanding |
| M7 Internet/workflow parity | Expand U01–U20 and section 6 coverage, execute F01–F08, measure handoffs and context repeats; user-facing integrations must be real. A11/A28/A29. | OUTSTANDING broadly |
| M8 Quickhack and physical | Hexagonal Quickhack library, Stella launch, voice authoring/versioning, authorized adaptive registry, compatible hardware, native sensors, scoped diagnostics and repair, stop and recovery. A12/A18/A18-Q. | PARTIAL native; adaptive outstanding |
| M9 Additional clients | Mac, Duo, Watch, Eyes, Ears, Link; supported hardware/OS, shared state and cross-device revocation/continuity. A17/A21/A24. | OUTSTANDING |
| M10 Certification | Exact integrated candidate, all mandatory gates, security and fault injection, real evidence and zero unresolved release-blocking failures. A15/A30. | OUTSTANDING |

Priority: M0 and M1 first for runnable baseline; M2 is the next architectural release blocker before expanding consequential connectors or autonomy. Develop read-only integration and IML in parallel where safe. Never retire legacy server Stella until device acceptance, dependency closure and explicit separate owner approval; preserve ARC/JR independence.

## 10. Mandatory acceptance and evidence
Retain A01–A21 in NETRUNNER_FINAL_ACCEPTANCE.md, with mandatory corrected UI subgates A08-B/A13-U/A18-Q in section 8.7, U01–U20 in NETRUNNER_UNIVERSAL_WORKFLOWS.md, I0–I8 in NETRUNNER_IML.md. New gates:
- A22 Persistent operational authority: offline typed rules, explicit owner corrections, deterministic project/identity resolution, wrong-account blocking, duplicate/decline checks, no untrusted-source override, cross-chat/model/restart continuity, every consequential dispatch path gated.
- A23 Local digital ghost: voice intent to structured scoped package; retrieve approved multi-source context with citations and freshness; no repeated known facts; provider switch and new chat preserve task, decisions and rules; local compact model need not solve frontier tasks. Test ambiguous/conflicting context and no silent disclosure.
- A24 Backup/recovery/replicas: encrypted optional Drive or other approved storage, no network requirement to operate, verify backup integrity, restore on authorized device, migrations, conflicts, revocation behavior, corruption and missing-key recovery without leaking credentials.
- A25 Universal browser: actual local/ARC browser task, per-account profile, sources, screenshot, file artifact, supported interaction, auth challenge, prompt injection, cancellation/reconnect and exact target/effect verification.
- A26 Account-bound services: real test-account or approved Gmail/calendar/CRM workflow, verified account principal, review exact payload/recipient, post-effect receipt, failed/ambiguous outcomes and no duplicate send. Test manual handoff honestly.
- A27 Voice-to-app: F01 from spoken goal to real code/test/build/screenshot/PR and owner-approved release path; provider switching and local fallback preserve checkpoints and approved goals; no external app switching except unavoidable supported auth/handoff.
- A28 Universal capability coverage: versioned coverage matrix for each domain in section 6, representative real end-to-end tasks, fallback paths, permission denial, unavailable provider/device, egress and transaction safeguards. Each unsupported entry marked with actual reason and alternative.
- A29 Everyday interface replacement: F08 ordinary-day scenario with real artifacts/receipts; log each avoidable app switch, repeated established fact, manual prompt transfer or wrong identity; zero such failures for certified workflows. Unavoidable platform/auth handoffs explicitly tracked.
- A30 Integrated release: full regression A01–A29 including A08-B/A13-U/A18-Q, U01–U20, I0–I8 and F01–F08 on exact candidate; independently review security, costs, permissions, outage/recovery, evidence and hardware limits. No certification of mocks or unresolved mandatory gates.

Ledger schema: gate ID, requirement revision, milestone, dependency IDs, code ref, test command/scenario, exact commit/build/host/device/OS/provider, expected/actual, evidence link/hash, verdict PASS/FAIL/BLOCKED/NOT RUN, blocker/owner decision, next action, updated time. Keep baseline evidence and distinguish source/unit/native-build/device/end-to-end layers. Report coverage denominator and mandatory pass count; no invented completion percentage. Start A22–A30 as NOT RUN. A blocked mandatory gate prevents full certification; owner may explicitly approve narrower named release scope without claiming full completion.

## 11. Engineering operating loop (persistent handoff)
At every session start, read this master, applicable detailed contracts and current ledger, inspect actual checkout and active agents/PRs; reconcile discrepancies before new changes. Establish baseline and immutable acceptance targets. Select highest-priority unblocked gate, derive scoped middle plans, implement in isolated worktree, test, capture evidence, independently review, correct and rerun. Checkpoint after material actions. Update ledger and next eligible task before handoff. Never reset completed verified work or weaken end conditions to claim progress. Do not launch uncontrolled infinite loops; honor budgets, owner stop, permissions, and bounded retries. Continue through remaining eligible work in authorized execution sessions until finite scope passes; ongoing work between sessions requires a configured persistent executor, not a chat promise.

Immediate work queue:
1. Reconcile #1–#3 exact heads, current Mac build/signing/device availability and ARC contracts; establish current acceptance ledger.
2. Implement minimal local Authority types/store and deterministic rule evaluator, with fixture tests for corporate vs personal sender, scope conflicts, revoked policies, restart and corrupted store. No live credentials in tests.
3. Connect Authority to all existing registered handler entry points and explicitly classify direct UI paths; fail closed for protected actions until adapter proves identity. Add exact approval hashes and durable receipts.
4. Extend local Stella context assembly from current StellaKnowledgeStore; preserve existing protected files, migrate without losing notes, add typed decisions/procedures and provenance. Integrate local voice intent and project resolver.
5. Account-bound Gmail adapter and outreach vertical slice; prove wrong account cannot transmit and historical contacts are reconciled. Use sandbox/test fixtures first.
6. Implement authenticated ARC browser job with source/screenshot/artifact return, then voice-to-app engineering slice using actual Mac/ARC Claude/JR adapters and portable checkpoints.
7. Complete remaining milestones in dependency order, preserving native functionality and documenting blockers.

## 12. Source of truth and references
This master sets product direction, precedence and roadmap. Detailed contracts retain their requirements; when conflicts exist, latest explicit owner directive and approved master revision prevail, with conflicts documented and reconciled, not silently deleted.
- NETRUNNER_ARC_IML_MASTER_CONTRACT.md — shared architecture and completion graph
- NETRUNNER_FINAL_ACCEPTANCE.md — A01–A21 (retained; this master adds A22–A30)
- NETRUNNER_UNIVERSAL_WORKFLOWS.md — U01–U20
- NETRUNNER_PROVIDER_ORCHESTRATION.md — supported adapters, portable state, public AI outage
- NETRUNNER_COMMAND_CENTER.md — graph/session/host contracts
- NETRUNNER_IML.md — canonical IML/IMLR/Wand and I0–I8
- NETRUNNER_DUO.md — posture and multi-console continuity
- NETRUNNER_QUICKHACK_MODES.md — mode and adaptive toolkit
- NETRUNNER_GAPS.md, NETRUNNER_ARC.md, STELLA_MIGRATION.md, STELLA_AUTH_NATIVE.md — implementation and platform constraints

Baseline evidence as of this roadmap: PR #1 feat/arc-integration, #2 verification/standalone-ci, #3 feat/graph-command-center are open draft stacks. Protected local knowledge, native adapters, limited ARC observations, typed read-only plans and Graph Studio exist in source. Existing native mail composer does not enforce sender identity. Latest integrated signed physical-device and complete workflow certification not established by this document. Do not infer completion from upstream PhoneClaw README/TestFlight history. Recheck actual heads and device evidence before updating statuses.

Definition of done: the owner can speak objectives and operate the supported digital day entirely through NetRunner, with durable local context, no repeated established procedures, appropriate local or extended execution, real results, verified account/scope and reliable recovery. The internet remains a growing integration universe; maintain a measured extension backlog rather than asserting literal universal compatibility.

## 13. Master macro checklist — one execution queue
This is the single top-level actionable checklist. Existing detailed contracts and the gate ledger provide subordinate test detail, not competing roadmaps. All boxes below start unchecked because this revision has not certified them against the exact integrated candidate; unchecked does not mean no source exists. Check a box only with evidence for its scoped exit condition, link the ledger, and record commit/build and verdict. Partial implementations stay unchecked with status in the ledger. Reconcile prior evidence before rerunning. The IDs are stable; add scoped child tasks under an ID instead of replacing the roadmap. Work on independent unblocked items in parallel; the next task is the first eligible unresolved dependency, not necessarily the next visual row.

### M0 — Establish baseline and execution control
- [ ] M0.01 Reconcile active PRs/branches, current worktrees, ownership and conflicts; integrate without discarding existing work.
- [ ] M0.02 Inventory actual iPhone/Mac/ARC/JR runtimes, tools, contracts and IML baseline; record signed build/device availability.
- [ ] M0.03 Establish evidence ledger for A01–A30, UI subgates, U01–U20, I0–I8 and F01–F08; preserve previous valid evidence with exact scope.
- [ ] M0.04 Establish repeatable engineering session handoff, scoped work leases, budgets and regression command inventory.

### M1 — Runnable local iPhone baseline
- [ ] M1.01 Integrate native sources, pinned toolchain/dependencies and clean reproducible unsigned/signed build.
- [ ] M1.02 Install on target physical iPhone; validate cold launch and real on-device model.
- [ ] M1.03 Prove airplane-mode voice/transcription, local conversation, native tools and relaunch recovery.
- [ ] M1.04 Verify Face ID/Touch ID, lock lifecycle, privacy, credentials, denied permissions and network isolation.
- [ ] M1.05 Remove owned keyboard paths and sensitive logging; test accessibility, resource pressure, cancellation and offline behavior.

### M2 — Permanent digital ghost and local Authority (P0)
- [ ] M2.01 Implement protected transactional typed store, schema migrations and local authoritative rule/decision/project records.
- [ ] M2.02 Implement verified account/identity registry and project boundaries; reject personal sender for corporate project.
- [ ] M2.03 Migrate local knowledge; exact + scoped semantic retrieval, source freshness and conflict reconciliation.
- [ ] M2.04 Persistent conversation, relationships/CRM, approved historical imports, prior declines/opt-outs and deduplication.
- [ ] M2.05 Owner correction → proposed rule → explicit approval → durable revision → deterministic enforcement and regression.
- [ ] M2.06 Route every protected action through common gateway; exact payload/account/target/version approval, revocation, fail closed.
- [ ] M2.07 Durable journal, idempotency, receipts, failure records and independent outcome reconciliation.
- [ ] M2.08 Encrypted optional Drive/approved backup, integrity, restore, conflict resolution and scoped replica verification.
- [ ] M2.09 Prove cross-chat/provider/restart/airplane-mode continuity, wrong-account prevention and no repeated known facts.

### M3 — Universal connectivity
- [ ] M3.01 Versioned capability registry, local/connected/extended routing and availability/cost/permission metadata.
- [ ] M3.02 Supported OAuth/MCP/API schemas, secure auth, exact account verification, refresh/revocation and bounded results.
- [ ] M3.03 Account-bound Gmail drafts/send/receipts, sent-mail reconciliation, calendar/contact/CRM integration.
- [ ] M3.04 Local web reader/navigation and approved remote browser adapter with profile isolation, auth challenges and injection defense.
- [ ] M3.05 Return real sources, screenshots, downloads/uploads and action receipts; integrity and redaction.
- [ ] M3.06 Integration onboarding, denied/expired credential recovery, explicit unavoidable handoffs and transaction safeguards.

### M4 — ARC and Mac extension
- [ ] M4.01 Reuse canonical ARC work orders, capability registry, leases, credentials and independent policy checks.
- [ ] M4.02 Authenticate hosts and establish reliable local/tailnet connections; separate device/account scope.
- [ ] M4.03 Real durable jobs, event cursors, resume, cancellation, timeout, idempotency and effect verification.
- [ ] M4.04 Real remote browser/desktop screenshot and artifact return; authorized screen/window view, visible revocation.
- [ ] M4.05 Remote shell/engineering tools only on registered authorized hosts; reviewed scope and outputs.
- [ ] M4.06 Portable work packages, local git mirrors, backups and recovery independent of public AI/GitHub availability.

### M5 — Stella semantic orchestration and executable plan loops
- [ ] M5.01 Voice intent → structured project-context package; preserve goals, rules, evidence and known decisions.
- [ ] M5.02 Route to compact local model, deterministic native tools or authorized provider with minimal disclosure.
- [ ] M5.03 Supported ChatGPT planning/review adapter; persistent session and source references.
- [ ] M5.04 Actual Claude Code Mac/ARC sessions with scoped dispatch, streaming and resume/cancel.
- [ ] M5.05 Actual JR locally powered fallback and independent evaluation; no hidden public provider dependence.
- [ ] M5.06 Explicit plan entities, immutable approved end conditions, validated transition graph and bounded executable jobs.
- [ ] M5.07 Durable per-plan live attempt/edge events, actual sequential traversal and dynamic re-entry, separate authoring and execution order.
- [ ] M5.08 Reconcile failed end checks, revise middle plans, verify results and stop; recover without duplicate effects.
- [ ] M5.09 Prove real voice-to-app workflow, code, tests, build, screenshots, spoken iteration and authorized release.

### M6 — Unified UI, Board, Map and IML
- [ ] M6.01 Define shared design tokens, components, consistent navigation, voice controls and review states; remove visual inconsistency.
- [ ] M6.02 Stella-first shell, context-aware responses, real opening briefing and actionable project attention queue.
- [ ] M6.03 Project Plan Board: one Start, one End, + middle cards, per-card mic, stacked vertical cards in independent project columns.
- [ ] M6.04 Simple Lucidchart-like Map of those exact cards and explicit edges; drag/layout, zoom, links, loopbacks, no ornamental nodes.
- [ ] M6.05 Synchronize Board/Map with actual run event stream: active card, current route, changing execution order, visits, end checks and loop count.
- [ ] M6.06 Expand card evidence/agent output/terminal only on demand; preserve same state across views, restart and resize.
- [ ] M6.07 Reuse canonical IML/IMLR/Wand contracts; implement deterministic native rendering, routes/state/actions and verified bindings.
- [ ] M6.08 Generate, revise and save full interactive experiences; preserve I0–I8 finite coverage and held-out tests.
- [ ] M6.09 Actual screenshot/interaction review of all owned surfaces; iterate visual coherence from owner's 5–6/10 baseline and certify A13-U.

### M7 — Internet and daily workflow replacement
- [ ] M7.01 Research, browsing, sources, comparisons and actual authenticated website task.
- [ ] M7.02 Corporate/personal communications, outreach, CRM, scheduling and follow-ups with correct identity.
- [ ] M7.03 Business/government/funding, analytics, marketing/media and project operations.
- [ ] M7.04 Engineering and deployment across Bureauify, Eden, ARC, NetRunner and other scoped repos.
- [ ] M7.05 Documents, spreadsheets, presentations, creative artifacts and export/versioning.
- [ ] M7.06 Shopping/travel/media/education/personal organization and permitted finance workflows; explicit review for transactions.
- [ ] M7.07 Unified notifications, durable scheduled work, proactive briefing and recovery.
- [ ] M7.08 Execute U01–U20 and F01–F08; publish service-by-service coverage and unavoidable handoffs; no avoidable app switching or context repetition in certified workflows.

### M8 — Simple Quickhack experience, adaptive capability
- [ ] M8.01 Shared hexagonal icon component with symbol and short name, minimal library, availability and accessibility.
- [ ] M8.02 Tap → description → Activate → same Stella conversation; ask what user wants done, reuse known context.
- [ ] M8.03 Bind intent to target, authorized capabilities, reviewed scope and verified execution; display actual result in Stella.
- [ ] M8.04 Voice-create simple named Quickhack; choose symbol/name/description, validate recipe, review and save locally.
- [ ] M8.05 Voice-create elaborate multi-step conditional Quickhack with bounded loops and evidence, using existing plan/capability engine.
- [ ] M8.06 Voice/touch update old Quickhack; version history, edit review, rollback, duplicate, archive/delete, export/import.
- [ ] M8.07 Validate stale approvals, unsupported hardware, scope denial, cancellation, emergency stop, resource limits and isolation.
- [ ] M8.08 Native NFC/BLE/sensors/HomeKit and approved peripherals; ARC/Mac for compatible extended capabilities.
- [ ] M8.09 Prove real authorized Quickhack execution, both local and extended, without fake success or an unnecessary separate interface.

### M9 — Cross-device continuity
- [ ] M9.01 iPhone portrait/landscape responsive project columns; preserve selected project, cards, approvals and run.
- [ ] M9.02 Mac client with shared state and verified local/remote work.
- [ ] M9.03 Compatible Duo posture/foldable client with readable multi-project cards and same Map projection.
- [ ] M9.04 Watch, Eyes, Ears, Link adapters with explicitly supported hardware/OS and scoped actions.
- [ ] M9.05 Device handoff, scoped replicas, revocation, state recovery and no redispatch on resize/fold/reconnect.

### M10 — Evidence-based completion
- [ ] M10.01 Integrated candidate and full acceptance ledger: all A01–A29 including UI subgates, U01–U20, I0–I8, F01–F08.
- [ ] M10.02 Regression across cold restart, offline, model/host failure, stale context, approval changes, memory/storage pressure and duplicates.
- [ ] M10.03 Independent security, privacy, authorization, cost, recovery and real-device visual review.
- [ ] M10.04 Ordinary-day app replacement proof; no repeat of established context, incorrect identity or manual provider transfers.
- [ ] M10.05 Resolve release-blocking issues, record exact tested build and complete A30; publish known limits and future extension backlog.
- [ ] M10.06 Separately obtain owner authorization for legacy Stella retirement only after dependency/device checks; do not retire ARC/JR.

