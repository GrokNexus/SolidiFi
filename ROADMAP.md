# Development plan

From a tested design with no product, to one working grid, to a first pilot customer.

Written 2026-12-20. Update this file in place as items move; it is the one plan.

## Now

Live board: overwrite rows, don't append history. The session start hook shows this section to every Claude Code
session, so keep it to 30 lines or fewer.

| Area | Thread | State | Next step | Waiting on | Updated |
|---|---|---|---|---|---|
| Repo home (M0.1) | T01-repo-home | in review: pull request 1, CI green | review and merge | the owner's review | 2026-12-22 |
| v3 import (M0.2) | T01-repo-home | done | built schema equals the tested one; loads clean (94 tables) | none | 2026-12-20 |
| Tests here (M0.3) | T01-repo-home | done: 21 of 21 here, 17 of 17 functional in CI | none | none | 2026-12-22 |
| Grid contract from R4 (M1.3) | R4 comparison | built; 17 of 17 functional tests green here | push for review | the owner's yes to push | 2026-12-22 |
| Phase 0 safety fixes (architecture review 2026-12-24) | Phase 0 | pushed to claude/project-thread-s5v101 (e118165): decisions 99 to 106, t20; all functional tests green | P0.10 lockfile and pinned actions, P0.11 licence | a lock tool; the licence choice | 2026-12-24 |
| Phase 1 robustness (architecture review 2026-12-24) | Phase 1 | pushed to claude/project-thread-s5v101 (b80e0c1), CI green: decisions 107 to 116 (edit locks, error codes, member check, token per transaction, calc pinned, stale grid refused, DuckDB bounds, caps, migrations, statistics and logs), ADR 0007 proposed | gateway and web items (P1.5 to P1.7, P1.9, P1.11, P1.17) | the owner's yes on gateway and web tools; ADR 0007 | 2026-12-24 |
| One home and tracker | design home | done: this repo is the one design (the vNext channel copy frozen at its Dec 20 export); tools/tracker rebuilt to decisions 1 to 128 (Dec 25) | v0.13 review fixes as decisions 117 on | none | 2026-12-24 |
| v0.13 review fixes | v0.13 comparison | decisions 117 to 123 and 128 pushed to claude/project-thread-s5v101 (CI green): t21, migrations 0004 to 0006, the Parquet export; pyarrow added to CI on Pentatope's yes | section 12 item 82's check functions | none | 2026-12-25 |
| Grid, design mode and formula gaps (G0) | gaps task, Pentatope's "Start G0" | G0.1 to G0.4 pushed (abd3235, CI green): decisions 124 to 127, t22; G0.5 pushed: decision 129 (a change recalculates only what reads it, goal seeking uses it) and 130 (linear rules worked a column at a time: same cells, 1.9 times faster; 10 million cells take 104 s); G0.6 rollups built (decision 133, t24: sum, avg, min, max, none and recalculate by account in every grid route, margin % right at cost centre, group and entity level), local commit, push waits on Pentatope's yes | then the working grid (M1.5 to M1.7), Pentatope's order 2026-12-26; G0.5 last part, a run's cells kept as columns | none | 2026-12-26 |
| Working grid (M1) | gaps task (gateway first, Pentatope 2026-12-25); the configurable grid in the vNext channel's grid research task (Pentatope's "1 and 2", 2026-12-26 16:59; the gaps task paused its grid work) | M1.4 gateway built (decision 131, t23) and M1.5 first part (decision 132), pushed with ADR 0008; decisions 147 to 149 (any grid, hierarchy, pivot, values saved as typed, spread; t25, t23; the screen on TanStack Virtual and Query) pushed, CI 52019532365 green with the first green browser run; decisions 154 to 156 (an emptied cell saves empty, a form lists the rows it can take, totals preview edits before a save; t25, t23, grid_unit, browser tests) committed locally | push waits on Pentatope's yes; merge with decision 134 when it lands (migrations 0009 and 0010 drafted again); M1.6 received rows, M1.7 budgets | none | 2026-12-27 |
| Platform UI design (section 19.17) | UI design task | canvas source pushed with section 19.17: two modes, server-decided buttons (not built), every menu; 8 new screens | the action catalogue `ledger.actions` as a decision when built; gateway routes for the 14 `ledger.*` functions without one | the brand on the canvas (Universal Ledger or SolidiFi) | 2026-12-26 |
| Data foundation (decisions 135 to 146) | data foundation task | recorded in platform-v3 section 2 with a map against v3: 3 of 18 parts in v3, 9 partly, 6 need a change; nothing built | the qualifiers discussion (section 12 item 85), then items 83 and 84 | Pentatope: qualifiers | 2026-12-26 |
| Model designer (decisions 150 to 153) | model designer task, Pentatope's "Model designer first" and "Go with all four" (2026-12-26) | designed in platform-v3 section 2 "The model designer": one model definition, model change sets previewed on live data, default models hideable; qualifiers as slots added on demand (Pentatope's choice after the speed test at 47M facts in `benchmarks/grain/`: grain dictionary 5.8x slower on the close month, sorted list 71x, slots as fast as today); local commit, nothing built | after the working grid: slots on demand with item 83, then MD1 | none | 2026-12-26 |
| Rules and calc graph (decisions 157 to 162) | rules task, Pentatope's "Rules editor next" and "Go with all seven" (2026-12-27) | designed in platform-v3 section 2 "Rules and the calc graph": integer columns and one kernel (157; `benchmarks/calc/`: decision 130's 10M-cell rule in 0.43 s, 0.56 GB, exact), a resident calculation per application following the commit log (158), cell-level recalculation (159), Build › Rules on the gateway with CodeMirror 6 (160, approved, not installed), scope, let, case, functions and tests in the language (161), views by downstream closure (162); designed, nothing built | after the working grid: R0 kernel, R1 cells, R2 resident calculation; then MD1; then R3 to R6 (section 12 item 88) | none | 2026-12-27 |
| Write path and workflow (decisions 163 to 174) | write path task, Pentatope's "Write path next" and "Go with all twelve" (2026-12-27) | designed in platform-v3 section 2 "The write path and workflow": one write door of values with read_at, lock before read (163); a conflict shows both numbers (164); spread and adjust as previews with holds and kept leaves over several dimensions (165); planning units from responsibility links, five states, seven actions (166); only the holder writes (167); checks at submit (168); the redline (169); final approval publishes, snapshots and freezes (170); undo of a save and cell history (171); anchored comments (172); server drafts later (173); close and reopen through the API (174); designed, nothing built | WP0 first (the lost-update fix and the conflict dialog), then WP1, WP2 with the working grid, then WP3 to WP6 (section 12 item 89) | none | 2026-12-27 |

