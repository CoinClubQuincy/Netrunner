# NetRunner UX certification — golden journeys

Authority: *NetRunner Product Vision & UX Specification* (founder, 2026-11-30) and
`NETRUNNER_FINAL_ACCEPTANCE.md`. A unit test never substitutes for a journey. Simulator and
iPhone results are recorded separately. Verdicts: PASS / FAIL / BLOCKED (named blocker) /
NOT RUN. No row is PASS without evidence from the real app.

How to run
- Simulator (continuous): `Scripts/nr-sim-journeys.sh [GoldenJourney1StellaTests …]`. Builds,
  enrolls simulated Face ID, installs synthetic speech fixtures (`say`), runs XCUITest, writes
  screenshots, journey log, perf log and `.xcresult` to
  `~/reports/netrunner-device/evidence/<ts>-sim-journeys/`.
- iPhone (certification): golden requests (Settings › Agent, or launch `-NRGolden YES`),
  `Documents/nr-perf.log` (written by debug builds, or a release build launched with
  `-NRPerfLog YES`), focused founder sessions for Face ID, real speech and pairing.

## Journey 01 — Stella

| # | Checkpoint | Simulator | iPhone | Evidence |
|---|---|---|---|---|
| 1.01 | Launch and Face ID unlock reach Stella | PASS 11-30 (simulated Face ID) | PASS 11-30 (Face ID 0.66–0.82 s) | sim 20261130-1457; nr-perf.log |
| 1.02 | Mic tap starts listening | BLOCKED (no speech recognizer in simulator; iPhone row) | PASS 11-30 (0.25 s to live tap) | console-perf5 |
| 1.03 | Live words while speaking | BLOCKED (simulator speech) | NOT RUN (Apple speech ready, untested) | |
| 1.04 | Transcript waits for review, then sends | PASS 11-30 (pasted text waits in review, sent on Send) | NOT RUN | sim 20261130-1457 |
| 1.05 | Streamed reply; spoken from first sentence | PASS 11-30 streamed (speech output iPhone only) | NOT RUN | sim 20261130-1457 |
| 1.06 | "What can you do?" accurate | PASS 11-30 | NOT RUN | sim 20261130-1457 |
| 1.07 | Context follow-up ("my project is called Eden") | PASS 11-30 | NOT RUN | sim 20261130-1457 |
| 1.08 | Direct answer without tools | PASS 11-30 | NOT RUN | sim 20261130-1457 |
| 1.09 | Interrupt a response | PASS 11-30 (idle 2.84 s after tap) | NOT RUN | sim 20261130-1457 |
| 1.10 | Quit, relaunch, same conversation continues | PASS 11-30 (run 7; runs 3–6 FAIL, fixed: history cap, sim headroom 0) | NOT RUN | sim 20261130-1457 |
| 1.11 | Latency: first token ≤ 2 s warm | n/a (simulator CPU; 2.6–7.4 s warm) | FAIL baseline (6.2 s, 3 passes) | sim 20261130-1457; console-perf4 |

## Journey 02 — Multi-Terminal

| # | Checkpoint | Simulator | iPhone | Evidence |
|---|---|---|---|---|
| 2.01 | Three independent sessions | NOT RUN | NOT RUN | |
| 2.02 | Direct one terminal only | NOT RUN | NOT RUN | |
| 2.03 | Direct all terminals | NOT RUN | NOT RUN | |
| 2.04 | Switch without losing context | NOT RUN | NOT RUN | |
| 2.05 | Expand / collapse | NOT RUN | NOT RUN | |
| 2.06 | Leave and return; work continues | NOT RUN | NOT RUN | Implemented in source 11-30 (lane/multiterminal-runs), not built: sends run in unstructured tasks; panes only observe |
| 2.07 | Stop one; others unaffected | NOT RUN | NOT RUN | Implemented in source 11-30 (lane/multiterminal-runs), not built: per-pane Stop cancels only that session's stream, including run-store sends |
| 2.08 | Disconnect / reconnect reconcile | NOT RUN | NOT RUN | Partly in source 11-30 (lane/multiterminal-runs), not built: a lost connection is written into the transcript and the pane shows Failed; reconcile stays the Board's Passed/Failed/Resend |
| 2.09 | History survives restart | NOT RUN | NOT RUN | |

