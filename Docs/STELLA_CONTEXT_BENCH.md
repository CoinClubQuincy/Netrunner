# Stella Context Bench

`StellaContextBench` evaluates Stella's continuity layer rather than model intelligence. It uses deterministic fixtures and never contacts production services or reads credentials.

## Run

```bash
GITHUB_SHA=$(git rev-parse HEAD) \
  python3 Scripts/stella_context_bench.py \
  --output artifacts/stella-context.json
```

The command exits non-zero if any required case fails.

## Cases

- `durable_recall`: retrieves a durable Stella operating rule.
- `cross_system_linking`: connects Bureauify, ARC, NetRunner, and Stella through relationships.
- `contradiction_detection`: preserves conflicting current/provisional facts instead of silently selecting one.
- `state_vs_history`: keeps stale success evidence historical while retaining the current blocked state.
- `intent_and_authority`: retrieves the founder's authorization boundary.
- `scope_isolation`: prevents private-project facts from leaking into Bureauify context.

The JSON report records the tested commit, evidence class, case-level checks, limitations, and pass/fail totals. This is fixture acceptance evidence; live ARC, external-account, physical Duo, microphone, speaker, and fingerprint checks remain separate.
