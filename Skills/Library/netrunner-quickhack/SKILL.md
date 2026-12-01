---
name: Quickhacks
description: List, create, modify, restore, activate (load) and run saved Quickhacks (reusable local iPhone checks or saved Cyberdeck plans); save a successful Cyberdeck plan as a Quickhack.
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
  - query: "Save the Fix the build plan as a Quickhack called Build fixer."
    scenario: "Call stella-quickhack with action=save_plan, plan=Fix the build, name=Build fixer"
---
A Quickhack is a saved, versioned set of local read-only iPhone checks. The checks available are phone.status (battery and device state), phone.storage (free space), phone.network (connection path), phone.clock (time and time zone) and phone.notifications (notification permission). Map the owner's words to these; if they ask for something outside them, say which checks exist instead of inventing one.

Create and modify save a new revision and run nothing; say so. When modifying, pass the full new list of checks in order (list first if you need the current ones). Earlier revisions are kept; restore one with action=restore and its revision number (this saves it as a new revision and runs nothing).

"Activate X" means load it: call action=activate, which runs nothing, and tell the owner it is loaded. "Run X" means execute: call action=run only when the owner says run (or confirms a loaded one) in this turn, and report each check's result plainly. Never claim a check ran unless the tool returned its result.

A Quickhack can also be a saved Cyberdeck plan. To save one, call action=save_plan with plan (the plan's title) and name (the Quickhack's name); only a plan whose run passed its end conditions can be saved, and saving runs nothing. Saving another successful plan under the same name saves a new revision. Running a plan Quickhack puts a new copy of the plan on the Board and starts nothing: tell the owner to start it on the Board. A plan Quickhack has no checks, so never pass operations when modifying one; to change its steps, save an updated plan under its name.

When the owner says they want to create or change a Quickhack without saying what, ask what it should be called and what it should check (or which plan to save); don't guess.