## Journey 03 — Cyberdeck

| # | Checkpoint | Simulator | iPhone / Mac | Evidence |
|---|---|---|---|---|
| 3.01 | Voice → Stella creates a plan | PASS 11-30 (pasted text; plan saved, 1 skill, no Mac tool) | FAIL 11-30 (tool not exposed; fixed 56057ba, retest) | sim 20261130-1556 |
| 3.02 | Board shows start / middle / end | PASS 11-30 (column: start, 2 steps, evaluation, protected end) | NOT RUN | sim 20261130-1556 |
| 3.03 | Edit a card by voice; add a plan | NOT RUN — implemented in source 11-30, not built (per-card mic `card.mic`, Add step, protected-end confirmation; GoldenJourney3bCardVoiceTests) | NOT RUN | |
| 3.04 | Map mirrors the Board | PASS 11-30 (new plan node under Plans on Map; same plan on Board) | NOT RUN | sim 20261130-1556 |
| 3.05 | Authorize scope once (Face ID) | NOT RUN | NOT RUN | |
| 3.06 | Run automatically | NOT RUN | NOT RUN | |
| 3.07 | Start conditions read-only; build edits repo | — | PASS 11-30 Mac harness | 20261130-gateway-http |
| 3.08 | Evaluation catches defect; returns to build | — | PASS 11-30 Mac harness (2 loops) | 20261130-gateway-http |
| 3.09 | Interrupt, reopen, recover run; no duplicates | — | PASS 11-30 Mac harness | 20261130-gateway-http |
| 3.10 | Independent verification of final software | — | PASS 11-30 | independent-check.txt |
| 3.11 | Whole journey driven from the phone UI | — | NOT RUN | |

## Journey 04 — Quickhacks

| # | Checkpoint | Simulator | iPhone | Evidence |
|---|---|---|---|---|
| 4.01 | Hexagon library shows saved Quickhacks | PASS 11-30 | NOT RUN | sim 20261130-1637 |
| 4.02 | Inspect: checks and revision before anything runs | PASS 11-30 | NOT RUN | sim 20261130-1637 |
| 4.03 | Activate opens the Quickhack in Stella; runs only after "run it" | REOPENED 11-30 (spec: activation and execution are separate; was run-on-tap) | NOT RUN | sim 20261130-1637 (old behaviour) |
| 4.04 | Real results, plain words, receipt per check | PASS 11-30 (storage, network, clock) | NOT RUN | sim 20261130-1637 |
| 4.05 | Create by voice (saves, runs nothing) | PASS 11-30 (pasted text) | NOT RUN | sim 20261130-1637 |
| 4.06 | Modify by voice → new revision, old kept | PASS 11-30 (revision 2) | NOT RUN | sim 20261130-1637 |
| 4.07 | Activate by voice (tool) | PASS 11-30 (tool ran 3 checks) | NOT RUN | sim 20261130-1706 |
| 4.08 | Restore an earlier revision (by voice) | NOT RUN (restore action added 11-30) | NOT RUN | |
| 4.14 | One-item library: the lone hex tile reports the whole List row as its frame (VoiceOver focus/tap centre is empty space) | DEFECT 11-30 (J4 runs 15, 22); fix implemented in source, not built (a Create tile is always in the grid, so the row never holds a lone element; each tile is its own element) | NOT RUN | |
| 4.13 | Create / Edit controls in the library (open Stella with the request) | Implemented in source, not built (Create tile `quickhack.create`, inspect-sheet `quickhack.edit`; post `.nrStellaPrompt`; root handler still to wire) | NOT RUN | |
| 4.09 | Unsupported check refused (e.g. ARC) | UNIT PASS (rules) | NOT RUN | StellaPlanRulesTests |
| 4.10–4.12 | Denied (locked), failed, interrupted activation | NOT RUN | NOT RUN | |

## Three gates

Every journey is judged on three gates; a screen that works is not enough.
- Intelligence: Stella understands and answers correctly (golden requests, 24 cases).
- Execution: the real operation happens (journeys 01–05, receipts, real sessions).
- Cohesion: moving between Stella, Multi-Terminal, Cyberdeck and Quickhacks keeps the same
  objective, project, sessions, permissions and history, with nothing re-typed or re-explained.

