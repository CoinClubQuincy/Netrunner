# NetRunner final product and acceptance directive — 2026-11-28

**Roadmap entry point (2026-11-29):** [NETRUNNER_MASTER_ROADMAP.md](NETRUNNER_MASTER_ROADMAP.md) consolidates the latest owner direction, local Stella digital-ghost role, operational Authority, universal internet access, milestones and additional acceptance gates A22–A30. This detailed contract remains in force where compatible; do not treat it as a separate competing roadmap.

The NetRunner is the human operator. The NetRunner App is the central technological interface. Stella is the persistent intelligence and operational counterpart across the phone, Duo, Eyes, Watch, and Ears. The relationship between Tony Stark and JARVIS informs how Stella anticipates, challenges, coordinates, and communicates. Stella is the only intelligence the operator interacts with directly. She manages provider selection and exposes destination, scope, progress, and evidence when they matter.

## Goal
Build a fully functional, voice-native local-first omni-app, not a re-skinned PhoneClaw, a passive chatbot, or a collection of independent dashboards. All authorized historical workflows across Bureauify, Eden, NetRunner, ARC and general assistant use should be reachable through Stella: research, engineering, outreach/email/CRM, scheduling, creative artifacts, personal organization, devices, cloud and authorized security assessment. Use on-device processing where feasible; connected services and ARC for approved external and persistent workloads. Do not advertise unsupported integrations.

## Visual and interaction authority
This directive supersedes the old ten-equal-workspace layout and the vertical flowchart in the earlier HTML. Preserve the working runtime and existing features; replace the presentation structure. Matte black #08090B, surface #111216, elevated #191B20, text #EEEEEF, secondary #A0A2AB, cool blue #579DFF in Regular mode and red #F34B65 in Quickhack mode, success #80BBA4, warning #D8AC75, borders #292B31. SF Pro for general UI, SF Mono for terminal text; native dynamic type, 44pt touch targets, consistent spacing, minimal separators. Keep ornament to a subtle activity glow on the Stella hexagon. Use flat surfaces, quiet transitions, and keyboard-free owned UI. Native system authentication/permission sheets exempt. Speech plus touch, selectable text, explicit paste, reviewed transcripts, spoken corrections; secret ingress only via explicit paste or protected import.

Primary modes:
1. Stella Chat: single continuous voice-first dialogue, proactive evidence-grounded opening briefing, contextual inline widgets; discuss, challenge, simulate, test and refine privately before authorizing actions. No fabricated progress or empty welcome.
2. Multi-Terminal uses two to four full-height columns with real conversational agent or infrastructure sessions, transcripts, and contextual evidence. Keep the shared Stella conversation and project/chat directory at left on wide layouts. Use portrait paging, landscape split view, and expandable panes. Each pane has a Console/Map selector that preserves session identity and state. Duo uses the normal phone layout folded and opens the multi-console layout with Stella at left when unfolded.
3. Cyberdeck Map is an interconnected, Obsidian-style web. The objective anchors radial clusters of starting conditions, adaptive plans and subplans, approved end conditions, agents, evidence, risks, evaluations, and decisions. Nodes can have multiple incoming and outgoing links. Distinguish dependency, execution, conditional, evidence, and recursive feedback links. Support concurrent feedback cycles and cross-project evidence links while preserving separate project approvals. Pan, pinch to zoom, move nodes, collapse or expand clusters, and inspect a selected node. Stella can propose revisions when evidence changes. Console, Map, and Board read the same plan and execution state.
Supporting: simple Settings list, optional Quickhack Mode (off by default), direct Shell, Screen View, Internet, Devices, Infrastructure and Knowledge accessible contextually.
Locked entry: monospaced secure terminal with accurate, redacted status/events/pending counts, freshness and biometric unlock. No sensitive details pre-authentication. Unlocked UI visually quiet.

## Execution governance
Private deliberation has no external side effects. Explicitly authorize disclosure to external providers. Stella challenges assumptions and compares scenarios; proposes project-scoped exact plan revisions, resource budgets and acceptance criteria. Approve consequential work before dispatch; exact destination and scope bound to approval. Independently verify actual effects. Reassess failed gates without weakening approved end conditions. Quickhack uses explicit registered target scope, reviewed operations, permission checks, receipts, cancellation and emergency stop. Only authorized lab/owned infrastructure; hardware gaps require compatible accessories, not simulated capabilities. ARC retirement and remote execution expansion remain held pending existing gates and owner authorization.

