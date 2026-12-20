# 0006. How Claude Code sessions are guided here

- Status: Proposed
- Date: 2026-12-20
- Rests on platform decisions: none

## Context

SolidiFi is built mostly by Claude Code sessions, often several at once, started from Claude Duet. Each session starts
cold. On 2026-12-20 the owner shared a general harness kit (in the claude.ai chat "Claude Code project setup docs"):
a short CLAUDE.md, rules that load by folder, agents, skills, hooks, PRD/FRD/STATUS/ARCHITECTURE templates, a
`contracts/` folder and a docs checker. It was written for a generic web app (`apps/`, `services/`, `packages/`,
FR-IDs), not for this repo.

## Options

| Option | Rating /10 | Why |
|---|---|---|
| Copy the kit as it is | 3 | Its PRD, FRD, ARCHITECTURE and STATUS would be a second design beside platform-v3.md and ROADMAP.md; its layout and rules name folders this repo doesn't have |
| Ignore it; keep everything in CLAUDE.md | 5 | Works now, but every session pays for every rule, and nothing carries state between sessions |
| Take its mechanism, fit its content to this repo | 8 | Short CLAUDE.md, rules by folder, on-demand skills and agents, handoffs and a thread registry, with the design's own files as the sources of truth |

## Decision

The third option. Taken and fitted: CLAUDE.md as a short operating manual (merged in place with the working rules
from ADR 0005, whose review checklist moved to the `review` skill so it loads only when reviewing); rules for db,
engine, tests, api, web, docs and CI; agents architect, reviewer, doc-keeper, test-engineer, oss-scout; skills review,
handoff, vertical-slice, scout-oss, sync-docs, adr, start-thread; hooks for a session briefing, a docs gate, a secrets
guard and a local transcript archive; `.context/` for handoffs, threads and sessions; a glossary, an open-source
registry and a Duet guide.

Left out: PRD, FRD and FR-IDs (decisions in platform-v3.md section 3 already carry the requirement, its test and its
status), ARCHITECTURE.md (platform-v3.md sections 0 to 2), STATUS.md (a "Now" board at the top of ROADMAP.md
instead), TEST_STRATEGY.md (ADR 0004 and the testing rule), a separate decisions folder (docs/adr), `contracts/` and
the integrator agent (the cross-layer contract is the `ledger.*` API today; the gateway's OpenAPI file and an
integrator come with M1), and the kit's docs checker and workflow (its useful checks, broken links and numbered doc
copies, were folded into `scripts/check-repo.sh`; its FR coverage check has nothing to count until decisions can be
checked against tests, which is an M0 follow-up once platform-v3.md is in the repo).

## Consequences

- Hooks are files only. They run only on a computer where someone opens Claude Code in this repo and approves the
  project hooks. Cloud sessions that open the repo may also run them; all four only read files and git, and two write
  inside `.context/` (gitignored transcripts, the session index).
- The stop hook will ask, once per turn, for a docs update when code changes without ROADMAP.md or platform-v3.md
  changing. If that proves noisy it can be switched off in `.claude/settings.json` without touching anything else.
- Agent model choices (opus, sonnet, haiku) are defaults from the kit and can be changed per file.
