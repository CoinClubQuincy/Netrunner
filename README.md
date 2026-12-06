# NetRunner

> A local-first AI agent for iPhone. You speak; Stella remembers, plans, acts within the authority you gave her, and proves what actually happened.

NetRunner turns an iPhone into the front end of a personal operations environment. **Stella**, the on-device assistant, runs a compact model locally (Gemma 4 E2B via LiteRT), keeps durable context in a protected local store, and reaches further only when you allow it: to a Mac on your network running Claude Code sessions, or to an [ARC](https://github.com/CoinClubQuincy/Augmented-Runtime-Command-Control-Server) server for governed infrastructure work.

The design rule: **the model interprets, the local Authority decides, and nothing counts as done without a receipt.**

[What it is](#what-netrunner-is) · [Status](#status) · [Architecture](#architecture) · [Build it](#build-from-source) · [Verify it](#verify-a-build) · [Mac gateway](#netrunner-gateway-for-mac) · [ARC](#connecting-to-arc) · [Docs](#documentation-map) · [License](#license-and-attribution)

> **Release status:** pre-release. There is no App Store or TestFlight build of NetRunner. Every capability below is labelled with the evidence it actually has. Source present is not the same as working on a phone, and a fixture test is not a live test.

## Contents

- [What NetRunner is](#what-netrunner-is)
- [What you can do with it](#what-you-can-do-with-it)
- [Status](#status)
- [Architecture](#architecture)
- [Three operating environments](#three-operating-environments)
- [The local Authority](#the-local-authority)
- [Build from source](#build-from-source)
- [Verify a build](#verify-a-build)
- [NetRunner Gateway for Mac](#netrunner-gateway-for-mac)
- [NetRunner Desktop](#netrunner-desktop)
- [Connecting to ARC](#connecting-to-arc)
- [Repository map](#repository-map)
- [Documentation map](#documentation-map)
- [Security and privacy](#security-and-privacy)
- [Roadmap](#roadmap)
- [Contributing](#contributing)
- [License and attribution](#license-and-attribution)

## What NetRunner is

Most assistants forget the project between chats, use whatever account is signed in, and report success because a tool returned. NetRunner is built around the opposite assumptions:

1. **Context is durable and local.** Projects, identities, rules, decisions and relationships live in a typed store on the phone, not in a model's context window.
2. **Authority is deterministic.** Whether an action is allowed is decided by Swift code against approved rules, never by a model, a web page or an email.
3. **Approval is exact.** An approval is bound to the precise payload, recipient, account and policy version. Change any of them and the approval no longer applies.
4. **Outcomes need evidence.** Every consequential action ends in a receipt: sent, failed, or *unknown*, and unknown blocks a blind retry.
5. **Local first, extended on purpose.** The phone works offline. Network, Mac and ARC access are separate switches, off by default.

Stella is one conversation across all of this. She can answer from local knowledge, run native tools, hand engineering work to a Claude Code session on your Mac, or ask ARC for an observation, and she reports back in the same thread.

## What you can do with it

| Surface | What it does |
| --- | --- |
| **Stella** | Voice-and-touch conversation with an on-device model; briefings, local knowledge, native tools (calendar, reminders, contacts, health, files, Shortcuts, NFC, BLE, Home) |
| **Cyberdeck Plan Board** | One Start card, one End card, middle cards you add or rewrite by voice; each project is a column |
| **Cyberdeck Map** | The same cards as a simple flowchart, coloured by the live run: active card, route taken, loops, end checks |
| **Multi-Terminal** | Side-by-side panes showing real Claude Code sessions running on your Mac |
| **Quickhacks** | Hexagonal one-tap actions; save a plan as a reusable Quickhack and edit it through Stella |
| **Configurations** | Approve or reject proposed rules, register identities, pair a Mac, connect ARC, set network switches |

Plans run as bounded loops: build, evaluate, and if the evaluation fails, build again with the reason, up to a loop budget, and stop when the frozen end condition passes.

## Status

Evidence levels: **SOURCE** (code present) · **UNIT** (automated test) · **SIMULATOR** · **FIXTURE** (synthetic integration, never live certification) · **DEVICE** (physical iPhone) · **LIVE** (real external service). The authoritative record is the [acceptance ledger](Docs/NETRUNNER_ACCEPTANCE_LEDGER.md).

| Area | Evidence | Still open |
| --- | --- | --- |
| Clean build | SIMULATOR + CI (preflight and unsigned iOS build pass on `main`) | Signed build of the current `main` |
| Install and cold launch | DEVICE: signed builds installed and launched; Face ID unlock; every screen captured | Lock/relock failure path on device |
| On-device model | DEVICE (files): Gemma 4 E2B and offline speech recognition present on the phone | An observed on-device answer in airplane mode |
| Typed local store, migrations | UNIT: restart and corrupt-store tests | Store-level encryption (relies on iOS file protection today) |
| Identity and wrong-sender prevention | UNIT + FIXTURE: personal sender rejected for business projects | One real account registered on the phone |
| Rules: correction → approval → enforcement | UNIT | — |
| Exact approval binding, common gateway | UNIT for mail, plan runs, card dispatch and build grants | ARC bridge still held behind the gateway |
| Journal, idempotency, reconciliation | UNIT + FIXTURE | — |
| Account-bound mail (SMTP, Face ID per send) | FIXTURE | One owner-approved live send to the owner's own address |
| Claude Code sessions on the Mac | LIVE on the Mac; phone path verified over HTTP | Phone pairing after the gateway's token-hash migration |
| Executable plan loop | UNIT (44 checks) + LIVE on the Mac | — |
| Board and Map bound to run events | DEVICE (Board), UNIT | Map colouring captured on device |
| ARC observations | SOURCE on the phone; ARC-side gateway merged in the ARC repo | Owner authorization hold; live HTTPS endpoint |
| NetRunner Desktop (Windows, macOS, Linux) | UNIT + CI: contract tests shared with the phone, Rust endpoint and storage tests, unsigned installers built on all three platforms | Owner acceptance of the installed app; live gateway session; signing |
| Duo, Watch and other clients | Not started | Roadmap milestone M9 |

Nothing in this table is a release certification.

## Architecture

```mermaid
flowchart LR
  subgraph Phone["iPhone — NetRunner"]
    S[Stella<br/>on-device model] --> A[Local Authority<br/>rules · identities · approvals · journal]
    A --> T[Native tools<br/>calendar · files · health · NFC · Shortcuts]
    A --> P[Plan runner<br/>Board · Map · loops]
  end
  P -- paired, LAN --> G[NetRunner Gateway<br/>Mac]
  G --> C[Claude Code sessions<br/>build · evaluate]
  G --> O[Ollama or other<br/>Mac-side models]
  A -- HTTPS, LAN or tailnet<br/>read-only --> R[ARC NetRunner gateway]
  R --> X[ARC registry · policy · receipts]
```

- **Stella** interprets speech and text, assembles a context envelope from the local store, and proposes actions. She never grants herself permission.
- **The local Authority** evaluates every consequential action before proposal, at approval, immediately before dispatch, and after the result comes back.
- **The plan runner** executes approved plans as bounded graphs with durable markers that separate "never sent" from "sent, outcome unknown".
- **NetRunner Gateway** runs on a Mac and gives the phone paired, scoped access to Claude Code and Mac-side models.
- **ARC** is independent infrastructure. It re-authorizes every request on its side; the phone's policy never bypasses ARC's.

Deeper reading: [master roadmap §3](Docs/NETRUNNER_MASTER_ROADMAP.md), [runtime architecture](Docs/RUNTIME_ARCHITECTURE_PLAN.md), [architecture decisions](Docs/architecture-decisions.md).

## Three operating environments

| Environment | What is reachable | Example |
| --- | --- | --- |
| **Offline** | The phone only: local model, store, native tools | Airplane mode: ask Stella what's on your calendar |
| **Connected** | Explicitly enabled internet, APIs and LAN devices | Look something up on the web; send from a registered account |
| **Extended** | A paired Mac, an ARC server, heavier compute | Have a Claude Code session build and test a change |

NetRunner discloses the route and what data leaves the device before dispatching where that is required. It never escalates silently after a failure or a denied permission.

## The local Authority

The Authority is NetRunner's governance core, in [`Authority/`](Authority/):

| Record | Holds |
| --- | --- |
| Project | ID, aliases, objectives, the identities allowed to act for it |
| Identity | Provider, verified principal, allowed operations, credential *reference* (secrets stay in the Keychain) |
| Rule | Scope, trigger, condition and action, mandatory or advisory, provenance and approver |
| Decision | What the owner decided, the alternatives, what it supersedes |
| Relationship | Contacts and organizations, prior correspondence, declines and opt-outs |
| Audit event | Monotonic ID, actor, policy revision, request hash, route, decision, redacted receipt |

A rule proposed by a model is stored as a proposal; it is enforced only after the owner approves it. The reference regression: a business project must send from its registered company account, never the personal one or the default Mail app, and a duplicate or previously declined outreach is refused.

## Build from source

**Requirements:** macOS 26 with Xcode 26.6 (what CI uses), CocoaPods 1.16.2, Git LFS, an iPhone on iOS 17+ for device runs, and an Apple developer team for signing.

```bash
git clone https://github.com/CoinClubQuincy/Netrunner.git
cd Netrunner
git lfs pull
pod install --deployment
open PhoneClaw.xcworkspace
```

The Xcode workspace, scheme and target still carry the upstream name **PhoneClaw**; the app's display name is **NetRunner**. Always open the `.xcworkspace`.

To run on a device: select the `PhoneClaw` target → Signing & Capabilities → set your Team and a unique bundle identifier → connect the iPhone → ⌘R. On first launch, open the model settings and download **Gemma 4 E2B** on the phone (about 2.4 GB). Bundling a model into the app and optional speech models are described in the [upstream build guide](Docs/upstream/PHONECLAW-README.md#quick-start).

Unsigned build of the native iOS target, exactly as CI runs it:

```bash
python3 Scripts/netrunner_preflight.py --xcode-build
```

> After a reboot, Xcode's Metal toolchain may need to be re-attached; see the environment notes at the end of the [acceptance ledger](Docs/NETRUNNER_ACCEPTANCE_LEDGER.md).

## Verify a build

Run these from the repository root. On `main` (2026-12-06) the preflight passed with all standalone suites (70 Authority checks), the core package ran 142 tests with 0 failures, and the gateway ran 27 tests with 0 failures (3 live tests skipped).

```bash
# Source wiring, skill registration and the standalone Swift suites
# (includes the Authority checks and the graph-executor checks)
python3 Scripts/netrunner_preflight.py --swift-tests

# Core Swift package tests
(cd Tests && swift test)

# Mac gateway tests (live tests are skipped unless you opt in)
(cd MacGateway && swift test)
```

CI ([`netrunner-standalone.yml`](.github/workflows/netrunner-standalone.yml)) runs the preflight and an unsigned native iOS build on every push to `main` and every pull request. It does not sign or install the app, download model weights, contact ARC or exercise a physical device.

## NetRunner Gateway for Mac

[`MacGateway/`](MacGateway/) builds **NetRunner Gateway.app**, a small macOS companion that runs in the menu bar:

- advertises itself on the local network over Bonjour; the phone pairs only after you approve on the Mac, and pairing tokens are stored as SHA-256 hashes;
- routes the phone's requests to Claude Code sessions or Mac-side models such as Ollama;
- hands Claude Code build sessions an isolated build worker, so commands run only inside workspaces you granted with `allow:` / `build:` lines in the app's settings.

```bash
cd MacGateway
bash build-app.sh               # builds "NetRunner Gateway.app"
bash install-login-agent.sh     # optional: install to ~/Applications and start at login
bash install-login-agent.sh --remove
```

## NetRunner Desktop

[`Desktop/`](Desktop) is NetRunner on Windows, macOS and Linux: Stella Chat, Multi-Terminal and Cyberdeck Map in a Tauri app. It edits plans on a larger screen, runs Claude Code sessions on a paired Mac (build turns need approval of the exact request) and reads ARC without changing it. The phone remains the authority for identities, rules and consequential actions. Plans use the same contract on both devices; the [shared fixtures](Docs/contracts) are tested by the Swift code and the desktop alike.

Installers are built by CI for every change; see the [desktop README](Desktop/README.md) for downloads, the security model and building from source. New to NetRunner? The desktop's [Explore Mode](Docs/explore/README.md) is a simulated, guided tour of everything above, with nothing to set up and nothing sent anywhere.

## Connecting to ARC

ARC is a separate, open repository: [Augmented Runtime Command & Control Server](https://github.com/CoinClubQuincy/Augmented-Runtime-Command-Control-Server). Its [`netrunner_gateway/`](https://github.com/CoinClubQuincy/Augmented-Runtime-Command-Control-Server/tree/main/netrunner_gateway) module is the ARC side of this connection: twelve fixed, read-only observations (system status, storage, services, VMs, containers, toolchain, security posture and more), an optional durable job queue, and a lifecycle event feed. Every observation is re-checked against ARC's live registry and returns a canonical receipt.

On the phone, ARC is off by default. Configure a trusted HTTPS endpoint for the LAN, the tailnet or both in Configurations; the bearer credential is kept in the Keychain. NetRunner falls back from LAN to tailnet only on connection failures, never after an authentication or TLS failure, and never follows redirects. Deployment guidance (reverse proxy, certificates, least-privileged identity) is in ARC's [gateway document](https://github.com/CoinClubQuincy/Augmented-Runtime-Command-Control-Server/blob/main/docs/NETRUNNER-GATEWAY.md).

## Repository map

```text
App/              App entry point, lifecycle, composition
Agent/            Agent loop, planning, routing, prompts, tool orchestration
Authority/        Local Authority: typed store, rules, identities, approvals, mail adapters
LLM/              On-device and remote inference backends (LiteRT, MLX, remote)
Live/, LiveLand/  Live voice mode; Dynamic Island and Live Activities
Skills/           Skill manifests and prompts (Stella, Cyberdeck, Quickhack, ARC, native)
Tools/            Tool handlers, ARC bridge, plan runner, system router
UI/               SwiftUI surfaces: Stella, Board, Map, Multi-Terminal, Quickhacks, setup
MacGateway/       NetRunner Gateway.app and the isolated build worker
Desktop/          NetRunner Desktop: Tauri app for Windows, macOS and Linux
Tests/            Swift test package and standalone harnesses
Scripts/          Preflight, source inventory, simulator journeys, IPA validation
Docs/             Product contracts, roadmap, ledger, architecture and upstream notes
Docs/contracts/   Machine-checked contracts and fixtures shared by the phone and the desktop
```

## Documentation map

| I want to… | Read |
| --- | --- |
| Understand where the product is going | [Master roadmap](Docs/NETRUNNER_MASTER_ROADMAP.md) |
| See what is actually proven | [Acceptance ledger](Docs/NETRUNNER_ACCEPTANCE_LEDGER.md) |
| Know the release gates | [Final acceptance A01–A21](Docs/NETRUNNER_FINAL_ACCEPTANCE.md), [UX certification](Docs/NETRUNNER_UX_CERTIFICATION.md) |
| Understand Stella | [Continuity](Docs/STELLA_CONTINUITY.md), [authority ledger](Docs/STELLA_AUTHORITY_LEDGER.md), [native auth](Docs/STELLA_AUTH_NATIVE.md), [executive review](Docs/STELLA_EXECUTIVE_REVIEW.md) |
| Understand the ARC integration | [ARC client](Docs/NETRUNNER_ARC.md), [ARC/IML contract](Docs/NETRUNNER_ARC_IML_MASTER_CONTRACT.md), [command center](Docs/NETRUNNER_COMMAND_CENTER.md) |
| Understand providers and handoffs | [Provider orchestration](Docs/NETRUNNER_PROVIDER_ORCHESTRATION.md), [universal workflows](Docs/NETRUNNER_UNIVERSAL_WORKFLOWS.md) |
| Use or build NetRunner Desktop | [Desktop README](Desktop/README.md), [shared contracts](Docs/contracts/README.md) |
| Understand Quickhacks and devices | [Quickhack modes](Docs/NETRUNNER_QUICKHACK_MODES.md), [companions](Docs/NETRUNNER_COMPANIONS.md), [Duo](Docs/NETRUNNER_DUO.md) |
| Understand interfaces generated from intent | [IML](Docs/NETRUNNER_IML.md) |
| Review known gaps | [Gap register](Docs/NETRUNNER_GAPS.md) |
| Write a skill | [Skill system](Docs/SKILL_SYSTEM.md), [skill contract v2](Docs/SKILL_CONTRACT_V2.md), [canonical tool contract](Docs/tool-canonical-contract.md) |
| Read the full docs index | [Docs/README.md](Docs/README.md) |

## Security and privacy

- Local operation needs no account, cloud model or ARC.
- Secrets live in the device Keychain, never in prompts, the plan graph, logs or backups. Mail credentials require Face ID for each send.
- Web tools, remote Mac inference and ARC are separate switches, all off by default.
- Untrusted content (email, web pages, documents, tool output) is treated as data and cannot change policy.
- Private operational data does not belong in this public repository.

Report vulnerabilities privately; see [SECURITY.md](SECURITY.md).

## Roadmap

The [master roadmap](Docs/NETRUNNER_MASTER_ROADMAP.md) is the single execution queue, M0–M10:

| Milestone | Scope |
| --- | --- |
| M0–M1 | Baseline: reproducible build, signed install, offline voice and local tools |
| M2 | Local Authority: the typed store, identities, rules, gateway, journal, backup |
| M3–M4 | Connectivity: account-bound services, browser, ARC and Mac extension |
| M5–M6 | Stella orchestration, plan loops, Board, Map and generated interfaces |
| M7–M8 | Everyday workflows; Quickhacks and physical devices |
| M9 | Additional clients: Mac, foldable Duo, Watch and wearables |
| M10 | Evidence-based release certification |

## Contributing

Read the [roadmap](Docs/NETRUNNER_MASTER_ROADMAP.md) and the [acceptance ledger](Docs/NETRUNNER_ACCEPTANCE_LEDGER.md) first. Keep changes scoped, run the [verification commands](#verify-a-build) before opening a pull request, and record new evidence in the ledger with its exact commit and evidence level. Never mark a capability complete on a mock. See [CONTRIBUTING.md](CONTRIBUTING.md).

## License and attribution

NetRunner is licensed file by file; [LICENSING.md](LICENSING.md) has the details and [NOTICE](NOTICE) the short form.

- **NetRunner's original files** are licensed under the [Common Public Attribution License 1.0](LICENSES/CPAL-1.0.txt) (CPAL-1.0). Any graphical application that includes them, even as part of a larger program, must show "NetRunner — Developed by R. Quincy Jones." with a link to this repository when it launches, no less prominently than comparable credits. Copyright notices must be kept, and a modified version offered to others over a network must publish the source of its changes to those files. [`Docs/licensing/cpal-paths.txt`](Docs/licensing/cpal-paths.txt) lists the files, and CI checks the list against git history.
- **Everything from PhoneClaw**, including NetRunner's changes to those files, stays under PhoneClaw's [Apache License 2.0](LICENSE) and authorship. NetRunner's license does not change PhoneClaw's.

NetRunner is a fork of [PhoneClaw](https://github.com/kellyvv/PhoneClaw) by kellyvv and keeps PhoneClaw's on-device inference, voice and native-skill foundations. The original README is preserved in [English](Docs/upstream/PHONECLAW-README.md) and [Chinese](Docs/upstream/PHONECLAW-README_zh.md). NetRunner is not affiliated with or endorsed by the PhoneClaw authors, and PhoneClaw's TestFlight build is not a NetRunner build.