---

## 1. Where we are

There is no product yet. What exists is a design that has been built and tested in code, and screens that have been
drawn. Nothing a user touches is connected to the engine.

| Area | Real today | Mock or missing |
|---|---|---|
| Schema (PostgreSQL 16) | One schema in six parts, about 95 tables and 200 functions, loads clean into an empty database | Never run with a real company's data |
| Engine (Python) | Consolidation (one operator, decision 19), five planning models joined by contracts, rule language and compiler, staging, promotion, certification. 19 test suites pass on synthetic data | No accountant has reviewed it (platform-v3.md section 13). Rule evaluator not timed at millions of cells |
| Grid, server side | `ledger.pivot`, `ledger.grid`, `ledger.submit_form`, `ledger.valid_members`, `ledger.explain_cell`, `ledger.spread_to_children`, change feed (decisions 84, 87 to 91); a missing side of a variance stays blank and direction comes from the account or the grid (decisions 92, 93); tested in t18 and t19 | `ledger.pivot` does not yet return the per-cell metadata the screen needs (tier, source, contract, comment, pending; section 19.16) |
| Gateway (the door from screens to the record) | Identity design: signed identity and `ledger.assume` (decision 86) | **Not built.** No HTTP service exists |
| Grid on screen | `web/canvas/src/grid.js`: keyboard, paste, spread, submit flow, explain drawer, all drawn | **Mock.** Numbers come from `src/grids/opex.json`. No network calls |
| Other screens (close, journals, FX, IC, structure, studio, publish, inbox, AI) | Drawn on the design canvas | Mock, and several need gateway calls that don't exist yet (section 19.16) |
| Data in | Staging with control totals and lineage to the file row, tested with made-up ERP and HR files | No real file has been loaded. HR files not staged |
| AI layer | Proposals with evidence, narratives the database checks, Essbase builder (decisions 23 to 32, 70 to 73) | No real language model behind it |
| Sign-in, users, hosting | none | All missing (ADR 0003: one machine until the pilot) |

