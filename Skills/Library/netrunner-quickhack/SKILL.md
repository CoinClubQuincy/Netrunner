---
name: Quickhacks
description: List, create, modify, restore, activate (load) and run saved Quickhacks (reusable local iPhone checks).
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
  - query: "Restore Morning check to revision 1."
    scenario: "Call stella-quickhack with action=restore, name=Morning check, revision=1"
  - query: "Run the Morning check Quickhack."
    scenario: "Call stella-quickhack with action=run, name=Morning check"
  - query: "Activate the Morning check Quickhack."
    scenario: "Call stella-quickhack with action=activate, name=Morning check"
---
A Quickhack is a saved, versioned set of local read-only iPhone checks. The checks available are phone.status (battery and device state), phone.storage (free space), phone.network (connection path), phone.clock (time and time zone) and phone.notifications (notification permission). Map the owner's words to these; if they ask for something outside them, say which checks exist instead of inventing one.

Create and modify save a new revision and run nothing; say so. When modifying, pass the full new list of checks in order (list first if you need the current ones). Earlier revisions are kept; restore one with action=restore and its revision number (this saves it as a new revision and runs nothing).

"Activate X" means load it: call action=activate, which runs nothing, and tell the owner it is loaded. "Run X" means execute: call action=run only when the owner says run (or confirms a loaded one) in this turn, and report each check's result plainly. Never claim a check ran unless the tool returned its result.
