# Agent rules

This repository is public. Do not put private addresses, machine names, device names, keys, contacts, mail, voice samples, or pictures of a person into code, tests, commits, pull requests, or screenshots.

## Hard limits

- Do not sign, approve, or say yes for a person. Approvals need Face ID or the watch, never a voice.
- Do not put passwords or keys in a chat, a log, or a file. If one is needed, stop and name the missing item.
- No store upload, no TestFlight, no signing with personal certificates, no push messages to real devices, no mail to real people, and no spending.
- Do not change ARC and do not connect to a live ARC. Use stand-ins.
- Do not weaken an approval check, the lock, the offline switch, or a test to make something pass.
- New files are CPAL-1.0. Files that came from PhoneClaw stay Apache-2.0. Run the license check.
- Do not add an outside library, model, or service before a proof-over-hype check: official source, small test, scorecard.
- Nothing is merged to `main` by an agent.

## How to work

- One concern for each pull request, from a `grok/` branch, marked draft. Say what a person can do now that they could not do before.
- Start with a test that shows the fault or the missing thing. Then write the code.
- Use the ledger levels honestly: SOURCE, UNIT, SIMULATOR, FIXTURE, DEVICE, LIVE. A stand-in is never called LIVE. Update the ledger row with the exact commit.
- Existing commands: `Scripts/netrunner_preflight.py`, `Scripts/netrunner_license_map.py --check`, `Scripts/secret_scan.py`, and `swift test` in `Tests` and in `MacGateway`.
- Builds run on a Mac. Check for 20 GB free before a build. Keep one build folder and clean it after. One heavy job at a time. Steps that do not need a full build should not wait for one.
- Three failed tries at the same thing: stop, write what is known, and take the next piece.
- A missing answer stops one piece, not the list.

## Checks before a push

```bash
python3 Scripts/secret_scan.py
python3 Scripts/netrunner_license_map.py --check
```
