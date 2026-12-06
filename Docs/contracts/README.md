# Shared contracts

NetRunner runs on more than one device. The iPhone (Swift), NetRunner Desktop (TypeScript and Rust) and the Android client (Kotlin) must read and write the same data and follow the same rules. This directory holds the parts of those contracts that can be checked by machine.

| Contract | Phone | Desktop | Android | Checked by |
| --- | --- | --- | --- | --- |
| Planning graph | [`Tools/NetRunnerGoalGraph.swift`](../../Tools/NetRunnerGoalGraph.swift) | [`Desktop/src/contracts/graph.ts`](../../Desktop/src/contracts/graph.ts) | [`GoalGraph.kt`](../../Android/contracts/src/main/kotlin/io/github/coinclubquincy/netrunner/contracts/GoalGraph.kt) | [`fixtures/`](fixtures), on every side |
| Gateway session turns | [`ClaudeCodeProvider.swift`](../../MacGateway/Sources/PhoneClawGateway/ClaudeCodeProvider.swift), [`NetRunnerAgentSessions.swift`](../../Tools/NetRunnerAgentSessions.swift) | [`Desktop/src/contracts/session.ts`](../../Desktop/src/contracts/session.ts) | [`GatewaySession.kt`](../../Android/contracts/src/main/kotlin/io/github/coinclubquincy/netrunner/contracts/GatewaySession.kt) | Desktop and Android unit tests |
| ARC observations and transport | [`Tools/ArcBridge.swift`](../../Tools/ArcBridge.swift) | [`Desktop/src/contracts/arc.ts`](../../Desktop/src/contracts/arc.ts), [`endpoints.rs`](../../Desktop/src-tauri/src/endpoints.rs) | not yet | Desktop tests read the observation list out of the Swift source |

## Planning graph

[`netrunner-goal-graph.schema.json`](netrunner-goal-graph.schema.json) describes the JSON: field names, enum values and size limits. Some rules span records, and a schema cannot express them, so `validate()` enforces them on both sides:

- exactly one `start` card and one `end` card;
- 2 to 32 cards and at most 128 links;
- card and link ids are unique, and every link points at a card that exists;
- no two links share the same `from`, `to` and `condition`;
- only `middle` cards can have a `parent`, a parent must itself be a `middle` card, and following parents never loops back.

Two encoding details matter for compatibility:

- **Every card field except `parent` is required.** Swift's synthesized `Codable` requires `plan`, `acceptance`, `role` and `state` even though they have defaults in code. Writers must always include them.
- **`parent` is omitted at top level.** Swift writes nothing for a nil optional, and the desktop matches that. Readers also accept `null`.

Ids are UUIDs. Swift writes them in upper case; both sides read either case.

### Fixtures

Each file in [`fixtures/`](fixtures) is a complete graph. If its name starts with `valid-`, the graph must decode and validate on every side. If it starts with `invalid-`, it must be refused on every side, either at decoding or at validation.

| Side | Test | Run with |
| --- | --- | --- |
| Phone | [`Tests/NetRunnerStandalone/NetRunnerGraphContractFixtureTests.swift`](../../Tests/NetRunnerStandalone/NetRunnerGraphContractFixtureTests.swift) | `python3 Scripts/netrunner_preflight.py --swift-tests` |
| Desktop | [`Desktop/src/contracts/graph.test.ts`](../../Desktop/src/contracts/graph.test.ts) | `cd Desktop && pnpm test` |
| Android | [`GoalGraphContractTest.kt`](../../Android/contracts/src/test/kotlin/io/github/coinclubquincy/netrunner/contracts/GoalGraphContractTest.kt) | `gradle -p Android :contracts:test` |

Every suite reads the directory, so a new fixture is picked up automatically. All three CI workflows run them.

### Changing the contract

1. Change the Swift source, the TypeScript port and the Kotlin port in the same pull request.
2. Add a fixture that pins the new behaviour. Use a `valid-` fixture for something newly allowed and an `invalid-` one for something newly refused.
3. Update the schema if a field, value or limit changed.
4. Run all three test commands above.

A rule that only one side enforces is a bug: one device would accept a plan the other refuses.

## Gateway session turns

A Multi-Terminal turn is an OpenAI-style `POST /v1/chat/completions` to NetRunner Gateway, with `stream: true`, a bearer token and these extra fields:

| Field | Meaning |
| --- | --- |
| `netrunner_session` | Lower-case UUID. The gateway creates the Claude Code session the first time it sees the UUID and resumes it afterwards, so only the new prompt is sent. |
| `netrunner_mode` | `plan` (read-only, the default), `evaluate` (no edits; permitted verification commands only) or `build` (edits only inside a workspace registered for Build). |
| `netrunner_workdir` | The workspace. It must be inside a root the owner allowed on the Mac; otherwise the session runs in a scratch directory. |
| `netrunner_operations` | Commands requested for this turn. The gateway keeps only those on its permitted list and never runs push, deploy, publish, release, `sudo`, `rm -rf`, `curl`, `ssh` or `scp`. |

The gateway is the enforcement point. Clients show the owner the exact body and, on the desktop, require approval before sending any `build` turn or any turn that requests commands.

Pairing is `POST /pair` with `{"name": "<device name>"}`. The gateway asks the Mac's owner and answers `{"token": "…"}`. Requests from a browser origin other than loopback are refused.

## ARC

Both clients speak the `netrunner.arc/v1` envelope over https with a bearer token. They refuse redirects and accept only a successful response (`"schema": "netrunner.arc/v1", "ok": true`).

The desktop reads `GET /v1/status`, `/v1/capabilities`, `/v1/jobs`, `/v1/observe/<id>` for the twelve observation ids, and `/v1/events/<cursor>`. It never submits or cancels jobs. The server side is `netrunner_gateway/` in the [ARC repository](https://github.com/CoinClubQuincy/Augmented-Runtime-Command-Control-Server).
