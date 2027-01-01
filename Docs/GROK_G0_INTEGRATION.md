# G0 integration line

Branch `grok/integration` starts at `473fab0`. Main and the listed outside branches were brought in one at a time. No branch was deleted. The keyboard demo branch was left out.

This VM has no Xcode. After each merge the source preflight ran. Standalone Swift tests, the Tests package, and the MacGateway package could not complete on Linux (see below). Nothing here is SIMULATOR, DEVICE, or LIVE.

## Branch table

| Branch | Taken | Left out | Why |
| --- | --- | --- | --- |
| `main` | yes | — | One commit: direct commands no longer re-enter the planner. Merged cleanly. |
| `fix/closure-quickhack-selection` | yes | — | Ambiguous spoken Quickhack selection is refused. Merged cleanly. |
| `fix/closure-session-history-recovery` | yes | — | Intact history is kept when the session index fails. Merged cleanly. |
| `fix/closure-stella-agent-admission` | yes | older unsealed-only discovery line | Fail-closed revalidation was already on this line. Sealed-channel discovery was kept. |
| `fix/closure-runtime-objective-binding` | yes | — | Runtime responses stay bound to the objective. Merged cleanly. |
| `fix/closure-stella-voice-turn-integrity` | yes | older preflight block that would have dropped later suites | Voice-turn epoch isolation was already present. Fixture transcript path and later standalone suites were kept. |
| `mac/keep-android-key-service` | yes | — | Key version is not reused after revoke. Merged cleanly. |
| `mac/keep-security-gates` | yes | older copies of files this line had already replaced | Secret scan, protected folders, and the upstream-only Pages guard were already on this line. |
| `mac/keep-channel-v1-fixes` | yes, as a merge | older channel-v1 pairing files that conflicted | This line already uses the later sealed channel. Replacing those files would have dropped that later path. |
| `mac/keep-channel-v1-hardening` | yes | conflicted pairing files | Same sealed-channel reason. Additive hardening that merged cleanly was kept. |
| `mac/keep-desktop-encrypted-channel` | yes | — | Desktop channel client merged cleanly. |
| `mac/keep-duo-expanded-layout` | yes | conflicted screens and project file | Later integration UI was kept. Duo layout sources that merged cleanly are in the tree and are not wired into the later root. |
| `mac/keep-duo-rc-integrated` | yes | conflicted gateway and root files | Later versions kept. |
| `mac/keep-duo-sidebar` | yes | conflicted project and root files | Navigation sources that merged cleanly were kept. |
| `mac/keep-duo-app-intents` | yes | conflicted workspace, project, and screen files | App Intent sources that merged cleanly were kept. |
| `feature/netrunner-keyboard-demo-20261217` | no | whole branch | Left out on purpose. |

## What ran on this VM

| Check | Result |
| --- | --- |
| `python3 Scripts/netrunner_preflight.py` | passed after each merge |
| `python3 Scripts/netrunner_preflight.py --swift-tests` | failed: `ChatSessionStore` uses `@Observable`, which this Linux compile does not provide |
| `cd Tests && swift test` | failed: no `os` module on Linux |
| `cd MacGateway && swift test` | failed: no `CryptoKit` module on Linux |
| Full iOS build | not run: no Xcode on this VM |

## License and secret scan

The starting commit already failed the license map (unclassified files) and the secret scan (test fixtures). Those gates are repaired on this branch so a push can be checked. The scan rules were not weakened.