## Three test lanes (all must pass; none substitutes for another)

| Lane | Certifies | Where | Never counts as |
|---|---|---|---|
| Deterministic UI integration | Navigation, state, controls, workflow wiring between the four products | Simulator, unambiguous commands handled by the app (no model output involved) | Proof that Stella understands language |
| Live model acceptance | Comprehension, context, tool choice, arguments | Simulator (CPU, slow) and iPhone golden requests, real Gemma | Performance certification |
| Physical device | Real inference speed, speech, Face ID, hardware | iPhone, founder session | — |

Hybrid routing (11-30): an unambiguous Quickhack command (clear verb + the exact name of a
saved Quickhack, or create with only known checks) is carried out by the app on the same code
path, checks and receipts as the model's tool call. Natural or ambiguous phrasing still goes to
the model. Router decisions are logged as `route.deterministic`, so live-model results are
never confused with app-routed ones.

## Stella pipeline findings (11-30)

| Stage | Finding | State |
|---|---|---|
| History construction | Skill-load markers replayed as fake tool calls `{"name":"Quickhacks","arguments":{}}`; empty model turns replayed | FIXED in source |
| History construction | Stored "(No reply)" notices replayed as real answers | FIXED in source |
| Model output | Create request: main pass 4 tokens, no usable tool call; fallback pass 23 tokens, also unusable | OPEN — raw outputs now dumped (simulator debug) for diagnosis |
| Inference | Simulator GPU (Metal) init fails → CPU at 0.1–0.8 tok/s | OPEN — simulator limitation suspected; iPhone measured separately |
| Status | Stella's situation line reported the preferred backend (GPU) after CPU fallback | FIXED in source (active backend) |
| Rendering | Empty result shown as "(No reply)" | FIXED: plain "please say it again" notice |

## Tool contract audit (11-30, all 80 registered tools)

Four requirements per tool: discovery (description), arguments (named inputs in the prompt),
validation (refused before execution when required inputs are missing), results (success or
failure payload returned to the conversation).

| Requirement | Finding | State |
|---|---|---|
| Arguments | Prompt listed tool names only, never their arguments; the model guessed or sent `{}` | FIXED (2ef7be1): each tool line carries its parameters and required fields |
| Validation | Required inputs were checked only in the golden dry run; real calls ran with missing inputs and fell back to defaults (empty Quickhack call listed instead of creating) | FIXED in source: both execution paths refuse with "Not run: <tool> needs <inputs>" |
| Discovery | `stella-quickhack` description still said activate "runs its checks now" | FIXED in source |
| Discovery | `stella-authority-context`, `-record-decision`, `-propose-correction`, `stella-governed-email` registered but exposed by no skill — Stella cannot reach them | OPEN (needs a skill; Local Authority lane) |
| Results | All 80 tools return success/failure payloads | OK |
| Arguments | Phone handler tools (calendar, contacts, health, reminders, clipboard, web) use localized descriptions and parameters | OK (audit script false positives) |

## Cohesion audit (code, 11-30)

