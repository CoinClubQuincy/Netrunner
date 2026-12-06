# Explore Mode

Explore Mode is NetRunner Desktop explaining itself. It is a guided, interactive demonstration for someone who has never used a terminal, a local model or a coding agent.

| | Purpose |
| --- | --- |
| [README](../../README.md) | Understand NetRunner from the outside |
| **Explore Mode** | Understand it from the inside, with nothing at stake |
| Operating mode | Use it for real, with your own models, Mac and ARC |

Open it with the compass button at the bottom of the left rail, or **Take the guided tour** in the browser preview. **Exit Explore** returns to exactly where you were.

## Chapters

| Chapter | What the reader can do |
| --- | --- |
| What NetRunner is | The idea, the five principles, and what the project has actually verified (from the README status table) |
| Meet Stella | Ask scripted questions, switch between a model on this computer and a paired Mac to see where words go, and try the simulated microphone |
| Cyberdeck Explorer | Play a plan run step by step: steps, a failed independent check, a retry, and the protected end condition |
| Terminal Explorer | Two simulated sessions side by side; review the exact request of a build turn; type a command and see whether the app's real rule allows it |
| Devices and infrastructure | Select the phone, desktop, Mac, ARC or model services; check whether an ARC address would be accepted |
| Architecture | Select each part of the desktop app, or follow one message from the window through the native core |
| Privacy and environments | Switch between Offline, Connected and Extended and see exactly what can leave the device |
| Example workflows | Three guided stories: a verified photo backup, a coding fix with exact approval, and a read-only server check |
| Glossary | Every term, with the ones shared with ARC marked |

Every explanation has three depths: **Simple** (no background needed), **Detailed** and **Technical**. Underlined words, cards and diagram parts open an explanation in the side panel. **Read aloud** speaks the chapter introduction with a voice installed on the computer; online voices are never used.

## Simulation guarantees

Explore Mode must be safe to open on any machine, with no setup.

- **No backend.** `Desktop/src/explore/` never imports the backend, the app state, Tauri or the Stella client, and never calls `fetch`, storage, the microphone or sockets. `explore.test.ts` fails the build if that changes.
- **No external actions.** Opening it, and anything done inside it, contacts no model, Mac or ARC server, reads no credential and writes no saved data. The browser-preview check recorded zero network requests while every chapter was exercised.
- **Real rules, made-up data.** Where a demonstration shows a safety rule (refused commands, approval of the exact request, which ARC addresses are accepted, plan validation), it calls the same function operating mode uses, on simulated input. The result is displayed and never sent.
- **Labelled.** The header says *Simulated · nothing here is real or sent anywhere*, and each demonstration carries a *Simulated* tag.

## Simulated versus verified

Explore Mode acts things out, so it also says what is real. Its evidence labels are the README's evidence levels:

| Label | Meaning |
| --- | --- |
| Simulated here | Acted out inside Explore Mode with made-up data |
| In the code | Written and reviewed (SOURCE), not yet seen working against a real service |
| Unit tested | Automated tests check the behaviour |
| Built in CI | Built and tested on every change |
| On a device | Observed on a physical iPhone |
| Live | Observed against a real external service |
| Planned | On the roadmap, not built |

`CAPABILITIES` in [`content.ts`](../../Desktop/src/explore/content.ts) mirrors the README status table. Change both together; the tests refuse a capability that claims more than the README (for example, ARC observations as live).

## Shared vocabulary with ARC

ARC has a complementary Explore Mode. The two use the same words with the same meanings: graph, end condition, independent evaluation, approval, receipt, evidence level, simulated, authority and ARC. See [VOCABULARY.md](VOCABULARY.md). Each repository keeps its own copy and tests it; neither depends on the other.

## Changing Explore Mode

- Text lives in [`content.ts`](../../Desktop/src/explore/content.ts) as plain data, so it can be reviewed like documentation. Simulations are pure functions in [`simulation.ts`](../../Desktop/src/explore/simulation.ts).
- Write the `simple` layer for someone with no technical background. Put protocols, file names and limits in `technical`.
- Never present simulated output as a result. If a capability's evidence changes, update the README status table, the acceptance ledger and `CAPABILITIES` in the same pull request.
- Run `cd Desktop && pnpm typecheck && pnpm test`.
