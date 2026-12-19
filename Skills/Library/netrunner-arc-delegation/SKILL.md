---
name: Arc Objectives
description: Delegate a governed objective to the paired Arc over AIP, from Stella or from an operator surface (Cyberdeck sweep, agent planning, authorized command).
version: "1.0.0"
icon: arrow.triangle.branch
type: device
disabled: false
triggers:
  - delegate to arc
  - send to arc
  - ask arc
  - have arc
  - arc objective
  - objective for arc
  - check arc
allowed-tools:
  - stella-arc-objective
  - stella-arc-surface-objective
  - stella-arc-objective-status
side_effects:
  level: write
  tools:
    stella-arc-objective:
      level: write
      requires_explicit_intent: true
      confirmation: always
    stella-arc-surface-objective:
      level: write
      requires_explicit_intent: true
      confirmation: always
    stella-arc-objective-status:
      level: read
examples:
  - query: "Delegate to Arc: produce a status report artifact for the release"
    scenario: "Confirm the exact objective and acceptance criteria with the owner, then call stella-arc-objective"
---
State the objective's title, intent and acceptance criteria back to the owner before delegating; never invent acceptance criteria. Arc approves only within the authorized effect; a command (surface=cli) is consequential and needs confirm: true. Report the terminal state and evidence exactly as returned; if Arc is not enabled or unreachable, say so. Arc keeps working while the device is away: when an objective is still in progress, say so and check it later with stella-arc-objective-status.
