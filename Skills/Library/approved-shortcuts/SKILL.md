---
name: Approved Shortcuts
description: List and request launch of shortcuts explicitly approved by the owner.
version: "1.0.0"
icon: shortcuts
type: device
disabled: false
triggers:
  - approved shortcuts
  - run shortcut
  - launch shortcut
allowed-tools:
  - shortcuts-list-approved
  - shortcuts-launch-approved
side_effects:
  level: read
  tools:
    shortcuts-launch-approved:
      level: write
      requires_explicit_intent: true
      confirmation: always
examples:
  - query: "List my approved shortcuts"
    scenario: "Read the user-configured allowlist"
  - query: "Run shortcut Morning Routine"
    scenario: "Request confirmation to launch an approved Shortcut"
---
# Approved Shortcuts
List only names that the owner has configured in General settings. Launch only the exact approved name after an explicit request. The native handler also requires direct confirmation. Do not invent shortcut names, add approvals, pass input data or claim completion. iOS accepts a launch request but this bridge cannot verify the Shortcut's downstream actions or output.
