# Stella migration — local NetRunner harness

Founder decision: Stella is the single conversational identity and small on-device harness for NetRunner, not a server-resident chatbot, independent model daemon, or separate agent application. Arc is an optional execution backend; it does not provide Stella inference.

## Mobile source
Reuse PhoneClaw's single AgentEngine, model catalog, inference coordinator, session store, prompt budgets, native registry, and skill dispatcher. Stella is the identity of this existing runtime, not a duplicate model process. Default to Gemma 4 E2B, prefer an installed local model and allow E4B or other supported local models via advanced settings. Never automatically select or invoke a remote model. Text and live voice use the Stella identity. Existing Arc tools, offline workspace, configured APIs and approved Shortcuts remain separate capability providers. Do not send conversation history to Arc for inference.

The first source change enforces local-only model selection and changes the default identity; it does not yet implement generalized per-task model switching or all planned NetRunner tools. Model acquisition still requires a locally available artifact; no model weights are included in the commit. Initial setup and device verification remain owner-side.

## Legacy Arc retirement
The original Stella files are in the private legacy infrastructure checkout, not the standalone Arc command-spine repository. The legacy retirement branch removes the direct conversational inference import and model invocation in the Secretary endpoint while retaining deterministic institutional operations. Do not confuse Secretary's model-independent state, permissions, evidence, worker or verification paths with the retireable model harness.

The dedicated warm service/timer, warm script, Stella inference module and legacy terminal client are retirement candidates. Before deleting source or installed copies, inventory references and dependencies across unit/install manifests, tests, ingress clients, deployment configuration, model residency, and live users. Preserve required institutional data and historical receipts; do not delete shared weights, Ollama storage, sessions databases, or credentials used by other components. Archive/export data only if needed and approved under existing retention policy.

Cutover sequence on the owner's computer: validate the on-device Stella build; inventory old clients and consumers; stop only Stella-specific residency after validating dependency ownership; verify no unexpected active requests; migrate remaining ingress clients or explicitly retire them; remove Stella-only source/units/configuration and exclusive model artifacts; confirm shared services and Arc command registry still pass tests; measure actual disk and RAM before/after. No live stop/delete/deploy has occurred.

## Acceptance
- Airplane-mode text and voice run with a preinstalled local model.
- The same Stella identity can use enabled local tools and governed Arc execution; disconnected Arc does not block local chat.
- No automatic remote inference, no second model daemon and no unnecessary duplicate model residency.
- Arc remains independently usable, with authority, receipts and execution history intact.
- Dedicated server model residency is retired and reclaimed resources are measured, not estimated.
- Full dependency closure, actual deletion and live retirement remain pending until the owner's machine verifies them.
