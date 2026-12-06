# NetRunner documentation

Start with the [project README](../README.md). This index lists every document in `Docs/` by purpose.

**Precedence:** the [master roadmap](NETRUNNER_MASTER_ROADMAP.md) sets direction and the single execution queue. The [acceptance ledger](NETRUNNER_ACCEPTANCE_LEDGER.md) is the single record of what is proven. Detailed contracts below stay in force where they agree with both. A specification is never evidence that something works.

## Direction and evidence

| Document | What it is |
| --- | --- |
| [NETRUNNER_MASTER_ROADMAP.md](NETRUNNER_MASTER_ROADMAP.md) | Product doctrine, architecture and authority, milestones M0–M10, gates A22–A30 |
| [NETRUNNER_ACCEPTANCE_LEDGER.md](NETRUNNER_ACCEPTANCE_LEDGER.md) | Current state of every roadmap item, with commit and evidence level |
| [NETRUNNER_FINAL_ACCEPTANCE.md](NETRUNNER_FINAL_ACCEPTANCE.md) | Release gates A01–A21 |
| [NETRUNNER_UX_CERTIFICATION.md](NETRUNNER_UX_CERTIFICATION.md) | Interface acceptance and recorded journey runs |
| [NETRUNNER_GAPS.md](NETRUNNER_GAPS.md) | Gap register NR-01 onward: what exists, what must be verified |
| [NETRUNNER_COHESION.md](NETRUNNER_COHESION.md) | Cohesion review, with [test results](NETRUNNER_COHESION_TEST_RESULTS.txt) |
| [BLACK_BOX_USER_TASK_TEST_MATRIX.md](BLACK_BOX_USER_TASK_TEST_MATRIX.md) | User-task test matrix |

## Stella

| Document | What it is |
| --- | --- |
| [STELLA_CONTINUITY.md](STELLA_CONTINUITY.md) | Conversation and workspace continuity, with [test results](STELLA_CONTINUITY_TEST_RESULTS.txt) |
| [STELLA_AUTHORITY_LEDGER.md](STELLA_AUTHORITY_LEDGER.md) | How Stella's actions pass through the local Authority, with [test results](STELLA_AUTHORITY_LEDGER_TEST_RESULTS.txt) |
| [STELLA_AUTH_NATIVE.md](STELLA_AUTH_NATIVE.md) | Native sign-in and account binding |
| [STELLA_EXECUTIVE_REVIEW.md](STELLA_EXECUTIVE_REVIEW.md) | Executive review loop, with [test results](STELLA_EXECUTIVE_TEST_RESULTS.txt) |
| [STELLA_MIGRATION.md](STELLA_MIGRATION.md) | Moving Stella from the legacy server to the phone |

## Integration and orchestration

| Document | What it is |
| --- | --- |
| [NETRUNNER_ARC.md](NETRUNNER_ARC.md) | The ARC client: transport, observations, jobs, certification gates |
| [NETRUNNER_ARC_IML_MASTER_CONTRACT.md](NETRUNNER_ARC_IML_MASTER_CONTRACT.md) | Shared NetRunner/ARC/IML architecture and completion graph |
| [NETRUNNER_COMMAND_CENTER.md](NETRUNNER_COMMAND_CENTER.md) | Graph, session and host contracts |
| [NETRUNNER_PROVIDER_ORCHESTRATION.md](NETRUNNER_PROVIDER_ORCHESTRATION.md) | Planner and executor providers, portable state, outage handling |
| [NETRUNNER_UNIVERSAL_WORKFLOWS.md](NETRUNNER_UNIVERSAL_WORKFLOWS.md) | Workflow coverage U01–U20 |
| [NETRUNNER_IML.md](NETRUNNER_IML.md) | Interfaces generated from intent; gates I0–I8 |

## Clients and modes

| Document | What it is |
| --- | --- |
| [../Desktop/README.md](../Desktop/README.md) | NetRunner Desktop for Windows, macOS and Linux: views, install, security model, architecture |
| [contracts/README.md](contracts/README.md) | Contracts shared by the phone and the desktop, the plan schema and the fixtures both sides test |
| [explore/README.md](explore/README.md) | Explore Mode: the desktop's simulated guided tour, its isolation guarantees and the vocabulary shared with ARC |
| [NETRUNNER_QUICKHACK_MODES.md](NETRUNNER_QUICKHACK_MODES.md) | Quickhack mode and the adaptive toolkit |
| [NETRUNNER_DUO.md](NETRUNNER_DUO.md) | Foldable posture and multi-console continuity |
| [NETRUNNER_COMPANIONS.md](NETRUNNER_COMPANIONS.md) | Watch, glasses, earbuds and other companion clients |
| [netrunner-ux-reference-v2.html](netrunner-ux-reference-v2.html) | Visual reference for the interface |

## Runtime, skills and platform

| Document | What it is |
| --- | --- |
| [RUNTIME_ARCHITECTURE_PLAN.md](RUNTIME_ARCHITECTURE_PLAN.md) | Runtime architecture |
| [architecture-decisions.md](architecture-decisions.md) | Architecture decision records |
| [SKILL_SYSTEM.md](SKILL_SYSTEM.md) · [SKILL_CONTRACT_V2.md](SKILL_CONTRACT_V2.md) · [tool-canonical-contract.md](tool-canonical-contract.md) | How skills and tools are declared and called |
| [skill-bilingual-sync.md](skill-bilingual-sync.md) | Keeping English and Chinese skill text in sync |
| [ON_DEVICE_GEMMA.md](ON_DEVICE_GEMMA.md) · [IOS_MEMORY_LIMITS.md](IOS_MEMORY_LIMITS.md) | Running Gemma on iPhone within memory limits |
| [AI_RUNTIME_COMPATIBILITY_PLAN.md](AI_RUNTIME_COMPATIBILITY_PLAN.md) · [IOS27_CORE_AI_RESEARCH_PLAN.md](IOS27_CORE_AI_RESEARCH_PLAN.md) | Runtime compatibility and iOS 27 research |
| [PROMPT_PACK_STRATEGY.md](PROMPT_PACK_STRATEGY.md) | Prompt packaging |
| [iphone_agent_permissions_phase1.md](iphone_agent_permissions_phase1.md) … [phase5 summary](iphone_agent_permissions_phase5_summary.md) | Phased permission model for the agent |
| [test-fixtures.md](test-fixtures.md) · [perf-baseline-20260421.json](perf-baseline-20260421.json) | Fixtures and performance baselines |
| [download-refactor-risk-audit.md](download-refactor-risk-audit.md) · [hotfix-plan-v1.0.md](hotfix-plan-v1.0.md) | Engineering risk audits |

## Inherited from PhoneClaw

NetRunner is a fork of [PhoneClaw](https://github.com/kellyvv/PhoneClaw) (Apache-2.0; see [LICENSING.md](../LICENSING.md) for how PhoneClaw's files and NetRunner's CPAL-1.0 files are separated). These documents describe the upstream project and are kept for reference; they are not NetRunner's roadmap or marketing.

| Document | What it is |
| --- | --- |
| [upstream/PHONECLAW-README.md](upstream/PHONECLAW-README.md) · [Chinese](upstream/PHONECLAW-README_zh.md) | The original PhoneClaw README, including model download and LIVE-mode setup |
| [PROMOTION_KIT.md](PROMOTION_KIT.md) · [SEO_GEO_STRATEGY.md](SEO_GEO_STRATEGY.md) · [EXTERNAL_LISTING_CORRECTIONS.md](EXTERNAL_LISTING_CORRECTIONS.md) | PhoneClaw launch and listing material |
