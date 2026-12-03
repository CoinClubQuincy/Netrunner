---
name: Claude Code
description: List, start and message Claude Code sessions on the paired Mac (shown in Multi-Terminal).
version: "1.0.0"
icon: terminal
type: device
disabled: false
triggers:
  - claude code
  - agent session
  - multi-terminal
  - terminal session
allowed-tools:
  - stella-agent-session
side_effects:
  level: read
  tools:
    stella-agent-session:
      level: write
      requires_explicit_intent: true
examples:
  - query: "What Claude Code sessions are running?"
    scenario: "Call stella-agent-session with action=list"
  - query: "Start a Claude Code session called Slug fix."
    scenario: "Call stella-agent-session with action=start and title"
---
For Claude Code on the Mac use stella-agent-session: action=list to show sessions, action=start with a title to open one, action=send with prompt and exact session to request a read-only expert plan or revision. The reply is a proposal for discussion, not execution; build authorization belongs to the Board. Use it only when the owner asks about Claude Code, a session or a terminal. A send leaves the phone and shows the owner the exact text for approval first; never claim it was sent until the tool says so. If no Mac is paired, say so and that pairing is in Settings. Never send, push, deploy or pay on your own.