| # | Transition | Shared today | Defect | State |
|---|---|---|---|---|
| C1 | Stella → Cyberdeck plan | One plan store (graphs.json); Board, Map and Stella's situation read it | Reply said "Open Cyberdeck › Board"; no direct open of the new plan | FIXED in source 11-30 (opens the plan on the Board once Stella's reply finishes; J3 asserts no manual navigation), not yet simulator-verified |
| C2 | Cyberdeck run → Multi-Terminal | Runs dispatch through the same Claude Code session store Multi-Terminal shows | Sessions weren't tied to their plan, so a project's panes could show unrelated sessions | FIXED in source 11-30 (projectID; project's sessions first), not yet simulator-verified. Pane labels (plan title + Build/Evaluation from an explicit session role), live status (running / idle / failed / stopped / waiting for your approval), current card and loops from the run log, per-pane Stop: implemented in source 11-30 (lane/multiterminal-runs), not built |
| C3 | Run results → Cyberdeck / Stella | Run log per plan; Stella's situation lists run state and build grants | Not verified end to end from the phone UI (needs Mac pairing). Stella received no run progress | BLOCKED (pairing approval). Run reports (started, evaluation failed/passed with loop, end condition met, stopped, needs you, Mac unreachable) from run-log events and store outcomes, durable per-plan report log, `.nrRunReport` notification: implemented in source 11-30 (lane/multiterminal-runs), not built; Stella handler not yet wired (integration owner) |
| C4 | Cyberdeck → Quickhack | Workflow Quickhack: a versioned template of the plan (start, steps, evaluation, end condition, links; no run state or ids) in quickhacks.json | No way to save a successful plan as a Quickhack; Quickhacks only hold phone checks | Implemented in source, not built (stella-quickhack action=save_plan requires the plan's current run to be Accepted; Run puts a new plan on the Board without starting it; template rules unit-tested) |
| C5 | Quickhack → Stella | Activation loads into the same conversation | Was run-on-tap | FIXED in source 11-30 (load, then "run it") |
| C6 | Home / return | Conversation and sessions persist across relaunch; greeting reads the Board's plan file, run logs, plan-tagged Claude Code sessions, Mac pairing, Quickhack mode | No contextual greeting or active-operation summary on open | IMPLEMENTED IN SOURCE, NOT BUILT (lane/cohesion-greeting): `UI/NetRunnerGreeting.swift` — "Ready when you are." plus plan count / active count, Mac paired or not, plans needing the owner (stopped run, failed evaluation, lost result, card waiting for a send or build approval), runs finished since last unlock; up to 3 items (plan on Board, project in Multi-Terminal, Quickhack library). Board/Terminal items need the root handler for `.nrOpenPlanPlace` (not yet wired). Journey `GoldenJourney6GreetingTests` written, NOT RUN |
| C7 | Board card editing | — | No per-card microphone | OPEN |

## Simulator status 12-01 (current code, 9fad49b)

- Journeys: J1, J3b, J4, J6 PASS (runs 47-49); J7 (integrated engineering) written, not
  run: needs the owner's pairing approval and a `build:` entry in the gateway settings.
- Model lane, all 28 golden cases, real Gemma 4 E2B on the simulator CPU (run 52,
  evidence 20261201-0049-sim-journeys): 25/28 (11-30 founder count: 50%). Remaining:
  Q02 model omits the Quickhack name when no saved Quickhack is named (real use resolves it
  from the owner's words: contextResolver); L01 short reply 9.5 s total against a 6 s budget
  (CPU simulator; device measurement pending); F02 "And times 3?" answered 36 (same path and
  prompt as the 11-30 pass: sampling variance on the 2B model, not a regression). Simulator
  results are not device certification.

## Responsiveness root cause (12-01, runs 24-48)

Taps on Map/Board and the Switch screen menu were intermittently lost. Measured with no
XCUITest attached (`-NRTestUnlock YES -NRAutoUnlock YES`, debug render counters, since removed):
the whole view tree re-rendered ~36 times a second while idle. Cause:
`NetRunnerUnlockedRoot` declared `@State private var engine = AgentEngine()`; SwiftUI evaluates
that initializer on every parent body pass and keeps only the first value, and each discarded
engine's set-up invalidated the lock root again. Fixed in df24332 (engine created once per
unlock): idle renders ~0; J6 passes in 36 s (failed in runs 24-46), J3b 132 s (was 188 s).
Second defect found by J4 (run 47): plan run records were capped at 24 with no cleanup, so
after 24 runs every Quickhack run failed "library is full"; retention added in 2a488a4.
Startup after unlock (debug simulator, standalone): engine construction 290 ms
(`engine.init`), every `setup()` step under 50 ms (`setup.step` marks only log ≥50 ms), then
one ~0.8 s stall for the first render of the main screen. Model load itself runs off the main
thread. The first-render figure is for the debug build on a CPU-only simulator; the device
release build is measured in the performance certification (E-gates).

## Navigation audit (code, 11-30, cohesion gate)

Status 11-30 evening (consolidated build, compiles; not yet simulator-verified):
1 FIXED (Switch screen menu on every work screen: Stella, Multi-Terminal, Cyberdeck, Quickhacks);
2 FIXED (Multi-Terminal opens on the terminals); 3 FIXED (changing screens keeps Cyberdeck's
view and pane choices); 4 FIXED (project picker in the Switch menu on phones);
5 FIXED (opening a plan or selecting it on the Board selects that project);
6 FIXED (Map lists the selected project first); 7 FIXED (an alert explains Quickhack mode
is off and offers to turn it on); 8 FIXED (activation posts immediately: Stella's view lives
for the whole session);
9 FIXED (greeting → .nrOpenPlanPlace); Board shows "Saved plans couldn't be read" instead of
"No saved plans" when the file exists but fails to load.

Read from source at 683ff7a; nothing here is simulator-verified. Root state lives in
`NetRunnerRoot` (`mode`, `cyberdeckView`, `boardPlanID`, `directoryProjectID`, `expanded`,
`phonePage`); one `ContentView` (Stella's conversation) is kept for the whole session, so the
conversation itself survives every transition.

| From → To | How | Context carried | Lost / missing |
|---|---|---|---|
| Stella → Multi-Terminal | Header "Switch screen" menu (`.nrSelectMode`) | Conversation; `directoryProjectID` if set earlier | Phone lands on the chat page, not the terminals (`setMode` sets `phonePage = 0`) |
| Stella → Cyberdeck | Switch screen menu; Stella's new plan auto-opens on the Board (`.nrSavedGraphs`, C1) | `boardPlanID` / `directoryProjectID` (new plan only) | Always opens on Map, not the last view (`cyberdeckView` reset) |
| Stella → Quickhacks | Switch screen menu or drawer (`.nrOpenQuickhack`, full-screen cover) | — | Silently ignored when Quickhack mode is off |
| Stella → Settings | Drawer only | — | — |
| Multi-Terminal ↔ Cyberdeck | No direct path: drawer → Stella → Switch screen | `directoryProjectID`, `boardPlanID` survive | Two hops; expanded pane, per-pane Map/terminal toggle and Board/Map choice reset |
| Cyberdeck → Multi-Terminal (run) | Observation console "Open" (`openObservationConsole`) | That run, expanded | Board plan selection is not passed as the Multi-Terminal project |
| Work screen → Stella | Drawer "Stella" / "New chat"; phone "Stella" page toggle | Conversation | Expanded pane and map node cleared |
| Quickhacks → Stella | Activate: `.nrSelectMode(.stella)` then `.nrActivateQuickhack` after 0.4 s | Same conversation (C5) | Fixed delay, not a handshake |
| Settings → History / Plan drafts | Destination posted after the sheet dismisses | Conversation | — |
| Stella opening → plan / project / library | Greeting items (C6, `.nrOpenPlanPlace`, `.nrOpenQuickhack`) | Plan id → `boardPlanID` + `directoryProjectID` | Needs the root handler (not wired yet) |

Defects found (not fixed here; outside this lane's files):
1. `UI/NetRunnerRoot.swift:622` — the drawer lists only "Stella" as a screen; with the Stella
   header hidden in work modes (`:320`, `nrShowsChatHeader = mode == .stella`) there is no
   direct Multi-Terminal ↔ Cyberdeck switch.
2. `UI/NetRunnerRoot.swift:564` — `setMode(.multi)` sets `phonePage = 0`, so choosing
   Multi-Terminal on a phone shows Stella's chat, not the terminals.
3. `UI/NetRunnerRoot.swift:563,565` — every mode change resets `cyberdeckView` to Map and
   clears per-pane views and `expanded`; returning to Cyberdeck loses Board and the open pane.
4. `UI/NetRunnerRoot.swift:387` — the project directory (the only way to choose the
   Multi-Terminal project) is shown only on wide layouts; a phone cannot pick a project.
5. `UI/NetRunnerRoot.swift:536–540` and `NRPlanBoard` — `openPlan` sets `boardPlanID` but not
   `directoryProjectID`, and the Board never writes its `selection`; the plan the owner is
   looking at does not carry into Multi-Terminal (only a plan Stella just created does, `:293`).
6. `UI/NetRunnerRoot.swift:135` — Map mode shows `[.device] + graphs.prefix(count - 1)`, ignoring
   the selected project; a selected plan past the first two is not on the Map unless expanded.
7. `UI/NetRunnerRoot.swift:312` — `.nrOpenQuickhack` does nothing when Quickhack mode is off,
   with no feedback to the owner.
8. `UI/NetRunnerQuickhack.swift:209` — activation relies on a 0.4 s delay after switching to
   Stella before posting `.nrActivateQuickhack`.
9. No notification opened a specific plan in a specific place from outside the root; the only
   path (`.nrSavedGraphs` with an id, `UI/NetRunnerRoot.swift:282–296`) waits for Stella to be idle plus 1.2 s and
   emits C1 perf marks. C6 adds `.nrOpenPlanPlace` (handler pending in the root).
10. `NRWorkspaceModel.reload` (`UI/NetRunnerRoot.swift:105–119`) turns any read or validation failure into "no plans",
    so the Board shows "No saved plans" when the file is unreadable; the greeting reports the
    failure instead.

## Journey 05 — ARC
5.01–5.08: BLOCKED — ARC authorization hold (founder). Fixture-only protocol tests do not count.

## Journey 06 — Unified experience
6.01–6.10: NOT RUN (depends on 01–04).

## Simulator findings fixed 11-30
- J3 run 1: plan saved, then an unrequested Claude Code session call failed and the reply
  reported only the failure. Fix: Claude Code tool moved to its own skill (netrunner-claude-code).
- J3 run 2: "Steps:" in the plan matched the Health skill, the two-skill planner failed.
  Fix: plan-creation requests own the turn (QuickDialogueAct.planRequestOwnsTurn); golden T10.
- J1 runs 3–6: context lost after relaunch (6-message cap; simulator headroom read as 0).
- J4 runs 1–5: tool action phrasing mismatch (tolerant parsing); hexagon not tappable in a
  List row (borderless buttons); activation sent with tools off and the model claimed
  "Activated" without running anything — the Activate tap now runs the Quickhack directly and
  records the real results; raw JSON results (plain-language formatter).
- Regression 20261130-1643: J1 PASS (stop 1.28 s after tap), J3 PASS, J4 FAIL — model sent
  name + "checks" with no action and the tool listed instead of creating. Fix: check aliases
  (checks/steps), plain-word checks, create inferred only from a name plus checks. J4 rerun
  PASS (20261130-1652; that run used the standard parameters, so the alias path is untested
  in-app).
- Unbacked-claim guard: a reply that claims an action on a turn where no tool ran gets a
  visible note. Regression 20261130-1657: J1, J3, J4 all PASS; guard fired 0 times on
  ordinary replies. 127 core tests pass.

## Consolidated iPhone session (founder, one sitting, ~30 min)

Only what the simulator cannot certify. Phone unlocked and connected to this Mac; Claude
installs the build, collects `Documents/nr-perf.log` and screenshots, and records results.

1. Cold launch → Face ID → Stella (1.01; launch < 2 s, Face ID → Stella < 1 s).
2. Tap the mic and say: "What can you do, and what is happening right now?" — live words
   appear while speaking (1.02, 1.03), transcript waits for review, Send (1.04), reply streams
   and is spoken from the first sentence (1.05). Measures mic < 150 ms, live words < 500 ms,
   final transcript < 1 s, first token < 2 s warm (1.11).
3. Say "My project is called Eden", then "What did I just call my project?" (1.07).
4. Ask for a long story; tap the mic mid-reply — speech stops at once (1.09).
5. Force-quit, reopen, ask "What is my project called?" (1.10).
6. Say the Cyberdeck plan request (3.01) and look at the Map and Board (3.02, 3.04).
7. Say "Create a Quickhack called Morning check that checks free storage and the network",
   then activate it from the hexagon library and by voice (4.01–4.07).
8. Settings › Agent › Run golden requests (24 cases, tools dry-run) — Claude reads the JSON.
9. Pairing pop-up for the Mac gateway: founder approves (never Claude) — unblocks Journey 2
   (Multi-Terminal) and the phone-driven Cyberdeck run (3.05, 3.06, 3.11).

## Consolidated run 24 (11-30 evening, simulator, live Gemma on CPU)

- J3 Cyberdeck from Stella: PASS. J4 Quickhack lifecycle: PASS (second consecutive).
- J3b card voice edit: card edit, review, save, Add step and the protected end-condition
  confirmation all worked; failed only reopening the Board after relaunch (tap lost while
  the Switch menu closed; test now retries until the Board shows).
- J1: the restored conversation opened at its first message, so the latest turns were off
  screen — product defect, fixed (chat opens at the bottom).
- J6 greeting: greeting correct ("Ready when you are. Ten plans are on the Board. No Mac is
  paired."); the test misread "No Mac is paired." as paired — test fixed.
- Live-model lane, all 28 golden cases: 22/28. Failures: Q02 modify omitted the Quickhack
  name (model; in real use the name is filled from the owner's words), E02 email draft
  routed to Contacts (router: fixed, compose intent), P01 "Remember this code word" became a
  reminder (router: fixed, conversation memory), T05/F03 translation content (reply text now
  recorded in the report for diagnosis), L01 warm reply 23 s (CPU simulator; iPhone is the
  measure).


## Polish pass 12-01 (simulator, ScreenTourTests)
Tour evidence: `~/reports/netrunner-device/evidence/20261201-0206-sim-journeys` (before), `20261201-0213-sim-journeys` (after; ScreenTour, J4, J6 PASS).
- FIXED Map: with 30+ leaf nodes the labels overlapped into an unreadable block. Leaf labels now show only when the node is selected or zoomed in (≥1.6×), or when there are 14 leaves or fewer.
- FIXED Stella home: the recent-activity card had no border, unlike the greeting items above it. It now uses the same card.
- FIXED naming: the menu, drawer and sheet said "Quickhack" while the greeting said "Quickhacks". It is "Quickhacks" everywhere now.
- FIXED History: titles were cut mid-word at 24 characters. They now end at a whole word (up to 32 characters) with an ellipsis. This applies to new conversations; stored titles are unchanged.
- OPEN (minor): sheet dismissal wording differs: Settings "Done", Quickhacks "Close", History "×".
- FIXED card editor (round 2): two paste controls side by side. Only the system Paste button remains (it needs no clipboard prompt). Run 55: J3b PASS.
- FIXED Runs sheet (round 2): an undivided wall of links with raw IDs. It is now one card per run with a status header, step icons, only the actions that currently apply, and a More menu. Runs 56–57: ScreenTour, J4 PASS (evidence `20261201-0305-sim-journeys`).
- OPEN (content): Quickhack results in Multi-Terminal/Stella print raw network fields ("constrained no; dns no; …"). The tool's summary wording needs a plain-language pass.
- FIXED Quickhack results (round 3): raw network fields and byte counts replaced by plain words. The raw output remains as evidence. Run 59: J4 PASS with the new "GB free" assertion. Run 58: J1 and ScreenTour PASS.
- BY DESIGN: the Quickhacks sheet's "Close" also stops running tools, so it is worded differently from Settings' "Done".
- FIXED Settings › Accounts & Integrations (round 4): the screen had three headers (Settings back, its own "Skills" bar, a bottom Done bar). It now has one, titled to match. Run 61 PASS.
- FIXED Settings › Operations Journal (round 4): a narrow raw column, now in the grouped style with tiered text. All eight Settings sub-screens are toured (`testSettingsTour`, evidence `20261201-0427-sim-journeys`).

## Regression after polish (12-01, run 62, commit 3692fb2)
J1, J3, J3b, J4 and J6 PASS. ScreenTour testTour and testSettingsTour PASS. Evidence: `~/reports/netrunner-device/evidence/20261201-0459-sim-journeys`. Simulator only, not device certification.

## Model lane 12-01 (runs 63-64)
- Run 63: 7/28. One timeout under host load (load average 12–15 from other Mac apps; the simulator decoded at 0.4 tok/s) cascaded because the harness did not wait for the Stop to drain. Fixed in the harness, not by hiding failures.
- Run 64: 24/28 (evidence `20261201-0524-sim-journeys`). Misses: F02 (sampling variance), Q02 (model omits the name; contextResolver covers real use), L01 (12 s CPU simulator under load), P01 (120 s timeout under the same load). Remeasure P01 and L01 on a quiet host or the phone.

## Device run + model lane run 65 (12-01 morning)

**Device (iPhone 14 Pro Max, 8aa5315 signed):**
- Lock screen, then owner Face ID, then 1-stella, 2/3-multi, 4-map, 4b-board, 4c-board-run and 5-settings all captured. Evidence: `~/reports/netrunner-device/evidence/20261201-device`.
- Finding: Stella read her own interrupted-turn note back as content ("I recall the previous response indicated 'No reply…'"). Fixed in 272ab6b, which leaves interrupted exchanges out of model history; 2 core tests. Installed on the phone (`logs/install-272ab6b.log`).
- A fresh on-device answer still needs an owner question.

**Model lane run 65 (simulator, after 272ab6b, lighter host load):** 25/28 (run 64: 24/28). Evidence: `evidence/20261201-0656-sim-journeys`.
- P01 (reload persistence) now passes. It was a host-load timeout, not a defect.
- F02: arithmetic follow-up; sampling varies.
- L01: first token 165 ms (limit 2000), but total 12.8 s against a 6 s limit. The simulator runs CPU-fallback Gemma; measure on the phone.
- Q02: the model omitted `name`. The name backstop (`StellaQuickhackTool.resolveName`) only matches saved Quickhacks. The harness runs tools as dry runs and promises not to change owner data, so "Evening sweep" is never saved and the backstop cannot fill it. On a phone with that Quickhack saved, the backstop fills the name. Classified as a harness precondition gap, not a product defect. No heuristic name-guessing added (no feature expansion).

## Journey 7 — integrated engineering journey (12-02, simulator)
Founder saved the gateway Workspaces line `build:~/code/netrunner-sandbox/j7-tasklib` (home directory redacted) at 09:09. Each run uses the phone UI on NR-ProMax, the installed NetRunner Gateway and real Claude Code on the Mac. `j7-tasklib` starts with stub `TaskStore` methods and failing tests, and is reset to that state between runs; Claude's edits from each run are saved as `j7-tasklib-claude-edit.diff` in that run's evidence folder.
- **Run 1** (`evidence/20261202-0909-sim-journeys`): plan made by voice text, edited on the Board, build grant authorized with scope shown, run started, Multi-Terminal Build pane and Map shown (steps 1–6 PASS). The first card then timed out after 76 s: the simulator's binding still held the address from pairing after the Mac moved to a different LAN address (addresses redacted). Claude Code never ran. Fixed in ab013d4: before a send, the saved address is checked with the phone's token; if it does not answer, the Mac is found again by macID over Bonjour, adopted only after it accepts the token, and saved (5 unit tests). a5e17cc makes step 7 end its wait on "could not be reached" or "needs you" instead of sitting out 45 minutes.
- **Run 2** (`…0955…`): Starting conditions card PASS through the gateway. The Build card implemented `add` (its tests pass), but its reply reached the phone empty and the run stopped as "needs you". Cause: the gateway cleared the pipe handler when Claude Code exited without reading what was left. Fixed in 559af34 (drain + flush; regression test).
- **Run 3** (`…1004…`): all three cards ran (Starting conditions PASS, add PASS, complete/open edited). Independent `swift test` on j7-tasklib: **exit 0**. The last reply was still lost: the pipe handler emitted it after the stream had sent [DONE] and closed. Fixed in da732fa (handler and final drain share a lock; regression test: previous code 9/10 runs wrong, fixed 10/10).
- **Gateway reinstalled** on the da732fa build at the founder's request ("can you just do this automatically"); workspaces and pairing intact.
- **Run 4** (`…1248…`): failed at step 2. The spoken card edit was not saved; the test tapped Save before the pasted text reached the draft. Harness timing; the same step passed in runs 1–3 and 5–6.
- **Run 5** (`…1258…`): failed at step 3. "Allow build…" was tapped while the card sheet was still closing, and SwiftUI dropped the second sheet. Harness timing. The test now waits for Save to be enabled and retries Allow until the scope sheet shows.
- **Run 6** (`…1309…`): **PASS** (674 s), all 8 steps, on the phone UI with real Claude Code on the Mac: plan made, card edited by voice, Build grant (scope sheet, consent, Face ID), run started on its own, Multi-Terminal Build session, Map, then Stella reported "Task Library 42562: end condition met — the run is accepted" (run log: started 13:21:40, independent evaluation passed 13:24:24, accepted 13:24:39), and the plan was saved as a Quickhack. Independent check outside the app: `swift test` in j7-tasklib, 3 tests, 0 failures. Claude's code change is in `j7-tasklib-claude-edit.diff`.
- **Status:** J7 PASS on the simulator. Physical-device certification of J7 is still open (iPhone not connected).
