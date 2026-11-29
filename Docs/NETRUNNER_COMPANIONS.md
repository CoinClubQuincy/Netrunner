# NetRunner companion interfaces

The NetRunner is the human operator. Stella is the persistent intelligence counterpart. The NetRunner App on iPhone is the hub. Eyes, Watch, and Ears offer different ways to reach the same conversation and authorized capabilities. Duo expands the full app on a foldable. Link connects computers. ARC provides private infrastructure and JR handles authorized engineering and recovery.

Tony Stark’s relationship with JARVIS informs Stella’s behavior. Stella understands intent, anticipates needs, speaks concisely, challenges assumptions with evidence, follows ongoing work, and coordinates providers and execution hosts within the operator’s authority. The behavioral reference has no place in navigation or autonomy settings. Stella is the highest level of abstraction. A Quickhack is the direct, predefined operation at the other end. Cyberdecks, graph loops, agents, and tools handle the work between them.

## One Stella

- Keep a single authorized conversation identity, project context, open decisions, and history. For example, start a conversation through Eyes, continue through Watch or Ears, then inspect the resulting plan on the phone. Handoff opens the corresponding conversation, decision, artifact, or node.
- Keep the Stella hexagon recognizable on monochrome displays. Use a distinct symbol for Ready, Listening, Thinking, Speaking, Executing, and Attention. A subtle glow may accompany real activity. Show icons first, short names second, and explanations on request.
- Keep microphone input, voice output, and captions independent. Use haptics on supported hardware and offer a short success, failure, or attention signal where appropriate. The operator can speak with voice output muted and read captions, or hear private audio with captions hidden.
- Keep controls appropriate to the device. Shared conversation and Quickhack access follow the same workspace, registered targets, and permission rules. Move complex review, long replies, files, detailed logs, and high-consequence decisions to the phone or Duo when the companion cannot present them clearly.
- Report stale, disconnected, and unavailable states. Carry forward approved context and receipts during reconnect. Verify supported local and ARC/JR paths during a public-provider outage. A disconnected or revoked companion loses access to the shared session and operations according to its host permissions.

## Eyes

Keep the display clear at rest. When summoned, show an icon-first launcher with **Stella**, **Quickhacks**, **Vision**, **Projects**, **Devices**, and **Settings**. Support voice, touch, or hardware gestures where the chosen glasses SDK provides them. When conversing, show the hexagon and a short caption or reply audio according to the operator’s output choices. Keep the conversation available without repeatedly reopening the launcher.

**Display-only glasses are a supported design target.** Give them a compact, live view of relevant ARC and project status, short decisions, and important updates. The phone or iPad can provide speech or command input while the glasses show information. Camera and microphone access depends on the actual device.

- **Vision** activates supported camera hardware only after an explicit user action. Display a capture indicator. Identify an object, device, document, or screen, retrieve relevant information, and present applicable authorized operations. Permit external image transmission only with separate authorization.
- **Quickhacks** shows short, relevant actions for the active authorized target. Offer applicable actions such as Inspect, Diagnose, Connect, Review, Repair, and Stop according to scope and device support. Keep approval and evidence attached to the underlying action.
- **Projects** shows actual concise state and attention items. Open details on the phone or Duo when requested. Use status updates and decision prompts on glasses in place of parallel console panes.
- **Devices and Settings** expose supported hardware and display, audio, and permission controls. Use a common adapter interface for compatible glasses. Verify each device SDK, activation gesture, display, microphone, camera, audio, and reconnection behavior independently.

## Watch

Open directly to **Stella**. Tap the hexagon to speak, show a visible Listening state, and return a short response by default. Allow a follow-up or a request for more detail. Provide direct access to favorites, updates, and settings using icons and short names. Use wrist interaction for quick commands, decisions, and attention when the phone or iPad is away.

- **Quickhacks** exposes a small set of eligible favorites chosen by the operator. Show an actual result and verification state. Include Stop where the operator can stop an eligible active operation.
- **Updates** shows brief developments or decisions. Open the exact item on the phone for long responses, documents, visualizations, or extended review.
- **Settings** separates microphone input, voice output, captions, and supported haptics. Keep the watch interaction keyboard-free and avoid terminal or dashboard layouts.

## Ears

Use AirPods or compatible headphones as a private voice interface through the iPhone. The operator can summon Stella, speak, hear short replies, and continue the same conversation without glasses or a watch. Reuse supported audio routing and supported headset controls. Let the operator keep speaking with response voice muted, using captions on the phone or Eyes when available. Check microphone and playback independently, including route changes, interruptions, and disconnects. Guard against a private reply automatically switching to a public speaker when the headphones disconnect.

## Duo, Link, and saved interfaces

- **Duo** uses the normal phone experience when folded. Unfolding opens the multi-console layout with Stella on the left and two to four conversational AI consoles. The operator can describe, hear, and revise a shared plan by speech. Each console preserves its actual session and links straight to its own interconnected Cyber Map. See [Duo and conversational consoles](NETRUNNER_DUO.md).
- **Link** connects authorized Mac, Linux, and Windows computers through lightweight supported adapters. Reuse ARC interfaces for applications, terminals, and files where available. Preserve host authority, capability discovery, disconnection behavior, and revocation.
- **Interface Model Language** renders contextual experiences from Stella conversation and saves named interfaces, such as an approved custom remote. Reuse the canonical Bureauify/ARC IML and IMLR contracts and project to capabilities available on the selected client. See [IML](NETRUNNER_IML.md) and [the master contract](NETRUNNER_ARC_IML_MASTER_CONTRACT.md).

## Evidence and delivery

Use [A21 in the final acceptance directive](NETRUNNER_FINAL_ACCEPTANCE.md) to certify real companion continuity. For every supported interface, record device and OS, build, session identity, actual capture and output where available, Quickhack scope and receipt, continuity, handoff, revocation, and behavior during disconnect or provider outage. Record missing hardware or unsupported SDK functions as blockers to the relevant acceptance path. The iPhone and core provider integrations remain ahead of wearable and hardware expansion in the delivery order.

Requirements were reconciled from the wearable and continuity specifications, the NetRunner and AR Glasses for Development chats, the Cyber Map correction, and the committed Graph Command Center documents. Device-specific support remains subject to implementation and verification.
