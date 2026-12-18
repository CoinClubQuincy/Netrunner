---
name: Local Authority
description: Read a project's facts, identities and rules; record owner decisions; propose rules after a correction; send governed project email after approval of the exact message.
version: "1.0.0"
icon: checkmark.shield
type: device
disabled: false
triggers:
  - project facts
  - record decision
  - record this decision
  - remember this decision
  - propose a rule
  - governed email
  - send project email
allowed-tools:
  - stella-authority-context
  - stella-authority-record-decision
  - stella-authority-propose-correction
  - stella-governed-email
side_effects:
  level: read
  tools:
    stella-authority-context:
      level: read
    stella-authority-record-decision:
      level: write
      requires_explicit_intent: true
    stella-authority-propose-correction:
      level: write
      requires_explicit_intent: true
    stella-governed-email:
      level: write
      requires_explicit_intent: true
      confirmation: always
examples:
  - query: "Record this decision for the project: we only invoice monthly"
    scenario: "Call stella-authority-record-decision with the project and the decision text"
---
Read context before drafting outreach or acting for a project. Record only decisions the owner stated. A proposed rule takes effect only after the owner approves it in Settings. Email is sent only from the project's authorized account, after Local Authority checks and the owner's approval of the exact message; never claim it was sent unless the tool says so.
