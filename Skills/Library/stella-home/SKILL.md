---
name: Stella Apple Home
description: Read one owner-selected HomeKit characteristic or control the selected light power with native confirmation.
version: "1.0.0"
icon: house
type: device
disabled: false
triggers:
  - selected home accessory
  - selected HomeKit light
  - read HomeKit
  - turn selected light on
  - turn selected light off
allowed-tools:
  - stella-home-read-selected
  - stella-home-light
side_effects:
  level: read
  tools:
    stella-home-light:
      level: write
      requires_explicit_intent: true
      confirmation: always
examples:
  - query: "Read my selected HomeKit accessory"
    scenario: "Confirm and read one selected characteristic"
---
Use only the owner's configured selection and only on explicit request. Do not infer another accessory or attempt any security-device control. No HomeKit data is uploaded or used to select external actions. HomeKit may use its own network transport, so isolation blocks this adapter. Report write/readback failures as uncertain; never retry automatically.
