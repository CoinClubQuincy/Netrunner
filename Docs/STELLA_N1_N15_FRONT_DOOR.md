# N1 and N15: ARC contract and one front door

DO NOT MERGE. Logic lives in `LocalPackages/StellaFrontDoor` so it can be tested with SwiftPM on Linux. The iOS app is not wired in this change: this VM has no Xcode.

## What a person gets

Stella answers what is live, what is stuck, and what needs this person. Each fact carries its age and its source. Unknown is said as unknown. Shared screens are the same four lists: Live, Stuck, Needs you, Briefing.

## Contract with ARC

Netrunner knows one HTTPS address and asks ARC. ARC itself is out of scope. Tests use `StandInArc`.

- `briefing(for:now:)` returns live, stuck, needs-person and unknown facts for that person.
- `role(for:)` returns the role ARC holds. Netrunner does not invent a role. Sign-in, joining and leaving stay with ARC.
- An unreachable ARC yields an unknown briefing. It does not invent live state.

## N15 rules in this package

- Every briefing, role, talk and model job names a `PersonID`. There is no default owner.
- One person cannot read another person's talk history.
- Models sit behind `ModelWorker`: job in, result, proof and cost out. Swapping `selectedID` changes the worker.
- Stella's own reasoning (`runForStella`) refuses `paidRemote`. Delegated work may use a paid worker.
- Moving ARC is `replacingArc` with one new address.

## What was not built

- Native shared screens in the iOS app.
- Live ARC.
- Wiring `Tools/ArcBridge.swift` to this contract. The existing bridge still uses one Keychain account `"gateway"` and is unchanged here.
