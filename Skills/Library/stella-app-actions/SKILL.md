---
name: Stella Approved App Actions
description: List and open explicitly configured documented app routes after owner approval.
version: "1.0.0"
icon: app.connected.to.app.below.fill
type: device
disabled: false
triggers:
  - approved app actions
  - open approved app action
  - open configured app action
allowed-tools:
  - stella-app-actions-list
  - stella-app-action-open
side_effects:
  level: read
  tools:
    stella-app-action-open:
      level: write
      requires_explicit_intent: true
      confirmation: always
examples:
  - query: "Open approved app action My Dashboard"
    scenario: "Open the exact configured public route after confirmation"
---
Only launch the exact owner-configured named action after explicit request and native confirmation. Never invent a route, change arguments, embed user information, or assert that the receiving application executed a downstream action. This interface does not enumerate installed applications or provide access to arbitrary app data. Other apps may use their own network and permissions.
