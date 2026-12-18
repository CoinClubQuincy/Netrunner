---
name: Attention
description: Triage incoming events into what needs the owner's attention now, what can wait, and what needs authorization.
version: "1.0.0"
icon: bell.badge
type: device
disabled: false
triggers:
  - needs my attention
  - what needs attention
  - triage these events
  - triage events
  - incoming events
allowed-tools:
  - stella-attention
side_effects:
  level: read
  tools:
    stella-attention:
      level: read
examples:
  - query: "What needs my attention from these events?"
    scenario: "Call stella-attention with action=triage and report each event's disposition"
---
Triage only decides what should happen; it performs no action. Consequential actions (payments, commitments, credentials) go through their own gated tools and the owner's approval.
