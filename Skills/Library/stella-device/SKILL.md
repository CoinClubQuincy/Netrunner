---
name: Stella Device Actions
description: Read one permitted location fix, schedule and manage local notifications, and open the iOS share sheet.
version: "1.0.0"
icon: iphone
type: device
disabled: false
triggers:
  - current device location
  - my current location
  - where am I
  - local notification
  - notify me in
  - pending notifications
  - cancel notification
  - share this text
  - open share sheet
allowed-tools:
  - stella-location-once
  - stella-notifications-list
  - stella-notification-schedule
  - stella-notification-cancel
  - stella-share-text
side_effects:
  level: read
  tools:
    stella-notification-schedule:
      level: write
      requires_explicit_intent: true
      confirmation: always
    stella-notification-cancel:
      level: write
      requires_explicit_intent: true
      confirmation: always
    stella-share-text:
      level: write
      requires_explicit_intent: true
examples:
  - query: "Notify me in 20 minutes to check the oven"
    scenario: "Ask for approval and schedule a local notification"
  - query: "Where am I right now?"
    scenario: "Ask for approval and obtain one OS location fix"
---
Use these tools only for explicit user requests. Never infer a precise location or claim a location fix without a successful receipt. Do not upload location data. Notifications are local and subject to iOS delivery settings; a schedule is not a delivery guarantee. Sharing opens a native review interface; never claim a message was sent. Never schedule or cancel without owner confirmation; use exact IDs returned by the list operation.
