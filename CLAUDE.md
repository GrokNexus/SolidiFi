# Working on SolidiFi with Claude Code

Loaded every session, so it stays short (under 150 lines). Detail loads only when needed: path-scoped rules in
`.claude/rules/`, workflows in `.claude/skills/`, helpers in `.claude/agents/`. The rules themselves live in
[CONTRIBUTING.md](CONTRIBUTING.md) and README "Rules this repo keeps"; this file says how an agent applies them.

## Product and where truth lives

SolidiFi is the Universal Ledger platform: one ledger for close, consolidation and planning. PostgreSQL holds the
record; every other number is calculated when it is read. There is no product yet (see ROADMAP.md section 1).

| Question | Source of truth |
|---|---|
| What is happening now, who is on what | ROADMAP.md "Now" board (read it first) and `.context/threads/THREADS.md` |
| What the platform does and why (decisions 1 to 134, each with its test) | `docs/design/platform-v3.md` section 3. Never read it whole (about 300 KB): grep for the decision number or section |
| What comes next | ROADMAP.md milestones |
| Engineering choices (repo, CI, tooling) | `docs/adr/` |
| Terms | `docs/glossary.md` |

## Commands (exact)

| Task | Command |
|---|---|
| Python dependencies | `make deps` |
| Local database (PostgreSQL 16, /tmp:5544) | `make db-local` (not as root) or `make db-up` with Docker, then `export PGHOST=localhost` |
| Build and load the schema | `make db` |
| Functional tests t01 to t19 | `make test`; one test: `make test T=t07`; with arguments: `make test T="t08 S M"` |
| Scale runs (long) | `make scale` |
| Lint (real errors only) | `make lint` |
| Repo rules (also in CI) | `make check` |
| Regenerate the design canvas | `make canvas` |
| Gateway dependencies; gateway over a demo database | `make deps-gateway`; `make demo` or `make gateway-dev` (serves `web/app/dist`) |
| Web app: build and checks; browser test | `make web`; `make web-e2e` |

## Layout and the rules that load with it

```
db/parts/       schema in six parts (load order in db/build_schema.sh)   rules: .claude/rules/db.md
engine/         ulp/ platform code, packs/, tests/ t01..t19              rules: .claude/rules/engine.md, testing.md
api/            the gateway: ledger.* only (milestone M1)                rules: .claude/rules/api.md
web/            screens; canvas/ is the design canvas (mock data)        rules: .claude/rules/web.md
docs/           design, ADRs, reviews, research, glossary                rules: .claude/rules/docs.md
.github/ etc.   CI, Makefile, compose                                    rules: .claude/rules/ci.md
.context/       handoffs, thread registry, session index, transcripts (transcripts never committed)
```

## Iron rules

1. **One design, updated in place.** The design is `docs/design/platform-v3.md`, `db/parts/`, `engine/`. Change those;
   never add `-v4`, `_new`, `engine2`, a parallel schema or a second doc for the same thing. CI refuses numbered copies.
2. **A decision is the requirement ID.** Product requirements are decisions in platform-v3.md section 3, not FR-IDs.
   A change that adds or changes behaviour names its decision number, updates that row in place (where it lives, the
   test that proves it, status) and adds or updates the test. No decision, no behaviour change.
3. **Vertical slices.** A feature is done when it works from the schema part through the engine and the gateway to the
   screen, with a test at each seam. Use skill `vertical-slice`.
4. **Docs move with code, in the same change.** Code changed: update the ROADMAP "Now" row and any affected doc.
5. **ADR for hard-to-reverse engineering choices** (framework, dependency, hosting, contract break). Skill `adr`.
6. **No new dependency without the scout gate** (skill `scout-oss`): licence on the allowlist, maintained, recorded in
   `docs/oss-registry.md`, and the owner's yes.
7. **Secrets never in the repo, logs, docs, handoffs or transcripts.**
8. **Ask the owner before:** pushing, merging to main, force anything, deleting branches, dropping or rewriting data,
   installing anything, publishing, anything that costs money.

## Before you change anything

- Read the decision a change touches before touching it.
- `make test` (or `make test T=tNN`) before you say a change works. A test passes only when it exits 0 and its result
  files say true (ADR 0004). Report a failing test with its output; never call it done.

## Numbers (break these and the ledger is wrong)

- Money is an integer in minor units; scale comes from `unit.scale`. No floats for money, anywhere, including tests.
- Rounding is half-even; splits use largest remainder.
- Null is never coalesced to zero, from SQL to screen.
- Only claims, links, definitions, frozen records and approved snapshots are stored. Everything else is calculated
  on read. A cache may exist; it is never the record.

## Reviewing a diff

Whenever you review a change, and on your own diff before you call it ready, follow skill `review` (the gate-first,
evidence-or-it-is-not-a-blocker checklist with this repo's ledger rules; adapted from garrytan/gstack, ADR 0005).
For a fresh-eyes review that has not seen the implementation, use the `reviewer` agent.

## Token discipline

- Start from the session briefing (ROADMAP "Now", last handoff, active threads, git), injected by the start hook when
  hooks are on. Otherwise read those yourself; don't reconstruct status from chat.
- Grep platform-v3.md and the large SQL parts for what you need; never load them whole.
- Hand wide searches and reviews to agents and ask for conclusions, not file contents.
- Never load `.context/transcripts/` wholesale; grep it for a specific decision.
- Edit a section rather than rewrite a file. Before context gets long, run skill `handoff`, then compact.

## Parallel threads

- One row per active thread in `.context/threads/THREADS.md` (goal, decisions, layers, files it owns, branch, state).
  Start one with skill `start-thread`; touching another thread's files means coordinating there first.
- Threads meet only through the `ledger.*` API (and, from M1, the gateway's OpenAPI file) and the test suite.

## Definition of done

- [ ] Decision number(s) named; platform-v3.md row updated in place
- [ ] Tests at each seam touched, all green with `make test`; `make lint` and `make check` clean
- [ ] ROADMAP "Now" row updated; affected docs updated in place; ADR if an engineering choice is hard to reverse
- [ ] Handoff written if the session ends with work in flight

## Text, not pictures

Diagrams are text (fenced box drawings or tables). No images in `docs/`. Be direct, flag weak assumptions, state
uncertainty instead of guessing.