## Persistent intelligence and companion interfaces

These requirements extend Stella beneath the three primary screens. Place the autonomy control in Settings and surface continuity, recommendations, Quickhacks, and recovery in the existing conversation, terminal, and Cyberdeck interfaces. Use the Stella hexagon as the common activation and status control. The iPhone remains the Stella hub. Companion interfaces use the same conversations, project state, capability registry, and permissions.

### Context and background work

- **Continuous context.** Resume the same conversation on authorized devices using its stable conversation and workspace identities. Preserve drafts, decisions, and progress across disconnects and restarts. Reconcile from a durable checkpoint and the actual execution state before resuming any in-flight work.
- **Temporal memory.** Preserve when a decision was made, what changed, and what evidence led to the change. Keep retained memory scoped to the workspace and available through its authorized devices.
- **Proactive and scheduled intelligence.** Surface verified developments or recommendations at the selected autonomy level. Use authorized persistent workers for recurring checks and eligible background work. Record each run, outcome, and cancellation.
- **Environmental context.** Use sight, audio, speech, location, motion, device state, screen content, documents, and telemetry only within their granted scope. Make recording visible and require separate authorization for external transmission. Accommodate denied or unavailable sensors.
- **Reusable skills and self-diagnostics.** Suggest approved reusable capabilities when a workflow repeats. Identify stale or broken integrations, show supporting evidence, and propose a repair. Use a verified local or independently authorized execution path when a provider is unavailable.

### Autonomy

| Setting | Behavior |
|---|---|
| Manual | Respond when summoned. |
| Assistant | Surface timely information and recommend actions. |
| Operator | Run previously authorized routine workflows within their saved scope. |

The setting governs proactively surfaced information and execution eligibility. Stella can coordinate complex objectives at the level and scope the NetRunner authorizes. Existing destination, permission, and consequential-action approvals apply at every level. Lowering autonomy affects future dispatches. Track already-running work by receipt so the user can inspect or stop it through the same interface.

### Programmable Quickhacks

Suggest naming a repeated workflow when its actions and outcome can be described. Let the owner review its parameters, authorized targets, execution conditions, verification criteria, and optional recovery procedure before enabling it. Reuse one saved definition across authorized devices. Recheck permissions and target scope at execution time, record evidence, and report whether the verification criteria passed.

### Independent safety and recovery

Emergency stop and manual override must remain accessible through authorized controls when Stella or a model provider is unavailable. Stop eligible work, reconcile in-flight actions against receipts, and identify work that needs operator intervention. Retain an auditable execution history with the authority, target, action, and observed outcome. Keep per-agent permissions enforceable at dispatch and on the execution host. Support rollback to a verified known-good state where the target provides that capability. Exercise restoration of permitted memory, execution records, and infrastructure in an isolated recovery environment. Preserve supported local operation during service outages.

### Companion interfaces

Eyes, Watch, and Ears share Stella's authenticated conversation, decisions, project state, and approved Quickhacks. Link connects authorized computers through existing ARC adapters. See [NetRunner companion interfaces](NETRUNNER_COMPANIONS.md) for specific device behavior and test coverage, and [NetRunner Duo](NETRUNNER_DUO.md) for foldable posture changes.

### Abstraction hierarchy

| Level | Component | Role |
|---:|---|---|
| 1 | Stella | Understands broad objectives, challenges assumptions, coordinates work, and verifies outcomes. |
| 2 | Cyberdeck | Collects interconnected executable workflows. |
| 3 | Graph Loop | Revises plans against defined end conditions and evidence. |
| 4 | Agents | Perform specialized work within scope. |
| 5 | Quickhack | Performs a direct, predefined technical operation within its authorized envelope. |
| 6 | Tools | Interact with software, hardware, and infrastructure. |

### Delivery order