Honest readiness for a paying pilot today: **2/10.** The hard part (a ledger that consolidates and plans correctly
and proves it) is further along than most products at this stage. The part a customer judges you on (a screen that
works with their numbers) does not exist.

---

## 2. The path

```
 M0 Repo home ──► M1 One working grid ──► M2 Five planning grids ──► M3 Actuals in, variance
   (this PR,         (Opex, end to end,      (contracts flow live      (a real file through staging,
    import, CI)       one machine)            across grids)             explain to the file row)
                                                                              │
                     M6 First pilot ◄── M5 Pilot readiness ◄── M4 Close and consolidation minimum
                     (one customer,      (sign-in, hosting,       (FX, IC, consolidated TB,
                      one planning        backups, migrations,     certify, lock; accountant
                      cycle)              security review)         review)
```

Each milestone ends with something a person can do on screen, not a document. A milestone is done only when its
"done means" holds and `make test` is green on `main`.

Why the grid first: it is how every user touches the product, it is the gap between "tested design" and "product",
and the server side of it already exists. One grid end to end proves the whole chain (screen, gateway, identity,
write path, calculation on read, explain) that every later screen reuses.

---

## 3. Milestones

### M0. Repo home

Goal: one place where design, schema, engine and tests live and move together, with CI.

| # | Item | Done means |
|---|---|---|
| M0.1 | Layout, CI, docs, ADRs, this plan, working rules for Claude Code (CLAUDE.md, .claude/, .context/) | Merged (this PR) |
| M0.2 | Bring the v3 code in with `scripts/import-v3.sh` | The script reports no warnings: built schema equals the last tested `schema-v3.sql`; no fixed machine paths left |
| M0.3 | Functional tests green here, locally and in GitHub Actions | `make test` and the `ci` workflow both report 19 of 19 (plus any CI-only fixes: socket paths, extensions, runtime) |
| M0.4 | Make the engine one installable package (`src/` layout, one package name, pytest calling `run_all`) | Same tests, same results, moved in place; no second copy |
| M0.5 | Retire the old working folders | The project-folder copies are marked read-only history (docs/history.md); edits happen only here |

### M1. One working grid: Opex plan grid, end to end, on one machine

Goal: the Opex grid on the canvas (Platform Engineering, US Parent Inc, Forecast 3+9 against Budget FY27, Jan to Jun
2027) works against the real ledger. Nothing on that screen is mock.

```
 browser                      gateway (api/)                          PostgreSQL 16
 ───────                      ──────────────                          ─────────────
 web/.../grid.js  ── GET  /grids/opex?page ───► ledger.assume(identity) ──► ledger.pivot (cell_meta)
   local buffer   ── GET  /members?cell ──────► ledger.valid_members
   "Submit 3"     ── POST /submit {request_id} ► ledger.submit_form ───────► claims (append only)
   re-read at tx  ◄─ receipt tx ────────────────┘                          receipt, commit log
   explain drawer ── GET  /explain?cell ──────► ledger.explain_cell ───────► claims → staging → file row
   live updates   ◄─ SSE  /changes ───────────── LISTEN ul_commit / ledger.changes
```

