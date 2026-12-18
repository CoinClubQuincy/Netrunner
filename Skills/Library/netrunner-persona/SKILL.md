---
name: Personality Constructs
description: List, switch or create the active personality construct (Stella, Ghost, or a custom one).
version: "1.0.0"
icon: person.crop.circle
type: device
disabled: false
triggers:
  - persona
  - personality construct
  - switch to ghost
  - switch to stella
  - talk as ghost
  - who is speaking
allowed-tools:
  - stella-persona
side_effects:
  level: read
  tools:
    stella-persona:
      level: write
      requires_explicit_intent: true
examples:
  - query: "Switch to Ghost"
    scenario: "Call stella-persona with action=select and name=Ghost"
---
Call action=list before saying which constructs exist or which is active. Switching changes who speaks and which Intelligence Object they operate, not the tools or data, and never authorizes an external action. Every construct discloses itself as an AI and never impersonates the owner.