1. Fully functional Stella, with continuous context as the first new intelligence capability.
2. Verified ChatGPT, Claude Code, and JR integration using their existing runtimes.
3. Provider-independent execution and recovery.
4. Real Multi-Terminal sessions and Cyberdeck Map.
5. Programmable Quickhacks.
6. NetRunner Watch.
7. NetRunner Eyes.
8. Expanded sensory and environmental intelligence.

Defer Ears and Link expansion and additional hardware or applications until the core experience works. Prioritize integration, observed outcomes, and recovery tests when deciding what to build next.

## Acceptance matrix — run, record, fix, rerun
A01 Clean checkout of exact integrated candidate: source wiring, standalone unit/contract tests, full native build, signed installation.
A02 On-device initial model installation, cold launch, airplane-mode local inference and speech recognition, offline native capabilities, permission-denied and model-unavailable paths.
A03 Walk all owned screens, sheets, dialogs, graph editors and settings; verify no software keyboard, voice/paste/review, cancellation and background locking. Verify no transcript or secret logging.
A04 Lock/unlock, biometric success/failure, privacy screen, stale/disconnected status, no pre-authentication private data.
A05 Stella opening briefing on every re-entry; changed/no-change/offline cases; source freshness, contextual widgets, continuity, no invented evidence.
A06 Private multi-project deliberation, counter-scenarios, proposal scope, explicit approval, refusal, amendment and re-approval; verify zero side effects before approval.
A07 2–4 real independent terminal sessions; correct dispatch target, bounded stream, reconnect/cursor recovery, no duplicate execution, concurrent sessions, cancellation, portrait/landscape resizing.
A08 Web graph. Verify many-to-many links, nested clusters, simultaneous directed feedback cycles, cross-project links with independent approvals, and distinguishable dependency, execution, conditional, evidence, and feedback edges. Check touch manipulation, save/reload, and shared Console/Map/Board identity. Failed verification revises middle plans while preserving approved end gates.
A09 Authorized screen share and revoke; no ambient capture or silent model transfer.
A10 Accounts/permissions: native tools, Gmail/calendar/CRM, configured APIs/MCP, ARC/cloud; denied/expired/revoked credentials, exact recipient or target review, real verified outcomes.
A11 Historical workflow parity U01–U20 in NETRUNNER_UNIVERSAL_WORKFLOWS.md: execute representative authorized end-to-end tasks, not just tool registration. Use test accounts or draft-only fixtures where live side effects are not authorized.
A12 Quickhack: explicitly scoped owned lab, passive diagnostics and permitted administration, evidence, refusal outside scope, unsupported hardware handled accurately, stop/revocation.
A13 Visual acceptance: capture every screen on actual device and simulator, compare against corrected design, verify portrait/landscape, dynamic type, no clipped controls and legible terminal text.
A14 Reliability: airplane mode, intermittent network, low storage, memory pressure, app termination, restart, cancellation, expired sessions and provider errors; preserve user state and no duplicate actions.
A15 Integration regression: preserve model runtime, authentication, native skills, existing app workflows, release reproducibility and independent acceptance evidence.

For every gate capture exact commit/build, device/OS, input/scope, expected and actual result, evidence location and verdict PASS/FAIL/BLOCKED/NOT RUN. Fix root causes, rerun affected tests and full regression, compare against end criteria. Do not weaken gates, silently omit unavailable integrations, or mark simulated UI as working. A successful build or phone installation is not full product acceptance. Report unresolved owner decisions and external blockers. Finish only when all required gates have evidence; no ARC retirement without explicit separate owner release.

## References
- NETRUNNER_COMMAND_CENTER.md and NETRUNNER_UNIVERSAL_WORKFLOWS.md
- [Stella provider orchestration and provider-independent continuity](NETRUNNER_PROVIDER_ORCHESTRATION.md)
- [Duo](NETRUNNER_DUO.md), [Quickhack modes](NETRUNNER_QUICKHACK_MODES.md), [IML](NETRUNNER_IML.md), [companion interfaces](NETRUNNER_COMPANIONS.md), and [the NetRunner/ARC/IML master contract](NETRUNNER_ARC_IML_MASTER_CONTRACT.md)
- netrunner-ux-reference-v2.html is useful for layout/interaction but its linear graph is obsolete; this directive governs the graph correction.
- Both current draft PRs #2 and #3 have successful hosted source/contract and unsigned native build checks at 0b59aa4 and b9da7b9 respectively; these are baseline checks, not evidence of the full product.


