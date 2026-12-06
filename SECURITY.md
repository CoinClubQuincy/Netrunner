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

## Out of scope

Issues in upstream PhoneClaw that NetRunner has not changed should also be reported to <https://github.com/kellyvv/PhoneClaw>.
