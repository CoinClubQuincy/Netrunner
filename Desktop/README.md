# NetRunner Desktop

NetRunner Desktop is the NetRunner interface on Windows, macOS and Linux. Like the phone app, it has three views: **Stella Chat**, **Multi-Terminal** and **Cyberdeck Map**. They share one conversation, one set of plans and one set of agent sessions.

It is a [Tauri 2](https://tauri.app) app. The interface is React and TypeScript. A small Rust core is the only part that touches the network, the disk or your credentials.

> **Status: pre-release (0.1.0).** It is built and tested in CI on all three platforms. The installers are unsigned. It has not yet been through owner acceptance on real hardware against a real NetRunner Gateway. See [What works today](#what-works-today).

## Contents

- [Where it fits](#where-it-fits)
- [What works today](#what-works-today)
- [The three views](#the-three-views)
- [Explore Mode](#explore-mode)
- [Install](#install)
- [Connect it](#connect-it)
- [Security model](#security-model)
- [Architecture](#architecture)
- [Shared contracts with the phone](#shared-contracts-with-the-phone)
- [Build from source](#build-from-source)
- [Test](#test)
- [Try it without installing](#try-it-without-installing)
- [Troubleshooting](#troubleshooting)
- [Project layout](#project-layout)

## Where it fits

```mermaid
flowchart LR
  subgraph You
    Phone["NetRunner on iPhone<br/>(the authority)"]
    Desk["NetRunner Desktop<br/>(this app)"]
  end
  Mac["NetRunner Gateway<br/>on your Mac"]
  Ollama["Ollama<br/>on this computer"]
  ARC["ARC<br/>(persistent infrastructure)"]

  Desk -- "Stella replies" --> Ollama
  Desk -- "pair, models, Claude Code sessions" --> Mac
  Phone -- "pair, models, Claude Code sessions" --> Mac
  Desk -. "read-only observations (https)" .-> ARC
  Phone -. "read-only observations (https)" .-> ARC
  Phone <-. "plan JSON (shared contract)" .-> Desk
```

- **The phone stays the authority.** Its local Authority holds identities, rules and approvals, and approves consequential actions such as sending mail. The desktop never sends mail, messages or payments, and it holds no project identities.
- **The desktop is a workstation for plans and agent sessions.** It edits plans on a larger screen and runs Claude Code sessions on a Mac you paired. Build turns and command requests need your explicit approval.
- **ARC is read-only from here.** The desktop can read ARC's status and its twelve observations. It cannot submit work or change anything. ARC execution stays behind the owner's authorization hold, the same as on the phone.
- **Each part works on its own.** With no Mac, no ARC and no network, the desktop still edits plans, and Stella still answers through a local Ollama model.

## What works today

Evidence levels follow the [acceptance ledger](../Docs/NETRUNNER_ACCEPTANCE_LEDGER.md): **SOURCE** (written and reviewed), **UNIT** (automated tests), **CI** (built and tested on the hosted runners), **PREVIEW** (exercised in the browser preview with the demo backend), **LIVE** (against real services). Nothing below is LIVE yet.

| Capability | Evidence | Still open |
| --- | --- | --- |
| Interface: Stella Chat, Multi-Terminal, Cyberdeck Map, Connections | UNIT + PREVIEW | Owner walkthrough of the installed app |
| Plan contract, identical to the phone's (validate, dictate, revise, add a step, protected end) | UNIT; the phone's Swift tests check the same 18 fixtures | — |
| Plan editing: draft, explicit save, nested steps, conditional links, protected end condition | UNIT + PREVIEW | — |
| Stella through Ollama on this computer | SOURCE + PREVIEW | LIVE reply from a local Ollama |
| Pairing and requests over nr-gateway/1 (the phone's encrypted channel): 6-digit code, owner approval on the Mac, code typed back on this computer before saving; HPKE-sealed requests; authenticated response frames | UNIT for the TypeScript reference (Swift vectors, pairing state machine, H1/H2, replay, rotation, legacy refusal); SOURCE only for the Rust core, which is **uncompiled** | `cargo test` in CI; LIVE pairing with a running gateway |
| Claude Code sessions in Multi-Terminal (plan, evaluate, build) with exact-request approval | UNIT (request builder) + PREVIEW | LIVE session on a paired Mac |
| Read-only ARC status and observations | UNIT (paths, endpoint and token rules) + PREVIEW | LIVE HTTPS endpoint; owner authorization hold |
| Endpoint and storage rules in the Rust core | UNIT (`cargo test`) | — |
| Installers: `.dmg` (macOS), `.msi` and `.exe` (Windows), `.deb`, `.rpm` and `.AppImage` (Linux) | CI (unsigned) | Code signing, notarisation and a release channel |
| Plans shared with the phone automatically | Planned. Today you move a plan by exporting its JSON and importing it on the other device | Sync through the paired Mac or ARC |
| Offline speech input and the phone's no-keyboard rule | Planned. The desktop uses the keyboard | Owner decision on desktop input |
| Gateway discovery over Bonjour | Planned. Today you type the Mac's address | mDNS browse in the Rust core |
| Explore Mode: a simulated, guided tour of NetRunner | UNIT (isolation, content and simulation tests) + PREVIEW | Owner walkthrough; accessibility review with a screen reader |

## The three views

### Stella Chat

This view is one conversation with Stella. A briefing at the top summarises real local state: whether Stella is ready, how many plans and blocked cards you have, when sessions last did anything, and what you are connected to. Nothing on it is invented. If nothing is set up, it says so.

- **Ask anything.** Stella answers through the model you chose in Connections, either Ollama on this computer or a model on your paired Mac. With Ollama, the conversation never leaves this computer.
- **Dictate a plan.** For example: `plan: audit the API routes, then fix the failing tests, done when CI is green on main`. This creates a local draft with:
  - a starting card;
  - one step for each part of the sentence;
  - an independent evaluation;
  - a protected end condition.

  The draft appears inline with a button that opens it in Cyberdeck Map. Nothing runs.
- **ARC status.** If ARC is connected, this reads ARC's status and shows it inline, labelled read-only.

Stella has no authority to act. Her system prompt says so, and the app gives her no tools that act.

Keyboard: <kbd>Enter</kbd> sends, <kbd>Shift</kbd>+<kbd>Enter</kbd> adds a new line, <kbd>Ctrl</kbd>/<kbd>⌘</kbd>+<kbd>1</kbd> opens this view.

### Multi-Terminal

Up to four panes sit side by side. Each pane shows one agent session: a persistent Claude Code session on your paired Mac. The left panel switches between the shared Stella conversation and a directory of sessions and projects.

- Each pane's header switches between **Terminal** (the session's actual transcript) and **Map** (the plan the session works for). Switching resets neither.
- Two panes can show the same session in different views at the same time.
- Every turn has a **work mode**. The gateway on the Mac enforces each one:

  | Mode | What the Mac allows |
  | --- | --- |
  | `plan` | Read-only. No commands. This is the default. |
  | `evaluate` | Reads, and runs only the verification commands on the gateway's permitted list. It cannot edit. |
  | `build` | Edits files only inside a workspace you registered for Build on the Mac, and runs only permitted commands. It never pushes, deploys or publishes. |

- **Approval binding.** A `build` turn, or any turn that requests commands, opens **Approve this exact request**. It shows the Mac, the session, the workspace, the mode, the commands and the exact JSON body. Approving sends that body and nothing else.
- Before anything is sent, the desktop refuses commands the gateway would also refuse: anything containing `push`, `deploy`, `publish`, `release`, `sudo`, `rm -rf`, `curl`, `ssh` or `scp`.
- **Stop** ends the stream. Dropping the connection makes the gateway end the Claude Code process.

Keyboard: <kbd>Ctrl</kbd>/<kbd>⌘</kbd>+<kbd>Enter</kbd> sends or reviews in a pane, <kbd>Ctrl</kbd>/<kbd>⌘</kbd>+<kbd>2</kbd> opens this view.

### Cyberdeck Map

This view is Plan Studio on a large screen.

- **Layout.** The start card is on the left, the protected end on the right and steps in between. Conditional links are colour-coded (advance, success, failure, depends on, reassess), and feedback loops are drawn as arcs.
- **Editing.** You edit a **draft**. Save is explicit and refuses an invalid plan. Discard returns to the saved version.
- **Card inspector.** Select a card to:
  - rewrite its instruction;
  - set its role and state;
  - nest it under another step;
  - add or remove links.
- **Protected end condition.** Changing the end condition opens a confirmation. Agents can never change it.
- **Moving plans between devices.** **Import** accepts plan JSON from the phone or another desktop and checks it against the shared contract. An invalid plan is refused, not repaired. **Copy plan JSON** exports a plan.
- **Limits.** The same as the phone: 32 cards, 128 links, 120-character titles and 8,000-character instructions.

Keyboard: <kbd>Ctrl</kbd>/<kbd>⌘</kbd>+<kbd>3</kbd> opens this view. Cards can be focused with <kbd>Tab</kbd> and selected with <kbd>Enter</kbd>.

## Explore Mode

Explore Mode is the app explaining itself. Open it with the compass button at the bottom of the rail (or **Take the guided tour** in the browser preview). It walks through what NetRunner is, Stella, plans, Multi-Terminal, your devices, the app's architecture and the three privacy environments, with three guided example workflows and a glossary. Every explanation has Simple, Detailed and Technical depths.

Everything in Explore Mode is simulated and labelled so. It uses no backend: entering it contacts no model, Mac or ARC server, reads no credential and changes no saved data, and tests enforce that. Where it demonstrates a safety rule, it runs the same rule operating mode uses, on made-up input. See [Docs/explore](../Docs/explore/README.md).

## Install

Each CI run on `main`, and each pull request that touches the desktop, builds installers for all three platforms. To download them:

1. Open the **NetRunner Desktop** workflow under the repository's **Actions** tab.
2. Choose a successful run.
3. Download the artifact for your platform: `netrunner-desktop-macOS`, `netrunner-desktop-Windows` or `netrunner-desktop-Linux`.

| Platform | File | First launch |
| --- | --- | --- |
| macOS (Apple silicon) | `NetRunner_0.1.0_aarch64.dmg` | The build is unsigned. Open the disk image, drag NetRunner to Applications, then Control-click the app, choose **Open** and confirm. |
| Windows 10 or 11 | `NetRunner_0.1.0_x64_en-US.msi` or `NetRunner_0.1.0_x64-setup.exe` | SmartScreen may warn about an unrecognised app: choose **More info**, then **Run anyway**. WebView2 is installed automatically if it is missing. |
| Linux (x86-64) | `.AppImage`, `.deb` or `.rpm` | AppImage: `chmod +x NetRunner_*.AppImage` and run it. Debian or Ubuntu: `sudo apt install ./NetRunner_*.deb`. Saving credentials needs a Secret Service, such as GNOME Keyring or KWallet. |

Signed, notarised builds and a release page are planned; see [What works today](#what-works-today).

## Connect it

Everything starts local. Open **Connections**, the plug icon at the bottom of the left rail.

**Stella's model**
- **Ollama on this computer:** install [Ollama](https://ollama.com), run `ollama pull llama3.2`, then choose the model here. The address must be on this computer (`localhost`, `127.0.0.1` or `[::1]`).
- **Paired Mac:** choose a paired Mac and one of its models.

**Paired Macs (NetRunner Gateway)**
1. On the Mac, run NetRunner Gateway (see [`MacGateway/`](../MacGateway)). It listens on port 18080.
2. Enter the Mac's address, for example `192.168.1.20:18080` or `studio.local:18080`, and choose **Pair**.
3. This computer shows a 6-digit code. The Mac asks whether to allow it and shows its own code: allow it only if the codes match.
4. Type the code your Mac showed into this computer. Only then is the pairing saved. This computer's private key stays in its credential store.

Only addresses on this computer, the local network, a link-local address, a `.local` name or a tailnet (`100.64.0.0/10`, `*.ts.net`) are accepted. The transport is plain HTTP, but every request after pairing is sealed with HPKE so only the paired Mac can read it, and every answer is authenticated frame by frame ([nr-gateway/1](../Docs/GATEWAY_CHANNEL.md)). There is no bearer token, and a pairing saved by an older version is refused and never sent: forget that Mac and pair again.

**ARC (read-only)**
1. Turn on **Use ARC**.
2. Enter the ARC gateway's `https://` address.
3. Paste its bearer token: 32 to 4,096 printable characters. It goes straight to the credential store and is never shown again.
4. **Observe** reads any of the twelve observations, the same ones the phone has.

The ARC side is `netrunner_gateway/` in the [ARC repository](https://github.com/CoinClubQuincy/Augmented-Runtime-Command-Control-Server).

## Security model

| Concern | How the desktop handles it |
| --- | --- |
| Network access | The web view cannot make requests: its content security policy allows only IPC to the Rust core. Every request is a named Rust command that checks its destination first. |
| Where it may connect | Gateway: loopback, private LAN ranges, link-local, `.local`, tailnet. Ollama: loopback only. ARC: `https` only, with no credentials, path, query or fragment in the address. Everything else is refused. |
| What it may ask ARC | Only `GET /v1/status`, `/v1/capabilities`, `/v1/jobs`, `/v1/observe/<one of 12>` and `/v1/events/<cursor>`. It never submits or cancels jobs. |
| Redirects and size | Redirects are never followed. Responses are capped: ARC 256 KiB, model lists 1 MiB, a streamed reply 64 MiB. |
| Credentials | The gateway device key (nr-gateway/1) and the ARC token live in the macOS Keychain, the Windows Credential Manager or the Linux Secret Service. The web view can store or forget one and ask whether one exists. It can never read one back. Credentials never appear in plans, sessions, settings or model messages. |
| Local data | The conversation, plans, sessions and settings are JSON files in the app's data directory, written atomically. A file that fails to load is set aside and never overwritten in that run, so a corrupted file is never silently replaced. |
| Agent work | `plan` mode is read-only. `build` turns and command requests need approval of the exact request body. The gateway on the Mac enforces workspaces, permitted commands and the never-push/deploy/publish rule independently. |
| Native surface | No shell, filesystem, opener or updater plugin is enabled. The complete list of native commands is in [`src-tauri/src/lib.rs`](src-tauri/src/lib.rs). |

Report vulnerabilities privately; see [SECURITY.md](../SECURITY.md).

## Architecture

```mermaid
flowchart TB
  subgraph WebView["Web view (React + TypeScript)"]
    Views["Views<br/>StellaChat · MultiTerminal · CyberdeckMap · Connections"]
    State["lib/state.tsx<br/>conversation · plans · sessions · settings"]
    Contracts["contracts/<br/>graph.ts · session.ts · arc.ts"]
    BackendTS["lib/backend.ts<br/>native or demo backend"]
    Views --> State --> BackendTS
    Views --> Contracts
  end
  subgraph Core["Rust core (src-tauri)"]
    Cmds["commands.rs<br/>the only native surface"]
    Endpoints["endpoints.rs<br/>where it may connect"]
    Secrets["secrets.rs<br/>OS credential store"]
    Store["store.rs<br/>atomic JSON documents"]
    Cmds --> Endpoints
    Cmds --> Secrets
    Cmds --> Store
  end
  BackendTS -- "invoke + streaming channel" --> Cmds
  Cmds -- "HTTP, no redirects, capped" --> Net["Gateway · Ollama · ARC"]
```

- **`src/contracts/`** holds pure TypeScript ports of the phone's contracts. It has no React and no I/O, so it is easy to test against the Swift originals.
- **`src/lib/backend.ts`** is the single boundary between the interface and the outside world. In the app it calls Rust commands. In an ordinary browser it uses an offline demo backend that labels everything as demo data.
- **Streaming.** `chat_start` returns a stream id at once, then sends raw server-sent-event text to a Tauri channel, always cut on line boundaries. The interface decodes it with the same rule as `NetRunnerSSE.delta` on the phone. `chat_cancel` aborts the stream.

## Shared contracts with the phone

| Contract | Phone (Swift) | Desktop (TypeScript) | Proof |
| --- | --- | --- | --- |
| Planning graph | `Tools/NetRunnerGoalGraph.swift` | `src/contracts/graph.ts` | Both test every file in [`Docs/contracts/fixtures/`](../Docs/contracts/fixtures). Schema: [`netrunner-goal-graph.schema.json`](../Docs/contracts/netrunner-goal-graph.schema.json) |
| Agent sessions and gateway turns | `Tools/NetRunnerAgentSessions.swift`, `MacGateway/.../ClaudeCodeProvider.swift` | `src/contracts/session.ts` | Request-builder and SSE tests in `session.test.ts` |
| ARC observations and transport rules | `Tools/ArcBridge.swift` | `src/contracts/arc.ts`, `src-tauri/src/endpoints.rs` | `arc.test.ts` reads the observation list out of the Swift source and compares it |
| Gateway channel nr-gateway/1 | `LLM/Backends/Remote/GatewayChannel.swift`, `GatewayClient.swift`, `LANBinding.swift` | `src/contracts/channel.ts`, `gatewayClient.ts`, `pairing.ts` (tested reference); `src-tauri/src/channel.rs`, `gateway.rs` (app, uncompiled) | `channel.test.ts` reads the Swift test vectors out of `GatewayChannelTests.swift` and matches every one |

Read [Docs/contracts/README.md](../Docs/contracts/README.md) before changing a contract.

## Build from source

Requirements:
- Node.js 22.
- pnpm 9. Corepack picks the right version from `package.json`.
- Rust (stable, 1.77.2 or later).
- The [Tauri prerequisites](https://tauri.app/start/prerequisites/) for your platform:
  - macOS: Xcode Command Line Tools.
  - Windows: Microsoft C++ Build Tools and WebView2.
  - Linux: `libwebkit2gtk-4.1-dev libxdo-dev libssl-dev libayatana-appindicator3-dev librsvg2-dev libdbus-1-dev pkg-config`.

```bash
cd Desktop
corepack enable
pnpm install
pnpm tauri dev      # run the app with hot reload
pnpm tauri build    # build installers into src-tauri/target/release/bundle/
```

## Test

```bash
cd Desktop
pnpm typecheck                          # strict TypeScript
pnpm test                               # contract and unit tests, including the shared plan fixtures
pnpm build                              # production interface bundle
(cd src-tauri && cargo test)            # Rust: endpoint, ARC path, token and storage rules
```

The phone checks the same plan fixtures:

```bash
python3 Scripts/netrunner_preflight.py --swift-tests
```

CI ([`.github/workflows/netrunner-desktop.yml`](../.github/workflows/netrunner-desktop.yml)) does the following:
- runs the interface checks on Linux;
- runs `cargo test` and builds installers on macOS, Windows and Linux;
- uploads the installers.

## Try it without installing

```bash
cd Desktop && pnpm install && pnpm dev
```

Open <http://localhost:1420>. In a browser the app runs on the **demo backend**: replies, the paired Mac and ARC are simulated so every view can be explored offline. A banner and a badge say so on every screen. Nothing in demo mode touches the network. Demo data is kept in the browser's local storage, under keys that start with `netrunner.demo.`.

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| "Ollama is not running on this computer." | Start Ollama (`ollama serve`) and choose **Refresh** in Connections. |
| "NetRunner Gateway is reached on this computer, the local network or a tailnet only." | The address is public. Use the Mac's LAN address, `.local` name or tailnet address. |
| Pairing waits and then fails | The request needs approval on the Mac within about two minutes. Check that the gateway is running and that nothing blocks port 18080. |
| "Something at the Mac's address refused…, but it could not prove it is your Mac" | An unsealed refusal. The pairing is kept. If the Mac's owner revoked this computer, forget the Mac and pair again. |
| "This pairing is from an older NetRunner version or is missing." | The credential is a pre-nr-gateway/1 token or was removed from the system store. Forget the Mac and pair again. |
| Linux: "The system credential store is unavailable" | No Secret Service is running. Install and unlock GNOME Keyring or KWallet. |
| "Your saved plans could not be read…" | The file in the app data directory is not valid. It is left untouched for you to inspect, and the app will not overwrite it in this run. |

App data directory:
- macOS: `~/Library/Application Support/io.github.coinclubquincy.netrunner/`
- Windows: `%APPDATA%\io.github.coinclubquincy.netrunner\`
- Linux: `~/.local/share/io.github.coinclubquincy.netrunner/`

## Project layout

```text
Desktop/
├── src/
│   ├── contracts/        graph.ts, session.ts, arc.ts, channel.ts + gatewayClient.ts + pairing.ts (nr-gateway/1 reference) and their tests
│   ├── lib/              backend.ts (native or demo), state.tsx (documents), stella.ts
│   ├── components/       GraphCanvas.tsx (plan map), ui.tsx (dialog, icons)
│   ├── views/            StellaChat, MultiTerminal, CyberdeckMap, Connections
│   ├── explore/          Explore Mode: content, simulations, chapters (no backend access)
│   ├── App.tsx           shell, navigation, shortcuts
│   └── styles.css        design tokens from the founder UX reference
├── src-tauri/
│   ├── src/              lib.rs (command list), commands.rs, channel.rs + gateway.rs (nr-gateway/1), endpoints.rs, secrets.rs, store.rs
│   ├── capabilities/     the window's permissions (core only)
│   ├── icons/            generated from the iOS app icon
│   └── tauri.conf.json   window, CSP and bundle settings
└── package.json
```

NetRunner Desktop is NetRunner original work, licensed under the [Common Public Attribution License 1.0](../LICENSES/CPAL-1.0.txt) (CPAL-1.0). Applications that include it must show "NetRunner — Developed by R. Quincy Jones." with a link to the repository when they launch; the app does this in its status line. It contains no PhoneClaw code. See [LICENSING.md](../LICENSING.md).
