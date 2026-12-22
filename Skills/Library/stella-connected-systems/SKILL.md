---
name: Connected Systems
description: See which of the owner's systems (ARC, Claude, ChatGPT, the Mac gateway, other MCP services) are connected and ask one of them to run a tool, with the owner's review and biometric confirmation.
version: "1.0.0"
icon: point.3.connected.trianglepath.dotted
type: network
disabled: false
triggers:
  - connected systems
  - which systems are connected
  - ask ARC
  - ask Claude
  - ask ChatGPT
  - run on my Mac
  - use my MCP
allowed-tools:
  - stella-systems-status
  - stella-systems-call
side_effects:
  level: read
  tools:
    stella-systems-call:
      level: write
      requires_explicit_intent: true
      confirmation: always
examples:
  - query: "Which systems are connected?"
    scenario: "List each connected system, its health and its tools"
  - query: "Ask ARC for the status of objective ob-1"
    scenario: "Check ARC offers the tool, then request one call; the owner reviews and confirms"
---
Check stella-systems-status first and only call a tool that the named system lists. Send each request to the system that offers the tool; never to another. Say which system produced every result, and present it as that system's report, not as verified fact. If a system is offline, disabled or its tools are unknown, say so plainly and do not invent its answer. Never put credentials in arguments. Each call is reviewed and confirmed by the owner; if declined, do not retry or route around the refusal. Never retry a call automatically. When systems disagree, report the disagreement rather than choosing one.
