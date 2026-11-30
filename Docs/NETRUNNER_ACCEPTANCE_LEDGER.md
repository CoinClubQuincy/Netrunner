# NetRunner acceptance ledger (single authority)

Keyed to `NETRUNNER_MASTER_ROADMAP.md` §13. Supersedes the device-lane ledger in the owner's local reports folder.
Evidence states: SOURCE (code present) · UNIT (automated test) · SIMULATOR · FIXTURE (synthetic integration, never live certification) · DEVICE (physical iPhone) · LIVE (real external service).
Branch `device/ios27-sdk-fence`. Local evidence paths are on the owner's Mac under `reports/netrunner-device/`.

## Updated 2026-11-30

| ID | Item | State | Commit | Evidence | Remaining deficiency / blocker |
|---|---|---|---|---|---|
| M0.01 | Reconcile branches | DONE | 4f8c5f4 | uncommitted 32-file tree committed (71c7b2a..52618e4); roadmap branch merged | PR #5 (CI runner fix) open, merge is owner's |
| M0.03 | Single ledger | DONE | this file | — | — |
| M1.01 | Clean reproducible build | SIMULATOR | 3d7bc5d | `logs/sim-build-agents.log` BUILD SUCCEEDED (Xcode 26.6, iOS 26.5 sim) | signed device build of this commit not yet made; hosted CI pending PR #5 |
| M1.02 | Physical install + cold launch | DEVICE | ef99ede, ffcf040 | signed build27.log; `logs/install-ef99ede.log`; launched PID 5255; `evidence/20261129-1621/0-lock.png` (real pre-auth status: Gemma on disk, 7.1 GB free, 70% charging); 11-30 ffcf040 signed build + install (`logs/build-ffcf040.log`, `logs/install-ffcf040.log`), Face ID unlock, all screens re-captured `evidence/20261130-device/` | — |
| M1.02b | Gemma 4 E2B + offline ASR present on device | DEVICE (files) | ef99ede | app container: gemma-4-E2B-it.litertlm 2.41 GB, sherpa-asr-en, silero VAD | inference answer on device not yet observed (needs owner prompt) |
| M1.04a | Face ID unlock on device, then every owned screen renders | DEVICE | ef99ede+tour fix | `evidence/20261129-1701-device/` 0-lock → 1-stella, 2/3-multi, 4-map, 4b-board, 5-settings; tour.log | lock/background relock/failure path on device not yet exercised |
| M1.04b | Defects found on device | FIXED / OPEN | see commits | (1) briefing time shown in Japanese → fixed (en development region); (2) empty reply after lock mid-generation → fixed b6f623e (cancel on lock, interrupted note, repair on load; 2 core tests) | repaired note confirmed on device (`20261129-2031-device`); a fresh Gemma answer still unobserved |
| M1.03 | Gemma answer, airplane-mode voice/chat, native tools, reboot without Mac | OPEN | — | — | **Owner: hands-on steps on the phone** |
| M1.04 | Lock lifecycle (simulator) | SIMULATOR | 3d7bc5d | `evidence/20261129-1555-sim/*.png`: unenrolled → explicit FAIL; enrolled → Authenticate | device run |
| M2.01 | Typed transactional store + migrations | UNIT | 31ce3b6 | `Authority/AuthorityStore.swift`; AuthorityTests (restart, corrupt store refuses) | SQLCipher-level encryption not added; relies on iOS file protection |
| M2.02 | Identity registry, project boundaries, wrong-sender prevention | UNIT + FIXTURE | 31ce3b6, 46b342f | personal sender rejected for business project; missing identity fails closed; wrong account key refused at registration (SMTP login as the principal) | **owner: paste the company app password once on the phone** |
| M2.03 | Knowledge migration into Authority | OPEN | — | — | StellaKnowledge not yet migrated |
| M2.04 | Relationships, declines, opt-outs, dedup | UNIT | 31ce3b6 | decline blocks re-pitch; 14-day gap blocks duplicate outreach | import of real sent-mail/CRM history (owner data, local only) |
| M2.05 | Correction → approval → rule | UNIT | 31ce3b6 | proposed rule not enforced until approved; Settings approve/reject | — |
| M2.06 | Common gateway, exact approval binding | UNIT (mail paths) | 31ce3b6 | payload/recipient change invalidates approval; stale policy refused at dispatch; native Mail refused for governed projects | plan runs (plan.run), card dispatch (plan.dispatch.claude-code) and Build grants (ce33293, 10 checks) now routed; ArcBridge held |
| M2.07 | Journal, idempotency, reconciliation | UNIT + FIXTURE | 31ce3b6 | duplicate refused; 5xx → unknown → Sent-mail Message-ID reconcile; crash → unknown after restart | — |
| M2.08 | Backup / restore | UNIT | 31ce3b6 | digest check, rollback refusal, restored store enforces same rules | Drive/iCloud target and backup encryption (**owner storage auth**) |
| M2.09 | Cross-chat/provider continuity | UNIT | 31ce3b6, 2989a89 | envelope auto-injected into project turns after routing (delta-cache safe); unrelated turns unchanged; 50 Authority checks | multimodal (image/audio-clip) path not augmented; on-device run with a registered project pending |
| M3.03 | Account-bound mail send (local key + Face ID, no OAuth) | FIXTURE | 46b342f | `Authority/SMTPAdapter.swift`: receipt, principal as From/envelope, dot-stuffing, revoked key / refused recipient / refused message = known failure, drop after DATA = unknown and blocks retry; Keychain .biometryCurrentSet, Face ID per send | LIVE: owner pastes app password, then one owner-approved send to the owner's own address; Sent-folder reconcile for unknown is manual (no IMAP) |
| M5.01 | Context envelope + routing | UNIT | 31ce3b6, 9b3f4f0 | envelope tests; explanatory questions answer directly (regression for 11-29 misroute), live-state questions still route; 115 core tests | on-device confirmation pending |
| M5.04 | Claude Code Mac sessions | LIVE (Mac, HTTP) / SOURCE (phone) | 16a497b, 3d7bc5d, 2b792ea, 0ca435c | gateway live test: 2nd turn recalled 1st-turn context in one session; installed LaunchAgent gateway, English "NetRunner Gateway"; pairing verified by authenticated request (no false "Paired"); tokens stored only as SHA-256 hashes (no Keychain prompt at launch); listener retries with port reuse; `restart-1.txt`, `restart-2.txt` | phone app pairing after the hash migration pending (owner taps Pair + Allow) |
| M5.06–M5.08 | Executable plan loop | UNIT + LIVE (Mac) | 3cd94d7, 0c6ced3, this commit | 44 checks: loop-back, budgets, frozen end condition, crash reconcile without duplicate effect, step mode; log refused for a plan with different card ids; durable `dispatched` marker separates "started, never sent" (safe to send) from "sent, outcome unknown" (Board offers Passed/Failed or explicit Resend, never a plain Send); live recovery above | — |
| M6.03–M6.05 | Board/Map bound to run events | DEVICE (Board) / UNIT | 0c6ced3, c6e6e38 | `evidence/20261129-2031-device/4b-board.png` (project column, plan-ordered cards) and `4c-board-run.png` (pass, pass, fail evaluation → back to Execution, visit 2, steps 4/24, loops 1/4); runner hardening + full workflow: 30 checks | Map run colouring not captured on device; card dispatch to Claude Code sessions not wired; voice editing of cards via Plan Studio only |
| M5.03 | Board cards dispatched to Claude Code (Plan / Build / Evaluate) | LIVE (Mac, phone HTTP path to installed gateway) / SOURCE (phone UI) | 374536d, ce33293, 0ca435c, this commit | `evidence/20261129-build-loop/`: real runner + real Claude Code through `ClaudeCodeSessionProvider.chat`: start → build (real edits) → evaluation FAIL (accents) → build with reason → evaluation PASS → end PASS, accepted, 1 loop; gateway mode tests (build only in build:/ workspaces, evaluator cannot edit, forbidden commands). **11-30 `evidence/20261130-gateway-http/RESULT.md`**: phone HTTP path (pair, bearer, mode fields) against the installed NetRunner Gateway LaunchAgent: start → build → eval FAIL (hidden accent + 20-char cap) → app kill with Execution attempt journaled unsent → gateway reinstall + 2 restarts (pairing survives, wrong/old token 401) → same attempt resumed (no new attempt) → eval FAIL (hard cut) → build → eval PASS → end PASS, accepted, loops 2, 8 attempts / 8 sends; independent check outside Claude: 4/4 tests + 6 own cases | the same loop driven by taps on the phone (Board Send) not yet run; deploy and ARC not enabled |
| M6 Multi-Terminal | Real sessions in columns | SOURCE | 3d7bc5d | `.agent` panes render streamed Claude Code transcript | device/simulator run with paired Mac |
| M8.07 | Quickhack scans gated + audited | UNIT | ef99ede | checkLocal: wildcard forbid blocks, decisions in audit chain (48 Authority checks) | voice authoring/versioning (M8.04–M8.06) open |
| M4, A07/A09 live, ARC adapter | ARC | BLOCKED | — | — | **Owner: ARC authorization hold** |
| M9 | Mac/Duo/Watch/Eyes/Ears | BLOCKED | — | — | hardware + owner |
| M10.06 | Legacy Stella retirement | BLOCKED | — | — | **Owner authorization**; device acceptance first |

## Verification commands (all green at this commit)
- `python3 Scripts/netrunner_preflight.py --swift-tests`: all standalone suites, Authority 70 checks, graph executor 44 checks
- `cd Tests && swift test`: 117 core tests (needs DEVELOPER_DIR=Xcode)
- `cd MacGateway && swift test`: 16 tests (+ `NETRUNNER_LIVE_CLAUDE=1` live session; `NETRUNNER_LIVE_GATEWAY=1 NETRUNNER_PHASE=1|2 NETRUNNER_EVIDENCE_DIR=…` live interrupt/resume against the installed gateway)
- Simulator build: `xcodebuild -workspace PhoneClaw.xcworkspace -scheme PhoneClaw -destination 'platform=iOS Simulator,...'`

## Environment notes
- Metal toolchain after reboot: mount the MobileAsset dmg read-only as user and point `~/Library/Developer/Toolchains/Metal.xctoolchain` at it (no sudo needed).
- Mac disk is the binding constraint (~2–3 GiB free); simulator UI tours deferred to avoid filling it.
