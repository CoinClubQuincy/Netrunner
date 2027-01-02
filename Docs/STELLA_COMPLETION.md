# Completing Stella

The order of work that takes Stella from tested parts to an assistant a person can talk to all day. The [master roadmap](NETRUNNER_MASTER_ROADMAP.md) stays the execution queue; this page says which of its parts come first and when one counts as done. Evidence levels are those of the [acceptance ledger](NETRUNNER_ACCEPTANCE_LEDGER.md).

## Goal

A person plans by talking to Stella. Her own thinking runs on local models, so the talk costs no paid usage. She keeps the thread, turns decisions into small exact tasks, hands each to a suitable worker and brings the answer back. Slow is acceptable. Invented is not.

The measure is paid usage for each finished task, before and with Stella. It is measured, never estimated.

## Base

Branches start from `stella/base`, which is commit `473fab05`. Work from other lines is not merged as a whole. A single commit may be taken when it passes the gate below unchanged; otherwise the part is written here.

## Gate for every change

1. A person can reach it in the app: a named button, sentence or event.
2. A test goes through the app's own path (`AgentEngine`, `ToolRegistry`, the live voice engine or a screen) and fails when the wiring is removed.
3. No fact without a source and its age. Without a source Stella says that she does not know or is not connected. Stand-in data stays in tests.
4. Stella's own reasoning never calls a paid model, not as a fallback either.
5. No private data, address, name, key or voice sample in this repository.
6. The lock, approvals, the offline switch and existing tests do not get weaker.

## The trial

`Scripts/trial/stella_trial.py` is the exam for S1 to S4 and for the parts of S5 and S6 that need no device. It talks to a program built from the app's own sources, invents its facts at the moment of the run, kills the program in the middle and cuts the network. Every check has to pass on every seed; there is no partial pass.

- `--self-test` proves that the exam can be passed and that it catches fourteen different kinds of cheating or error.
- `--wired FILE...` fails for a source file that only its own test uses.
- A run by the author is a rehearsal. The run that counts is made by a second person with seeds and sentences the author has not seen.

It proves the core, not the app: speech, calls, locks and answer times need a phone.

## Packages, in order

| | Package | Done when |
|---|---|---|
| S0 | Truth table: each existing part is connected, only tested, or missing, with file and function; outstanding fixes brought in with their tests; an unsigned build in CI | The table, green tests and one build log |
| S1 | Every question gets an answer or a plain reason; contacts and calendar work | Fifty questions through the real engine, none empty, none without a source or "I do not know" |
| S2 | Long planning talks on local models: the phone first, a person's own server for heavy questions | A one-hour transcript played back with zero paid calls, decisions of minute five still known |
| S3 | Subjects: notice a change, file the old one, bring it back, find facts through the index | Three changes and a return in one talk; nineteen of twenty old facts found with their source |
| S4 | Talk becomes tasks: goal, what to read, limits, proof wanted, suggested worker; the person edits and confirms | In nine of ten cases another worker can do the task without asking back |
| S5 | Front door: people, roles, servers and providers from the first line; what is live, stuck or needs me, with the age of each fact | A director and a resident each see only what is theirs |
| S6 | Coordination: pass words on, bring answers back, hand over, see stuck work, catch contradictions | Nine of ten planted contradictions caught, at most one false alarm, no task done twice |
| S7 | The call: answer time measured first during a locked ten-minute call, then live words, tappable parts, ending, ringing back, missed calls | No cut-off in ten calls with pauses; a missed call shows its notice within five seconds |
| S8 | Character: moods chosen from records, true facts only, an order is never delayed or changed; editable with preview, versions and undo; clean public presets | The test talks of the character suite pass |
| S9 | Siri, Action button, Dynamic Island, widgets, Shortcuts | Each opens the right place on a device |
| S10 | iPad, CarPlay, Watch, AirPods, Mac | Real targets that share the same records |
| S11 | Every function has a way that works when Stella is off or a model is missing | The same tasks finished without her |
| S12 | Weekly improvement: an approved correction becomes a test; a version that answers worse is not offered | A weekly report with right, wrong, unknown, seconds and usage |

Design and tests only, until a second reader is named: voice signature, approvals by face or watch, control of other apps.

S0 to S4 together are the first version for a person's hand.

## Status

Nothing on this page is built by this page. All packages are open.
