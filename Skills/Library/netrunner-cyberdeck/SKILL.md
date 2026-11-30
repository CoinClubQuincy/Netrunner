---
name: Cyberdeck Plans and Claude Code
description: Turn what the owner says into a Cyberdeck plan on the Board and Map, and work with Claude Code sessions on the paired Mac.
version: "1.0.0"
icon: square.grid.3x3
type: device
disabled: false
triggers:
  - cyberdeck
  - cyberdeck plan
  - make a plan
  - create a plan
  - build plan
  - new plan called
  - plan called
  - claude code
  - agent session
  - multi-terminal
allowed-tools:
  - stella-cyberdeck-plan
  - stella-agent-session
side_effects:
  level: read
  tools:
    stella-cyberdeck-plan:
      level: write
      requires_explicit_intent: true
    stella-agent-session:
      level: write
      requires_explicit_intent: true
examples:
  - query: "Make a Cyberdeck plan called Slug separator. Start: run swift test. Step: add a separator parameter. Evaluation: swift test passes. Done when: tests pass and behaviour is unchanged."
    scenario: "Call stella-cyberdeck-plan with title, start, steps, evaluation and done_when; it saves a draft on the Board and runs nothing"
  - query: "What Claude Code sessions are running?"
    scenario: "Call stella-agent-session with action=list"
---
A Cyberdeck plan is a draft. Saving it runs nothing: the owner starts it on the Board, allows build for one workspace, and can then run it automatically. Map the owner's words to the fields: title (the plan's name), start (what is true now, optional), steps (the middle plans in order; separate them with new lines or "then"), evaluation (how an independent check verifies the work) and done_when (the protected end condition). If the owner gave no step or no end condition, ask for it in one short question instead of inventing one. After saving, say the plan name and the number of steps, and that it is on the Board.

For Claude Code on the Mac use stella-agent-session: action=list to show sessions, action=start with a title to open one, action=send with prompt (and session) to give it a task. A send leaves the phone and shows the owner the exact text for approval first; never claim it was sent until the tool says so. Never send, push, deploy or pay on your own.