| # | Item | Done means |
|---|---|---|
| M1.1 | Choose the grid base. Recommended since 2026-12-24 (ADR 0007, proposed): port, then retire. The canvas grid's keyboard map, parse rules, paste plans and `why()` wording become behaviour tests; the production grid is built once in `web/app/` on the gateway, computing no number of record; the canvas grid is deleted (or renders that component) in the same milestone. Editing `grid.js` in place was the earlier recommendation and is dropped: it cannot run outside the design tool, fixes 10 columns, costs about 289 ms per keystroke at 10,000 cells and computes in floats. The older `studio` grid is looked at for ideas only | ADR 0007 accepted; behaviour tests written first; one grid component at the end of M1, no second one |
| M1.2 | Demo tenant: a seed script builds a company from `packs/default` with Workforce, Capex and Opex input claims that match today's canvas figures | `make demo` gives a database where the Opex grid's numbers equal opex.json's, but come from claims |
| M1.3 | Close the last schema gap from section 19.16: `ledger.pivot` returns per-cell `cell_meta` (tier, source, contract, comment, pending). The other two gaps there are already closed: a missing side stays blank (decision 92) and direction comes from the account or the grid (decision 93). Partly built 2026-12-22 from the R4 review: reads pinned to one commit with a cursor (95), a form save that refuses a cell changed since it was read (96), a state per cell with value or missing, hidden, via (input, rule, contract) and editable with why (97), rounding ties by key (98). Still open: the contract's name, comment and pending on a cell | Decisions 95 to 98 in platform-v3.md section 3 with their tests; the rest of cell_meta as its own decision; `make test` green |
| M1.4 | Gateway: the five calls in the picture. Signed identity per request into `ledger.assume` (decision 86). Local-only dev sign-in that picks one of the pack's people (Admin, Approver, Planner) | API tests on a fresh database: read, submit, retry with the same `request_id` returns the same commit, refusal names the line |
| M1.5 | Grid reads and writes through the gateway: dirty buffer, "Submit N changes", re-read at the receipt, refusal mapped from "line n" back to the cell with the message as written, read-only banner when not Live. Since 2026-12-26 (Pentatope's "1 and 2": the configurable grid, decisions 147 to 149) the one grid opens any grid of any application: context pickers, hierarchy rows that open and close, a pivot at run time, values saved as typed, a spread from a total, virtualised rows and columns (TanStack Virtual, TanStack Query), Excel keys, copy, paste and fill | Browser test (Playwright) in CI; t25 and t23 |
| M1.6 | Received rows (Salaries and Benefits from Workforce, Depreciation from Capex) shown as received through their contracts, read-only, explained by the contract | Explain on Salaries shows the contract `wf_to_opex` and the Workforce cells behind it |
| M1.7 | Performance budgets from section 19.10 measured on a laptop | First paint under 1 s cold, submit to refreshed grid under 1 s, explain under 500 ms; reported in CI (warning first, failing later) |

**M1 done means:** on one machine, a person opens the Opex grid, changes March rent, submits, closes the browser,
reopens it and sees the new value with the H1 total and the variance against budget updated. Clicking the cell
shows the claim: who, when, which request. A second person's change appears without a reload. Every number on the
screen comes from PostgreSQL.

Not in M1: the other four grids, real sign-in, hosting, phone layout, AI.

### M2. Planning: five grids as one application

Goal: the five models (decision 75) work together on screen.

- Workforce, Revenue, Capital spending and Cash flow grids on the same component as Opex.
- Contracts flow live: change headcount in Workforce, see Salaries move in Opex and payroll move in Cash flow.
- Spread a total over months (`ledger.spread_to_children`, largest remainder); member pickers from `ledger.valid_members`.
- Send for review and approve, with the preparer unable to approve; an approved version is
  snapshotted with its rules and contracts pinned.
- Comments and text cells (`ledger.submit_cells`, decision 91).
- Measure the rule evaluator at plan sizes that a mid-size customer would have; if it is slow, that is the next
  engine item (platform-v3.md section 18.2).

**Done means:** one headcount change flows to cash in three grids, a second person approves the version, and the
approved numbers can be reproduced later from the snapshot.

### M3. Actuals in, and variance

Goal: real numbers arrive through the front door.

- Data in screen: upload a trial balance file; mapping, control totals per currency, held lines (never guessed).
- Actual months replace forecast months (rolling forecast, decision 77).
- Variance grid: absolute and percentage, favourable by the account's direction, zero baseline shown blank.
- Explain any actual from the grid to the file row in two clicks.
- First realistic dataset: hand-built and realistic, or a prospect's anonymised file with their written permission.

**Done means:** a trial balance file loads, reconciles to its own control totals to the cent, and every actual on
the variance grid explains back to its file row.

### M4. Close and consolidation minimum

Goal: one group closes a month on screen.

- FX rates entry and approval (enterer cannot approve); intercompany matching with dispute.
- Consolidated trial balance read for one group (DuckDB in-process, decision 85), with NCI and CTA.
- Acquisition record drafted by the engine, approved by a person, frozen (decision 3).
- Checks that block the lock; certify, lock, publish a snapshot with its export.
- **External accountant reviews section 13 of platform-v3.md** against these screens. Findings become decisions.

**Done means:** a group's month goes from loaded trial balances to a certified, locked, published consolidation on
screen, and an accountant has signed off the review list or their findings are fixed.

### M5. Pilot readiness

Goal: safe to hold one customer's real data.

- Sign-in (OIDC) at the gateway, mapped to the signed identity; people and roles managed on screen.
- Tenant provisioning; backups and a restore drill; the schema baseline frozen and migrations from then on
  (db/migrations/README.md).
- Hosting chosen and recorded (ADR); the hosting review suggests one container plus one PostgreSQL instance.
- Logs, slow-query visibility, error reporting.
- Security review of the gateway and the ledger API; data processing terms ready.
- Onboarding runbook: from the pilot's chart of accounts and hierarchies to a configured tenant (ERP builder, and the
  Essbase builder if they come from Essbase).

