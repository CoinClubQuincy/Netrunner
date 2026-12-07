# Security policy

NetRunner is pre-release software. No version is currently supported for production use.

## Reporting a vulnerability

Please report security problems privately through GitHub's private vulnerability reporting for this repository (the **Security** tab → **Report a vulnerability**). Do not open a public issue for a vulnerability.

Include the affected commit, the component (for example `Authority/`, the ARC bridge, the plan runner or NetRunner Gateway), reproduction steps and the impact you observed. You should get an acknowledgement within a week.

## Areas of particular interest

- Any path that dispatches a consequential action without going through the local Authority, or with an approval that no longer matches the payload, account or policy version.
- Credential handling: Keychain storage, biometric gating, pairing tokens, the ARC bearer credential.
- Network egress that happens while the corresponding switch (web tools, Mac inference, ARC) is off.
- Prompt injection from email, web pages, documents or tool output that changes policy or triggers an action.
- The Mac gateway's pairing, workspace grants and isolated build worker.

## Repository secret policy

No credential, API key, signing key, keystore, wallet seed, home-directory path, private address or tailnet name belongs in this repository or its history. NetRunner keeps secrets only in its own [key service](Docs/NETRUNNER_KEY_SERVICE.md): Secure Enclave-sealed, this-device-only Keychain items on Apple platforms, Android Keystore (StrongBox where present) on Android, and the OS credential store on desktop, each with an audit trail that never holds values. The checks that enforce this on every commit, push, pull request and build are described in [security gates](Docs/NETRUNNER_SECURITY_GATES.md).

- `Scripts/secret_scan.py` runs on every push and pull request (`Repository secret scan` workflow). Run `python3 Scripts/secret_scan.py` before committing and `--history` to audit every reachable blob, binaries included. Findings print masked.
- Reviewed exceptions live in `.secret-scan-allow`, each with a reason: validation-test addresses, placeholders, vendored and upstream documentation. Private keys and secret-bearing files can never be allowlisted.
- `.gitignore` excludes env files, keystores, signing material, provisioning profiles and service config.
- Workflow actions are pinned to commit SHAs and check out without persisted credentials.
- GitHub secret scanning, push protection and Dependabot alerts are on; `main` refuses force-pushes and deletion.

If you find exposed material, report it privately as below; do not open a public issue quoting it.

## Out of scope

Issues in upstream PhoneClaw that NetRunner has not changed should also be reported to <https://github.com/kellyvv/PhoneClaw>.
