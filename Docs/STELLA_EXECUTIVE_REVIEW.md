# Stella: executive continuity and plan-first delegation

Stella is a lightweight executive secretary, institutional memory and conversational representative. She recovers scope, reconciles facts, identifies conflicting instructions, records decisions, asks qualified specialists to plan complex work, presents feasibility and alternatives, and delegates only approved execution. A plan is not a command. Completion is not a provider's claim.

## Candidate contents
- `Tools/StellaExecutiveReview.swift`: persistent, bounded brief/review/revision records, read-only planner contract, feasibility/blocker states, immutable review matching, policy revision check, ledger-bound dispatch, restart recovery. The trusted owner UI must call approval; models must never gain access to that entry point. The planner adapter must actually enforce read-only operation and verify identity; a prompt does not establish permissions. The original authority and stream ledgers remain the execution source of truth.
- `Tests/NetRunnerStandalone/StellaExecutiveReviewTests.swift`: 17 checks using simulated planner and executor. Initial test compilation exposed an await inside a short-circuit expression; corrected before the passing run.
- `apply_integration.py`: deterministic local source replacements guarded by the exact three base blob hashes, no Git operation. Updates the live Stella identity, direct Claude session planning path (explicit session, complete disclosure, return a read-only planning proposal rather than fire-and-forget), stream update coalescing and response cap, and Xcode source registration of eight new and previously committed Swift files. The script is a proposed integration patch, not itself production app wiring. Its Python syntax was checked; the actual Xcode project and app integration were not compiled in this Linux environment. Apply only against the specified base commit. The script itself is a delivery aid, not a repository file unless explicitly approved.

## Run core tests from repository root
```
swiftc -swift-version 6 Tools/StellaAuthorityLedger.swift Tools/StellaCapabilityDirectory.swift Tools/StellaDelegatedStreams.swift Tools/StellaExecutiveReview.swift Tests/NetRunnerStandalone/StellaExecutiveReviewTests.swift -o /tmp/stella-executive-test
/tmp/stella-executive-test
```

## Outstanding integration and validation
- Wire the structured planner contract to authenticated read-only planner adapters, a persistent trusted plan-review UI with full proposal and feedback, and shared executive review instance. Current direct Claude route returns textual proposals; it does not yet parse and register them in this structured review store.
- Migrate existing Cyberdeck build grants, Quickhacks and all connector side effects through the same gate. The existing Board grants may authorize repeated actions without a new expert review; this candidate does not change those grants. Do not claim universal plan-first enforcement until these paths are migrated. Do not enable execution based on an untrusted plan or a truncated preview.
- Bind plans to verified project/account, remote identity, resource scope and evidence; handle cross-system conflicts, drift, revocation, distributed locks and capability freshness. The review store does not independently validate every planner assertion or provide distributed serialization. Reconcile uncertain outcomes before any repeat. Do not feed raw authority records, tokens or secrets into model context.
- Validate the full device build, Mac read-only enforcement, real planning/feedback/approval/verification journeys, concurrent UI, memory, thermal, battery and latency on physical hardware. The standalone tests do not certify actual provider access or performance. Voice-editable settings and broad multi-provider connection UI remain pending.
