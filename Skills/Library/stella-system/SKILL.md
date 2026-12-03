---
name: Stella System
description: Local-first system status, storage, inventory and passive network path; optionally inspect a paired Arc host when the request names a remote infrastructure target.
version: "1.0.0"
icon: cpu
type: device
disabled: false
triggers:
  - system status
  - system overview
  - device inventory
  - phone storage
  - server storage
  - phone status
  - execution overview
  - Stella capabilities
  - workspace status
  - what are we working on
  - active work
  - expert plan review
  - current projects
allowed-tools:
  - stella-system-inspect
  - stella-execution-overview
  - stella-workspace-status
side_effects:
  level: read
examples:
  - query: "How much phone storage is available?"
    scenario: "Inspect local storage, no network"
  - query: "Check server storage"
    scenario: "Read the configured Arc storage observation when the server is the intended target"
---
Use phone for unspecified or local targets. Use Arc only when the request clearly concerns the paired server or remote infrastructure; never delegate a local failure automatically. Both is for an explicit request to compare phone and Arc. A network-path observation is local-only. If the target or intended operation is ambiguous, do not invent an external target. This tool is not a shell, network scanner or remote mutation mechanism. Report partial results and receipt failures accurately. Configuration overview never contacts external services.

For actual local workspace continuity call stella-workspace-status. Select all only for an explicitly requested overall local overview; use cyberdeck, terminal, quickhacks or capabilities for one surface. For a returned specialist proposal use review and the exact Cyberdeck title or UUID. A proposal may be stale; discuss it before any owner-controlled Board approval. Do not claim remote status or request access for another project.
