# Augmentation doctrine

This is the permanent architecture that NetRunner and ARC are built toward. It describes the intended whole, not a claim that every part works today; each repository's acceptance ledger or roadmap records what is actually verified. The same text is kept in both repositories.

> NetRunner augments the human. ARC augments the machine. Intelligence is an interchangeable resource for both.
>
> The human directs. Stella understands. ARC orchestrates. Intelligence reasons. Tools execute. Evidence verifies. Memory preserves.

## Two independent products

| | NetRunner | ARC |
| --- | --- | --- |
| Augments | the individual | the computational environment |
| Runs | on the person's devices, local-first | on a server the person or organisation controls |
| Persistent agent | **Stella**: identity, personal context, rules and orchestration | the **runtime**: objectives, capabilities, resources, execution state |
| Remembers | the person: decisions, preferences, relationships, projects, rules | the environment: capabilities, procedures, artifacts, evidence, failures |
| Its loop | Understand → Recall → Plan → Select capabilities → Authorize → Dispatch → Evaluate → Respond → Remember | Observe → Reconcile → Plan → Allocate → Execute → Evaluate → Verify → Correct → Preserve → Continue |
| Useful without the other | local intelligence, memory, rules, plans, native tools, any compatible service or runtime | persistent computation, factories, library, agents, CLI, desktop, APIs, MCP |

Neither product requires the other. Each is a complete product on its own.

## Principles

1. **Model, provider and agent agnostic.** No AI company, model, agent or subscription is a mandatory dependency. A provider-specific adapter is an optional, replaceable module.
2. **Roles, not brands.** Intelligence is selected by what it can do and under what constraints: roles (`planner`, `executor`, `evaluator`, `researcher`, `orchestrator`), skills, context size, locality, cost and privacy. A capability may name its provider for information; selection never depends on it.
3. **Independence is not equivalence.** Any compatible provider can fill a role it is capable of. The systems do not pretend every provider is equally capable, and they say so when no available capability can fill a role.
4. **Intelligence is not authority.** A model can propose; deterministic authority decides. Permissions, identities, approvals and effect limits are enforced outside the model and hold even when the model forgets them.
5. **Fixed success, adaptive route.** An objective's acceptance criteria are fixed when it is accepted. Plans may change as evidence accumulates; the definition of success may not, except by a new, authorized objective.
6. **Evidence, not assertion.** Work is done when observable evidence says so: tests, measurements, hashes, observed state, real artifacts. An exit code or an AI's summary is not evidence of the outcome.
7. **Unknown is not failure.** When an external effect may or may not have happened, it is reconciled before anything is retried.
8. **The runtime remembers.** Objectives, plans, checkpoints, artifacts and evidence are durable and owned by the system, not by any AI conversation. A provider can be replaced mid-objective without losing the work.
9. **Local first, minimal context out.** Personal context stays on the person's devices where feasible. An external provider receives the smallest context package its role needs, and only where the person's rules allow.
10. **Loosely coupled through open interfaces.** The products work together through documented, versioned, generic protocols (AIP, MCP, REST/OpenAPI, event streams, SSH, artifact and evidence contracts), never through a hard-coded integration with each other.
11. **Honest capability.** Every capability is labelled for what it is: operational and verified, implemented awaiting verification, experimental, planned, or unsupported/blocked. A demonstration is never presented as real work.
12. **Autonomy inside authority.** Eligible work continues until verified completion, a real blocker, a budget limit or an explicit stop. Autonomy never includes sending, purchasing, publishing, merging, deploying or committing the person without the appropriate authorization.

## How they work together

```
 person ──intent──▶ NetRunner / Stella ──AIP objective──▶ any compatible runtime (e.g. ARC)
                      ▲    │ recall, rules, plan                 │ discover, allocate, execute,
                      │    │ select capability, authorize        │ evaluate, correct, verify
                      │    ▼                                     ▼
 person ◀──answer── NetRunner / Stella ◀──events, approvals, artifacts, evidence──┘
```

The interface between the two loops is the structured objective and the observable state of its execution. Neither side shares internal reasoning state, and neither competes for the other's authority: NetRunner's Local Authority governs the person's actions; the runtime's authority governs its computational effects; an approval is bound to the exact action it approves.

**The Augmentation Interop Protocol** (`interop/aip/`) is the generic contract for that exchange: discovery, capabilities, objectives, events, approvals, artifacts, evidence and cancellation. NetRunner implements it as a client and would use it with any conforming runtime; ARC implements it as a runtime and serves any conforming client. A reference runtime with no AI and a black-box conformance suite ship with the protocol, so each side is tested without the other and without any AI provider.

Existing dedicated links (NetRunner's ARC bridge, ARC's NetRunner gateway) remain as compatibility adapters until the generic path is verified on every platform. They are not the architecture.

## What "done" means

The founder can wake up, speak to Stella, establish an objective, let an authorized runtime do the work, inspect real progress, approve what needs approval, and receive independently verified results, without carrying instructions, context or evaluations between AI applications, and while able to switch providers, close every app, or change devices without losing the state of the work.

Completion is measured by certified workflows and supported platforms, not by feature or command counts.