## Mandatory additional gate A16 — public AI outage continuity
Read NETRUNNER_PROVIDER_ORCHESTRATION.md, section Mandatory provider-independent continuity. Block public inference services in controlled testing and demonstrate locally powered JR completes real engineering work initiated from Stella, resumes interrupted ChatGPT/Claude work from portable checkpoints and actual repo state, repairs a staged ARC fault, continues on local git when GitHub is unavailable, and reconciles safely on restoration. Verify no hidden public inference dependency, no duplicate side effects, no unauthorized scope expansion, and real evidence of source changes/tests. Test ARC-unreachable degradation and independent recovery path. A16 is mandatory for full certification; unsupported capability is BLOCKED, not PASS.

## Mandatory additional gate A17 — NetRunner Duo
See NETRUNNER_DUO.md for foldable posture continuity, conversational AI console correction, shared Stella planning and voice approval, independent web map projections and real remote session evidence. This supersedes raw-terminal-first visuals. Target hardware/OS must be established and tested; unavailable hardware is BLOCKED, not PASS.

## Mandatory additional gate A18 — blue/red modes and adaptive Quickhacks
See NETRUNNER_QUICKHACK_MODES.md. Supersedes red-only regular mode palette and single-command-only Quickhack interpretation. Verify inert mode switching, actual scoped adaptive tool selection, owned lab and live-app non-disruptive diagnostics, scope/approval, provenance, cancellation, outage continuity, evidence and recovery. No new privileges from UI mode.

## Mandatory additional gate A19 — IML generative interfaces
See NETRUNNER_IML.md. Verify conversational generation, native rendering, actual authorized tool bindings, speech revisions, saved named interfaces, cross-device adaptation, persistence, offline behavior, validation and security. No arbitrary generated executable code or authority escalation. Real device/tool evidence required.

## Mandatory A20 — universal canonical IML interoperability and coverage
Adopt the existing Bureauify/ARC IML and IMLR contracts; no competing dialect. Execute I0–I8 in NETRUNNER_IML.md, including the 100 archetypes x 10 variations target, novel held-out compositions, complete multi-screen application experiences, state/navigation/motion/media/spatial, flagship proofs, native projection and independently verified actions. Explicit finite coverage, extensibility and hardware limits. A19 remains mandatory.

## Mandatory A21 — wearable and Link continuity
Verify actual supported Watch, Eyes, Ears/headphones and computer Link adapters: shared session, speech, optional voice/captions, scoped Quickhacks, handoff, device revocation, actual results, offline degradation and no duplicate side effects. Test hardware-specific limitations; missing hardware or OS client is BLOCKED. See NETRUNNER_ARC_IML_MASTER_CONTRACT.md for unified dependency graph and precedence.

Use [companion interface requirements](NETRUNNER_COMPANIONS.md) for the individual Eyes, Watch, Ears, and Link checks, including display-only glasses and private headset route changes.

## A22–A26 — persistent intelligence and recovery

A22 Continuous context and temporal memory. Resume one conversation across authorized devices after disconnect and restart. Recover drafts and show dated decisions and their evidence. Check workspace isolation, unauthorized-device refusal, and conflict reconciliation without duplicated work.

A23 Autonomy and background work. Exercise Manual, Assistant, and Operator. Verify solicited responses, proactive recommendations, and routine execution within saved scope. Test scheduled work, revocation, and consequential-action approval at every level.

A24 Programmable Quickhacks. Suggest a repeated workflow, save an approved definition, and run the same definition from two supported interfaces. Verify parameter and target restrictions, the outcome, the receipt, and recovery where configured.

A25 Independent safety and recovery. Interrupt and reconcile an active operation using emergency stop or manual override with the selected model unavailable. Verify permission denial, audit readback, supported rollback, and restoration from a known-good state.

A26 Integration diagnostics and sensory controls. Verify stale and unavailable integrations produce evidence and a repair proposal. Grant, deny, and revoke permitted sensor access. Confirm visible capture indicators and explicit authorization for external transmission.
