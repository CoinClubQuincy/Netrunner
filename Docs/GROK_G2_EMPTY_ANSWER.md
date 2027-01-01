# G2 empty answer on calendar and contacts

Level: UNIT for the budget policy. The phone turn itself was not run here.

## Cause

A calendar or contacts question loads that skill into the first prompt. The default on-device budget is 3500 tokens, including 700 reserved for the answer. A contacts first turn with the full skill text measures 2805 prompt tokens, so 2805 + 700 is over the budget. There is no history to trim. The turn then ends with the context-too-long notice instead of an answer. That path does not call the model, so it can finish in a few hundred milliseconds.

Calendar measured under the budget in the same reconstruction (2597 + 700). The same compact step still applies if a real prompt goes over.

## Test

`Tests/NetRunnerStandalone/SkillPromptBudgetTests.swift`

With a reject-only policy the test failed: `contacts turn must compact instead of ending empty`.

With the cure it passed on Linux Swift 6.2.1.

## Cure

When the preflight budget is exceeded and history cannot be trimmed, the turn rebuilds the prompt once with the compact skill schema. It rejects only if that compact prompt still does not fit.

## Not verified

- iOS compile of `ProcessInput.swift`
- A real calendar or contacts question on a phone
- Model output after the compact prompt is sent
