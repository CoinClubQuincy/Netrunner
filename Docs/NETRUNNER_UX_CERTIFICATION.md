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
  `Documents/nr-perf.log`, focused founder sessions for Face ID, real speech and pairing.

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
| 2.06 | Leave and return; work continues | NOT RUN | NOT RUN | |
| 2.07 | Stop one; others unaffected | NOT RUN | NOT RUN | |
| 2.08 | Disconnect / reconnect reconcile | NOT RUN | NOT RUN | |
| 2.09 | History survives restart | NOT RUN | NOT RUN | |

## Journey 03 — Cyberdeck

| # | Checkpoint | Simulator | iPhone / Mac | Evidence |
|---|---|---|---|---|
| 3.01 | Voice → Stella creates a plan | PASS 11-30 (pasted text; plan saved, 1 skill, no Mac tool) | FAIL 11-30 (tool not exposed; fixed 56057ba, retest) | sim 20261130-1556 |
| 3.02 | Board shows start / middle / end | PASS 11-30 (column: start, 2 steps, evaluation, protected end) | NOT RUN | sim 20261130-1556 |
| 3.03 | Edit a card by voice; add a plan | NOT RUN | NOT RUN | |
| 3.04 | Map mirrors the Board | PASS 11-30 (new plan node under Plans on Map; same plan on Board) | NOT RUN | sim 20261130-1556 |
| 3.05 | Authorize scope once (Face ID) | NOT RUN | NOT RUN | |
| 3.06 | Run automatically | NOT RUN | NOT RUN | |
| 3.07 | Start conditions read-only; build edits repo | — | PASS 11-30 Mac harness | 20261130-gateway-http |
| 3.08 | Evaluation catches defect; returns to build | — | PASS 11-30 Mac harness (2 loops) | 20261130-gateway-http |
| 3.09 | Interrupt, reopen, recover run; no duplicates | — | PASS 11-30 Mac harness | 20261130-gateway-http |
| 3.10 | Independent verification of final software | — | PASS 11-30 | independent-check.txt |
| 3.11 | Whole journey driven from the phone UI | — | NOT RUN | |

## Journey 04 — Quickhacks
4.01–4.12 (library, activate into Stella, execute, create by voice, modify, version, scope,
unsupported/denied/failed/interrupted): NOT RUN.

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
