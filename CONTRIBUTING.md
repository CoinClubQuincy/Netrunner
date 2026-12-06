# Contributing to NetRunner

Thanks for helping. NetRunner is pre-release, and its main rule is that nothing is called done without evidence. Contributions should keep it that way.

## Before you start

1. Read the [master roadmap](Docs/NETRUNNER_MASTER_ROADMAP.md). It is the single execution queue: the next task is the first unresolved dependency, not the next row.
2. Read the [acceptance ledger](Docs/NETRUNNER_ACCEPTANCE_LEDGER.md) to see what is proven and at what level (SOURCE, UNIT, SIMULATOR, FIXTURE, DEVICE, LIVE).
3. For anything beyond a small fix, open an issue first. The runtime has tight memory and threading limits on device, and the Authority's guarantees are easy to weaken by accident.

## Building

Requirements: macOS 26 with Xcode 26.6, CocoaPods 1.16.2, Git LFS, and an iPhone on iOS 17+ for device runs.

```bash
git clone https://github.com/CoinClubQuincy/Netrunner.git
cd Netrunner
git lfs pull
pod install --deployment
open PhoneClaw.xcworkspace
```

Build for a physical iPhone. Some bundled frameworks (`piper_plus`, `sherpa-onnx`, `onnxruntime`) ship only an `ios-arm64` device slice, so a full simulator link is not a supported destination. The unsigned build that CI runs is `python3 Scripts/netrunner_preflight.py --xcode-build`.

## Testing

Run these before opening a pull request (the last two only if you changed `Desktop/`):

```bash
python3 Scripts/netrunner_license_map.py --check
python3 Scripts/netrunner_preflight.py --swift-tests
(cd Tests && swift test)
(cd MacGateway && swift test)
(cd Desktop && pnpm install && pnpm typecheck && pnpm test)
(cd Desktop/src-tauri && cargo test)
```

Changes to `Authority/`, the plan runner or anything that dispatches an action need tests for the failure paths too: wrong account, changed payload, stale policy, restart, duplicate submission and provider failure. Use fixtures; never send real messages or touch real accounts in tests.

## Licensing your contribution

NetRunner's original files are CPAL-1.0; files that came from PhoneClaw stay Apache-2.0 ([LICENSING.md](LICENSING.md)). A new file is NetRunner original work: add it to [`Docs/licensing/cpal-paths.txt`](Docs/licensing/cpal-paths.txt) (a directory glob may already cover it), and the license check will confirm. Changes to a PhoneClaw file are contributed under Apache-2.0; do not move a PhoneClaw file to CPAL. Do not remove or reword the launch-screen attribution.

## Recording evidence

If your change moves a roadmap item, update the ledger row with the exact commit, the evidence level you actually reached, and what is still open. A mock or fixture result is never recorded as DEVICE or LIVE. Partial work stays unchecked in the roadmap.

## Pull requests

- Keep each pull request to one concern and describe how you tested it (device model, OS, build configuration).
- Do not add credentials, private hostnames, personal data or operational records; this repository is public.
- Do not weaken an approval binding, an end condition or a fail-closed default to make a test pass.

## Reporting issues

Open issues at <https://github.com/CoinClubQuincy/Netrunner/issues>. Include the device and iOS version, the commit you built, which model was in use, and steps to reproduce. Report security problems privately as described in [SECURITY.md](SECURITY.md).

Issues with PhoneClaw itself (the upstream project) belong at <https://github.com/kellyvv/PhoneClaw/issues>.

## Code of conduct

This project follows the [Contributor Covenant](CODE_OF_CONDUCT.md).
