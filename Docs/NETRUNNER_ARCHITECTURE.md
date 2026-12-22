# NetRunner architecture

NetRunner is a unified context and continuity layer over an MCP orchestration system. It is a
standalone app with no backend of its own: no cloud service, central database, hosted OAuth
broker, hosted agents or hosted connectors. It uses the user's own systems through MCP.

```
                         NetRunner
        ┌─────────────────────────────────────────┐
        │ Global context and continuity layer     │
        │ Intent, memory links, state, routing,   │
        │ permissions, handoffs, receipts         │
        └─────────────────────────────────────────┘
                           │
                        Stella
             conversational interface and context
                           │
                    MCP orchestration
        ┌──────────────┬──────────────┬──────────────┬──────────────┐
      ARC          Gateway        Claude         ChatGPT     other MCPs
   remote agent  local device    own memory     own memory
   and factory   agent           and voice      and voice
```

**The underlying systems generate intelligence. Stella preserves continuity and makes that
intelligence interoperable.**

## Roles

- **Stella** is the contextualizer and coordinator, not the intelligence source and not the final
  corroborator. She understands the current request, retrieves relevant shared context, connects
  it to prior decisions, decides which systems to involve, gives each the right context, presents
  the combined result, says which system produced what, and names uncertainty and unresolved
  disagreement. She never decides one system is right because it sounds confident: verification
  belongs to a supervisor, evaluator, source system or independent agent.
- **Each endpoint stays intelligent** with its own memory, context, instructions, tools,
  reasoning, limits and output style. NetRunner does not flatten them into one model.
- **NetRunner Gateway** is the local agent on the user's own Mac. It performs device work
  (commands, files, apps, builds, simulators, devices, local agents, logs, recovery) behind its
  own MCP. It runs only on the user's Mac, exposes only approved capabilities, needs biometric
  approval for consequential actions, keeps a full audit trail, and does not hold Stella's
  central memory. NetRunner works without it.
- **ARC** is the user's own remote agent and factory: planning, long-running work, supervision,
  agent coordination, its own Intelligence Object. NetRunner connects to it; it does not replace it.

## Context flow

```
You speak to Stella
  → Stella identifies intent and relevant context
  → MCP coordinator selects one or more systems
  → each system works with its own memory and capabilities
  → results return with source identity and evidence
  → supervisor/evaluator checks what needs checking
  → Stella contextualizes the outcome for you
  → NetRunner records the updated continuity state
```

## Shared context layer

Objectives, relevant history, project relationships, decisions, constraints, authority, system
status, active agents, pending actions, blockers, evidence, receipts and unresolved conflicts. It
does not replace any system's private memory; it is the shared operating context they need to
cooperate.

## Where this lives in the code

| Concern | Implementation |
|---|---|
| Continuity state: event history, current-state projection, provenance, freshness, conflicts, intents, receipts | `Tools/StellaTruth.swift` (`StellaTruthStore`) |
| Local Intelligence Object, remote boundary, fallback | `StellaTruthPersistence`, `StellaRemoteSync`, `StellaIntelligenceSource` |
| Request flow: plan → supervisor → agent → verify → report, labelled statements | `Tools/StellaCoordinator.swift` |
| MCP discovery across endpoints | `Tools/StellaCapabilityDirectory.swift`, `Tools/StellaMCPDirectoryAdapter.swift` |
| Multi-endpoint coordination: routing, parallel and dependent calls, context passing, timeout, cancel, read-only retry, approval for consequential calls, attributed receipts | `Tools/StellaMCPCoordination.swift` |
| App runtime and "What Stella knows" | `Tools/StellaTruthRuntime.swift` |
| Gateway pairing, sealed channel, Developer Mode | `MacGateway/` |
| Benchmark of all of the above | `Tests/NetRunnerStandalone/StellaContextBench.swift` |

Endpoint results are recorded as claims from that endpoint. Two endpoints that disagree show as
CONFLICTED; nothing is reported done without independent evidence.
