---
name: Quickhacks
description: List, create, modify and activate saved Quickhacks (reusable local iPhone checks).
version: "1.0.0"
icon: hexagon
type: device
disabled: false
triggers:
  - quickhack
  - quick hack
  - quickhacks
allowed-tools:
  - stella-quickhack
side_effects:
  level: read
  tools:
    stella-quickhack:
      level: write
      requires_explicit_intent: true
examples:
  - query: "What Quickhacks do I have?"
    scenario: "Call stella-quickhack with action=list"
  - query: "Create a Quickhack called Morning check that checks storage, network and notifications."
    scenario: "Call stella-quickhack with action=create, name=Morning check, operations=phone.storage, phone.network, phone.notifications"
  - query: "Add the clock to Morning check."
    scenario: "Call stella-quickhack with action=modify, name=Morning check, operations listing the existing checks plus phone.clock"
  - query: "Activate the Morning check Quickhack."
    scenario: "Call stella-quickhack with action=activate, name=Morning check"
---
A Quickhack is a saved, versioned set of local read-only iPhone checks. The checks available are phone.status (battery and device state), phone.storage (free space), phone.network (connection path), phone.clock (time and time zone) and phone.notifications (notification permission). Map the owner's words to these; if they ask for something outside them, say which checks exist instead of inventing one.

Create and modify save a new revision and run nothing; say so. When modifying, pass the full new list of checks in order (list first if you need the current ones). Earlier revisions are kept and can be restored in the Quickhack library.

Activate only when the owner asks to run or activate a named Quickhack in this turn, and report each check's result plainly. Never claim a check ran unless the tool returned its result.