**Done means:** a pilot's real year loads, reconciles to their source to the cent, and their people can sign in and
plan in the grids.

### M6. First pilot customer

- Scope agreed with them: planning (M1 to M3) first is the shorter path; consolidation (M4) when they close on it.
- Success measured by: weekly use, exact reconciliation every load, one full planning cycle approved in the product.

---

## 4. Cross-cutting work

| Track | What | When |
|---|---|---|
| One design | Every new decision goes in platform-v3.md section 3 with its test; no second copies (CI checks) | Always |
| Engine size | `ulp/engine.py` is one 144 KB file. Split it by responsibility as each part is touched, in place | From M1 |
| Known engine gaps (platform-v3.md sections 12 and 18) | Rule language has no conditionals or allocation functions; rolling forecast seeds by carrying forward only; goal seek solves one driver at a time; staging posts line by line; HR files not staged; promotion doesn't carry link types, trees or master data | Each when a milestone needs it (M2: rules and goal seek; M3: staging; M5: promotion) |
| AI | First real model use: the Essbase-to-v3 configuration builder and variance explanations (agreed 2026-12-17), behind the proposal and evidence checks that already exist | After M3 |
| Scale | Keep the scale runs (t05, t08, t17) passing; run the `scale` workflow before each milestone closes | Each milestone |

---

## 5. Decisions only you can make

None of these block M0. Each is needed by the milestone shown.

| Decision | Options | Needed by |
|---|---|---|
| Repository visibility | Private (the design is unreleased) or public | Before the v3 code is pushed |
| License | Keep proprietary (the placeholder now says all rights reserved) or pick an open license | Before anyone else sees the code |
| Grid base | Port the canvas grid's behaviour into one production grid, then retire the canvas grid (recommended, ADR 0007); canvas grid.js in place (earlier recommendation, dropped for the reasons in ADR 0007); or the older studio grid | M1.1 |
| Gateway framework | Decided at M1 start; Python to sit beside the engine | M1.4 |
| Pilot target | Which industry and which prospect; this sets M3's data and M4's depth | M3 |
| Pending installs | Apache AGE or Neo4j (graph view), platform-v3.md section 12. pyarrow is installed on the test machine and in CI (Dec 25, decision 128) | When a milestone needs them |

---

## 6. First work items

```
[ ] M0.2  run scripts/import-v3.sh from the folder that holds the v3 files; fix any warning it prints
[ ] M0.3  make test green locally; ci workflow green on GitHub
[ ] M1.1  ADR: grid base
[ ] M1.2  make demo: seed tenant matching opex.json from claims
[~] M1.3  ledger.pivot cell_meta: pinned reads, conflict check, cell states, ties (decisions 95 to 98) built; contract name, comment, pending open
[x] M1.4  gateway: read, valid members, submit (idempotent), explain, change feed (decision 131)
[~] M1.5  the one grid in web/app on the gateway (decisions 132, 147 to 149, 154 to 156): any grid, hierarchy, pivot, keys, paste, empty rows, totals before a save; browser tests run in CI only
[ ] M1.6  received rows explained by their contracts
[ ] M1.7  performance budgets measured
```
