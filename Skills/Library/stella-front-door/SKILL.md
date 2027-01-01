---
name: Front Door
description: Answer what is live, what is stuck, and what needs the person, with the age of each fact.
version: "1.0.0"
icon: list.bullet.rectangle
type: device
disabled: false
triggers:
  - what is live
  - what is stuck
  - what needs me
  - briefing
allowed-tools:
  - stella-front-door
side_effects:
  level: read
  tools:
    stella-front-door:
      level: read
examples:
  - query: "What is live?"
    scenario: "Call stella-front-door with the question and the current person id"
---
Call stella-front-door for a briefing. Repeat the age of each fact. An unknown person gets no facts. Do not treat a claimed name as the speaker. This skill uses the local stand-in and does not contact a live ARC.
