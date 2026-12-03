# Stella authority ledger — standalone implementation candidate

Proposed repository: CoinClubQuincy/Netrunner. Intended paths: `Tools/StellaAuthorityLedger.swift` and `Tests/NetRunnerStandalone/StellaAuthorityLedgerTests.swift`. The latter is a separate executable test entry point; integrate it as a separate invocation, not into an existing executable containing another `@main`.

## Local verification

```sh
swiftc -swift-version 6 Tools/StellaAuthorityLedger.swift Tests/NetRunnerStandalone/StellaAuthorityLedgerTests.swift -o /tmp/stella-authority-tests
/tmp/stella-authority-tests
```

27 standalone checks pass in Linux Swift 6. The initial test compilation required a `@MainActor` isolation correction. No iOS build, live tool, external service, or physical-device acceptance was performed.

## Integration contract (not implemented in this candidate)

- One authoritative ledger instance per owner/device, shared by all surfaces. Remote agents must use a broker with serialized durable claims; do not instantiate independent writers or allow direct side-effect paths. Cross-device coordination and process-level file locks are not included.
- Typed, authenticated adapters resolve a stable business intent key, canonical action, account and external effect ID. The model must not invent these or supply its own verification evidence. Canonicalization across real Gmail/browser/MCP/ARC providers is not implemented.
- Voice and touch can prepare and review preferences and actions. Only owner-controlled confirmation can issue approval. No model tool can call the approval API. Wire trusted UI, settings persistence and policy projection into the model separately. Mandatory guards must remain immutable. Voice UI is not included.
- Existing native consent, session/lock checks and connector permissions still apply. Block unknown or unclassified writes. Persist a consumed approval before dispatch. On ambiguous completion, reconcile via independent read; never auto-repeat. External systems without idempotency or verification cannot guarantee exactly-once effects.
- The ledger currently blocks automatic repeats and retries; a separately approved repeat/cancel/recovery flow, resource claims for competing agents, and reviewed conflict resolution remain to be implemented. An externally observed matching effect invalidates pending approval; it is intentionally not treated as verified against that local attempt.
- Facts are retained with project/account, effective period and scope. Conflicting facts are surfaced, not automatically resolved. External updates can be acknowledged per consumer. The app must apply these to the conversation, opportunity, project and engineering views.
- Storage is atomic local JSON and uses complete file protection on iOS. It is not a production encrypted synchronization database. Schema migration, size limits, retention, secret filtering, protected backup, recovery and privacy review are still required. Never store credentials or publish actual user records in the public repository.

## Acceptance scenarios for subsequent integration

1. One outreach intention, three draft revisions, one approved send from the exact account; no duplicate via another agent or browser.
2. Existing sent mail imported through a second tool blocks a pending send; source access failure reported explicitly.
3. Same incoming event across two connectors appears once; an update-only report survives a restart without repeating acknowledged events.
4. A source conflicts with another or is stale; show scope, timestamps, and evidence, and request resolution if it affects action.
5. A second engineering agent cannot change files claimed by the first; deployment remains independently approved; candidate tests cannot certify production.
6. Voice changes a preference with exact confirmation, shows version history, and survives app restart; an attempt to bypass the mandatory gate is rejected.
7. A delegated ARC/Claude operation loses its connection; recover status from independent evidence rather than creating a second job.
8. A conversation, Cyberdeck, terminal, and Quickhack display the same durable operation state and verification record.
