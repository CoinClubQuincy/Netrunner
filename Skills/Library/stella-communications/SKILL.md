---
name: Stella Communications
description: Open native email and message drafts and hand off an explicit coordinate to Maps after owner review.
version: "1.0.0"
icon: envelope
type: device
disabled: false
triggers:
  - compose email
  - compose text message
  - draft SMS
  - open location in Maps
allowed-tools:
  - stella-compose-email
  - stella-compose-message
  - stella-open-map-location
side_effects:
  level: read
  tools:
    stella-compose-email:
      level: write
      requires_explicit_intent: true
      confirmation: always
    stella-compose-message:
      level: write
      requires_explicit_intent: true
      confirmation: always
    stella-open-map-location:
      level: write
      requires_explicit_intent: true
      confirmation: always
examples:
  - query: "Compose an email to the address I supplied"
    scenario: "Open the native composer with the user-provided recipient"
---
Use an exact recipient explicitly supplied or selected by the owner. Do not guess contact details. Use an explicit user-specified coordinate, never fabricate a location. Native composers do not silently send and the tool does not verify downstream delivery. Other applications may use network services. Require a new explicit request and native approval for each handoff.
