---
name: Intelligence Objects
description: List, switch or create the owner's Intelligence Objects (Bureauify primary, Ghost secondary, provisional objects) and import records between them with Face ID / Touch ID.
version: "1.0.0"
icon: brain
type: device
disabled: false
triggers:
  - intelligence object
  - intelligence objects
  - which object
  - active object
  - primary object
  - provisional object
  - switch object
  - bureauify object
  - ghost object
allowed-tools:
  - stella-intelligence-object
side_effects:
  level: read
  tools:
    stella-intelligence-object:
      level: write
      requires_explicit_intent: true
examples:
  - query: "Which intelligence objects do I have, and which one is primary?"
    scenario: "Call stella-intelligence-object with action=list and report the objects, which is primary and which is active"
  - query: "Switch to the Ghost intelligence object"
    scenario: "Call stella-intelligence-object with action=select and name=Ghost"
---
Answer from the tool's result, never from memory: call action=list before saying which objects exist or which is primary or active. Switch (select) or create only when the owner asks. Each object is isolated (its own knowledge, credential namespace and history). Import copies named records between objects and needs a genuine Face ID / Touch ID gesture; never claim an import happened unless the tool says so.
