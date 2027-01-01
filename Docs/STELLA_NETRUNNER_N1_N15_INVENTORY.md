# Inventory: Netrunner with Stella, rows N1–N15

Written 1 January 2027, before any new code for these rows. Looked at `main` (`f4800ff`) and the 23 open pull requests on CoinClubQuincy/Netrunner. A specification is not evidence that something works. Status is **built**, **partial**, or **missing**.

Rule used: if a row is already done, say so with paths. Nothing below was rebuilt from a claim in a document alone.

## Open pull requests checked

| PR | Title | Relevance to N1–N15 |
| --- | --- | --- |
| #23 | Stella intelligence object | Partial for N2 index: local snapshot, keyword search, assignment leases. Not on `main`. |
| #12 | Agent sessions governed independently | Partial for N3: Mac agent sessions. ARC sessions remain held (`Tools/NetRunnerAgentSessions.swift` on main). |
| #24 | Gateway agent session tools | Partial for N3: ask/task on the Mac gateway, ships off, unwired. |
| #28 | Phone approval sheet logic | Partial for N10: Face ID then approve one Mac action; no voice approve. Logic only, no screen. |
| #25, #26 | Gateway screen control | Mac screen, not the iPhone. N11 is phone control. |
| #27 | Phone client for Mac Gateway tools | Mac tools from the phone, not App Intents phone control. |
| #6–#11, #13–#22, #29 | Desktop, Android, security, closure batches | No N1–N15 cure. |

No open PR is titled N1–N15. No file on `main` mentions those row numbers.

## Row table

| Row | Status before | Evidence |
| --- | --- | --- |
| N1 Base: ARC contract and shared screens; live / stuck / needs him, with age | **partial** | ARC transport and twelve read-only observations: `Tools/ArcBridge.swift`, `Docs/NETRUNNER_ARC.md`. Local greeting of plans that need the owner: `UI/NetRunnerGreeting.swift`. Situation line with no fact age: `Tools/StellaSituation.swift`. Missing: a briefing of live, stuck, and needs-him from ARC, each fact with its age; shared screens for that briefing. |
| N2 Context: subject change, file, bring back, index | **partial** | Continuity snapshot from the authority ledger: `Tools/StellaContinuityContext.swift`, `Docs/STELLA_CONTINUITY.md`. Local knowledge search: `Tools/StellaKnowledge.swift`. Session history recovery is open PR #15. PR #23 adds a local intelligence snapshot and keyword search, not on main. Missing: subject pages, change-of-subject filing, “back to X”, three-step index (sections 11–12). |
| N3 Ultimate supervisor | **partial** | Executive review loop: `Tools/StellaExecutiveReview.swift`. Delegated streams: `Tools/StellaDelegatedStreams.swift`. Mac Claude Code sessions: `Tools/NetRunnerAgentSessions.swift` (comment: ARC sessions remain held). Conflicting facts surfaced, not resolved: `Tools/StellaContinuityContext.swift`. Missing: pass words to the Supervisor, prepare handoff, stuck-session table (section 5), carry a task to the next session, push back on contradictions as N13 describes. |
| N4 The call | **partial** | Live voice, interruption, on-device speech: `Live/`, `Shared/Audio/StellaLiveTranscript.swift`. Audio background mode: `Info.plist` `UIBackgroundModes` = `audio`. Live Activity: `LiveLand/`. Missing: CallKit / LiveCommunicationKit, VoIP background mode, lock-screen call, locked ten-minute answer-time test. `Docs/STELLA_AUTH_NATIVE.md` says background voice continuation is not supported in locked mode. |
| N5 Components in the call | **missing** | IML is a plan only: `Docs/NETRUNNER_IML.md` gates I0–I8. No in-call approval, session, reading, or dashboard components. |
| N6 Ending, calling back, missed calls | **missing** | No hang-up-when-done, no Stella ring, no missed-call notification that opens the right chat. Persistence rules in section 17 are not in code. |
| N7 Ways to reach her | **partial** | App Intents and Shortcuts: `Tools/StellaAppIntents.swift`, `LiveLand/App/LiveLandShortcuts.swift` (Open Stella, LIVE mode, LiveLand). Launcher widgets: `LiveLand/Widget/LiveLandLauncherWidgets.swift`. Missing: “Hey Siri, call Stella”, Action button call, Dynamic Island call status such as “approval waiting”. |
| N8 Every Apple device | **partial** | iPad orientations in `Info.plist`. Watch/Ears plan and UI stubs: `Docs/NETRUNNER_COMPANIONS.md`, `Wearables/`. Mac gateway exists, no Stella call. `Docs/STELLA_AUTH_NATIVE.md`: CarPlay not enabled. Missing: iPad call, CarPlay, Watch call, AirPods locked-call test, Mac call. |
| N9 His voice only | **missing** | No registered voice signature, no “Is it quiet where you are?”, no sample-add flow. FluidAudio speaker IDs are TTS voice selection, not owner verification. Design and tests only this round. |
| N10 Approvals | **partial** | App unlock is Face ID: `Tools/StellaAppLock.swift`. PR #28: approve a Mac action only after a fresh Face ID check; words cannot approve. Missing: approval opened with Face ID as the N10 path, watch tap + second tap, never by voice, as a Netrunner contract. Design and tests only this round. |
| N11 Control of his phone | **partial** | App Intents and owner-named Shortcuts: `Tools/StellaAppIntents.swift`, `Tools/NetRunnerWorkspace.swift` (`NetRunnerShortcuts`). Screen seeing/tapping is not on the phone. PRs #25/#26 are Mac screen tools. Design and tests only; screen control stays a written plan, off by default. |
| N12 Everything works when Stella is off | **partial** | Local-first: `Docs/STELLA_MIGRATION.md`, `NetRunnerNetworkPolicy.remoteInferenceAllowed` is always false in `Tools/ArcBridge.swift`. Isolation default on. Greeting and Board read local stores without a model (`UI/NetRunnerGreeting.swift`). Missing: an explicit Stella-off switch and proof that Board, ARC observations, and approvals still run. |
| N13 Personality, ego | **missing** | Live persona name is “Stella” (`LLM/LiveVoice/LiveLocale.swift`). No seven moods, no mood-from-records program, no persona card, no eighty test talks, no three-engine voice test. |
| N14 Personality settings | **missing** | Prompt edits persist (`Docs/NETRUNNER_ARC.md`). No presets, live preview, versions, or undo for personality. Nothing in section 18 settings exists. |
| N15 One front door for a team | **partial** | Ledger records carry `project` and `account` (`Tools/StellaAuthorityLedger.swift`). One ARC HTTPS origin pair and one gateway Keychain account `"gateway"` (`Tools/ArcBridge.swift`). Situation text says “the owner’s iPhone” (`Tools/StellaSituation.swift`). Greeting speaks of “the owner” (`UI/NetRunnerGreeting.swift`). Missing: user and role on every Netrunner request, replaceable model workers behind one contract, proof that two people cannot see each other’s talks, no assumption of one user / one ARC / one provider. |

## What this inventory does not claim

- Native iOS compile, device runs, and live ARC were not executed in this inventory.
- Open PRs were read, not merged, and are not treated as done on `main`.
- ARC itself is out of scope. Later rows define a contract and use stand-ins.
