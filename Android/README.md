# NetRunner for Android

NetRunner on Android phones, tablets and foldables. It is the same product as the iPhone and desktop clients, not a separate assistant: it reads and writes the same plan files and follows the same gateway and approval rules, checked against the same contract fixtures.

**Status: early.** The ledger rows for this client are M9.10–M9.18 in [`Docs/NETRUNNER_ACCEPTANCE_LEDGER.md`](../Docs/NETRUNNER_ACCEPTANCE_LEDGER.md).

| Area | State |
| --- | --- |
| Shared plan-graph contract (decode, validate, encode, Map layout) | Kotlin port, tested against `Docs/contracts/fixtures/` in CI |
| Shared gateway session contract (exact request, forbidden commands, approval rule, streaming) | Kotlin port, unit tested |
| Lock: starts locked, relocks in the background, fails closed without a device lock | Source; emulator test checks the fail-closed path |
| Recent-apps privacy | Source (Android 13+ per-app control; earlier versions hide content while paused) |
| No Android backup or device transfer of local data | Source (manifest and extraction rules) |
| Plan Board and Cyberdeck Map over one shared plan store | Source; emulator test creates a plan and sees it on both |
| Stella voice, on-device model, offline speech | **Not built** (M9.12, M9.13). The Stella screen says so |
| Gateway pairing, Multi-Terminal sessions, Quickhacks, ARC | **Not built** (M9.15). The Terminal screen says so |
| Tablet and foldable layout | Navigation rail at 600 dp and wider. Posture-aware panes are not built (M9.16) |
| Signed APK and App Bundle | Blocked on the owner's signing arrangement (M9.18) |

Nothing in this build contacts a network service. It requests no network permission.

## Architecture decision

**Native Kotlin and Jetpack Compose**, with the shared contracts in a plain Kotlin (JVM) module.

| Option | For | Against |
| --- | --- | --- |
| **Kotlin and Compose (chosen)** | First-class access to Android Keystore, BiometricPrompt, `SpeechRecognizer` and TextToSpeech, Jetpack WindowManager for foldable posture, and on-device LLM runtimes (LiteRT-LM reads the same `.litertlm` Gemma files as the iPhone). Matches the iPhone's native approach. Contracts are testable on the JVM without an emulator. | A third UI codebase alongside SwiftUI and React. |
| Tauri 2 mobile, reusing NetRunner Desktop's React UI | One UI codebase with the desktop. | Every native capability (biometrics, Keystore, speech, posture, on-device inference) would need a custom Rust/Kotlin plugin, so the native work remains while adding a bridge layer. The mobile UI is voice- and touch-first, not the desktop's keyboard-first layout. |
| Kotlin Multiplatform shared with iOS | Shares logic with an eventual iOS port. | The iPhone client is already native Swift with device evidence; rewriting its logic is out of scope. |

Consistency across clients comes from the shared contracts and the design tokens (the same values as `Desktop/src/styles.css`, in `Theme.kt`), not from sharing UI code.

## Layout

| Path | Contents |
| --- | --- |
| `contracts/` | `GoalGraph.kt` (port of `Tools/NetRunnerGoalGraph.swift` and `Desktop/src/contracts/graph.ts`), `GatewaySession.kt` (port of `session.ts`), `PlanRepository.kt` (atomic plan storage shared by Board and Map) |
| `app/` | Compose app: `MainActivity.kt` (lock lifecycle), `Screens.kt` (shell, Board, Map, Stella, Terminal, Settings), `Theme.kt` (design tokens), `Attribution.kt` (CPAL Exhibit B) |
| `app/src/androidTest/` | Emulator UI tests |

## Build and test

You need JDK 17, Gradle 8.11 and the Android SDK (platform 35).

```bash
gradle -p Android :contracts:test
```

```bash
gradle -p Android :app:assembleDebug
```

```bash
gradle -p Android :app:connectedDebugAndroidTest
```

The last command needs an emulator or device. CI runs all three ([`.github/workflows/netrunner-android.yml`](../.github/workflows/netrunner-android.yml)) and uploads an unsigned debug APK.

## Changing a shared contract

Change the Swift source, the TypeScript port and the Kotlin port in the same pull request, and add a fixture under `Docs/contracts/fixtures/`. A rule that only one client enforces is a bug. See [`Docs/contracts/README.md`](../Docs/contracts/README.md).

## Licence

NetRunner's original files, including all of `Android/`, are CPAL-1.0. The app shows the Exhibit B attribution on the lock screen from launch and in Settings. See [`LICENSING.md`](../LICENSING.md).
