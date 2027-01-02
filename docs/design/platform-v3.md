# Universal Ledger platform v3: one design that carries today's decisions

Status: built and tested on PostgreSQL 16, 2026-12-18. Not yet reviewed by an accountant or by you.
Updated in place 2026-12-18: one consolidation engine (decision 19); then the unchecked parts tested
(cash flow and CTA split at 3.7M claims, records dated in an earlier year, unrealised profit), 5 engine
defects fixed, decisions 21 and 22 added, and a list for an accountant's review (section 13). Then the AI
layer (section 16, decisions 23 to 27): exact variance attribution, narratives the database checks, an
Essbase-to-vNext config builder, drafted consolidation journals, and agents that only propose. Then the
Essbase reconciliation moved into the database (decision 28): the source files are stored there and every
cell is recomputed from them before a pack can be submitted, approved or activated. Then the AI layer was
tied to the master data graph (decisions 29 to 32): the structure step splits by change set and a booking
step shows misbookings against the declared links; an explanation is checked for the reader it is written
for; a narrative cites the link path behind each structure and booking line; and the Essbase builder maps
attribute dimensions, UDAs, shared entities, renames and moves to links. Then the coverage
gaps of section 17 were built (decisions 33 to 39): what a change triggers is declared per semantic and the
impact preview obeys it; the dependency semantic is used (close calendar with critical path, controls over
key accounts, rule graph); profit centres and counterparty kinds in the default; the missing four-company
examples; payroll and intercompany checked by the one generic anomaly engine. Then the remaining open
items were built (decisions 40 to 52): an entity merge inside consolidation, every record kind on all four
companies, proportionate consolidation of joint operations, GAAP adjustment books and a statutory entity
tree, plan grain for any pair of dimensions, a dated change of functional currency and hyperinflation,
Pillar Two, transfer pricing, price-volume-mix, emissions, an intercompany dispute workflow, vendor industry
packs, and onboarding from ERP and HR files. Carve-out statements are still not built. Then nine ideas from
a review of schema v6 were folded in (decisions 53 to 61): identity from the database login and a narrow
ledger API for everyone but the platform service, retry-safe writes with receipts, claims only under a commit
open in their own transaction, missing keys, a claim's sensitivity never lowered, one rounding rule with
allocation lines that add up, the claims behind every number read, the direction of a variance, and actuals
only from loads or approved journals. Then seven ideas from a review of schema v7 and four more custom
dimension slots were folded in (decisions 62 to 69): a fence between closing a period and posting into it, a
ledger role that can only read and append and no superuser code, complete totals when detail is hidden,
drill-through to the claims behind a cell, allocate-and-post in one call, read-only and deny exceptions on the
link-derived access, one insert per submission, and custom slots d7 to d10. Then four ideas from a review of a
schema v7 with AI features were built our way (decisions 70 to 73): every agent proposal carries its evidence
(model version, prompt and context hashes, cited sources checked against the ledger), every decision on a proposal
records its outcome and reason so each agent's acceptance rate is measured, each agent's capabilities sit on its
responsibility links and cover a subtree, and the platform's own checks run when a proposal is made and again
when it is approved. Then the last open item of the schema v6 review (decision 74): plan, forecast and what-if
numbers only on combinations the links allow, derived from the link types the application already declares
(a cost centre in its entity, a position in its cost centres), with exceptions as dated links approved in a change
set, checked for every writer, named by line in the ledger API and refused when an agent proposes them. Then every
capability gap of a review against 12 subsystems was built (decisions 75 to 84, section 18): five component models
(workforce, revenue, operating expenses, capital expenditure, cash flow) joined by versioned contracts that are
calculated on read, reconciled, pinned in every snapshot and refused at approval when they break; a typed rule
language with a compiler, the database's own check, a cell trace and dependency analysis; goal seeking through the
same calculation, booked only as an approved proposal; the rolling forecast as a process; staging with recorded
transformations so lineage runs from a claim to its file row; promotion from dev to test to prod with a diff, an
approval and a reconcile check; certified publication as one flow; percentage variance, close status and the
checks before go-live; and grids with a pivoted, sorted, filtered and paged query and form write-back. Later (2026-12-26)
the data foundation every customer model stands on was agreed and recorded (decisions 135 to 146, section 2 "The fact and
its basis"): a fact has five essentials (measure, value, unit, time, basis), the platform stamps it, everything else is an
open qualifier that a profile may require, and basis is one tree with two fixed roots, Observed and Projected; a map of what
v3 already does sits beside it, and the changes are planned (section 12 items 83 to 85), not yet built. Then
(2026-12-28) the metadata catalogue was agreed (decisions 195 to 206, section 2 "The metadata catalogue"): one change
pipeline for every kind of object, one compiled catalogue image per metadata commit, a kind registry, meaning cards,
AI through the same door and one Build workspace; section 12 item 91, steps C0 and C1 built 2026-12-28. This file,
schema-v3.sql and the code in this folder are the one design; every later change goes into them, never
into a new version.
Everything here is text. There are no pictures.

The reference documents (v2 draft, snapshot design, snapshot delta) are unchanged. v3 is a new
schema file that loads them and adds the platform on top.

---

## 0. How it works

Added 2026-12-19 at your request: six views of the platform end to end, as text. Each view summarises sections
that follow (storage: 6 and 8; consolidation: 2, 7; planning: 18.1; master data: 4; AI: 16). Where a view and a
later section differ, the later section is the detail and this view should be corrected.


### 0.1 The whole platform in one picture
```
 SOURCES     ERP trial balance, HR roster, FX rates, Essbase export,
             people typing into grids and forms
                    │
                    ▼
 STAGING     received → parsed → mapped → control totals → posted
             (lines with no home are held, never guessed)
                    │
                    ▼
 ┌──────────── POSTGRES: THE RECORD (one schema) ─────────────┐
 │ members       links: ONE table,       claims: append only, │
 │ (dated life)  10 semantics            never edited         │
 │               (hierarchy, ownership,                       │
 │               mapping, assignment,    TB totals: running   │
 │               allocation, ...)        sums of claims       │
 │               two clocks: true-when                        │
 │               and known-when          frozen consol records│
 │ definitions: rules, contracts,        approval snapshots   │
 │ checks, pinned per version            receipts (hash chain)│
 └──────────────────────────┬─────────────────────────────────┘
                            │ everything below READS, stores nothing
                            ▼
 ENGINES ON READ   aggregation · consolidation · allocation ·
                   plan rules and contracts · checks · security
                            │
       ┌────────────────────┼───────────────┬───────────────┐
       ▼                    ▼               ▼               ▼
  grids, forms       consolidated TB,   variance and    snapshot at
  (pivot, write      NCI, CTA,          narrative that  approval =
  back)              cash flow          cites rows      point-in-time
                                                        export
```
The one rule: claims, links, definitions, frozen records and snapshots are stored. Every other number is calculated when it is read.

### 0.2 Life of one actual number
```
 ERP line: DE01, acct 6100, March, EUR 12,000
   │ staged: mapped to entity DE01, account Rent, CC-4100;
   │ control total per currency must match the file
   ▼
 claim (Actual, Mar, DE01, Rent, CC-4100, EUR 12,000)  written once
   │ trigger → write log → merger folds it into TB totals (exact)
   ▼
 someone opens "Opex, Europe, March, USD"
   │ links as of 31 Mar: CC-4100 → ... → Europe
   │ rate: March average EUR/USD
   ▼
 grid cell = sum through the tree, translated on read
   │ click it: trace → claim → staging line → file row
   ▼
 March locked → snapshot stamped with rules hash, structure hash,
 rates hash and "as known at" time = provable a year later
```

### 0.3 Close and consolidation
```
 TB loads (staging) ─► IC matching ─► ownership and rate changes approved
                                            │
 "Gulf_Offshore needs an acquisition record" ◄┘  (the database asks)
        │ drafted by the engine, approved by a person (not the preparer,
        │ never an agent) → FROZEN, hashed
        ▼
 consolidate on read:
   level-0 claims ─► operator (node, out account, coefficient)
     ─► translate by rate class ─► eliminate at lowest common parent
     ─► NCI ─► CTA by flow ─► cash flow
        │
 every close: record checks (basis, price, integrity, goodwill,
 structure) ─► a broken record blocks the lock until recomputed
        ▼
 certify ─► lock ─► snapshot
```

### 0.4 Planning: five models, one store, joined by contracts
```
 WORKFORCE  Headcount x Avg_Salary ─► Salaries, Benefits
    │ wf_to_opex: position → cost centre, same month
    ▼
 OPEX       Rent, Travel + received Salaries, Benefits, Depreciation
    │ opex_to_cash: payroll same month, suppliers a month later
    ▼
 CASH FLOW ◄── rev_to_cash: 60% after 1 month, 40% after 2 ◄── REVENUE
    ▲                                                   Units x Price
    └── capex_to_cash: same month ◄── CAPEX (PPE)
                                       └─ capex_to_opex: 36-month
                                          straight line ─► OPEX
```
- A model reads only what it holds. Anything else arrives through a contract, and nothing is copied.
- Every amount is accounted for: placed, after the window, replaced by actuals, or unplaced. A break blocks approval.
- Plan input lands only on combinations the links allow (CC-4100 can't be planned in an entity it doesn't belong to).

### 0.5 Changing master data
```
 "move CC-4100 from DE01 to US01 from 1 April"
   ▼
 change set: links staged, nothing live yet
   ▼
 impact preview, limited to what that link type declares it can move
 (journals, mappings, claims, plans, security, checks, definitions);
 verify mode flags anything that moved but wasn't declared
   ▼
 approved by someone else (never an agent)
   ▼
 old link ends 31 Mar, new link from 1 Apr:
 March reports as-was, April as-is, both readable forever
```

### 0.6 Where AI sits
```
 agent ─ proposes ─► evidence checked (model, prompt hash, cited
                     cells still equal the ledger) ─► combination
                     and lock checks stored ─► waits
 person (not the author) ─► accept / modify with reason / reject
                            only accepted lines are booked
 narratives: every figure must cite a row of the engine's table,
             or the database refuses the text
```

What is real today: all six are built and tested, but only on synthetic data Claude made. No real company's year
has run through the platform, and no real language model is behind the AI layer. The consolidated read at 3.7M
claims takes 3.1 to 3.7 s since decision 85 (11 to 16 s before; section 12 items 10 and 66).

---

## 1. What you get, in one screen

```
schema-v3.sql  (7,194 lines, 92 tables, 196 functions, loads clean on PG16)
  = v2-draft.sql                 the ledger: claims, members, periods, rates, commit log, row security
  + snapshot-delta.sql           approval snapshots (the decision "store at approval")
  + sql/10-link-model-delta.sql  10 link semantics and what each change can trigger, one typed link table,
                                 lifecycle, change sets, sensitivity, cycle check, custom slots d1 to d10
  + sql/20-engine.sql            structure at a date, path maps, checks (incl. checks that read claims),
                                 impact, workforce, neighbours with semantics, critical path, dependents,
                                 rule graph, lineage successors; access and agent capabilities from links;
                                 plan input rules derived from links and their check, rule conflicts (decision 74)
  + sql/25-v3.sql                today's decisions: records, TB totals, operator diff, go-live control,
                                 structure stamp, dividend check, AI views for consolidation and plan grain
                                 AI guards: narrative check, event and activation guards, agent main-line guard,
                                 stored import sources and the database's own Essbase reconciliation;
                                 entity events (merger, functional currency change, hyperinflation) with
                                 price indexes; plan grain for any pair; IC disputes; vendor pack releases;
                                 the database's own ERP and HR reconciliation (decisions 40 to 52);
                                 login binding, receipts, live-commit check, missing keys (decisions 53 to 61)
                                 period fence, write-scope policy, drill-through, allocate (decisions 62 to 68)
                                 AI proposals: evidence, outcomes, checks, accuracy views (decisions 70 to 73)
                                 valid plan combinations: ledger.valid_members (decision 74; the rules are in part 20)
                                 capability gaps (decisions 75 to 84): model_account and contract breaks, compiled
                                 rule checks, roll_forecast, staging and lineage, promotion, certification,
                                 close status, go-live checks, calc cache for SQL readers, ledger.pivot, submit_form
                                 schema ledger: the only interface for logins other than the platform service
                                 (submit, review, grid, rolling, explain_cell, allocate, spread, variance,
                                 account_variance)
  + sql/30-roles.sql             app role grants; ledger_owner reads and appends only (decision 63)

packs/default.py                 the universal default: a template an organisation may pick (232)
packs/oil_gas.py, meta_like.py,  four industry packs shipped as vendor releases (oil and gas, tech/SaaS,
apple_like.py, anthropic_like.py  consumer hardware, AI lab), installed on the default, extension only
ulp/consolidation.py             THE consolidation operator: the only one (decision 19)
ulp/engine.py                    platform engine: reads claims, links, ownership, rates and frozen
                                 records from Postgres, calls the operator; drafts records; cash flow
ulp/rules.py                     the engine's rule part (decisions 75 to 81): the rule language and its compiler,
                                 every model calculated on read with its contracts, cell trace, dependency
                                 analysis, goal seeking, the plan snapshot and its export
ulp/ai.py                        AI layer: narrative template, Essbase builder and reconciliation,
                                 ERP and HR onboarding builder and trial balance load,
                                 proposals; the numbers come from Engine.explain and
                                 Engine.consolidation_journals (section 16)
ulp/ (rest)                      loader, staging (Stager), promotion packages
tests/t01..t07                   day one, four companies, scenarios, integrity and security, scale,
                                 regression against the consolidation benchmark, v3 additions
tests/t08_flow_scale.py          cash flow and the CTA split by flow at 64k, 840k and 3.7M claims
tests/t09_prior_year.py          records dated in an earlier fiscal year; opening, restatement, lock
tests/t10_unrealised_profit.py   unrealised profit on group stock against an independent reference
tests/t11_ai_layer.py            AI layer: attribution, isolation, narratives, journals, Essbase
tests/essbase_fixture.py         synthetic Essbase outline, calc script, export and retrieve (not real Essbase)
tests/t12_gaps.py                every change kind on all four companies, semantics per hop, rule cycle,
                                 intercompany before consolidation, lineage (section 17.9 gaps)
tests/t13_open_items.py          the open items of decisions 40 to 52, each against figures worked out in the test
tests/erp_hr_fixture.py          synthetic ERP and HR files (companies, chart of accounts, cost centres, trial
                                 balance, rates, roster, payroll); every name and number made up
tests/t14_ledger_api.py          decisions 53 to 61: logins, the ledger API, live commits, keys, rounding, direction
tests/t15_v7_review.py           decisions 62 to 69: period fence, least privilege, complete totals, drill-through,
                                 allocate, access exceptions, one insert per submission, slots d7 to d10
tests/t16_ai_proposals.py        decisions 70 to 73: evidence on agent proposals, outcomes and accuracy, capabilities,
                                 checks when proposed and when approved
tests/t17_plan_combinations.py   decision 74: valid plan combinations on the default and the four companies; with
                                 the argument scale, 50k cost centres, 100k positions and 1.2M plan claims
tests/t18_capability_gaps.py     decisions 75 to 84: the five models as one application on the default and four
                                 companies, the rule language, goal seeking, rolling forecast, staging, promotion,
                                 certified publication, close status and go-live, grids
tests/speed_vs_old_operator.py   the merged operator against the one it replaced, at 18M claims
tests/run_all.py                 runs every test on its own fresh database; a test passes only when it exits 0 and its
                                 result files say pass; writes results/run_all.json
build_schema_v3.sh               rebuilds schema-v3.sql from the parts
```

Coverage of every design point from today's conversation, with its test, status and the gaps (sized): section 17. Both sides of the conversation are logged in `../conversation.md`.

schema-v3.sql is self-contained: load it into an empty PG16 database and it is the whole platform.
All six parts, the v2 draft included, are in `db/parts/`, so the build needs nothing outside the repo. The schema
built in the repo on 2026-12-20 equals the last tested schema-v3.sql byte for byte below its header.

How to rebuild and test (since 2026-12-20 the design lives in the SolidiFi repo; run from the repo root):

```
make db-local                  # local PostgreSQL 16 on /tmp:5544 (or make db-up with Docker)
make schema                    # db/build_schema.sh writes db/build/schema-v3.sql from db/parts/
make test                      # t01 to t19, each on a fresh database; exits 1 on a failure (engine/tests/run_all.py)
make test-all                  # the same, then the scale runs
make test T="t08 S M"          # chosen tests (t06 needs duckdb; t08 takes S M L; t17 takes scale)
sh db/setup_db.sh lm6          # by hand: new database, loads the built schema
cd engine && PGDATABASE=lm6 python3 tests/t01_dayone.py   # one test; it exits 1 and writes pass false when a check fails
cd engine && N_CC=20000 N_POS=40000 PGDATABASE=lm python3 tests/t05_scale.py
```

Where this file's older names now live: `sql/*.sql` and the two reference files are `db/parts/`; `build_schema_v3.sh`
is `db/build_schema.sh`; `tests/setup_db.sh` is `db/setup_db.sh`; `ulp/`, `packs/` and `tests/` are under `engine/`;
`ui/` is `web/canvas/`; `tracker/` is `tools/tracker/` (docs/history.md has the full map).
---

## 2. The shape of the platform

```
                         ┌──────────────────────────────────────────────┐
                         │  EXTENSIONS (per company, declare only)      │
                         │  new link types, trees, allocations, checks  │
                         │  never edit anything below this line         │
                         └──────────────────────┬───────────────────────┘
                                                │ declares
                         ┌──────────────────────▼───────────────────────┐
                         │  UNIVERSAL DEFAULT (a template to pick)      │
                         │  28 link types, 7 trees, chart of accounts,  │
                         │  flows, scenarios Actual/Plan/Forecast,      │
                         │  consolidation roles, checks, allocations    │
                         └──────────────────────┬───────────────────────┘
                                                │ uses
┌───────────────────────────────────────────────▼──────────────────────────────────────────────┐
│ CORE (fixed)                                                                                 │
│                                                                                              │
│  MASTER DATA                    STRUCTURE                         NUMBERS                    │
│  member (dated lifecycle) ──┐   link (one typed table)            claim (append only)        │
│  member_attr (sensitivity)  ├──► 10 semantics with fixed rules ──► read through links        │
│  principal (people)         │   change sets (preview, approve)    tb_total + write log       │
│  definition (rules, pinned) ┘   ownership_at (day level)          consolidation_record       │
│                                                                   snapshot (approved)        │
│                                                                                              │
│  ENGINES: aggregation, consolidation, allocation, derived dimensions, checks, security,      │
│           impact, workforce, plan grain. All read the same link table.                       │
└──────────────────────────────────────────────────────────────────────────────────────────────┘
                                                │ projects (optional, read only)
                         ┌──────────────────────▼───────────────────────┐
                         │  GRAPH VIEW FOR AI: v_graph_node, v_graph_edge │
                         │  Neo4j or Apache AGE only if a benchmark      │
                         │  shows it is needed. Meaning only, no numbers.│
                         └──────────────────────────────────────────────┘
```

The rule that holds it together: every relationship between two things (a cost centre and its
entity, an employee and a position, an entity and its owner, a rule and the rules it pins) is a
row in one link table, typed by one of 10 semantics. Every engine reads that table. So master data,
consolidation, planning and security cannot drift apart: they read the same rows.

### The fact and its basis: the foundation every customer model stands on (decisions 135 to 146)

Agreed with Pentatope on 2026-12-26 between 10:52 and 11:38 (conversation.md has both sides). Why: SolidiFi is a
platform, "a framework or canvas and tools for organization to work on their financial analytic data modeling", on
which an Anthropic or a Google builds its own planning, reporting and consolidation without new platform code. It is
its own product, independent of PHYSIKA and NumeriQ. So the platform fixes as little as possible about a number, and
fixes it in one place: "not over engineer ... simplifi the basics and make it adaptive and flexible".

```
  LAYER 2  CUSTOMER        their measures and qualifiers, as many as they need
           (Anthropic:     model, cluster, GPU type, API customer, token tier; Google: product, ad format, region)
                                     │ declares, never edits below
  LAYER 1  PROFILES        finance, workforce, reference data, operations ...
           (pack data)     which qualifiers a measure's facts must carry, which bases they may take
                                     │ uses
  LAYER 0  THE FACT        five essentials + the stamp; the same for every organisation, never changes
  ┌────────────────────────────────────────────────────────────────────────────────────────────────┐
  │ measure   what is counted        Revenue, Headcount, GPU hours, Oil price (an account is a     │
  │                                  measure with a finance type)                                  │
  │ value     how much               an exact integer in the unit's minor units                    │
  │ unit      in what                USD, bbl, hours, count, ratio; currency is one kind of unit;  │
  │                                  defaults from the measure                                     │
  │ time      when it is true        a period, or a from-date open to the future for a constant    │
  │ basis     observed or projected, and which version (one attribute, decision 138)               │
  ├────────────────────────────────────────────────────────────────────────────────────────────────┤
  │ stamp     added by the platform, never typed: who, from where (load row, journal, proposal),   │
  │           recorded at (commit). Gives audit and "as known on date X".                          │
  ├────────────────────────────────────────────────────────────────────────────────────────────────┤
  │ qualifiers  0 to many, open: entity (owner), account type, counterparty, product, cost centre, │
  │             cluster ... Owner is a qualifier: an FX rate, a commodity price, a tax rate or a   │
  │             benchmark has no internal owner, and forcing one invents a fake entity.            │
  └────────────────────────────────────────────────────────────────────────────────────────────────┘
```

**Basis** (decisions 138 to 146; Pentatope's "Copy" at 11:13 and "All as suggested" at 11:38). One tree per
application. Its two roots are fixed by the platform and tell the platform what kind of number it is; everything
beneath is named and nested by the customer. Observed numbers come from a source of record or an approved journal and
change only by a new correcting claim. Projected numbers come from people, rules and models, and are versioned and
approved.

```
  Basis
  ├── Observed  (platform root)
  │     └── Actual                              a restatement is a new observed claim, never "Actual v2";
  │                                             actuals as known on a date come from the stamp
  └── Projected (platform root)
        ├── Budget ── 2027 ── v1, v2, v3          each leaf is a version: a full copy when created (decision 140)
        ├── Forecast ── Q2 6+6                     frozen once approved (decision 141)
        ├── What-if ── High growth
        └── Assumption

  Stored on every fact: the leaf's id, one small integer. The tree is for naming and navigation only.
  Read on demand, never stored: blends such as "actual to the closed month, forecast after" (decision 142).
```

How a variance between any two bases is read (decisions 143, 145, 146):

```
  read Budget 2027 v3 against v2 (or Actual against Budget, Forecast against Budget, several as grid columns)
    1. partitions: model, basis, period          only the two leaves' partitions are read
    2. one columnar scan                         both sides summed in the same pass, grouped at the shared grain
    3. compare minus base                        favourable or unfavourable from the measure type (decision 60)
    approved leaf: its totals were computed once, at approval; working leaf: cached, only changed cells recomputed
```

**Qualifiers and model definitions** (section 12 item 85) were settled on 2026-12-26 at 19:29 as decisions 150 to 153
("Go with all four"): qualifiers have no fixed cap, each model is one versioned definition changed through a model
change set, the default's models are templates a customer can hide, and drafts are previewed on live data. Qualifiers
are stored as slots added on demand (Pentatope's "Add slots on demand", 20:06), after the grain dictionary and the
sorted list both failed their speed test (decision 150). The next subsection has the model designer these decisions
make.

#### What v3 already does, partly does, or needs to change

Checked against `db/parts/` and `engine/ulp` on 2026-12-26 (branch head 31faf79). Of 18 rows, 3 are in v3 as agreed,
9 partly, and 6 need a change. No code was changed with these decisions: every gap touches the claim table's shape or
the scenario model, and both change again with the qualifier decision, so they are planned together (section 12 items
83 and 84) instead of built in pieces.

| Part of the foundation | v3 today | State | Change needed |
|---|---|---|---|
| measure (135) | `claim.account_id`; non-money accounts with units already work (headcount, bbl, emissions) | Partly | call it a measure; an account is a measure with a finance profile |
| value (135) | `claim.amount` bigint at `unit.scale`, half-even (decision 58) | In v3 | none |
| unit (135) | `claim.unit_id`; `unit.kind` currency, volume, energy, mass, time, count, ratio, price | Partly | a default unit on the measure, used when a fact gives none |
| time (135) | `claim.period_id`; constants live outside claims (`rate`, `unit_conversion`, `ownership` carry `valid` dates) | Partly | a fact may carry a from-date open to the future instead of a period |
| stamp (136) | `commit_log` (actor from the database login, kind, at), `claim.tx`, `load_batch_id` + `source_row`, `journal_id`, `proposal_id`, staging lineage, `ul.claims_at(tx)` | In v3 | none (source is spread over four columns; one source reference would be tidier, not needed) |
| qualifiers open, owner a qualifier (135) | `entity_id`, `flow_id`, `origin_id` required on every claim; `counterparty_id`; slots d1 to d10 | Change | entity, flow and origin required only by the profiles that need them; no fixed cap on qualifiers: slots added on demand, named by qualifier code everywhere above storage (decision 150); entity, flow, counterparty, origin and book stay physical columns, nullable, named through the catalogue, and platform roles tell the engine what each means (decisions 190, 191) |
| profiles (137) | requirements are claim columns, the same for every measure; `account_class` holds the finance type | Change | a profile per measure: required qualifiers, allowed bases; per qualifier required, optional or not allowed, with an input level, and a customer may only tighten (decisions 188, 194) |
| basis tree, two roots (138) | `scenario` with four fixed classes actual, plan, forecast, whatif; flat; the class is the partition key | Partly | a parent per basis member and the two roots; kind read from the root |
| estimate on observed (139) | claim kind has no estimate marker | Change | a qualifier with the estimate role on observed facts (decision 191) |
| new version is a full copy (140) | no copy; decision 77 seeds the month entering a rolling forecast from the month before; workspaces overlay changes on a base commit | Change | `ledger.copy_basis(source, target, as_of, rule)` writing a stamped copy |
| copy from any basis, optional rule (140) | none | Change | the same call; rule written in the rule language (decision 76), e.g. actual +5% |
| approved version frozen (141) | approval freezes a snapshot (decisions 1, 81); the scenario still takes claims; a rolling forecast rolls in place and publishes many labels on one scenario (77) | Partly | refuse a claim into an approved leaf; a roll becomes a copy to the next cycle's leaf; decisions 121 to 123 read "newest approved snapshot" of the leaf |
| blends on read (142) | `scenario_setting.inherits_from_scenario_id` and `actuals_through_period_id`: a scenario reads actuals before its start, on read (decision 77) | Partly | a named blend definition over any bases |
| profile restricts bases (137) | decision 61 limits how actuals arrive (loads and approved journals only), not which measures may be projected | Partly | the profile's allowed-basis list checked on every write |
| grain may differ, variance at shared grain (143) | `scenario_setting.leaf_grain`, `annual_after_period_id`; plan grain (decision 44); rollups (decision 133) | Partly | a variance read that finds the shared grain of the two bases itself |
| archive untouched working versions, approved never deleted (144) | claim partitions by fiscal year can be detached without deleting a row | Change | a per-application setting (default 12 months) and an archive job that skips approved leaves |
| variance = compare minus base, direction from the measure (145) | `ledger.variance`, `ledger.account_variance` (decision 60) | In v3 | none |
| speed: basis as one integer, partitions, approved totals once, working cached (146) | `claim.scenario_id` int on every claim; partitions by class and fiscal year; DuckDB read path (85); snapshot aggregates (81); recalc only what reads a change (129); cache cleared by operator diff (5) | Partly | partition by model, basis and period; a two-basis variance read as one call; benchmark at Google-like volume (only about 47M claims tested) |

### The model designer: how a customer builds a model with no code (decisions 150 to 153)

Pentatope's "Model designer first" (2026-12-26 19:10) and "Go with all four" (19:29). Research, gap list and the
click-by-click design are in `solidifi/reports/SolidiFi model designer.md` in the project folder; this subsection is
the part that binds the build.

Today a model is already data: packs are dictionaries applied by the generic loader (`ulp/pack.py`), rules and
contracts are text in the rule language, and promotion moves a model as a pack-format package (decision 80). What is
missing is any way for a customer to change that data, a shape for each measure (`model_dimension` exists in the v2
draft and nothing reads it), and room for more than ten custom qualifiers (slots d1 to d10, decision 69).

```
 BUILD › MODELS                        GATEWAY                         DATABASE AND ENGINE
 ──────────────                        ───────                         ───────────────────
 measure table (the grid component)    POST /builds                    change_set kind 'model' (draft)
 add, set type, role, shape, rollup ─► POST /builds/{cs}/ops ─────────► ledger.model_op(cs, op, args, read_hash)
 rule in the row, notes, format                                         edits the draft model definition;
                                                                        a stale hash is refused (as decision 149)
 [Preview] ──────────────────────────► POST /builds/{cs}/preview ─────► apply in a transaction, compile, check,
                                                                        read sample totals, ROLL BACK
 [Submit] [Approve] [Apply] ─────────► POST /builds/{cs}/submit|approve|apply ─► ul.cs_submit, cs_approve, cs_apply
                                                                        Loader.apply_model writes the tables below
                                                                        at one commit T
 grids and pickers refresh ◄───────── change feed (decision 89) ◄────── NOTIFY ul_commit

 after T: ledger.grid_model reads the catalogue at T; a grid whose member set covers a new measure shows it; the rule
 graph recalculates only cells that read a changed measure (decision 129); ul.rollup_ops reads the new rollup from its
 effective date; approved snapshots keep their pinned rules and structure, untouched
```

**The model definition (decision 151).** One `definition` of kind `model` per model: code, name, time range and grain,
allowed bases, and its measures, each with profile, class, type and unit, role (input, calc, receives), shape (the
qualifiers it carries), time balance, rollup per qualifier, direction, entry settings (spread, breakback), format,
notes, and an inline rule or the contract it receives from. It is the authoring form, produced from the tables and read back as change items, never stored as a second record
(decision 196); the engine keeps reading the tables it reads now:

| Field | Written by the apply into |
|---|---|
| model | `model` |
| measure type, unit, default rollup | `member` (measure_type, default_unit_id, agg_op) |
| class, time balance, rate type, sign, cash flow category | `account_class`, valid from the change set's effective date |
| rollup per qualifier | `agg_override`, dated |
| role | `model_account` |
| shape | `measure_qualifier`: per qualifier required, optional or not allowed, and its input level (decisions 188, 194); `model_dimension` keeps the model's tree and default member |
| rule, contract | `rule` and `model_contract` definitions, compiled by `ulp/rules.py` |
| groups | account hierarchy links |
| direction, notes, format, entry | `member_attr`, dated, per model |

A pack's models are written as model definitions (a `model_docs` key), so the default's five models become five
documents and `PLAN_RULES` moves into them: one format for packs, promotion packages and the designer.

**How it changes (decisions 151 and 153).** A change is a model change set: `change_set` gains the kind `model` and
groups the draft model definition, its draft rules and grids, and new members, so they apply at one commit. Writes are
small operations through `ledger.model_op` (about 15: add, rename or retire a measure; set type, role, shape, rollup,
time, entry, format, notes or rule; add a qualifier or a group; reshape), each carrying the hash of the draft it read.
The author and any agent cannot approve, and approval signs the preview's fingerprint, as for structure change sets
today. An agent may draft a change set and nothing more (decision 27).

**Preview on live data (decision 153).** Because no calculated number is stored (decision 1), a draft is checked
against live data with no copy: the preview applies the change set inside a transaction, runs the compiler, the
database checks and a sample read through `Calc` (which reads everything as at a commit), then rolls back. Tabs:
compile errors with line and column; impact by `definition_ref` (grids, reports, checks, contracts, access rules);
facts reshaped or left without a home, by basis; one grid page before and after; facts and combinations per measure.
Row security and clearance apply to the preview's read as to any read. Development, test and production
environments (decision 80) stay, but an everyday change does not need them.

**Changing a model that holds data** (planned with decision 151, section 12 item 87). Adding an optional qualifier to a
measure's shape rewrites nothing: old facts read "(none)" (decision 189). Making one required applies to working
versions created after the change (decision 192); old facts are mapped only by a copy with a rule into a new version
(decision 140, by a link type or a driver), stamped with the change set, never by an invented member; approved bases
keep the old shape (decision 141). Removing a qualifier sums on read at the shared grain (decision 143). A type or unit change
is refused while facts exist unless a conversion is given. Nothing is erased, and undo is a change set that reverses
the operations.

**Default content (decision 152).** The default's models and the four company packs are templates. A customer can
hide a default measure or model in an application; nothing is deleted, so the default stays one known thing and later
versions of it still apply.

**Qualifiers (decision 150).** No fixed cap. The agreed storage shape, a grain dictionary, went to its speed test at
47,040,000 facts in PostgreSQL 16 (`benchmarks/grain/`):

| Read | Today's columns | Grain dictionary | Sorted list |
|---|---|---|---|
| Grid page (10 entities, 12 months, accounts by cost centre) | 887 ms | 1,708 ms (1.9x) | 1,049 ms (1.45x) |
| Close-month trial balance (entity by account by flow by counterparty) | 269 ms | 1,560 ms (5.8x) | 19,185 ms (71x) |
| Two-basis variance (no qualifier read) | 1,592 ms | 1,397 ms (0.88x) | 1,426 ms (0.90x) |
| One product's revenue, every month | 480 ms | 692 ms (1.4x) | 1,010 ms (2.1x) |
| Full-grain totals, 12 months | 11,776 ms | 10,247 ms (0.87x) | 14,160 ms (1.20x) |
| Size of the facts | 4.58 GB | 3.75 GB + 0.6 GB dictionary | 5.21 GB |

All three shapes returned the same answer on every read. Both the grain dictionary and its fallback fail the
1.5-times gate on the close month; the grain also fails on the grid page. The cause is structural: one grain id
carries every qualifier, so a read that needs two of them must still resolve each fact's grain. Growing today's slots
past d10 when an application needs more (one nullable column, 2.9 ms, no row rewritten, size unchanged, reads within
the run-to-run drift) keeps today's speed with no fixed cap. Not measured: DuckDB, the consolidated read path of
decision 85, was not installed for the test.

**Chosen: slots added on demand** (Pentatope's "Add slots on demand", 2026-12-26 20:06):

```
  qualifier code (what a customer, the designer, a rule, a grid and the API use)
        │  ul.dim: code → slot, per application, set once when the qualifier is created
        ▼
  claim column dN (storage only; never shown, never typed)
        • a new qualifier takes the application's lowest free slot
        • none free: the platform adds column d(N+1) to claim: nullable, no default, catalogue only in PostgreSQL 16,
          no row rewritten; partitions take it; existing facts read it as missing
        • a slot number is per application, so the table has as many slots as the largest application needs
          (PostgreSQL allows 1,600 columns; empty slots cost nothing on disk)
```

Every reader names qualifiers by code and finds the column through the catalogue (`ul.dim_column`), so the storage can
change later, for example a grain dictionary inside a columnar read copy, without a customer, a rule or a grid
noticing. To build: the places that name d1 to d10 by hand (about ten in `db/parts` and `ulp`: the member and
sensitivity checks on claims, the slot check on `dim`, `Calc`'s hidden dimensions, the loader, TB totals and the
consolidation read) read the slot list from the catalogue instead, and `ul.add_slot` adds a column under the
schema owner's role, recorded in the commit log.

### Qualifiers: what a qualifier is and how it behaves (decisions 187 to 194)

Pentatope chose qualifiers as the next discussion on 2026-12-27 (14:58 UTC) and settled the eight decisions below with
"All as suggested" (21:37 UTC). Three details this write-up added (one qualifier per role per application, a role
fixed at creation and deciding the column, an input level per projected leaf) and two open points (facts with no
owner stay out of the TB totals; relaxing a requirement applies to new working versions only) were confirmed with
"All as suggested" at 22:19 UTC. Storage was already settled (slots added on demand, decision 150); these decide how a
qualifier behaves. Decision numbers 175 to 186 are left free for the dimensions and hierarchies work (trees, dated
structure, which members are bookable), which is committed elsewhere and not yet on this branch. Qualifiers sit on top
of it: a qualifier's members, trees and dated structure come from there.

```
  QUALIFIER  (code: product, cluster, cost_centre ...)
   ├ members   always from one dimension (decision 187); its trees and dates from the dimensions work (175 to 186)
   ├ role      none, or one the platform knows (decision 191):
   │           owner · counterparty · flow · estimate · engine origin
   ├ rollup    sum by default, dated override per measure (agg_override, decision 133)
   └ storage   ul.dim: code → column, through ul.dim_column (never shown, never typed; decision 150)

  MEASURE  (Revenue, GPU hours ...)
   profile (pack data) sets the floor; the customer may tighten, never loosen (decision 188)
   per qualifier:  required | optional | not allowed      (a qualifier the measure does not list is not allowed)
                   + input level, leaf by default          (decision 194)

  WRITE CHECK (every claim, once per statement over the distinct combinations)
   required qualifiers present? not-allowed ones absent?
   member in the qualifier's dimension, valid on that date, at the input level?
   → refused UL422, naming the measure, the qualifier and the member
```

**The eight decisions in one table** (the rows in section 3 carry where each lives and its test):

| # | Rule | Why |
|---|---|---|
| 187 | A qualifier always points to a member of one dimension. No free text or numbers on a fact; a yes/no flag is a two-member dimension | free values on facts break totals and the member check |
| 188 | Per measure, each qualifier is required, optional or not allowed. The profile sets the floor; a customer can only tighten it | the platform keeps finance safe (an owner on every finance fact) while a customer shapes the rest |
| 189 | An optional qualifier left off is stored empty (null) and reads as "(none)" in totals; never a fake "Unallocated" member | the total always adds up and nothing hides in a made-up member |
| 190 | Entity, flow and counterparty stay physical claim columns, made nullable (counterparty already is), and are named through the catalogue like any slot. Origin and book stay physical columns too. Origin keeps its engine-only members (engine origin role, decision 191); it is not provenance and does not move into the stamp. A fact with no owner (an FX rate) stays out of the TB totals and is read as reference data | today's trial-balance speed is kept and no reader is rewritten for the move; a rate is not a balance |
| 191 | Five platform roles: owner (translation and consolidation), counterparty (eliminations), flow (movements), estimate (accruals and other booked estimates, decision 139) and engine origin (members only the engine writes: consolidation entries, decision 2). A customer may give a role to their own qualifier when it is created, such as owner on "fund" for an asset manager | the engine needs to know what a qualifier means without fixed column names |
| 192 | Making a qualifier required on a measure that already holds facts applies to working versions created after the change. Old facts read "(none)"; approved versions are never touched; a copy with a rule (decision 140) maps old facts if wanted. Making a required qualifier optional again also applies to new working versions only | no silent rewrite of numbers people have already seen, either way |
| 193 | A slot is never reused inside an application, even after its qualifier is removed | old facts and the audit trail stay readable |
| 194 | Input level per qualifier per measure, leaf by default. A projected leaf may take a higher level for its own facts (as plan grain does today, decision 44), so a budget is entered at region while actuals arrive at cost centre; comparing them uses the shared grain (decision 143) | planning is coarser than actuals; nobody invents cost-centre budgets to fit |

**Roles and where each qualifier is stored.** One qualifier per role per application (today's unique index on
`dim.role` already holds this for entity, flow, origin, counterparty and book). A role decides the column: owner in
`entity_id`, counterparty in `counterparty_id`, flow in `flow_id`, engine origin in `origin_id`; estimate and plain
qualifiers take slots. That is why a role is given when the qualifier is created: a slot never moves (decision 193).

| Role | What the engine does with it | Column |
|---|---|---|
| owner | translation, ownership, consolidation, row security by entity scope | `entity_id` |
| counterparty | intercompany matching and eliminations | `counterparty_id` |
| flow | movements, opening and closing, cash flow, CTA | `flow_id` |
| estimate | marks accruals, reserves and other booked estimates on observed facts (decision 139) | a slot |
| engine origin | members in `engine_origin` mark consolidation entries; only the engine writes them, and they are stored only in an approved snapshot | `origin_id` |
| none | plain analysis: GPU cluster, ad format, product, customer | a slot |

#### Worked example: an AI company with 18 qualifiers

```
 #  QUALIFIER      ROLE           STORED IN
 1  entity         owner          entity_id
 2  counterparty   counterparty   counterparty_id
 3  flow           flow           flow_id
 4  cost_centre    -              d1
 5  department     -              d2
 6  product        -              d3
 7  model_family   -              d4
 8  cluster        -              d5
 9  gpu_type       -              d6
10  region         -              d7
11  customer       -              d8
12  channel        -              d9
13  project        -              d10
14  position       -              d11   ← added
15  vendor         -              d12   ← added
16  contract       -              d13   ← added
17  token_tier     -              d14   ← added
18  estimate_kind  estimate       d15   ← added
```

Rows 14 to 18 went past today's ten slots, so the platform added d11 to d15 when they were created (decision 150).
Nobody sees a slot number: rules, grids and the API say "cluster", never "d5".

What each measure needs (R required, o optional, · not allowed):

```
                Rev  Opex Sal  GPUh FX
entity           R    R    R    R    ·
counterparty     o    o    ·    ·    ·
flow             ·    ·    ·    ·    ·
cost_centre      ·    R    R    o    ·
department       ·    o    o    ·    ·
product          R    ·    ·    o    ·
model_family     o    ·    ·    R    ·
cluster          ·    ·    ·    R    ·
gpu_type         ·    ·    ·    o    ·
region           o    ·    ·    o    ·
customer         o    ·    ·    ·    ·
channel          o    ·    ·    ·    ·
project          ·    o    o    o    ·
position         ·    ·    R    ·    ·
vendor           ·    o    ·    ·    ·
contract         o    o    ·    ·    ·
token_tier       o    ·    ·    ·    ·
estimate_kind    ·    o    ·    ·    ·
```

The finance profile puts R on entity for Rev, Opex and Sal; the customer added the rest. FX rate needs nothing beyond
the five essentials, so it has no owner.

Four sample facts:

```
FACT A  Revenue                         FACT B  GPU hours
 1,250,000.00 USD · Mar 2027              84,000 hours · Mar 2027
 basis Actual (Observed)                  basis Budget 2027 v3 (Projected)
 entity=US Inc · product=API              entity=US Inc · cluster=Iowa-2
 model_family=Large · customer=Bank X     model_family=Large · gpu_type=H200
 token_tier=Enterprise
 (other 13 qualifiers empty)

FACT C  Opex (accrual)                  FACT D  FX rate GBP→USD
 40,000.00 USD · Mar 2027                 1.2700 ratio · Mar 2027
 basis Actual (Observed)                  basis Actual (Observed)
 entity=UK Ltd · cost_centre=Research     (no qualifiers at all)
 vendor=Cloud Co · estimate_kind=Accrual
```

What the write check refuses:

```
GPU hours 5,000 · Mar · Budget v3
entity=US Inc · model_family=Small · cluster = (missing)
        │
        ▼
REFUSED  UL422  cluster is required for GPU hours
```

How a grid reads it (GPU hours, Budget v3, rows by cluster):

```
cluster        Jan      Feb      Mar
Iowa-2      80,000   82,000   84,000
Oregon-1    41,000   41,000   43,000
(none)           -        -        -    ← cluster is required, so always empty
Total      121,000  123,000  127,000
```

For an optional qualifier, such as region on GPU hours, facts booked without it show as a "(none)" row, so the total
always adds up and nothing is hidden in a fake member (decision 189). Fact A is one claim row with 18 qualifier columns,
6 of them filled; empty columns cost nearly nothing on disk, and totals group by any one or several in one scan.

#### How a qualifier travels: a code in, a code out

Only the database maps a code to a column, through one catalogue.

```
WRITE: a number going in

SCREEN / LOAD / API
 {measure: GPU_hours, period: 2027-03, basis: Budget 2027 v3, value: 84000,
  cluster: Iowa-2, model_family: Large}                 codes only, never d5
        ▼
GATEWAY (FastAPI)   checks shape, user, request id
        ▼
ledger.submit_grid / ledger.submit  (PostgreSQL)
 1 codes → ids       Iowa-2 → member 4711
 2 catalogue         ul.dim: cluster → slot 5;  ul.dim_column → "d5"
 3 profile check     required? not allowed? input level?          (to build: decisions 188, 194)
 4 one INSERT        claim(..., d5 = 4711, d4 = ...); empty slots stay NULL
        ▼
TRIGGERS on that insert (once per statement)
 member check        each id belongs to its qualifier's dimension → else UL422 (decision 109)
 engine origin       a member in engine_origin written by anyone but the engine → refused
 lock, approval, security, commit stamp
        ▼
CLAIM row  append-only; a change is a new claim or a retraction, never an update
```

The member check runs once per statement over the distinct combinations: a 100,000-row load with 300 distinct
combinations is checked 300 times, not 100,000. The profile check is built the same way.

```
READ: the number coming back

GRID asks: GPU hours, Budget v3, rows = cluster, columns = month, context entity = US Inc (a parent)
        ▼
ledger.pivot / ledger.grid_view (pinned to one commit)
 1 codes → columns     cluster → d5, entity → entity_id
 2 member sets         US Inc → its leaves, from the hierarchy
 3 one SQL scan        WHERE basis, period, entity_id IN (leaves)  GROUP BY d5, period
 4 totals              parents through the hierarchy, by each qualifier's rollup
 5 missing             NULL d5 → the "(none)" row
        ▼
cells back with codes and a state each: {cluster: Iowa-2, period: 2027-03, value: 84000, state: input}
```

The database reads only the columns a grid names: a grid by cluster touches d5 and nothing else of the 18, and
partitions by basis and period skip the rest.

#### What exists today and what has to be built

Checked against `db/parts/` and `engine/ulp` at branch head 0f5dadc (2026-12-27).

| Part | v3 today | To build |
|---|---|---|
| Codes to members, catalogue | `ul.dim` (role, slot), `ul.dim_column` maps entity, account, counterparty, book and custom slots | `ul.dim_column` also maps flow and origin; every reader names qualifiers by code (decision 150's list of about ten places that name d1 to d10 by hand) |
| Member check | `ul.claim_member_check`, set-based per statement, UL422 (decision 109) | read the slot list from the catalogue, so d11 and later are checked |
| Engine origin | `engine_origin` and the refusal in `ul.claim_after_insert` (decision 2) | none beyond calling it a role |
| A slot never moves, dims never deleted | `ul.dim_guard`, unique slot per application; t04 slot_moved | keep it when `ul.add_slot` adds d11 and later |
| Three states and input level per measure | none: a claim's required columns are the same for every measure | `measure_qualifier` written by the model definition's apply (decision 151's shape), and a profile check beside the member check |
| Missing reads "(none)" | no "(none)" member row: how today's grid shows a fact with an empty slot was not checked | a "(none)" row in `ledger.grid_view` and `ledger.pivot` for an optional qualifier |
| Nullable entity, flow, origin | `entity_id`, `flow_id`, `origin_id` not null on `claim`; `tb_total` and `tb_write_log` keyed on `entity_id` and `flow_id` | made nullable with section 12 item 83, with a speed check on partitions and the consolidated read (item 90); a fact with no owner never enters `tb_total` or `tb_write_log`, so their keys stay not null |
| Roles read by the engine | consolidation, eliminations and movements read `entity_id`, `counterparty_id`, `flow_id` by name | the engine finds each role's qualifier through the catalogue |


### Rules and the calc graph: how a rule is written, checked and recalculated (decisions 157 to 162)

Pentatope's "Rules editor next" (2026-12-27 00:51) and "Go with all seven" (01:50). Research, gap list, ratings and
the click-by-click editor are in `solidifi/reports/SolidiFi rules editor and calc graph.md` in the project folder;
the speed test is `benchmarks/calc/`. This subsection is the part that binds the build.

What the code showed (branch head e1bd392): a calculated grid is served only from `ul_cache.calc_cache`, and once any
input changes after the cached commit a fresh read is refused (decision 112) while nothing outside the tests runs the
calculation again; a run reloads every claim of the scenario, keeps each cell as a `Fraction` in a dict, and rewrites
the whole cache through JSON; decision 129 reruns whole rules, inside one `Calc` no service keeps alive. Rated 4/10
as a rules block; the language alone about 6.5. Decision 130's 104 s come from that storage: the same rule over
10,183,688 cells as integer columns took 0.43 s and 0.56 GB, exact.

```
 ULR text ──► Parser ──► checker (types, units, shape per node, scope overlap, warnings) ──► typed IR in
                                                                                             definition.body.compiled
 typed IR nodes: load(account, period map) · gather(via link) · total(over Dim | to link) · arith · cmp ·
                 where3 · case · fn · allocate · round(target unit)
 each load is an edge of the rule graph with its kind (decision 159)
                     │
                     ▼
 KERNEL (the one evaluator, decision 157)        per node: int64 numerator column, a denominator (a number, or a
                                                 column after a division by a column), a missing mask, a bound;
                                                 past 2**62 the node uses Python-integer columns (still exact);
                                                 the target rounds half-even to each cell's unit, once
                     │
 RESIDENT CALCULATION per application (decision 158)
   commit_log ─ NOTIFY ─► read what changed ─► mark dirty cells (159) ─► kernel on dirty positions only
              ─► write only changed cells to ul_cache.calc_cell (rows valid tx_from .. tx_to, like claims)
              ─► publish "calculated through commit N"
   ledger.pivot: reads calc_cell as at its commit; a person's own write waits up to 2 s for N, then shows the
   cells not yet worked as "calculating", never a stale number; a pinned read reads the rows valid at its pin
```

**How a change spreads** (decision 159). Dirty cells are bitmaps over the application's interned cell index, per
account and period. A rule whose dirty share passes about a fifth of a column works the whole column (cheaper).

| Edge kind | A change in source cells S reaches |
|---|---|
| identity | S |
| shift +n | S moved n periods later; past the calendar, nothing |
| window (ytd, qtd, ttm, range, cumulate, moving) | every later period inside the window |
| broadcast (a dimension dropped with `= none`) | every target cell that shares the kept dimensions |
| gather (`via`) | the cells whose link points at S (a reverse index per link type, built once per commit) |
| total (`over Dim`, `to link_type`) | the cell with Dim dropped, or the parent member |
| allocate | every member of S's group |
| contract | S through the grain map and the timing profile |
| structure, rate or rule change | the whole target account, as decision 33's effects say |

A cell whose new value equals its old one stops the spread. Grid totals stay on read (decision 133). A declared loop
(decision 119) is one node, solved again from the first dirty month.

**Exactness.** Money stays int64 minor units; one half-even rounding where a cell is made (`q, r = divmod(n × 10^scale,
d)`, up when 2r > d, or 2r = d and q is odd); missing as a mask with the language's meaning; division by zero missing
and a finding (decision 101); sqrt, exp, ln and irr per cell in 40-digit Decimal (decision 124); allocate by largest
remainder vectorised per group. The cell-by-cell `Calc.ev` moves to `engine/tests/` as the oracle, so production has
one evaluator. An incremental result equals a full one cell for cell, findings included: a property test of 500 random
changes compares a hash of every calculated cell with a fresh full run after each, and the resident calculation is
rebuilt from the record every night and its hash compared with the live one.

**The editor** (decision 160), Build › Rules, also opened from a measure's Rule cell in the model designer:

```
 ┌ Build ▸ Rules ───────────────┬─────────────────────────────────────────────────────────┬──────────────────────────┐
 │ ▾ Opex                       │ rule opex_bonus_us "US bonus"     Draft v4 ● compiles    │ Shape │ Uses │ Test       │
 │   ● opex_salaries  v7        │   model Opex                       ● 2 of 2 tests pass   │ money, entity currency    │
 │   ◐ opex_bonus_us  v3→4      │   for Entity in descendants(E_US), basis under Projected │ Entity × CostCentre ×     │
 │   ● opex_bonus_de  v1        │   let base = Headcount * Avg_Salary                      │   Grade × Period          │
 │ Functions · Checks           │   Bonus = min(base * target, Bonus_Cap[Entity = none])   │ drives 48,210 cells       │
 │ ● active ◐ draft ▲ failing   │ Problems: every error and warning, line, column, fix     │ used by Opex_Total        │
 │                              │ [Test on live data] [Explain a cell] [Impact] [Submit]   │                           │
 └──────────────────────────────┴─────────────────────────────────────────────────────────┴──────────────────────────┘
```

Gateway routes (all through `ledger.*`, the gateway computes nothing): `POST /v1/rules/check` (every diagnostic, and
type, unit and shape per node; under 100 ms at the 95th percentile for a 50-line file), `GET /v1/rules/complete`,
`POST /v1/rules/test` (the draft applied in a rolled-back transaction, decision 153, calculated as an overlay on the
resident calculation: cell, before, after, change, cells driven, time), `GET /v1/cells/explain` (the kernel run on a
slice of one cell, recording each node, with named steps, exact and rounded values, down to claims and contracts),
`POST /v1/rules/find` (cells meeting a ULR condition, up to 500), `GET /v1/rules/profile`. Submit is a model change
set (decision 153); the author and agents can't approve. The component is CodeMirror 6 (MIT), approved by Pentatope
2026-12-27 and installed only when the editor build starts (`docs/oss-registry.md`; an ADR then).

**The language, in place** (decision 161): `for` scope (member sets of decision 147, `basis under X` of decision 138,
period ranges; several rules may write one account only when their scopes can't overlap, proved at compile and
again at activation), `let` named steps, `case`, application functions (definition kind `function`, typed, versioned,
inlined at compile), `test` blocks (`given` cells, `expect` values, `is missing` or `refused`; run on every check and
as go-live check `rule_tests`), and `firstvalue`, `lastvalue`, `rate(pair, rate_type)`. Left out on purpose: text
functions, trigonometry, bond coupons, and any assignment outside a rule's one target.

**Views by clearance** (decision 162): per commit the worker works out which accounts are downstream of an input
more sensitive than each view; only those get columns per view, the rest are shared. Decision 122's guarantee is
unchanged.

**Performance targets** (CI fails when a 1 million cell version regresses by more than 20%): P1 one 10M-cell rule
under 2 s; P2 one input edit to calculated cells visible under 500 ms at the 95th percentile with 10M calculated
cells and 30 rules; P3 a cold start at 47M facts under 60 s (unmeasured; the main risk); P4 under 25 bytes per
calculated cell; P5 the check call under 100 ms; P6 test on live data for one rule over its scope under 5 s at 10M
cells.

**Order** (Pentatope's choice with the seven): the kernel (R0) and the resident calculation with cell-level
recalculation (R1, R2) right after the working grid; then the model designer server (MD1); then the language (R3),
the gateway routes (R4), the editor (R5) and AI help (R6). Section 12 item 88 has the steps and risks.

### The write path and workflow: how a change gets in and who signs it off (decisions 163 to 174)

Pentatope's "Write path next" (2026-12-27 10:05) and "Go with all twelve" (10:13). Research (Oracle EPM Planning,
OneStream, Anaplan, Pigment, Workday Adaptive), the gap list, ratings and screen sketches are in
`solidifi/reports/SolidiFi write path and workflow.md` in the project folder. This subsection is the part that binds
the build.

What the code showed (branch head e9564f2, read, not run): the record under the write path is strong (receipts and
retry, decision 54; the read-at conflict per cell, 96; edit keys, 107; the period fence, 62; snapshots and
publications, 81). What sits on top is thin: `work_item` has a `planning_unit` kind with five statuses and the event
trigger keeps preparer and approver apart, but nothing starts, submits, approves, rejects or locks a unit, nothing
derives who reviews whom, and a submitted unit stops nobody writing. `preparer_id` is fixed when an item is made, so a
unit's second round would check the wrong person. Comments are a table design; undo is the browser buffer; a spread
books at once with no read-at; an approved scenario still takes claims (decision 141, partial). Three concurrency
holes are left: `ledger.submit_grid` reads what a cell holds before it takes a lock, and `ledger.submit_form` locks
and checks only when `read_at` is given, so two saves without it can both start from one old value (100, then +50
and +100: 250, a value nobody typed); a spread does not check what changed since the page was read and rescales
another person's change; and the screen marks one conflicting cell, re-reads, and the next Submit overwrites without
showing the other value. Rated 4.5/10 as a block (record layer 8 to 8.5, approvals 2); designed 8.

```
 type · paste · spread preview · adjust preview · undo preview · draft merge (later) · approved proposal
                              │  each produces VALUES with the commit they were read at; nothing books
                              ▼
 browser buffer ── totals preview (156) ── "Submit N changes"
                              ▼
 ═════════════ ONE DOOR: ledger.submit_grid(request, grid, cells, read_at) (decision 163) ═════════════
   1 lock the edit keys, sorted (always first, read_at or not)
   2 write gate: the cell's planning unit and its holder (167)            → UL423 naming unit, state, holder
   3 data_lock and the period fence (62)                                  → UL423
   4 changed after read_at? every cell, with you read / now / changed by  → UL409 (164)
   5 the change = value − value at read_at; empty retracts (149, 154)
   6 ledger.submit: scope, clearance, combinations, receipt, one insert
 ════════════════════════════════════════════════════════════════════════════════════════════════════
                              │ tx
   NOTIFY ul_commit ─► resident calculation recalculates the cells reached (158, 159)
                    ─► screens: ledger.changes ─► "3 cells changed by Dana" outlines

 WORKFLOW (166 to 170)    unit = scenario leaf × entity node (× optional secondary member)
   owner  = the end of the unit entity's owner link (responsibility links, as access is, decision 67)
   reviewer = the owner of the parent unit; delegation is a dated delegates_to link
   not_started ─start─► in_progress ─submit (checks, 168)─► submitted ─approve─► approved ─(final)─► publication
        ▲                    ▲                                  │                             + snapshot + freeze
        └──── reopen ────────┴──────────── reject (reason) ◄────┘                             (170; a change = a copy)
```

**The seven actions** (decision 166), each `ledger.unit_act(unit, action, note, request)`, one `event` under one commit:

| Action | Who | From → to | Effect |
|---|---|---|---|
| start | owner (or their first save) | not_started → in_progress | holder = owner |
| submit | holder | in_progress or rejected → submitted | checks run (168); children must be approved; holder = reviewer |
| approve | holder of a submitted unit, a person, not its last submitter | submitted → approved | holder = next reviewer; at the definition's `final` unit, decision 170 |
| reject | holder of a submitted unit | submitted → rejected | reason required; holder = owner |
| reopen | holder of the parent unit, or an admin | approved → in_progress | reason required; units above go back to in_progress |
| delegate | owner or holder | none | a dated `delegates_to` link; the delegate holds while it lasts |
| take | holder of an ancestor unit | none | holder = taker; reason logged |

**Who may write** (decision 167). For input, spread, driver and override claims on a scenario with an active
workflow, the cell's unit (that of the nearest ancestor-or-self entity that is a unit; every input cell has exactly
one) must be not_started, in_progress or rejected and the writer its holder or the holder's delegate; a holder of an
ancestor unit may write into a submitted child (the reviewer's fix, logged on the child). Loads, journals, the engine
and contracts are not gated: actuals have their own close (174). Read from `ul.unit_holder(tenant, scenario, entity)`,
a projection kept by the event trigger, once per scenario and entity per save; never one `data_lock` row per period.

**What stays a preview** (decisions 165, 171). `ledger.spread_preview(cell, total, profile, holds, over, read_at)`
takes one or more dimensions in `over` (a quarter over months and cost centres in one call) and keeps, with a reason
each, the leaves named in `holds`, those the links do not allow, those locked, those in a unit the caller does not
hold, those with detail the caller is not cleared for and calculated cells; the rest share the total less what the
kept leaves hold, by `ul.spread` (largest remainder, ties by code). `ledger.adjust_preview(cells, by)` is the same
shape. `ledger.undo_preview(commit)` gives each cell a commit wrote its value just before that commit, with read_at
= that commit, so a cell changed since is a conflict. All three return values that land in the buffer and are saved
through the one door. `ledger.spread_to_children` and `ledger.allocate` stay for services and scripts; the gateway
stops offering the booking spread.

**Free from as-of reads.** The reviewer's redline (169) is `ledger.unit_diff(unit, from_tx, to_tx)`: the unit's slice
at its last approval (or start) and at the submitted commit, cells that differ only, with who and which commit, and
their comments. Cell history (171) is `ledger.cell_history(cell, limit)`. Neither needs a change table.

**Comments** (decision 172) are `work_item`s of kind comment anchored to one cell at `anchor_tx` with
`anchor_value`, threaded by `parent_id`, open or resolved, never deleted, attachments through `attachment`, read
under the cell's sensitivity; `ledger.comments(grid, view)` gives a page its markers, stale where the value has moved
since the anchor. Text, date and list accounts (decision 91) stay data a rule can read, never a comment.

Not built, and later than the rest: unsaved edits kept on the server as a workspace (decision 173).

### The metadata catalogue: one way to change it, one compiled view, one registry (decisions 195 to 206)

Pentatope's ask (2026-12-28 09:54 UTC) to analyse the metadata layer from the foundation to the screens, and "All
twelve" (10:15 UTC). Research, the gap list (M1 to M23), ratings and the click-by-click flows are in
`solidifi/reports/SolidiFi metadata layer, foundation to UI.md` in the project folder; this subsection is the part that
binds the build. Rated 4/10 today (record 7, middle layer 3, link to data 6.5, AI 4, screens 1.5 built), 8/10 designed.

Why: every block designed so far (model designer 150 to 153, rules 157 to 162, write path 163 to 174, dimensions 175 to
186, qualifiers 187 to 194) has its own way in. Checked at branch head 235ab87: five live ways to change metadata (the
pack loader, link change sets, definition activation, promotion packages, direct inserts of members, attributes and
states), two more designed (153's model change set, dimensions G's change request), and at least four catalogue
loaders that read it separately (`Engine.__init__` as known now, `rules.Catalog` as at a commit, `pack.Loader`, the
`ledger.*` functions). These decisions add no new feature; they are the three shared pieces the blocks plug into.

```
 SOURCE (the record)             COMPILE (in every apply)              RUN (every read and write)
 identity rows, never changed    each object checked by its kind       grids, forms, pivot, consolidation,
 dated property rows        ──►  codes → ids, slots, roles      ──►    calc worker, gateway, screens, AI
 links (two clocks)              closures by structure epoch           read ONE image for the commit
 definitions (versioned)         profiles, input levels, rule graph    they are pinned to
 kind registry                   effects, where-used, health
                                 = catalogue image (application, T), hashed
```

```
 UI        Build workspace: explorer │ grid · tree · rule editor · grid designer │ inspector from the kind │
           change tray (always open) │ health │ as of                                          (decision 205)
 GATEWAY   /v1/catalogue: kinds, objects, search, where-used, history as of, health, actions;
           change sets and items, preview, submit, approve, apply                            (decision 201)
 AI        the same routes, read, draft and preview only; evidence and outcome per item       (decision 203)
 SERVICE   catalogue service in the engine package: image cache by (application, meta commit), compiler,
           item validator, preview runner, linter                                            (decisions 200, 204)
 RECORD    identity immutable, properties dated (195) · tables the only record (196) · kind registry (197) ·
           change_set + change_item for every kind, writes only from the apply (198, 199) · catalogue_image (200)
           ledger.* SQL keeps reading the tables at a commit: the tables stay the truth and the database checks
           stay the authority
```

**The record (decisions 195 to 197).** Identity is immutable and every property is a dated row, as links, attributes
and account classes already are. Application, model and model_dimension get two clocks (today they can be updated in
place with no history); definition_ref is compiled into the image instead of kept by hand. A member's measure type,
default unit and default rollup move to dated platform attributes in `member_attr`, because `member` is append only and
decision 151's "set type" had nowhere to write. The catalogue tables are the only record: decision 151's model
document is produced from them on demand (the designer's table, export, promotion, diff, AI) and read back as change
items, proven by a round-trip test, never stored as a second record. A kind registry (platform data) declares for each
object kind its identity, fields and where each is stored, versioning, effects (the words of `ul.link_effect`), policy,
editors, actions and lint; about 18 kinds cover what is designed. Definition bodies are validated against their kind's
schema when drafted (`schema_version` is stored today and never checked). Named through the catalogue, stored where it
is fast, as decisions 150 and 190 already do for qualifiers.

**One change pipeline (decisions 198, 199).** `change_set` keeps its lifecycle (draft, previewed, submitted, approved,
applied; four eyes; an agent never approves; approval signs the preview fingerprint) and gains `change_item`:

```
 change_set   label only: reorg, new model, onboarding, vendor upgrade, promotion, plan exception ...
   └── change_item  kind · object code · op (add | set | end | move | retire | hide | rename_label | activate ...)
                    before = the object version it read (base_tx) · after = the new value
                    validation (live, from the kind's checks against the image) · author · reason
```

Decision 153's model change set and the dimensions work's change request (G) are this one table. Definition
activation is an item. Pack installs, vendor upgrades (206), promotion packages (80) and the Essbase and ERP/HR
builders (25, 28, 32, 52) produce change sets by code, so a reviewer sees the same preview. Catalogue tables take
writes only from `ul.cs_apply` (and the schema owner's migrations); a direct insert is refused. Policy per kind or
subtree decides who approves (dimensions G); an application can be free before go-live, and small kinds (labels,
meanings) can be self-approved by policy after it, through the same pipeline. An item whose object changed after its
`base_tx` is refused at apply with UL409, naming the item, the value then and now and who changed it (the shape of
decision 164), and the preview offers rebase onto current.

**The compiled image (decision 200).** `ul.cs_apply` writes the rows at commit T and, in the same transaction, compiles
the catalogue image of the application at T: codes to ids, slot map and roles, closures by structure epoch, profiles
and input levels, the rule graph with every active rule compiled, effects and where-used, health findings. A compile
error rolls the apply back, so invalid metadata never reaches live. The image is stored (`catalogue_image`:
application, meta commit, hash, body) and NOTIFY names it (`{"meta": T}`); `ledger.changes` (decision 89) also names
the objects a metadata commit touched. Every Python reader (Engine, Calc, the calc worker of 158, Loader, the builders,
the gateway) asks the catalogue service for the newest image at or before its commit, so a consolidated and a
calculated read at one commit see the same rates, classes and trees, and no reader scans every member of the tenant.
An approved snapshot pins one catalogue hash. Preview (153) is the same steps inside a transaction that rolls back.
SQL keeps reading tables. Speed gate before the engine reads it: compile at most 2 s at 100k members and 200 rules,
load at most 50 ms warm and 500 ms cold, at most 50 MB at 1M members, or very large flat dimensions stay out of the
image and are read by page (dimensions D15). If the gate fails, the image serves hashing, health and screens only.

**API, meaning, AI and health (decisions 201 to 204).** One catalogue API on the gateway with the generated client;
the action catalogue of 19.17 rule 2 reads each kind's actions and policy. Every object carries a meaning card
(description, synonyms, business owner, example), required on measures and qualifiers before go-live and searched with
PostgreSQL's full-text search (no new tool; embeddings wait for a real model and a test). Agents use the same routes
to read, draft items and preview; they never approve or apply (decision 27). Evidence (70) and outcomes (71) extend to
change items, so acceptance is measured per agent and per kind of item. Health findings (no meaning, nothing reads a
measure, a rule nobody reads, a member in no tree, a required attribute missing) are compiled with the image, listed in
Build with a fix action each, and errors block go-live (extends decision 83).

**The screens (decisions 205, 206).** One Build workspace inside Build mode (19.17): explorer by kind and search,
editors (metadata in the same grid component as numbers, writing change items: paste 5,000 cost centres; the rule
editor of 160; the structure tree; the grid designer), an inspector generated from the kind's schema, the change tray
always open with item count, live validation and Preview, health, and As of in the top bar to read the catalogue at any
metadata commit. Explain cites the change item behind a structure step. A vendor upgrade is a three-way change set
(old default, new default, the customer's extensions) previewed like any other, so "extended, never edited" survives
an upgrade.

What stays out: a separate master data application, a graph database, a vector store, dev/test/prod for everyday
changes (153), a generic attribute store for numbers. Build order and open points: section 12 item 91.
### Dimensions and hierarchies: structure dates, trees and change requests (decisions 175 to 186)

Pentatope's "Build the save fix and then dimensions next" (2026-12-27 10:55) and "Go with all twelve" (11:02). Research
(Oracle EDM, Essbase and Planning, SAP BPC, Anaplan, Pigment, OneStream, Workday Adaptive), the gap list, ratings and
the screen sketch are in `solidifi/reports/SolidiFi dimensions and hierarchies.md` in the project folder. This
subsection is the part that binds the build.

What the code showed (branch head 257f7ce, read, not run): the link core is the strongest part of the platform (ten
fixed semantics, dated and bitemporal links, one parent per tree per date by an exclusion constraint, cycles and
shares checked per statement, change sets with a preview gated by link effects, four eyes, member lifecycle). Above
it: `ledger.grid_view` and `ledger.pivot` read every period of a grid through the tree on one date, the end of the
grid's last period, while `Engine.group` (consolidation) reads each period at its own end, so a cost centre that moves
on 1 April shows its Q1 under the new parent on a grid and under the old one in consolidation. `Engine.by_derived_range`
already has as-was and as-is with lineage, but only there. When a dimension has several trees and none is named, three
places pick the one with the most links. `ul.closure` is a recursive query on every read; `ul_cache.hierarchy_closure`
is unused. Members, attributes and states change outside change sets; `attr_definition.required` is not enforced; a
fact can be booked on a parent; members have codes and no names; there is no import or export besides the Essbase
builder (16.3) and no Structure screen. Rated 4.5/10 as a block (link core 8.5, dated reads 3.5, screens 0.5);
designed 8.

```
 STRUCTURE IS A LENS ON THE READ, NEVER A COPY (175)
   read(..., structure = as_was | as_of <date> | as_is)
     as_was   each period's leaves roll up through the tree in force at that period's end
     as_of D  every period through the tree on D; leaves retired by D hand history to successors by lineage shares
     as_is    as_of today
   leaves never move; only the parent a leaf's number lands in does

   default           observed basis: as_was · projected leaf: as_of its structure date · variance: both sides as_of
                     the projected side's date · consolidation and statutory: as_was · security: as_is · workflow
                     units: fixed when a cycle opens (186)

 EPOCHS (176)        a tree is constant between the dates its links start or end
   tree  ├── epoch 1 ──┤├──── epoch 2 ─────┤├── epoch 3 ──►
         1 Jan         1 Apr (CC-4100 moves) 1 Oct
   ul_cache.structure_epoch (type, valid, tx, edge-set hash) ──► ul_cache.hierarchy_closure (type, hash, ...)
   a 12-month as_was grid reads 2 or 3 closures; equal edge sets share one; a link commit drops that type's
   epochs from its earliest changed date

 TREES (177 to 180)
   model_dimension.link_type_id names the tree (required once a dimension has 2+ hierarchy types)
   link_type.coverage  complete: a member that reaches no root lands under "Unassigned (tree)" + a finding
                       partial:  presentation trees; data outside reads as one "outside this tree" line
   one parent per tree, no shared members: a second placement is a second tree
   facts only on leaves of the primary tree; a parent number is a spread

 ONE CHANGE REQUEST FOR MASTER DATA (181)
   change_set ── change_item (one per member touched): add_member · label · attribute · state · link_add ·
                 link_end · move · reorder; live validation per item
   member_attr gains change_set_id (staged like links); members insert as proposed with the request
   policy per dimension: requesters (responsibility link, capability request_structure), approvers (role or owner of
   the touched subtree), four eyes always, an agent drafts and never approves, 'free' before go-live
   preview adds "totals as booked vs as restated" for the last closed year on any hierarchy change

 DERIVED TREES (182)   tree on Entity = country → region → world, from list attributes or mapping paths, read on
                       the structure date, nothing stored
 WHAT-IF ORG (183)     a projected leaf pins an unapplied change set and reads through it (ul.links_at overlay);
                       the leaf can't be approved until the set is applied or unpinned
 LABELS (184)          code never changes; label sets: name, short, language, source system; dated, unique per set
 IMPORT, EXPORT (185)  parent-child or level columns → diff as of the file's date → a change request; export any
                       tree as of any date and tx
```

**Build order** (section 12 item 92): after the save fix (163, 164) and the working grid (item 83), because 175 changes
the read the grid uses. DH0 named trees, coverage, leaf-only booking, required attributes (177 to 180; 2 to 3 days);
DH1 the structure argument and the epoch cache with the speed test (175, 176, 186; about a week); DH2 change requests
and labels (181, 184; 1.5 to 2 weeks); DH3 import and export (185); DH4 derived trees and the what-if org (182, 183);
DH5 the Structure screens of section 19.17 (dimension list, tree with an as-of slider and compare, member page,
request inbox). Two gates: the epoch cache passes only if an as_was read at 50k cost centres, 3 trees, 24 months and 4
reorgs takes at most 1.3x today's single-date read, else grids default to as_of their last period (declared and
labelled) and as_was stays for consolidation and reports; and before a million-member dimension is promised, a load
of 1M customers with 2 trees and 3 attributes is timed (load, closure, grid), else such a dimension keeps no stored
tree, only attributes and derived trees (182).

### Master data: what-if structure, one property framework and bulk change (decisions 207 to 231)

Pentatope's ask (2026-12-28 10:25 UTC): preview reorgs, acquisitions and disposals before they happen, with actual,
budget and forecast shown as they are today and as they would be after the change; a built-in, AI-native master data
layer with a platform minimum of properties that each organisation extends; and bulk edits with little effort (set
Revenue on 25,000 of 50,000 accounts and Expense on the rest by condition, formula or property), with the same for
hierarchies. Then a study of an Informatica MDM user guide (132 pages, read in full) and the full Oracle EDM guide
(1,186 pages, read in full by chapter), "Core and differentiators" (11:48 UTC) and "Write all six" (13:13 UTC) for the
controls and later tiers. Research, the gap list, the
capability inventories with page references, worked examples and ratings are in
`solidifi/reports/SolidiFi what-if master data, properties and bulk edits.md` and `solidifi/research_notes/EDM full
guide/` in the project folder; this subsection is the part that binds the build. Rated 3/10 today against EDM's 7.5;
8.5/10 designed with all the tiers. Decisions 230 and 231 (packs and the further screens) are built only once the core
runs on a first customer.

Why: checked at branch head 2855b15, a structure preview reads one basis, one period and one node
(`Engine.preview`); merges and splits hand history on only in Python (`Engine.by_derived_range`); attributes have six
types, no inheritance, no rule and an unenforced `required`; there is no way to select members by condition and change
them together; a change set has one approver column and six fixed kinds; there is no crosswalk to source systems, no
matching and no inbound feed. EDM and Informatica have most of the governance and none of the money: nothing in either
guide shows what a change does to actuals, plan or consolidation.

```
 READ      ledger.* / grid / report  ──  lens { structure (175) · with [unapplied change sets] · perimeter }   207, 210
             └─ Today │ After │ change columns per basis                                                      208
             └─ After for property changes: preview image + calc worker on the compared slice               209
 DEALS     Projected › Deals leaves for pre-deal history and plan; facts on proposed members only there       211
 HISTORY   merge and split read through lineage in SQL; split by shares or a driver                          212
 DEFINE    property definition: type · source (value, inherit along a named tree, rule) · checks · minimum   213
 RESOLVE   values resolved at apply with an origin; follow-on items for every dependant                      214
 CHANGE    select (expression) → act → preview → stage as one change_op of many change items                 215, 216
 SOURCES   crosswalk (source system, key) · owner per property · match before add · inbound feeds            218 to 220
 GOVERN    domains, roles, policies by method · approval by money · assertions · validation by stage        221 to 223, 226
 WATCH     reconciliation with the numbers, drift by source, health and governance measures                 224
 CONTROL   certification by owners · consumer registry and outbound extracts · freeze windows · promotion  227 to 229, 80
 LATER     domain packs · Deal room, health board, inbox, two-clock tree compare                          230, 231
 LANGUAGE  one expression language for all of it: the rule language with member fields                     225
 AI        through the catalogue API: plain words to a shown expression, classify, crosswalk, explain, lint  217
```

**The lens (207, 210).** Every read already takes a structure argument (175). It also takes an ordered list of
unapplied change sets and a perimeter, so the same leaf facts are read through another closure and other properties;
nothing is copied. A lens is a saved definition (kind `lens`) or an argument, and the context bar says it in words
("Structure as of 1 Apr 2027 · with Americas reorg (draft) · as reported"). Sets apply to the overlay in order; two
sets touching one object are shown both and marked, and at apply decision 199 refuses the later. Perimeter is derived
from ownership links, live or in the lens, never typed: as reported; continuing (drops entities whose disposal is in
the lens or that are held for sale from a date); like-for-like (only entities in scope through both compared periods);
pro forma (acquired entities for the whole period, their pre-deal months read from the deal leaf). A lens reads with
the reader's access before the change (118); a change that brings in an entity they cannot read withholds the
consolidated figure and says why. Decision 183's pin is a saved lens.

**Compare (208, 209).** Any grid or report can turn on Compare structure: each basis column becomes Today, After and
change. Every change set's preview gains "before and after by basis": the last closed year of actuals restated, the
current budget and the latest forecast, at the top two levels of every tree the set touches. A structure-only set
costs one more closure per epoch touched (176). A set that changes properties (statement class, rate type, time
balance, a rule) compiles a preview image (200) and the calc worker (158) evaluates only the compared slice against
it, cached by (set fingerprint, slice) and dropped when the set changes or applies. Gate: 3 bases x 12 months x 5,000
rows with a property-changing set reads in at most 2x the live read; if not, After shows structure moves at once and
property effects at the top two levels only, with a line saying so.

**Deals and history (211, 212).** An acquisition before close gets a deal room: the proposed entity and ownership in
the change set, the acquisition record drafted in the set, the target's history and its own budget loaded through the
crosswalk into Projected › Deals › <target> leaves (138), never into Observed, and lenses as reported, pro forma and
like-for-like. Facts on proposed members are allowed only in a projected leaf whose lens includes the set that proposes
them; everywhere else decision 180's lifecycle keeps refusing them. At close the set applies and actuals load from the
close date; the deal leaves stay as the source of pro forma comparatives. A disposal ends the ownership link from the
sale date. Merge and split hand history to successors in the SQL read path, not only in Python: a merge reads the
merged members' facts under the survivor in as_is reads; a split divides by fixed shares or by a driver measure per
period, declared on the lineage link. IFRS 5 presentation stays a later statement definition.

**One property framework (213, 214).** Every property of every member, platform or customer, is one kind in the
registry (197), a property definition: code, label, meaning card (202); applies to a dimension role or one dimension,
on members or on links; type text, decimal number with unit (never float), percent, date, bool, list, multi-list or
member; source value, inherit along one named primary tree, or rule; checks (allowed values, live allowed lists from a
member set, range, required when, unique within, code format, set only at creation, cross-checks); contextual
properties (a controlling value decides which apply). The platform minimum is marked platform: a customer may tighten
it (narrow the values, make it required, add checks) and never loosen, rename or remove it, as profiles do (188).

| Role | Platform minimum (stored where it is fast, named through the catalogue) |
|---|---|
| Account | statement class, time balance, time skip, rate type, cash-flow category, consolidation role, intercompany flag, normal sign (`account_class`); measure type, unit, rollup (195); plug account, CTA target, default movement, translation override, upper-level input, value kind, postable, reconcile, subledger control |
| Entity | functional currency, country, consolidation method, legal or management, intercompany partner, held for sale from |
| Cost centre | owner (a responsibility link), active from and to, entity |
| Any dimension | labels (184), meaning card, state |

Time balance and normal sign default from the statement class, so they cannot disagree unless typed. Values resolve
at apply, not on read: typed value, then the source (inherit or rule), then the default; `ul.cs_apply` writes a dated
row with its origin (typed, inherited from <ancestor>, rule <version>, default, source system, proposed) and adds a
follow-on item in the same set for every member whose result changes because an ancestor moved, an ancestor's value
changed, a rule changed or its inputs did. So every SQL read keeps reading plain dated rows (196), history as of any
date is exact, and a value cannot go stale, because the only way to change its inputs is the pipeline that recomputes
it. A live rule reads member fields (code, name, labels, level, leaf, parent, ancestors) and other properties, never
facts. A typed value that disagrees with its tree is a health finding (204), not an error.

**Select, act, preview, stage (215, 216, 225).** One grammar for every bulk change. Select with an expression in the
one expression language (225): the rule language's member sets (147, 161) plus member fields and, in one-time
selectors only, data conditions ("has data in Actual FY2026"); or a pasted list, or a clipboard of members. Act: set
a value, set by formula (case, a lookup through a pasted two-column table), clear to inherited, copy from another
property, or make it the rule (writes the property's source, so future members follow); on trees, move under,
reparent by rule or table, insert or remove a level, merge into, split into, sort, copy a subtree to another tree,
rebuild from attributes, retire, rename by pattern, add like (a new member copied from an existing one). Preview:
counts, a sample, follow-ons, checks, assertions and the lens compare. Stage: one `change_op` (kind, selector, action,
matched count and matched-set hash, author, actor kind, evidence if an agent drafted it) holding one change item per
member (198). At apply the selector runs again; if it matches a different set, the apply is refused with UL409 naming
the difference. A load file uses the same items, with keywords for "clear to inherited" and "defined blank", and
returns a status per row. Targets, proposed, not measured: select over 50,000 members in 300 ms, preview 50,000 items
in 3 s, apply in 10 s.

```
 50,000 accounts, one operation:
   SELECT  leaf and code between '40000' and '49999' and not name matches 'intercompany'      → 25,000
   ACT     set statement_class = 'revenue'   (or: make it the rule, so a new 4xxxx account follows)
   SELECT  leaf and code between '50000' and '89999'                                          → 25,000
   ACT     set statement_class = 'expense'
   PREVIEW 50,000 items · 50,000 follow-ons (time balance, normal sign) · 0 assertion failures ·
           Budget 2027 Operating profit unchanged; 3 accounts typed differently from their tree (findings)
   STAGE   2 operations in CS-2027-07; the approver sees two lines and can open the items
```

**Sources (218 to 220).** Each member keeps dated (source system, source key) rows and the source's golden id;
each property names its owner system; a value from a source that does not own the property is a finding and a
source label, never an item. Before an add and before an import, candidates are found by source key, code pattern and
normalised name, ranked with AI; a person accepts, rejects or skips, and auto-accept or auto-exclude scores still land
as items a person approves. Merge, map and deduplicate are three uses of the same match; a duplicate found later is
merged by a lineage link, so unmerge ends one link. An inbound feed (a file, a pull from a hub's API, pushed change
events) runs land, map, identify, diff, authority, policy into one change set per run: hub merges become lineage, end
dates and deletes become retirements (delete handling off, safe or forced), unknown columns are reported, a feed may be
scoped to one branch, and pending hub records are never taken. New members from an owning source arrive active under
Unassigned (179) so actuals keep loading, and placing them is a task.

**Governance (221 to 223, 226).** A domain (accounts, entities, cost centres or any set of dimensions) has an owner
and stewards; function roles (request, steward, approve, audit) are separate from data access. A change set gains
collaborators, send back, reject with reason, recall, withdraw approval and per-item accept or reject; any edit after
an approval clears it; a set is frozen after final approval. Policies name a method (parallel, serial, ownership from
responsibility links, old and new owner on a move, management chain), filters (action, property, condition, origin),
reminders, escalation on timeout and on deadlock (found at submit), and delegation; the submitter sees the policy plan
before submitting. The author and agents never count as approvers (27), and turning a policy off never approves what
waits on it. Approval by money (222): because the lens prices every change, a policy can read "a change that moves more
than 500k of budget or reported EBITDA between segments needs the segment controller; more than 5m, the CFO", using
the `materiality` definition (73); the subtree owner's approval stays the floor. Structure assertions (223) are tests
in the rule language's test form (161), such as "every leaf under Ops-US has country US" or "a reorg never changes the
group total of any basis"; they run on every preview and nightly. Validation by stage (226): each check and assertion
has a severity per stage (warn at submit, error at approve), warnings acknowledged are recorded, "my issues" lists
them, and duplicate codes are checked across all open change sets.

**Watch (224).** Every night the numbers check the master data: codes a load booked that SolidiFi does not know (79's
mapping table), members with no data for 18 months, actuals booked to a member a source retired, members with data
still under Unassigned; each feed's last state is compared with SolidiFi's trees (drift by source, with take theirs,
keep ours or map). The health board (204) shows these with a fix action that becomes an operation, plus open requests
by owner and age and governance measures (cycle time, time per stage, aging, exceptions, automation rate).

**AI (217).** Through the catalogue API's read, draft and preview routes only (203): plain words to an expression shown
in the editor with a test on ten sample members, so the person approves the expression and not the sentence; classify
a new member with evidence and a confidence, acceptance measured per kind (70, 71); draft a deal's crosswalk as items;
explain a lens compare citing only the table (24); lint; a read-only explorer over metadata and impacts; plain-language
guidelines as advisory findings. The actor kind (person, agent, feed, rule) stays on every item even after a person
edits an agent's draft. No AI or email approval: agents never approve (27).

**Controls (227 to 229, 80).** Certification (227): each period the policy names (quarterly by default), the owner of a
subtree or domain gets every change since their last certification, read from the two clocks (structure, properties,
access, with who approved each), and attests it or raises a question; the attestation is theirs to make (an agent never
attests, 27), and either answer is recorded with the diff's hash. Consumers (228): a registry says which systems,
extracts and reports read each domain, so a preview lists what a change reaches next to the money ("the ERP extract, two
board reports, the payroll feed"); each consumer gets incremental extracts with an action code (add, change, move,
retire) since its own watermark, or a flattened extract (one column per level), and every run is recorded with what
it sent. Freeze windows (229): a structure freeze like `data_lock` for numbers (174), recurring and fiscal-aware
("working day -2 to +5 of each close"), per domain or tree, with named exemptions (a role, an emergency policy with its
own approvers); a set touching a frozen object can be drafted and submitted but not applied, and on release it is
validated again before apply; future-dated changes need nothing new (valid dates). Promotion (80, amended): a package
is the diff between two catalogue commits (200) with its dependencies worked out when it is built, and environment
settings (connections, users, schedules) stay apart and never travel; the approval, reconcile and dev-test-prod rules
of 80 stay as they are.

**Later (230, 231), built once the core runs on a first customer.** Domain packs (230): for a company with no hub, a
pack per domain (chart of accounts, legal entities, cost centres, products, projects, assets) with its minimum
properties, checks, assertions, roles, policies and freeze calendar, extended and never edited, upgraded three-way
like the default (206). Screens (231): the Deal room (the set, the record draft, the deal leaves, the crosswalk and the
three lenses), the health board (224's findings and measures), the master data inbox (mine, unclaimed, due, with due
dates coloured by age) and the two-clock tree compare (a tree as of two dates or two commits side by side).

What stays out: a separate MDM application, locks on pending records (stale items are refused at apply instead, 199),
shared members (178), reset and replace imports that bypass validation, trust scores (one owner per property instead),
the customer portal and party data of a customer hub. Build order and open points: section 12 item 93.

### Shared dimensions: one organisation library that applications bind (decisions 237 to 256)

Pentatope's ask (2026-12-31 11:39 UTC): "load all organizations dimensions and hierarchies within with their
properties and settings in one Place and ... configure which application I want to use those hierarchies"; then "Both
hold, fold all in" (12:11 UTC) and "All, push when green" (12:57 UTC). Research on Oracle EDM with Planning and FCC,
OneStream, SAP BPC, Analytics Cloud and Group Reporting, CCH Tagetik, Anaplan, Pigment, Workday Adaptive, Board, Jedox
and Planful, the settings catalogue by level, the gap list, the screens and the table sketches are in
`solidifi/reports/Shared dimensions across EPM applications.md` and its notes folder in the project folder. This
subsection is the part that binds the build.

What the record does today (read at Phase 0, e118165, and the dimensions work at 257f7ce): `dim`, `link_type` and
`scenario` carry `application_id`, `link_type_check` refuses a dimension from another application, and the claim's six
custom slots come from `dim.slot`. Models of one application already share dimensions and one claims store; two
applications cannot share anything. No vendor read keeps one organisation library that applications bind: Oracle EDM
keeps a copy per application and syncs copies, Anaplan copies lists per model, Pigment shares from an owning
application, SAP Analytics Cloud shares public dimensions but allows no per-model override.

```
 ORGANISATION LIBRARY (tenant)                                   versions v1 … v145, each a change set with a diff
   dimensions · members (codes never change) · org trees (Legal, Management) · derived trees (182)
   org property values (dated) · label sets per source system (253) · meanings (254)
   catalogues: currencies · rate types · calendars · consolidation methods (247)
        │
        │  BIND: app_dimension, one row per application × dimension (238)
        │  role, slot, primary and other trees, scope, input cut, default member,
        │  follow or review, pinned library version (244)
        ▼
 APPLICATION "Acme Finance"                        APPLICATION "Acme Workforce"
   Entity: Management (Plan), Legal (Close)          Entity: Management, scope Americas
   override: JV-7 method proportional (reason, review date)   local dimension: Employee
   settings: dated rows with a change rule each (246)
        │  models narrow the binding, never widen it (239)
        ▼
   Plan model · Close model · Report model (one application by default, 250)
```

The rules that bind the build:

- **Leaves hold numbers; every tree is a lens on read** (240). Four kinds: primary (input; its leaves are bookable),
  alternate org (Legal, Management), alternate app (one application's view; regroups org members, never edits an org
  tree), derived (from a property, nothing stored). Input on primary leaves only; one member once per tree (178);
  coverage with "Unassigned" (179); every complete tree's grand total equals the others for the same slice; rollup by
  account type the same in every tree; dated, with actuals as booked and a plan at one tree date (181); a plan may pin
  a future tree (183, 243); ownership on Legal links only (242).
- **Alternate totals and security** (255, Pentatope's pick): a reader sees an alternate parent's full total only if they
  can see all its leaves; otherwise the cell shows the sum of permitted leaves with a mark, never computed by
  subtracting hidden ones. **No weighted parents** (256, Pentatope's pick): a split across parents is an allocation rule
  onto leaves, so every tree stays a plain sum.
- **Properties resolve model, then application, then org, then inherited, then default, with their origin** (241).
  Finance-critical account properties (statement class, time balance, sign, rate type, consolidation role) are never
  overridable. An application override needs a reason and a review date; three applications overriding the same way
  get a drafted promotion.
- **The library works like code** (244): each applied library change set is a numbered version; each application pins
  a version per bound dimension, like a lockfile; follow mode moves the pin only on a CI pass; review mode on the
  owner's word; rollback moves it back unless the application booked to a member only the newer version has. A pin is
  a transaction watermark on the two-clock record, so nothing is copied.
- **Library CI is a gate** (245): before apply, every bound application's checks run (trees compile, totals as booked vs
  restated, rules, grids and load maps resolve, security, workflow units) and return pass, warn or block per
  application; a block stops the apply. A **usage index** (251) of what reads each member, subtree root and property
  makes it check only what a change touches. Gate: a change at 100k members bound to 5 applications runs CI in under
  2 s.
- **Stewards by subtree** (252) from responsibility links; organisation-wide items stay with the library owner; four
  eyes; the agent never approves.
- **Settings are not library objects** (246): only catalogues are. An application's settings are dated rows, each key
  with a change rule; only the application code, the calendar choice (once data exists) and bound roles are fixed.
- **Onboarding merges copies** (248): the assistant and match (219) turn a customer's per-application copies into one
  library before data, with differences proposed as overrides, app trees or label sets.

Ratings, two numbers from here on (design: does the idea hold up; proven: has it run against real data on a real
screen): library, binding, versions, CI and overrides design 9, proven 0; the tree strategy design 8.5, proven 3
(dated links and the primary tree run today); meaning design 8, proven 1; whole block design 9, proven 1. It earns 9.5
only by the five proofs of section 12 item 94.

### One consolidation engine (decision 19)

```
 Postgres (the record)                           ulp/engine.py               ulp/consolidation.py
 ───────────────────                             ─────────────               ────────────────────
 link: entity_rollup; ownership (dated runs, ─────┐
       change set staged, rows ownership_at reads │
 account_class: rate class, consol role ──────────┤
 tb_cells: TB totals, copied out in binary ───────┼─► Engine.group() ──────►  Group  (no company code)
 rate: average, closing, historical ──────────────┤   months, ownership,        │
 consolidation_record (frozen lines) ─────────────┘   roles, records, rates     ▼
                                                                              compile_op ──► operator rows
                                                                              (node, out account, coef)
                                                                                │
                      ┌─────────────────────────────────────────────────────────┤
                      ▼                                                         ▼
   Engine.consolidate: evaluate() (decision 85)               benchmark product: closure x operator
     compile_key per operator key (Python, exact)               x TB as one SQL product (no flow
     x every TB cell as one DuckDB join, exact 128-bit          split, used by the speed tests)
     integers over one common denominator
   amounts split by flow (CTA, cash flow),
   rounded half-even at the end (in integers)
                      │
                      ▼
   TB, eliminations, NCI, CTA check, cash flow, records read, consideration
```

Since decision 85 the trial balance of a consolidated read never passes through Python one cell at a time:

```
 Postgres (record)            in-process DuckDB (lives for one read)        Python
 ─────────────────            ──────────────────────────────────────       ──────
 ul.tb_cells ── binary ──►  raw ──► tb (summed, no zero sums) ──► cells ──► distinct operator keys ──┐
   totals + write log,           │                                 ▲          (a few thousand)       │
   every claim at the            │ units in use ──► ul.currency_close_check                          ▼
   caller's entity scope         │                                 │      compile_key: rows of each key,
                                 │                     record lines and     exact Fractions, scaled to one
                                 │                     restated entities ─► common denominator
                                 ▼                     (Python, small)           │
                           product: cells x rows of their key, group by ◄────────┘
                           (node, account, flow, key), exact HUGEINT sums; if a sum could pass
                           2^126 the amounts are split into limbs and the limb sums added in Python
                                 │
                                 ▼
                           integers over the common denominator ──► rounding, CTA plug, eliminations
```

Every consolidation in the platform goes through `compile_op` or `evaluate`, and both build their rows
with the same `rows_for`. The benchmark's round 3 now runs on this file too (tests/regression_ref/engine3.py
is a role map, not an engine). The benchmark folders keep their own engines only as evidence.

---

## 3. Decision log

Each decision from today, where it lives in the schema, the test that proves it, and its status.
Status words: **Done** (built and tested), **Partial** (built, part not tested or not built),
**Not yet** (designed, not built), **Unchanged** (lives in an earlier document, carried as is).

| # | Decision (as settled today) | Where it lives | Test that proves it | Status |
|---|---|---|---|---|
| 1 | Storage follows version state for every derived value. Aggregation is not consolidation. Working: computed on read, cache never the record. Approved or locked: content-addressed snapshot | snapshot (snapshot-delta), `ul.cache_invalidate`, `ul.structure_hash`, `ul.rates_hash`, trigger `snapshot_stamp`, `ul.snapshot_stamp_ok` | t07 structure_stamp: hash stable at the old tx, differs after change, snapshot stamped, stamp verifies | Partial: stamping done; writing the Parquet export is in the snapshot prototype, not re-tested here |
| 1a | Snapshot stamped with the versions of rules, hierarchy, rates and ownership | `rule_set_hash` (existing) plus new `structure_hash` (hierarchy, ownership, mappings) and `rates_hash` | t07 structure_stamp | Done |
| 2 | Consolidation entries are engine output while working, stored only in the snapshot (option B) | table `engine_origin`; trigger `claim_after_insert` refuses a claim with an engine origin (default: O_ELIM) | t07 engine_origin: posting an elimination refused; declaration cannot be removed | Done |
| 3 | Acquisition accounting is its own frozen record type | `consolidation_record`, `consolidation_record_line` (append only, written once in the record's transaction) | t07 records: second record refused, edit refused, delete refused, line added later refused, tampered line caught | Done |
| 3a | Break checks: basis, price, line edit | `ul.record_breaks`: basis, price, integrity (hash and sum), goodwill not negative, structure (ownership link ended) | t07 records: late correction breaks basis, price change breaks price, tampered line breaks integrity | Done |
| 3b | Fixes are only recompute or redate | `ul.record_fix`: recompute needs a break; redate takes a date only; anything else refused | t07 records: fix without break refused, other fix refused, recompute and redate keep history | Done |
| 3c | Step acquisition: earlier stake at fair value, NCI at fair value; partial sale that keeps control goes to equity | record kinds `step_acquisition`, `equity_transaction`, `loss_of_control`, `impairment`; `ul.consolidation_requirements` says which record a change needs; `Engine.draft_record` drafts each kind from the ledger; the operator reads frozen records | t07 operator_diff: selling 20% reports `record_needed = equity_transaction`; t06 section 5 writes 7 records of all 5 kinds through `ul.record_create` and the platform engine matches round 3 to the cent | Done |
| 3d | Goodwill is checked net of the entity's other records (an impairment record reduces it) | `ul.record_write` and `ul.record_breaks` sum goodwill over the entity's frozen records | t06 section 5: impairment of 30% and 25% accepted, 0 breaks | Done (found today: a lone impairment record was refused as negative goodwill) |
| 4 | IC eliminations use the sale month | `ulp/consolidation.py` (benchmark round 2 fix, carried into the one operator) | t06 regression: claims identical, 0 cells different from round 3 | Done (in engine) |
| 4a | Dividends get IC_Diff_Dividend and a fifth break check | account `IC_Diff_Dividend` in default; `ul.dividend_breaks` | t01 IC_Diff_Dividend posted; t07 dividends: overstated income caught, income with no declaration caught | Done |
| 5 | Cache invalidation by operator diff, not by entity or period | `ul.structure_diff`, `ul.operator_affected`, `ul.cache_invalidate` | t07 operator_diff: 0 missed, 0 stale cells served (over-invalidates 4 of 7 nodes, which is safe) | Done |
| 6 | Postgres TB totals table fed by a write log merged every 0.5 s | `tb_total`, `tb_write_log`, statement triggers on claim and retraction, `ul.tb_merge`, `ul.tb_read`, `ul.tb_rebuild` | t07 tb_totals: 8 writers, 32,000 rows, 9 of 9 reads exact during load, exact after merge, exact after retractions | Done |
| 6a | Totals obey the same row security as claims | restrictive policies for entity scope and sensitivity on both tables; totals keyed by sensitivity | t07 tb_totals: uncleared reader sees 445 rows, cleared reader 517, both exact | Done (found and fixed today: totals leaked sensitive rows before) |
| 7 | Ownership is a dated, versioned, approved link with day-level dates, changed through change sets | `ownership` semantic, `ul.ownership_at`, `ul.go_live`, trigger `link_change_control`, `link_type_control_guard` | t06 ownership_at matches benchmark round 3 for every entity and month; day_level_ok; t07 change_control: 9 refusals and one approved change | Done |
| 8 | MDM is integral; everything connected at schema level | member lifecycle (`member_state`), `ul.missing_links`, readiness check before a member can be used | t04: booking to a proposed member refused, ready without links refused; t03 reclass: not ready before links | Done |
| 8a | The structure graph lives in Postgres as the single source; the graph holds meaning, never numbers | `link`, `v_graph_node`, `v_graph_edge`, `ul.neighbours` | t05: 2 hops in 0.02 s, 3 hops in 0.07 s at 20k cost centres | Done |
| 8b | Neo4j or AGE only as an optional AI projection, if a benchmark justifies it | views above are the projection source | none | Not yet: neither is installed here, not benchmarked |
| 9 | Declared links compared with observed links | `ul.observe`, `ul.run_checks` | t01: both planted misbookings found, no false positives; t05: 200 of 200 planted T&E misbookings found at 20k, 500 of 500 at 50k | Done |
| 10 | About 10 core semantics, one typed link table, endpoints can be a member, a principal or a definition | `link_semantic` (10 rows), `link` with from/to member, principal or definition | t02: four companies built by extension, core unchanged | Done |
| 11 | Universal default that works on day one for an organisation that picks it; extensions never edit the core; application agnostic. Amended for phase G1 (Pentatope, 2026-12-30: "there should be option for org to use default model but it should not be there by default"): a new organisation starts empty (232) and the default is a template it may pick, never loaded by default | `packs/default.py` (the template); `ulp/onboard.py` applies it only when the organisation asks (`template: default`); loader refuses core edits | t01 day one with no configuration; t02 four companies; every result records `core_unchanged: true`; t28 Harbor Analytics picks the template, Larkspur and Ridgeline do not | Done |
| 12 | Change sets for reorg, acquisition, disposal, reclass, with an impact preview | `ul.cs_open/add/end/move/submit/approve/apply`, `ul.cs_fingerprint`, `ul.claim_impact` | t03: all four scenarios pass; approver must differ from creator and cannot be an agent; stale preview refused | Done |
| 12a | Preview goes stale only when something it touches changes | `ul.cs_fingerprint` scoped to touched members | t03: a posting on an unrelated cost centre leaves the preview valid; a posting on the moved one makes it stale | Done (was a weakness this morning) |
| 13 | CFA = cash flow adjustments; CTA = currency translation adjustments | default flows (F_ACQ, F_DISP, F_FX ...), CTA account, cash flow in engine; every amount split by flow in `evaluate`, so CTA is the sum of its F_FX parts, not a plug | t01: cash identity holds, CTA check holds; t03 acquisition CFA and disposal net of cash equal independent figures; t08 at 64k, 840k and 3.7M claims: split and unsplit reads equal on every node and account (0 of 75,260 differ at 3.7M), CTA split equals the plug, invariants hold, acquisition CFA equal to the claims within the rounding of its lines | Done (fixed 2026-12-18: a fair-value uplift's depreciation was translated at one rate for the whole life, so its translation difference landed on the movement flow; on round 3's data the cash flow was out by 14,647. Each month's depreciation now moves at that month's rate) |
| 14 | Member lifecycle | `member_state`, `ul.set_state`, `ul.claim_lifecycle` | t04 lifecycle | Done |
| 14a | A book on claims (multi-GAAP) | `book_id` on claim, `book_rollup` tree, book in TB totals key | t01/t02 post to books; TB totals keyed by book | Done: the GAAP adjustment layer is decision 43 |
| 14b | Attribute sensitivity | `member_attr.sensitivity`, `ul.cleared`, `claim_sensitivity`, `link_sensitivity` | t04 security: pay hidden from uncleared reader; small groups suppressed | Done |
| 14c | Security derived from links | `responsibility` semantic, `ul.derive_security`, `ul.entity_scope_for` | t04 security | Done |
| 15 | The 20 platform scenarios | see section 9 | see section 9 | Mixed: 16 Done, 4 Partial, 0 Not yet (was 9, 6, 5 before decisions 40 to 52) |
| 16 | Your scenarios: workforce chain, T&E misbooking, actuals-to-plan grain, process gaps, TB and elimination reports, AI that finds where eliminations, translation, CTA, CFA and journals are needed | see section 10 | see section 10 | 6 Done (the AI one moved from Partial: it now drafts the journals, decision 26) |
| 17 | As-was and as-is views of derived dimensions | `Engine.by_derived_range(basis='as_was' or 'as_is')` | t07 as_was: before the move the old function keeps the amount; after it the new one; totals equal | Done (was a weakness this morning) |
| 18 | The 3 core changes the company builds forced this morning | absorbed into the default: allocation `inputs` chaining, `driver_by: pair`, loader `link_type_updates` | t02 rerun: all four companies pass with no core edits | Done |
| 19 | One consolidation engine. The benchmark's exact operator (consolidated = closure x operator x TB) is compiled from the link table and schema (ownership links, the same rows `ul.ownership_at` reads; consolidation records; roles; account rate class; IC partners; rates) with no company code; the platform engine calls it for every consolidation and has no path of its own | `ulp/consolidation.py` (`Group`, `compile_op`, `evaluate`); `Engine.group` builds the Group from Postgres; 24 consolidation roles added to `account_class_consol_role_check` and the default chart; benchmark folders marked superseded | t06: round 3 on the operator 0 cells different (9,077); t06 section 5: platform engine on round 3's data 1,545 cells, 0 exact and 0 cent differences; t01 to t04, t07 all pass on it; speed test: 18M claims, same 10,112 cells as the old operator | Done |
| 20 | One design, changed in place: every change goes into schema-v3.sql, this file and the one engine; no second version, parallel engine or separate file set | this file's decision log; `build_schema_v3.sh` rebuilds the one schema file | decision 19 was made this way: no new schema or doc file, benchmark code kept only as evidence | Rule |
| 21 | A consolidated read runs from the first month with claims to the read month (inception to date). Earlier fiscal years' P&L, NCI income included, closes into retained earnings on read and is never booked; this year's opening is at the closing rate of last year end; a record dated in an earlier year is read at its own month. A correction posted to a closed year restates this year's opening retained earnings, unless the year is locked | `Engine.group` (window start), `Group.closed`, `evaluate` (opening cells), `ul.claim_tb` (earlier years read as retained earnings), `ul.data_lock` | t09: round 3's year cut at 6 points (0, 3, 4, 5, 6, 11 months in the earlier year), every node, account and month exact against the reference; at 6: FY2026 opening equals FY2025 December close line by line; a late correction moves opening retained earnings by exactly its translated amount and leaves FY2026 P&L alone; with FY2025 locked the correction is refused; cash flow identity holds | Done (fixed 2026-12-18: the window started at the fiscal year, so a record from last year was listed and skipped; opening cells were dated as acquisitions; an associate's OCI recycled on a dividend was dated at the read month instead of the acquisition month) |
| 22 | Unrealised profit on stock bought from a group company. The seller claims its margin on sales to each buyer as a statistic (IC_Margin, a percentage by month); the buyer claims the stock on IC_Inventory with the seller as partner. The group holds back the latest margin on the stock held, at the lowest node holding both, only while both are subsidiaries; the seller's NCI bears its share (upstream); stock with no margin claimed is listed | accounts `IC_Inventory`, `Unrealised_IC_Profit`, `IC_Margin` and unit `PCT` in the default; consol role `ic_margin`; `ul.claim_driver`; `_urp` in `ulp/consolidation.py`; read field `urp_no_margin` | t10: 6 pairs (upstream, downstream, inside a sub-group, across a sub-group, bought before control, no margin) over 7 months, 84 of 84 lines exact against an independent reference; invariants hold; CTA moves only by translation | Done (fixed 2026-12-18: on a sale from inside a sub-group to outside it, the seller's NCI share at the sub-group was charged at the sub-group, where nothing is eliminated; it is now charged where the profit is held back). Deferred tax on it is not modelled |
| 23 | Variance explanation is exact: the change in any consolidated cell between two reads is split into volume, structure, closing rate and average rate by walking the one operator through five states, each step split by the entity that produces it; the steps sum exactly to the engine's change, and one rounding line per account makes the table add to the reported change | `ulp/consolidation.py` (`attribution_states`, `frozen_group`, `evaluate(by_source=True)`), `Engine.explain` | t11 attribution: 7 month pairs around every round-3 event, 161 account tables, all exact, largest rounding 3 cents; t11 isolation: a rate restatement moves only rate_closing, a staged ownership change only structure, an adjustment-book correction only volume and by exactly amount x rate | Done. Step order fixed and stated; within one read window |
| 24 | A narrative may only cite the attribution table, and the database refuses one that does not reconcile | `ul.narrative_check`, `ul.narrative_ok`, trigger `event_ai_guard` ('explained' on a variance item needs the table, a passing narrative and the anchored end value) | t11 narrative: 161 of 161 drafted narratives pass; 7 kinds of wrong narrative refused with the right code; the event guard takes a good one and refuses 3 bad ones | Done; no real model wired in |
| 25 | Essbase-to-vNext config builder: from an outline and calc scripts an agent proposes an extension pack, never edits the default, and the pack must reconcile to an Essbase export to the cent before it can be submitted, approved or activated (the database recomputes it: decision 28) | `ulp/ai.py` (`build_pack`, `reconcile`, `propose`, `apply_pack`); `event_ai_guard` and `definition_activation_guard` on extension packs with an origin | t11 essbase: 3,213 cells and 167 rule cells equal; two wrong mappings found and refused; agent cannot apply, approve or activate; a person applies; core, reused accounts and round-3 TB unchanged | Done on a synthetic fixture; not tried on a real Essbase export |
| 26 | Consolidation journals (eliminations by kind, translation and CTA, cash flow adjustments) are drafted from the engine as proposals; an agent never posts or approves them; they must equal the engine to the cent and go stale when anything is committed after them | `Engine.consolidation_journals`, `consolidate` returns `elims_exact`; `event_ai_guard` on 'approved' (every check true, not stale) | t11 journals: 4 months, all 5 checks, no blockers; agent approval and activation refused; stale approval refused; posting an elimination still refused (decision 2) | Done. Stale check is conservative |
| 27 | An AI agent proposes and never writes the main line: master data, links, link types, account classes, attributes, lifecycle, rates and active definitions refuse an agent | `ul.agent_main_line_guard` on 8 tables (claims were already guarded) | t11: agent applying a pack refused, agent posting a claim refused, agent activation refused | Done |
| 28 | The reconciliation that decides is the database's, never a figure the builder records. The Essbase source (outline, calc script, export, retrieve) is stored in the database by a person or a service, never by an agent, and cannot change. At submission, approval and activation the database parses it and recomputes every cell and rule cell through the proposed pack; it refuses any difference, a recorded figure it does not find, a source that is missing or not the one recorded, and activation of any body other than the one a person approved | `ul.import_source`, `ul.import_file` (append-only, written once, agent refused), `ul.essbase_reconcile`, `ul.rule_expr_eval`, `ul.round_half_even`, `ul.import_pack_check`, called by `event_ai_guard` and `definition_activation_guard`; `ulp/ai.py` (`load_source`, `db_reconcile`) | t11 essbase: the database's figures equal the sandbox's for the good pack (0 differences in 3,213 cells and 167 rule cells) and both wrong ones (476 and 119); a forged "0 differences" refused at submission, approval and activation; 5 other forgeries refused; a swap after submission refused at approval; a change after approval refused at activation; source edit, delete, late file and agent load refused. 0.18 s a check | Done on a synthetic fixture |
| 29 | Variance attribution follows the graph. The structure step is split into one step per change, in effective-date order: an approved change set, a dated link or a record, each step naming the change set it came from. A booking step between volume and structure carries the claims that book a pair the links do not declare (every link type with an observed declaration, the same declared-against-observed comparison `ul.observe` and `ul.run_checks` make). A booking issue is a step only in a read that groups by the booked member; elsewhere it changes no figure and is listed as a note. The steps still add up exactly to the engine's change | `ul.claim_booking` (reads at restricted clearance inside, judges each link type's sensitivity against the caller); `ulp/consolidation.py` `mixed_group`; `Engine.explain` (structure items with change set, booking step, `booking_notes`) | t11 isolation: a staged ownership change moves only structure_1, named for its change set. t11 graph: four change sets on one day; the consolidation read gives structure_1 (ownership) and structure_2 (segment move), each naming its change set; a cost centre booked to the wrong entity is the booking step with its declared path; position misbookings are notes there and steps in the function view; every view exact | Done. Order inside the structure step is by effective date, then change set; another order moves amounts between structure steps, not out of structure |
| 30 | An explanation is checked for the person it is written for. The engine explains as the reader (their entity scope from responsibility links, their clearance); the database refuses a narrative that names a figure, member, attribute or link type above the reader's clearance or an entity outside their scope, whoever drafted it. A principal carries a clearance | `principal.clearance` (`principal_guard`); `Engine.as_reader`; `ul.narrative_graph_check(app, table, text, reader)` codes entity_out_of_scope, not_cleared; `event_ai_guard` runs it for the work item's owner on 'explained' | t11 graph: a Europe controller with internal clearance gets the same consolidated figures as an unscoped read inside Europe, is refused the total, and is refused the pay (personal) view; an HR lead with personal clearance gets it; text naming a personal member or attribute is refused for the controller and passes for HR; the explained event refuses the HR narrative on the controller's item and accepts it on HR's | Done. Checks the item's owner only; a clearance change is not itself approval-controlled |
| 31 | A narrative cites the link path behind each structure and booking line. The table carries the path ({POS_000002 -> CC_OpsUS_02 -> Sales_Marketing}); the text must write it; every hop must be a link of the named type valid on the path's date, never after the table's as-of date; a path written in text must exist on some day between the two compared dates | `Engine.explain` (path per structure and booking line, from the derived route or the ownership and hierarchy links); `ai.path_text`, `draft_narrative`; `ul.narrative_graph_check` codes path_after_as_of, path_not_in_links, path_not_written | t11 graph: drafted texts for the consolidation, function (d4), lineage and pay (d1) views pass; refused: a forged path in text, a booking line cited without its path, a forged path in the table, a path dated after the as-of date | Done. A path whose route cannot be found falls back to the member and its new parent |
| 32 | The Essbase builder maps the outline's graph to links, not just its hierarchy: an attribute dimension becomes a derived dimension and a mapping link type; a UDA that is not a class becomes a membership in a derived UDA dimension (the class UDA still sets the class); shared entities become an alternate entity hierarchy; against the previous outline a rename becomes the old member retired at the fiscal year start plus a lineage link new to old, and a move becomes the old parent link ended and a new one started on that date (a move is not lineage). The previous outline is stored with the source and the database checks the lineage and history against both outlines | `ulp/ai.py` `build_pack(previous=)`; `Loader.link` from_date and to_date, pack `states`; `ul.import_file` accepts outline_previous (in the fingerprint); `ul.essbase_reconcile` links by valid range at the read date, alternate entity rollup, lineage_errors, history_errors | t11 essbase graph mapping: market size is a mapping link (4 entities), 6 UDA links, class UDA still sets the class, shared E_CA and E_DE under an alternate root; rename and move as dated links; database lineage and history clean (1 rename, 3 ended links); a forged rename, a forged move and a dropped alternate rollup refused; after a person applies it the tenant shows Freight under Opex in 2025 and Cost_of_Sales in 2026 and the old name retired. 3,672 cells and 184 rule cells reconcile | Done on the synthetic fixture. Renames are found by same alias and parent; only Account renames and moves are converted |
| 33 | What a change triggers is declared once per semantic and narrowed per link type, never widened; the impact preview computes only the declared parts. A vocabulary of 14 effect words, each naming one part of the preview. A link type with no declaration inherits its semantic's set; a wider declaration, on creation or later, is refused (a mapping can never move CTA). `verify=True` computes every part and lists any part that moved outside the declaration, so a too-narrow declaration is a finding, not a silent gap. The checks part runs only the checks that read a touched type | `ul.link_effect` (vocabulary, global, append-only), `ul.link_semantic.effects`, `ul.link_type_check` (inherit, narrow, refuse widening, on insert and update), `Engine.preview(verify=)`, `ul.run_checks(p_only)` | t03: every scenario previewed as declared and with verify: 0 undeclared parts, declared output equal to verify output; widening refused on declare and update; a too-narrow tenant type caught (derived view moved); a mapping change skips consolidation and moves no balance; disposal moves CTA and NCI under ownership's set. t12: reorg, reclass and disposal on all four companies, 0 undeclared. t05: preview at 50k cost centres | Done |
| 34 | The dependency semantic is used. Close calendar: tasks with hours and "needs" links, critical path and slack; a cycle is refused. Controls: a control covers an account in an entity, sits in a process that covers the account, and every key account booked by an entity needs one. Rule graph: what a rule reads (from its own body, written to `definition_ref` by the loader) plus "runs after" links between definitions; rules run in level order and a cycle is refused. Impact: everything that depends on a member, at a date, with a change set overlaid | default: `CloseTask`, `Control`, `Process` (derived), `task_after`, `task_owner`, `control_covers` (qualified by entity), `control_process`, `process_account`, `control_owner`, `rule_after`; definitions `close_calendar` (workflow), `key_accounts_controlled` (covered), `control_in_its_process` (path agreement); `ul.critical_path`, `ul.dependents`, `ul.rule_graph`, `ul.rule_order`, trigger `rule_graph_check`; loader `_refs`; `ul.cs_definitions` also finds definitions that read a changed link type | t01: critical path 28 h, 6 tasks critical; 16 controls. t03: making FX rates wait for IC matching moves the finish from 28 to 31 h, the preview shows it and what now depends on IC matching; a closing cycle is refused. t02: a missing control found (Apple-like); dependents in all four packs; rule order in two. t12: a rule cycle through a body reference and a link refused | Done |
| 35 | The universal default carries profit centres and counterparty kinds. Profit centre is derived from the cost centre (every cost centre maps to one) and maps to a segment; a counterparty is a customer, vendor, intercompany partner, JV partner or other, and a counterparty is of kind intercompany exactly when it is a group entity | default: `ProfitCentre`, `pc_rollup`, `cc_profit_centre` (coverage required), `profit_centre_segment`, `pc_owner`; attribute `kind` on Counterparty (list); check `ic_counterparty_kind` (template attr_requires_link) | t01: profit-centre P&L equals the cost-centre total, nothing unmapped; t02: four companies with customers, vendors and partners, 0 false findings; t04: a new cost centre is not ready until it has its profit centre | Done |
| 36 | Payroll and intercompany are declared-against-observed checks of the one generic engine, written as check definitions, not code. Two templates read claims: a member seen in a claim column on named accounts needs a link (pay on a cost centre with no position; an IC account booked against a counterparty that is no group entity, or against the booking entity itself), and a flagged member needs a covering link per qualifier (key accounts) | `ul.check_from_claims` (templates `observed_needs_link`, `covered`), template `attr_requires_link` in `ul.run_checks`; default definitions `payroll_has_positions`, `ic_partner_is_group_entity` | t02: planted in all four companies, all found, 0 false positives; t12: the IC findings come from claims and links alone, before any consolidation, in 0.07 s | Done |
| 37 | The four-company examples of the 13:39 table are built by extension only: crew to field, engineer to product team, researcher to training run (assignment, shares sum to one); AFE to asset, ad market to region, customer to tier (mapping; AFE checked against capex claims); approver and requester of compute spend kept apart; operator of record. One dependency per company: well tie-ins, software projects an app depends on, supply plan after demand plan, training runs that need a cluster. Operator of record is a responsibility for the accountable person; which company operates stays a mapping to an entity, because a company is not a person | `packs/oil_gas.py`, `meta_like.py`, `apple_like.py`, `anthropic_like.py`; `ul.claim_by_slot` reads the counterparty and entity columns too (usage by customer tier) | t02: core unchanged in all four; crew and team shares, AFE map, tier totals, dependents and rule order as built; a misbooked AFE, a self-approved compute spend and a customer with no tier found | Done |
| 38 | Graph navigation says what each hop means: `ul.neighbours` returns, per member, the member it was reached from, the link type, that type's semantic and the direction, so a reader that knows only the 10 semantics can describe a company graph nobody wrote code for | `ul.neighbours` | t12: two hops round an oil well describe themselves from semantics alone (mapping, allocation, dependency, hierarchy); t05: 3 hops at 50k timed. `ulp/ai.py` does not call it yet (the AI layer's thread owns that file) | Done for the projection |
| 39 | Lineage is read, never booked: a rename, merge or split is a lineage link with shares from a date; an as-is read hands an old member's history to its successors (followed to the end of the chain, shares multiplied) before mapping it; an as-was read leaves history where it was booked; claims never move | `ul.successors`, `Engine.by_derived_range(basis='as_is')` | t12 lineage: a rename, a two-into-one merge and a 70/30 split of cost centres on 1 April; six months as is by function equal figures worked out from the claims, within 1 cent a line; totals as was and as is equal; no successor before April | Done for cost centres and any dimension read through a path; an entity merge inside consolidation (intercompany between the merged entities disappearing) is not built |
| 40 | An entity merge is consolidated, not only read through lineage. The merger is an applied change set (lineage link from the merged entity to its survivor, the merged entity's ownership ended, then held 100% by the survivor and rolled up under it; when the survivor has facts and no child yet, the same change set adds a direct child, such as Singapore_Direct, held 100% by it, that takes the survivor's own books by lineage from that day, so the survivor becomes the total of both, decision 180, Pentatope's "Option 1", 2026-12-30) plus an approved entity event of kind merger dated on the first day of a period. From that day the merged entity's cells are re-expressed in the survivor's currency at the frozen cross rate, its intercompany with the survivor is extinguished into `Merger_Reserve` (never IC_Diff), and its NCI holders keep their share through the survivor. History before the date reads as was | `entity_event` (append only, preparer differs from approver, no agent), `ul.entity_event_create` (refuses a merger with no lineage link in force), `ul.entity_event_breaks` (basis and rate), change-set kind `merger`, account role `merger_reserve`; operator: `Group.merged`, `is_merged` | t13 merger: March as was unchanged; as is the group total is the same and Singapore's node holds India; June: India in SGD at the cross rate, merger reserve exact (87,593 cents on that run's data), NCI exact; a late correction breaks the basis; INR booked after the merger refused; event before the change set, agent and self-approval refused | Done |
| 41 | Proportionate consolidation for joint operations: method `proportional` takes the investor's share of every line, eliminates intercompany at the partner's share, eliminates equity, and creates no NCI | `ulp/consolidation.py` (`INLINE` methods, share `kq` on IC), ownership props method `proportional` | t13 proportionate: every joint-operation line at 40%; profit equal to full consolidation's attributable profit exactly; profit against the equity method differs by exactly the dividend difference; the partner's 60% of IC revenue stays; no NCI | Done |
| 42 | Every record kind runs on every company: acquisition, step acquisition, impairment, equity transaction and loss of control, on all four companies in their own reporting currencies | `Engine.draft_record`, `ul.record_create`, the operator | t13 records: goodwill, impairment, uplift, step gain and equity transaction exact on all four; loss-of-control gain against the IFRS 10 formula: 0, -1, 1 and 1 cent (the formula rounds twice, the engine once per line) | Done |
| 43 | GAAP adjustment books and GAAP views: one ledger read under several GAAPs, each view the ledger plus its own adjustment book (`book_in_view`, a membership); a statutory (legal) entity tree beside the management tree, consolidated by legal sub-group | default books `IFRS_ADJ`, `USGAAP_ADJ`, views `GAAP_LOCAL`, `GAAP_IFRS`, `GAAP_USGAAP`; link types `book_in_view`, `entity_legal_rollup` (purpose statutory); `Engine.consolidate(book_view=, tree=)` | t13 multi_gaap: each view differs from local by exactly its adjustments; local unchanged by them; the statutory sub-group eliminates its own IC and carries its own NCI; the management tree has no such node | Done |
| 44 | Plan grain for any pair of dimensions: each side a tree or a link path; per level pair, how many pairs carry actuals, how many are material, have a plan, have both, and actuals with no plan above; a suggested level | `ul.plan_grain`; `ul.actuals_grain` is now a wrapper over it | t13 plan_grain: four companies, four pairs each (cost centre x account, entity x product, function path x account, one dimension), every row equal to a reference computed in the test; t07 still passes through the wrapper | Done (the suggested-level rule is still my heuristic) |
| 45 | A dated change of functional currency and hyperinflation are entity events, approved and frozen. A change of functional currency (IAS 21.37) re-expresses every earlier balance at the rate on the change date and CTA stops moving for those balances. Hyperinflation (IAS 29) restates non-monetary items by a price index, books the gain or loss on the net monetary position, and translates everything at the closing rate (IAS 21.42). A close check refuses a period where a currency is used that the entity's events do not explain | `entity_event` kinds `functional_currency_change`, `hyperinflation`; `price_index`, `hyperinflationary_currency` (append only); `ul.closing_rate`, `ul.currency_close_check`; account attribute `monetary`; account `Hyperinflation_NMP`; `Engine.group` applies events, `Engine._restate` | t13 currency_change: refused without the event; CTA stops at March; balances at the frozen rate. t13 hyperinflation: 16 lines equal an IAS 29 calculation in the test; no CTA; refused without the event or the index | Done, with limits (section 12 items 30 and 31) |
| 46 | Pillar Two: per jurisdiction, GloBE income, covered taxes, effective tax rate, substance-based income exclusion from payroll and tangible assets, top-up, de minimis; a jurisdiction with a QDMTT collects its own top-up, otherwise the parent collects it under the IIR. Rates and thresholds are a definition, not code | default `Jurisdiction`, `TaxGroup`, `entity_jurisdiction`, `entity_tax_group`, attributes `pillar_two` and `qdmtt`, definition `consolidation_settings pillar_two`; `Engine.pillar_two` | t13 pillar_two: four jurisdictions equal a reference in the test; Ireland's top-up collected locally (QDMTT), Singapore's under the IIR, US and India nil | Partial: the core computation only (section 12 item 29) |
| 47 | Intercompany disputes are work: a pair whose difference passes a threshold is raised with an owner (named, else the entity's controller, else the partner's), moves through open, investigating, agreed, resolved or written off, and ages in 30-day buckets. It cannot be resolved while the difference is still over the threshold; an agent cannot agree, resolve or write off; the owner cannot write off their own; a write-off needs a reason | `ic_dispute`, `ic_dispute_event` (append only), `ul.ic_pair_difference`, `ul.ic_dispute_open`, `ul.ic_dispute_move`, `ul.ic_dispute_ageing` | t13 ic_disputes: three pairs raised, owner from the controller link, ageing at 45 days, every refusal holds, the planted pair resolved after its correction | Done |
| 48 | Transfer pricing is a check: a service cost centre charges its cost plus a markup to the entities it serves (allocation link with shares and a markup), and the check compares what each recipient was charged on IC revenue with cost x share x (1 + markup) | default `tp_service`, check definition `transfer_pricing`; `Engine.transfer_pricing` | t13 transfer_pricing: the correct recipient within policy; the under-charged recipient found with the exact gap (80,739 cents on that run) | Done |
| 49 | Price, volume, mix: the change in revenue between two reads split into price, volume, mix, new, lost, items with no quantity, FX and rounding, adding up exactly | `Engine.pvm` (quantity from a statistics account, grouping by a link path) | t13 price_volume_mix: every component equal to a reference; components add up exactly | Done |
| 50 | Emissions: activity accounts mapped to a scope (`activity_scope`), factors as a definition, reported under operational control or equity share | default `EmissionScope`, `activity_scope`, rule `emission_factors`, units L and KWH; `Engine.emissions` | t13 emissions: both approaches equal a reference; a 60%-owned field at 60% under equity share; a regional factor used | Partial: emissions scopes 1 to 3 only (section 12 item 34) |
| 51 | Industry packs ship as vendor releases: a published release (manifest and its SHA-256) is installed by a person; what it declares belongs to the vendor and changes only with a later release of that pack; a tenant extends it under its own codes; an upgrade adds types and new definition versions and narrows settings, and leaves the tenant's additions alone | `vendor_pack_release` (global, written by the platform operator only), `vendor_pack_install`, `link_type.vendor_pack`, `definition.vendor_pack`, `ul.vendor_pack_begin`, trigger `ul.vendor_guard`; loader install and upgrade | t13 vendor_packs on all four packs: installed as release 1, core unchanged; tenant extension loads; tenant edit of a vendor type refused, a vendor definition code taken by the tenant refused; reinstall of release 1, an unpublished release 2, a tampered manifest and an agent install refused; release 2 upgrade adds a type, versions a definition (v1 retired, v2 active), narrows a type, and leaves the tenant's rows and links identical; invariants hold after. t02 now installs the four packs this way | Done |
| 52 | Onboarding from ERP and HR files: the builder reads companies, chart of accounts, cost centres, trial balance, rates, roster and payroll, and proposes an extension pack: each ERP account under the default account whose meaning it has (carrying that account's class, cash flow category, role and attributes), the ERP's own summary tree as an alternate hierarchy, entities, ownership, IC counterparties, cost centres with company, function and location, positions and people with dates and pay (no names), and who reports to whom. The database reconciles the pack to the stored files (summary accounts, account types, mappings, HR facts) and compares payroll with the ledger; only a person approves and applies it | `ulp/ai.py` (`build_erp_hr_pack`, `load_erp_tb`), `ul.import_csv`, `ul.erp_hr_reconcile`, `import_source` kind `erp_hr`, `ul.import_pack_check` by kind | t13 erp_hr_import: 392 cells and 128 HR facts, 0 differences; the 7 planted payroll differences found and nothing else; five wrong packs (an account under the wrong class, a summary link dropped, a leaver kept in post, a cost centre left out, the wrong ownership share) each found by the database's recompute; one of them with a forged "0 differences" refused at submission; an agent cannot load the source, approve or write; the trial balance loads and reads back to the cent (576 cells); the group consolidates with NCI and every invariant. Found and fixed: a check that names an account now covers accounts placed under it (the payroll check missed the ERP's wage accounts) | Done on synthetic files (section 12 item 35) |
| 53 | (Where the caller comes from is superseded by decision 86 for the front end's gateway login; the rest stands.) Who is calling comes from the database login, never from what the client sets. The platform service ("app": engine, loader, builders) is trusted to set tenant, clearance and entity scope per request and is never handed to a person, a BI tool or an integration. Every other login is bound to one principal (`login_binding`), belongs to `ledger_login`, has no rights on `ul` or `ul_cache`, and reaches the ledger only through schema `ledger`, whose functions resolve the caller first: tenant, clearance from the principal, entity scope from the principal's responsibility links (as everywhere else, not per-cell grants). They run as `ledger_owner`, which is neither superuser nor table owner, so the usual row security applies inside them | `login_binding`, `ul.bind_login`, schema `ledger`, roles `ledger_owner`, `ledger_login` (30-roles.sql) | t14 identity: a bound login cannot read `ul.claim` or call `ul` functions; with another tenant's id, scope "all" and restricted clearance set on its connection it still reads only its own entity; the approver's scope covers all four entities through one responsibility link; personal grain stays hidden | Done |
| 54 | Writes through the API are retry-safe: each carries the caller's request id; the same id, body and caller get the same commit back; the same id with another body or from another caller is refused; the receipt holds the exact body the commit's payload hash was taken from, and `ul.audit_ok` checks receipts against the chain. No tenant-wide lock (schema v6 had one): concurrent retries meet on the receipt's key | `receipt`, `ledger.submit`, `ul.audit_ok` | t14 writes: retry returns the same commit, other body refused, other caller refused, approval retry returns the same commit; audit true | Done |
| 55 | A claim, a retraction or a receipt is written only under a commit begun in the same database transaction and not yet sealed. One check per statement over the rows it wrote, so bulk loads pay once | `ul.live_tx_rows`, statement triggers on `claim`, `claim_retraction`, `receipt` | t14 integrity: a claim under a commit from an earlier transaction refused; every existing test and load still passes | Done (the sealed case is in the check but not separately tested) |
| 56 | Keys the v2 draft left out: a claim's model belongs to its application; its journal and its workspace exist. The calculation cache holds one row per workspace and cell (the main line's null counts as one value) | `claim_model_fk`, `claim_journal_fk`, `claim_workspace_fk`, `calc_cache_identity` (nulls not distinct) | t14: a claim naming an unknown journal refused; a second identical main-line cache row refused | Done |
| 57 | A claim's sensitivity is the higher of what it was given and what its grain carries: a writer can raise it, never lower it (v3 overwrote it with the grain's) | claim trigger in `10-link-model-delta.sql` | t14: a claim given restricted on a non-sensitive grain keeps restricted | Done |
| 58 | One rounding rule: half to even, the operator's, now also the engine's (`rnd` rounded half away from zero). An allocation splits each sender's amount by largest remainder, so its lines add up to what the sender gives exactly; `ledger.spread` does the same for any signed total | `ulp/engine.py` (`rnd`, `split_exact`, `allocate` returns `lines_add_up`), `ul.spread`, `ledger.spread` | t14: half-even on four ties; spreads of -1,001 and 100 exact; Meta-like's two allocations add up per sender (the old rule happened to add up on this data too, so the change is preventive); t02 reports `lines_add_up` for every company's allocations | Done |
| 59 | A number read through the API carries the claims behind it, as at any commit; a month with nothing booked is missing, not zero | `ledger.grid` (source claim ids per cell, retractions honoured as at the cut), `ledger.rolling` (a window across fiscal years, null where nothing is booked) | t14 reads: 12,500 with its one claim; gone after its retraction; back as at the commit before the retraction; a four-month window from November gives 7,000 then three nulls into the next year | Done for the API; the engine's consolidated reads do not return claim ids (the AI layer's tables cite steps and paths instead) |
| 60 | A variance says whether it is good news: more revenue and less expense are favourable; a balance sheet or statistical account has no direction of its own and the caller must give one | `ul.benefit_sign`, `ledger.variance`, `ledger.account_variance`, `Engine.explain` tables (`better_direction`, `favourable`) | t14: revenue up 10 favourable 10, salaries up 10 favourable -10, cash refused without a direction; explain tables carry the right direction for revenue, salaries and cash | Done |
| 61 | An actual on the main line is a load or a line of an approved, balanced journal, never a manual input, spread or override. A journal balances per entity, book and unit with at least two lines (an empty one no longer counts as balanced). A proposal books nothing; a person allowed to approve, not its author, approves it once; at that moment the author's and the approver's rights are checked again and the lines approved are frozen in the receipt; an agent only proposes | claim trigger; `ul.journal_balanced` (replaced); `proposal_decision`; `ledger.submit` (propose, approve), `ledger.review` | t14 writes: manual actual refused through the API and for the service directly; unbalanced proposal refused; proposal books nothing; planner cannot review or approve; agent cannot approve; approver sees the exact lines and author; approval books two topside lines on the journal, balanced; second approval refused; a proposal whose author was deactivated refused at approval | Done |
| 62 | A fence between closing a period and posting into it (from the schema v7 review). The claim trigger checked the lock when a row was written, so a posting already open when a close committed still committed into the closed period (shown on v3: 1 claim in the closed June). Now every main-line claim or retraction statement takes a shared advisory lock per tenant, scenario and period (sorted), and a close or reopen (a `data_lock` row added or ended) takes the exclusive one. A close waits for postings in flight; a posting that meets a close waits, reads the locks again and is refused. Unlike v7's, the fence covers every writer, the loader and engine included, not only the API. Main-line writes must run at read committed | `ul.period_key`, `ul.close_fence` (trigger on `data_lock`), `ul.claim_fence`, `ul.retraction_fence`, `ul.fence_and_recheck` | t15 fence: a close waits while a posting is open and the posting lands first; a posting during a close waits, is refused and leaves nothing in the closed period; the same for a retraction; repeatable read refused; two postings into one period do not wait for each other | Done |
| 63 | Least privilege on the way in (v7). `ul.bind_login` is no longer security definer owned by the superuser: it runs as `ledger_owner` and finds the login's own binding through a policy (`login_name = session_user`) before any tenant is set. `ledger_owner` reads under row security and may only insert into the seven tables a submission writes; it updates and deletes nothing. Widened for the catalogue change set routes (decision 201; Pentatope's "Widen decision 63", 2026-12-29 17:23 UTC): it may also insert and update the change set, change item and catalogue tables (application, model, model dimension, model account, member, member attribute, member state, account class, attribute definition, definition, link, meaning), delete a change item of a draft, and append catalogue versions and images, all reached only through `ledger.cs_*` and `ledger.model_stage` over `ul.cs_*` and `ul.ci_*`; once the tenant is live the guard (decision 198) refuses any of those writes outside an approved change set | `login_binding_access` policy, 30-roles.sql | t15 privilege: as `ledger_owner`, updating or deleting a claim, raising a clearance and writing a binding are refused, inserting a unit is refused; t17: once the tenant is live, the API role inserting a member outside an approved change set is refused by the guard; no `ul` function runs as definer; a session sees no binding before its tenant is set; an unbound login is refused | Done; widened 2026-12-29 (C4) |
| 64 | Sensitivity hides the grain, never the money, in the API too (v7 refuses an incomplete subtotal; we return the complete one). `ledger.grid` used to drop claims above the caller's clearance, so a planner's salaries total for OpsUS in June was 0. Now those claims come back summed at the trial balance grain (no origin, no custom dimensions, no claim ids) in rows marked `hidden_detail`; a filter on a dimension more sensitive than the caller is refused; `ledger.rolling` carries the flag | `ledger.grid`, `ledger.rolling` (section G) | t15 totals: the planner's grid total for OpsUS June salaries equals every claim (150 thousand dollars a run; all of it hidden detail, none of it lost); hidden rows carry no grain; a filter on Position refused; the rolling month is complete and flagged | Done |
| 65 | Drill-through (v7): every claim behind one cell or slice as the grid shows it at that commit, with who posted it, when, the request id, journal, load batch and source row; the hidden part is one line with its amount, so the lines add up to the cell | `ledger.explain_cell` | t15 drill: an API input explained with its commit, author, request, kind and origin; OpsUS June salaries explained as one hidden line equal to the cell; a cell without entity and account refused | Done |
| 66 | Allocate and post in one call (v7): a total split by weights with the one rounding rule, zero parts left out, posted as one input under the request id, so a retry returns the same commit and the rights, locks and fence are those of any input | `ledger.allocate` | t15 allocate: 100,001 over three cost centres gives 33,334, 33,334 and 33,333; retry same commit; mixed periods, a target with an amount and a weight count that does not match refused | Done |
| 67 | Access exceptions on top of access by responsibility links, never instead of it (v7's slice rules are keyed by literal ids and ignore hierarchies; left out). A responsibility link's `props.access` is write (the default), read, deny_write or deny; exceptions win and follow the hierarchy at the date like grants. The API reads with the read scope and writes with the write scope; a restrictive claim policy holds every insert to the write scope a session carries | `ul.derive_security`, `ul.entity_scope_for`, `ul.entity_write_scope_for`, `claim_write_scope` policy, `Engine.access` | t15 access: an auditor reads all four entities and cannot write or allocate; a controller with deny on OpsEU and deny_write on OpsUK reads HoldCo, OpsUK and OpsUS, writes OpsUS, is refused on OpsUK (read-only) and OpsEU (outside); a service session carrying a write scope cannot insert outside it; the engine's access preview agrees | Done |
| 68 | One insert per submission (v7's set-based input): `ledger.submit` resolves the lines, then writes them in one statement, so the statement checks (live commit, period fence, TB log) run once | `ledger.submit` | t15: 1,000 lines in one commit; timed on the same build, 1,000 lines 0.41 s before and 0.25 s after, 5,000 lines 1.97 s and 1.11 s | Done (lines are still resolved one at a time) |
| 69 | Ten custom dimension slots, d1 to d10 (your yes, 01:36). An application with more than six booked custom dimensions keeps every one in a fixed column that totals, checks, consolidation, drill-through and impact read. v7 put a seventh axis in JSON that its trial balance totals ignored; that is left out. The TB totals carry no custom dimensions, so they are unchanged | `claim.d7` to `d10`, also on `cell_value` and `work_item`; `dim.slot` 1 to 10; every function that names the slots | t15 slots: a line with Channel (slot 7) and Programme (slot 10) books d7 and d10; the grid filters on and shows them; totals by d7; impact finds d10; drill-through by d10; slot 11 refused | Done |
| 70 | Evidence on every agent proposal (from the review of a schema v7 with AI features, built our way). An agent's proposal must carry its model version and the SHA-256 of its prompt and of its context, and may cite sources: claims as {claim_id, tx}, which must exist and be readable by the agent, and cells with an amount, which must equal what the ledger shows now (the complete total). A wrong figure or a made-up source refuses the proposal; the model's own confidence is never a gate. The evidence is in the receipt's body, so it is in the commit's hash | `proposal_evidence`, `ul.check_cited_sources`, `ledger.submit` (evidence argument), `ledger.review` | t16 evidence: no evidence refused; a short hash refused; a claim that does not exist refused; a cell cited 100 off refused; a claim of OpsEU (outside its scope) refused; a good proposal stores model, hashes and sources, and its receipt hashes to its commit | Done |
| 71 | Every decision on a proposal records its outcome: accepted, modified (the approver books other lines; the difference line by line is kept, and a reason code is required) or rejected (reason code required, nothing booked). One decision per proposal. `ul.v_agent_accuracy` gives proposals, decisions and acceptance rate per author, model version and kind; `ul.v_agent_rejections` the reasons, for the AI test harness | `proposal_decision` (outcome, reason_code, note, diff, decided_by, checks), operation `reject`, `ul.line_diff`, `v_agent_accuracy`, `v_agent_rejections` | t16 outcomes: accepted recorded; a modification without a reason refused, with one booked 750 and -750 instead of 800 and -800 and the difference kept; a rejection without a reason refused, with one books nothing; no second decision; accuracy model-a 1 of 1, model-b 0 of 2 (one modified, one rejected) | Done |
| 72 | An agent's capabilities sit on its responsibility links, like access: `props.capabilities` lists explain, propose_journal, propose_input, propose_structure and allocate, each over the link's member and its subtree at the date, less deny exceptions. Before this every agent had the same propose-only rights everywhere. An agent reads through the API only where it may explain, writes nowhere, proposes plan input (operation `propose_input`, booked as input on approval), allocates only as a proposal, stages structure links only with propose_structure, and records an explanation only with explain | `ul_cache.agent_capability` (built by `ul.derive_security`), `ul.agent_scope_for`, `ul.agent_can`, `ul.bind_login`, `ledger.submit`, `ledger.allocate`, `agent_main_line_guard`, `event_ai_guard` | t16 capabilities: a journal for OpsEU refused for the OpsUS agent; an explain-only agent cannot propose; each agent reads only its subtree; a deny on OpsUK removes it from a group-wide agent; an agent without explain cannot read; the agent's allocation of 1,001 is a proposal that books 501 and 500 as input only when approved; allocate needs its capability; staging a link from OpsUS allowed, from OpsEU refused. t11 and t14 now give their agent its capabilities | Done |
| 73 | The platform's own checks run when a proposal is made and again when it is approved, stored with it, and shown to the approver: a locked period or entity, a member retired or not yet active for an actual, a line whose cost centre (or any custom member) has a declared mapping to another entity, and materiality (an entity's gross amount at or above the application's `materiality` definition: a flag, not a failure). If the checks fail at approval, the approver must reject or approve with reason code checks_overridden, which is recorded. Hard refusals stay hard (balance, scope, clearance, unknown codes) | `ul.proposal_checks`, `proposal_evidence.checks`, `proposal_decision.checks`, `ledger.review` (checks when proposed and now) | t16 checks: an OpsEU cost centre in an OpsUS journal found; a journal of 5,000 each way (10,000 gross) flagged material at a threshold of 10,000; approving it refused until overridden, and the override recorded; a period closed after a proposal shows as passed then and failing now, and its approval is refused; a cost centre not yet active found; a clean proposal passes; the audit chain holds | Done |
| 74 | Valid combinations for plan input come from the links, never from a cell list (your "Build it", 02:36; the last open item of the schema v6 review). A link type says where a member belongs when its semantic is a mapping, an assignment or a membership (an allocation may opt in) and both its ends are booked dimensions: the default's cost centre to entity and position to cost centre become rules with nothing to maintain, and they chain through a booked dimension left blank (position > cost centre > entity) and through an equivalence into a dimension that is not booked (a cost centre that is a store plans only in its store's channel). The links as at the plan's period decide (a move inside a month allows both entities that month); a member planned at a parent node is allowed where any member under it is, and so is an entity above or below the allowed one; a member with no link of an optional type is not constrained, one with no link of a required type cannot be planned until it has one. A pack narrows a rule with `input_check` off. An exception is a dated link of an exception type (membership, `input_check` allow) added only through an approved change set, with a reason and an end date. Every writer of plan, forecast and what-if claims passes the check; the ledger API names the line and what the links allow; an agent's proposed input is refused when it is proposed, and an approval the links no longer allow is refused (reject it, or approve the exception first); a journal of actuals is only flagged, since actuals record what happened. `ledger.valid_members` offers what a write would accept; `ul.input_rule_conflicts` lists members whose rules leave nothing to plan on | `link_type.input_check` and its trigger, `link_prepare` (an exception needs an end date), `ul.input_rules`, `ul.combination_violations`, `ul.combo_step`, `ul.combination_message`, `ul.input_rule_conflicts`, trigger `claim_input_combinations`, `ledger.submit`, `ul.proposal_checks`, `ledger.valid_members`, change-set kind `plan_exception`, default types `cc_entity_exception` and `position_cc_exception`, loader `input_check` | t17: the default's 3 rules and each company's (Oil and gas 6, Meta-like 3, Apple-like 10, Anthropic-like 9) as written in the test; a cost centre in another entity refused by line with what the links allow; a position on another cost centre and, cost centre blank, in another entity; a cost centre group in its entity booked, elsewhere refused; a segment above the entity booked; a dated move (old entity in August, both in September, new in October); a cost centre with no entity link refused, then booked once linked; an exception: direct write after go-live, open-ended, without a reason, approved by its author or an agent all refused, booked inside its dates, refused after them; a rule turned off and on; a journal of actuals flagged on both lines and booked only with an override; an agent's wrong proposal refused when proposed, a good one refused at approval after a reorg and rejected; what `valid_members` offers is accepted; 1,000 good service rows booked, 3 bad among them refuse the statement; each company's own rules both ways; two Apple-like stores whose location is not their cost centre's found by the conflict check. Scale: see section 11 | Done |
| 75 | Cross-model contracts: an application's models work as connected components. Each component model declares what it holds (input: typed by planners; calc: a rule of the model calculates it; receives: a contract brings it), a model reads only what it holds, and the only way between two models is a contract: a versioned definition naming the source and target model, what moves (source account to target account, negated where a cost becomes a cash payment), the grain (a dimension moved through a mapping, assignment or hierarchy link, or dropped), and the timing (same month, a lag, a profile adding to 100%, straight line over n months). Calculated on read from the one claim store, never copied; every amount split by the one rounding rule, so each contract reconciles exactly (source = placed in the window + after it + in months the actuals replaced + unplaced); a plan snapshot pins every rule and contract in force; an approval is refused while a contract it pins has a break (a source member with no link of its grain's type, shares that do not add to one, an account a model no longer holds). The default carries five models: Workforce, Revenue, Opex, Capex and CashFlow, with 4 rules and 6 contracts (your list, 03:36) | `model_account`, trigger `claim_model_scope`, `ul.contract_breaks`, triggers `snapshot_pins_models` and `publication_contracts`, `ul.api_line` takes a model; `packs/default.py` PLAN_RULES; `ulp/rules.Calc`; milestone M1.6 (2026-12-29): `ledger.explain_received` names, for a received cell, each contract moving into it and its source cells (the grain's linked members with the link weight, each timing part's month and share; members of a dimension the caller may read only in aggregate are counted, never named), gateway `GET /v1/explain-received`, the grid marks the cell read-only as received and its Explain shows them | t23 (M1.6): Salaries in Opex explained by wf_to_opex and the positions behind it for a cleared reader, the positions counted and unnamed for one who is not; Depreciation named as capex_to_opex, straight line; t18 A: on the default and all four companies every calculated cell equals the figure worked out in the test (1,851 cells on the default); all 6 contracts reconcile; workforce pay = opex pay, payroll cash = -(opex pay), capex cash = -spend; typing into a received or calculated account refused, an override accepted and carried through the contract; a position whose cost centre link ends: the calculation reports the exact unplaced amount, the database lists the break for each month, the approval is refused, and once relinked it goes through | Done |
| 76 | A typed rule language, compiled into the engine's form. Rules and contracts are written as text (`rule ... model ... Target = expression end`); the compiler checks syntax, accounts, booked dimensions and members, types (money, a quantity in its unit, a ratio, money per unit) and what each model holds, and reports every problem with line, column and code; the compiled form names the (model, account) cells each definition reads and writes, so the rule graph orders rules and contracts across models and refuses a cycle; the database checks the compiled form again when it is activated (a rule that reads another model's account is refused even if the compiler is bypassed). Expressions: + - * /, percents, min, max, round, qualifiers on a dimension (`Benefit_Rate[CostCentre = none]`), `period = prior(n)` across fiscal years and `period = ytd`. The cell trace shows how one cell was made, step by step down to the claims; dependency analysis lists what a cell is calculated from and what it reaches | `ulp/rules.py` (Parser, Catalog, compile_source, Calc, trace, upstream, downstream), loader compiles `lang: ulr`, `ul.rule_graph` (reads cell edges), trigger `definition_compiled_check` | t18 B: 13 compile errors each at the right line, column and code (syntax, unknown account, adding money per head to heads, wrong target type, unknown dimension and member, another model's account, a read that needs a contract, a rule with no own grain, a profile of 90%, a contract between types, a target not declared as received, a grain through the wrong link); several errors reported at once; the database refuses a forged cross-model read; a cycle between two rules refused; a year-to-date and a growth on the same month a year earlier exact on every cell; a net cash flow cell traced to 81 claims, every contract's contributions adding to its cell; upstream and downstream as written in the test; a reader not cleared for positions gets cost-centre totals complete and position cells refused | Done |
| 77 | The rolling forecast as a process: when an actual month closes, the forecast rolls (actuals-through moves to that month and the horizon one month on, as a new setting row so an as-of read sees the forecast as it was), the forecast is locked for input in the closed month, and the month entering the horizon is seeded with the input drivers of the month before it unless a planner has planned it. A month rolls once, in order, and only when closed. Reads take actual movements of the ledger book up to actuals-through for every model that holds the account, and calculate after it; a contract's amount landing in a month the actuals replaced is counted, not added | `ul.roll_forecast`, definition kind `rolling_forecast` (default: Forecast, 12 months, carry forward), `Calc` (closed months) | t18 D: four months rolled; the closed month equals the actual movements cell by cell (157 cells); nothing is calculated in a closed month; February receipts are 60% of January's actual revenue and March's add February's forecast; forecast input into a closed month refused; rolling out of order or an unclosed month refused; the horizon moves a month each roll; the entering month seeded equal to the month before; an as-of read sees the earlier setting; every contract reconciles after four rolls | Done |
| 78 | Goal seeking through the same calculation: solve one driver cell so that one target cell reaches a goal (secant steps through the calculation on read, the integer driver amount checked against its neighbours for rounding), written first to a workspace for a what-if and booked only as a proposal a person approves | `ulp/rules.goal_seek`, workspace claims as deltas, `ledger.submit` with `propose_input` and a line's model | t18 C: June net cash +1,000,000.00 solved on May's price of one product in 6 calculations (0.6 s), the answer within 2 cents of the independent estimate, no closer neighbour, the workspace reaches it and the main line does not move until a person approves; a headcount that brings a cost centre's June pay to a budget solved through the Workforce to Opex contract | Done |
| 79 | Staging and transformation between a file and the claims: rows staged as they arrived with their hashes, each transformation a recorded step (map through the one mapping table, derive, convert, aggregate, filter with a reason) naming the transform definition version, with rows and totals in and out; lines name their source rows and steps; posting creates the load batch (the same file twice refused) only when every source row ends in a line and the lines add to the file's control totals in every currency; every check a claim passes names the line and its rows; lineage runs claim to line to steps to rows to file. The ERP trial balance load now goes through staging | `staging_batch`, `staging_row`, `staging_step`, `staging_line`, `staging_posting`, `ul.stage_post`, `ul.claim_lineage`, `ul.map_inbound`; `ulp/pack.Stager`; `ulp/ai.load_erp_tb`; default data contracts and transform `erp_trial_balance`, systems ERP and FILE; on screen (2027-01-02): Explore › Load a plan file (`web/app/src/Explore.tsx`) over `POST /v1/apps/{app}/files` (the gateway reads the CSV: Account, Entity, Period, Amount, optional Scenario, one column per other dimension) and `ledger.load_file` (each row staged, one line in the account's minor units, more decimals refused, an empty amount dropped with its reason, a total refused, one bad row refuses the file naming it), posted by `ul.stage_post` into the caller's application; a file is previewed first (Pentatope's "Add preview first": the same checks run and are undone, the lines that would post and the rows left out come back) and posts on Post (migration 0064); another system's codes (Pentatope's "Start mapping"): a code that is no member is read through the FILE drop's inbound mapping (`ul.file_member`), a preview lists each code with no match and its rows, Explore asks for the member of each and `ledger.save_file_mappings` (`POST /v1/apps/{app}/file-mappings`, administrators only) keeps them in `ul.mapping` for later files, a code mapped again replaces its mapping; the staged row keeps the file's own code; the Library's File mappings list (Pentatope's "Add mapping list first": `ledger.file_mappings`, `GET /v1/file-mappings`) shows each mapping as it stands with when and by whom it was saved, and an administrator changes its member or removes it (`ledger.end_file_mapping`), the old one staying in the record; a mapping belongs to the organisation's dimension, so every application binding it reads the same one (migration 0065).; the load gaps (Pentatope's "Fill the load gaps", migration 0066): a mapping by prefix (62) or range (6100 to 6199, as numbers when they are whole numbers) after an exact code, added from the Library's New mapping form, the list searchable; one row may carry one column per month of the calendar (FY2027 P01 ...); the same file twice is refused unless its load was undone; Explore lists the recent loads (`ledger.recent_loads`, `GET /v1/apps/{app}/loads`) and Undo takes back every number a file posted by retraction, the load and its lineage kept (`ledger.undo_load`, `POST /v1/apps/{app}/loads/{load}/undo`). Not yet: the map step recorded as a staging step naming a transform | t18 E: a budget file of 5 rows becomes 3 claims and 1 dropped line; an aggregated claim traces to rows 1 and 2 with their raw text and the four steps; each step's rows in and out; the same file twice, a control total 1 cent off, an unmapped code (named by row) and an invalid combination (named by line and rows) refused, nothing posted; t13's ERP trial balance (576 cells) loaded this way and read back to the cent; t29 switching (a plan file loads into Larkspur Sales: 3 numbers and 1 empty row left out, Programs_And_Tools adds the loaded lines, a loaded number traces to its row; an unknown account names row 2, too many decimals and a total refused, a refused file posts nothing); browser test library.spec.ts (the administrator previews february.csv with nothing kept, posts it, sees Programs_And_Tools at 1,500.00; a file with a misspelt account is refused naming row 2; a cancelled preview posts nothing); t29 a preview shows rows 1, 2 and 4, row 3 left out, and keeps no claim or staging batch; t29 mapping (a file in another system's codes lists Account 4000, 6100, 6200, Entity US01 and Product CORE to map, a post refused naming row 1, a planner cannot map, a mapping to no member refused, after mapping it previews as members and loads, Programs_And_Tools adds up, the staged row keeps 6100, mapping 6100 again replaces it); browser test library.spec.ts (the administrator maps 6100, 6200 and US01 in the preview, posts erp_june.csv, sees Programs_And_Tools at 1,500.00, and erp_july.csv previews with no mapping asked; in the Library he changes 6200 to Marketing_Programs and removes 6100, the next file asks for 6100 again, a planner sees the list with no buttons); t29 the list shows the five mappings, a planner reads it and cannot end one, an ended mapping leaves its code unmatched, ending it again refused; t29 load gaps (7100 to 7199, prefix 72 and exact 7150 resolve in that order, a range that runs down refused, a wide file posts one line per month cell and leaves an empty row out, a row with neither refused, the same file twice refused, recent loads list it, undo takes its numbers back and is refused twice, the file then loads again, a range mapping ends by its range); browser test library.spec.ts (the administrator adds 8100 to 8199 and 82*, searches the list, loads wide_oct.csv with months across, sees Programs_And_Tools at 150.00, and undoes it) | Done |
| 80 | Promotion between environments. A tenant is one environment of an organisation; what moves is a package in the pack format built by code from the source (definitions, rules and contracts as their source text, what the models hold, the accounts they need), with a diff against the target (added, changed with the source lines that changed, only in the target) and its content hash. A person other than the requester approves (never an agent); the loader applies it like any extension and it counts as applied only when it reconciles (every definition has the source's content, every rule compiles in the target, the rule graph has no cycle); a package that fails changes nothing. Promotion runs dev to test to prod one step at a time, and prod takes only a package whose exact content was applied in test. Amended (Pentatope's "Write all six", 2026-12-28 13:13 UTC; section 2 "Master data"): once the catalogue image exists (200), a package is the diff between two catalogue commits with its dependencies worked out when it is built, and environment settings (connections, users, schedules) stay apart and never travel | `promotion`, `promotion_log` (read across one organisation's environments), `ul.promotion_guard`, `ul.env_rank`; `ulp/pack.build_package`, `request_promotion`, `approve_promotion`, `apply_promotion`; loader `org`, `env`, new versions by code | t18 F: three environments of one organisation; a changed rule, a new rule, account and model holding promoted dev to test (diff as expected, source lines shown) and test to prod with the same package hash; dev to prod, backwards, approval by the requester or an agent, applying before approval, applying twice and a package changed only in test refused; a rule naming a member only dev has fails in test with nothing changed. Planned for the amendment: t18 a package built from two catalogue commits carries a new property definition and the members it needs, and no connection settings | Done; the catalogue-diff form is planned (section 12 item 93, MD6) |
| 81 | Certified publication as one flow: a plan version's snapshot holds every model's cells as calculated at its as-of commit, built twice to prove it deterministic, with content hash, control totals and a manifest (contracts' reconciliation, definitions and calculation order); its publication signs it off; its export must carry exactly the snapshot's content hash, row count and control totals; a certificate ties the four together in one hash anyone can recompute. Re-exporting later gives the same bytes. Written as canonical text rows (csv-v1): the Parquet writer of the snapshot prototype needs pyarrow, which is not installed | `ul.export_reconcile`, `certification`, `ul.certify`, `ul.certificate_hash`; `ulp/rules.build_snapshot`, `export_snapshot`; default export `plan_version_csv` | t18 G: deterministic build of 3,582 rows in 0.3 s holding every calculated cell; the file read back adds to the control totals; certificate recomputed independently; certifying before approval, by an agent or twice refused; an export with other control totals refused; a plan change after certification moves the live plan but the re-export is byte-identical | Done (Parquet export added by decision 128) |
| 82 | Percentage variance and close status. A variance's percentage is of the baseline's size, rounded to 4 places, null on a zero baseline, and a favourable percentage follows the account's better direction. Close status: each close task's state per period and entity is an append-only event; a task is done only when every task it needs is done and reopened only when nothing that needs it is done; the status shows what each task waits for and the hours left on the critical path | `ledger.variance` and `ledger.account_variance` (favourable_pct), `close_task_event`, `ul.close_task_guard`, `ul.close_status` | t18 H: five variance cases (expense up, revenue down, negative baseline, zero baseline, rounding); the close calendar: done before its needs refused, waits named, 14 critical hours left after the first three tasks, reopening with a done dependant refused, entities separate | Done |
| 83 | Checks before go-live: the plan-combination rules may not contradict each other for any member (decision 74's conflict check), every contract's definition must place what it reads, and the rule graph must have no cycle; go-live is refused naming each failing item | `ul.go_live_checks`, `ul.go_live` | t18 H: the default goes live; the Apple-like company's go-live refused naming its two store cost centres and the positions on them | Done |
| 84 | Grids, server side: a grid definition (rows, columns Period or Scenario, filters, scenarios, variance, page size; a form adds writable accounts of one model) and `ledger.pivot`, a pivoted, sorted (by row keys, a column or a variance measure), filtered and paged query with the total row count, over the ledger or over calculated models through the calculation cache (written by the engine at a commit under the rules in force; refused once the rules change). Sensitivity hides the grain, never the money. A form writes back through `ledger.submit`, so every check of a submission applies. No screens | definition kind `grid`, `ul_cache.calc_cache` (dimensions added), `ul.calc_rules_hash`, `Calc.cache`, `ledger.pivot`, `ledger.submit_form` | t18 I: a calculated grid equal to the calculation cell by cell; sorted by a column and by rows; page 2 is rows 6 to 10 with the total count; filtered; a reader not cleared for positions gets one hidden row per entity with the same total; actual against plan with delta, percentage and direction right on every row and sorted by percentage; a form booked as Opex input, another account and a wrong combination refused; a rule change makes the cache stale until recalculated | Done |
| 85 | The consolidated read applies the operator set-based (your yes, 11:37, "Build DuckDB path"). The trial balance is copied once from the TB totals in binary (`ul.tb_cells`: the totals and the write log, every claim whatever its sensitivity, at the caller's entity scope, as `ul.claim_tb` reads them) into an in-process DuckDB database that lives for one read; the cells are built there; the operator is compiled per operator key in Python as before (`compile_key`, the code `evaluate` ran per key) and applied to every cell in one join with exact 128-bit integers over one common denominator, splitting the amounts into limbs if a sum could overflow; the read rounds in integers. Record lines and the entities with a change of functional currency or hyperinflation are still built in Python and go into the same product. The currency rule before close takes the units the read already holds (its own scenario) instead of scanning the totals a second time. `ul.t`, `ul.cleared` and `ul.sensitivity_rank` are marked parallel safe, so a read filtered by row security may use parallel scans. Postgres stays the record; DuckDB keeps nothing between reads | `ul.tb_cells`, `ul.currency_close_check` (units in use passed by the read), `Engine._tb_table`, `Engine.group`, `ulp.consolidation.CellTable`, `compile_key`, `evaluate` (set-based, `ints`, `limb_bits`), `Engine.consolidate` (integer rounding) | t08 at 64k, 840k and 3.7M claims: the read equal to the engine before decision 85 on every output (lines, translated lines, TB, exact values, eliminations, CTA check, consideration) and the cash flow, compared on one database; the product through 17-bit limbs and from a plain dict equal to the table product, exactly; every t08 invariant holds. Every test rerun through tests/run_all.py, the scale runs included | Done |
| 86 | Signed identity (your choice, 14:16, "Signed identity"; supersedes where decision 53 takes the caller from, keeps everything else of 53). The front end holds one database login for everyone, a gateway (role `ledger_gateway`, a member of `ledger_login`, bound to no principal). It can do nothing until it calls `ledger.assume(token)` in the transaction: token = base64(payload) . hex(HMAC-SHA256(payload, key secret)), payload = key id, login (a `login_binding` name), issued, expires, nonce. The database checks the signature with the gateway's key (`ul.gateway_key`, read only by `ledger_owner`; not readable by the platform service), that the key belongs to this gateway and, when the key names a tenant (`only_tenant`), that the login is in it, a lifetime of at most two minutes, not expired, not issued in the future, a nonce never seen (`ul.gateway_assertion`, append-only, primary key on the nonce), one identity per transaction, and that a gateway is never the identity. The verified login is held against the backend and the transaction id, never in a setting the client can write, so it ends with the transaction. `ul.caller_login()` returns it (session_user for every other login) and `ul.bind_login` and the `login_binding` policy use it; from there decision 53 is unchanged (tenant, clearance, read and write scope from the principal; the client's settings overwritten). Logins of their own still work as before. The gateway commits every transaction, reads included, so each token is spent (section 12 item 68) | `ul.gateway_key`, `ul.gateway_assertion`, `ul.caller_login`, `ul.assume_identity`, `ledger.assume`, `ul.bind_login`, policy `login_binding_access`, role `ledger_gateway`, pgcrypto (30-roles.sql grants) | t14 gateway, 20 checks: without a token the gateway is refused; with the planner's token it reads only OpsUS even with another tenant's id, scope "all" and restricted clearance set on its connection; a write through it is booked to the planner; the identity ends with the transaction; refused: a replayed token, a payload changed after signing, a token signed with another secret, a malformed, expired, two-hour or future-dated token, an unbound login, a tenant-scoped key used for another tenant, another gateway's key, a gateway named as the identity, a second identity in one transaction; a direct login cannot call `ledger.assume`; the gateway cannot read `ul` tables or the keys, nor can the platform service; the other tenant's login through the same gateway sees none of this tenant's rows. Every test rerun through tests/run_all.py, the scale runs included | Done |
| 87 | Grids take several column dimensions (your "Build all five", 14:52; section 19.12 gap 2). A grid's `columns` is one dimension code or an array of up to four (Period, Scenario, Entity, Account, Counterparty or a custom dimension); a cell's column key is their members joined by " \| " ("Actual \| FY2026 P01"). A dimension is a row or a column, not both. A variance grid keeps Scenario as its only column. Sorting by `col:<key>` takes the joined key. Same for ledger and calculated grids | `ledger.pivot` (columns, column key in all three read paths) | t19 pivot: Scenario × Period columns against sums of the claims worked out in the test; Entity × CostCentre columns (a custom dimension) against the claims; row-and-column refused; variance with two column dimensions refused | Done |
| 88 | A ledger grid at the trial-balance grain reads the TB totals, not the claims (gap 4). When every row, column and filter is Period, Scenario, Entity, Account or Counterparty, `ledger.pivot` sums the merged totals and the unmerged write log in one snapshot (exact between merges), by ids at the grain the grid shows, with entity and account filters applied while summing, then names members by one join. Row security is the same (tenant, entity scope); totals the caller is not cleared for are counted and their row marked hidden_detail, as the claim path does. Any custom dimension, origin or flow sends the grid to the claims; `"read": "claims"` forces it. Every row says where it was read from (`read_from`: tb_total, claims, calc_cache) | `ledger.pivot` (TB path, `read`, `read_from`) | t19: the same grid both ways equal in every cell and hidden flag, for a reader of the whole group and for one entity's planner; planner scope kept; an input shows before the merge and the same after it. At 3.7M claims (t08 L database): whole group, 70,308 rows × 12 months, 7.7 s from the totals against 55 s from the claims, cells equal; one entity, 813 rows, 0.1 to 0.9 s against 15 s | Done |
| 89 | A change feed (gap 3). Every commit and every advance of the seal sends NOTIFY on channel `ul_commit` with an empty payload: delivered only when the transaction commits, and it tells a listener of another tenant nothing but that something committed. A screen then calls `ledger.changes(after_tx, limit)`: each later commit the caller can see something of, with its kind, time, whether sealed, and the scenarios, periods and entities it touched within the caller's scope and clearance; structure, definition, publication and promotion commits are told to every reader of the tenant | trigger `commit_log_notify`, `tenant_seal_notify`, `ul.notify_commit`, `ledger.changes` | t19 feed: nothing heard before the commit; heard on commit; a rolled-back submission wakes no one; the planner sees its own change (Plan, FY2026 P05, OpsUS, 1 claim) and not the approver's OpsEU change; the approver sees both; a definition change is told to the planner; a limit over 1,000 refused | Done |
| 90 | Spread a parent cell to its children on the server (gap 5): `ledger.spread_to_children(request, cell, total, spread_profile)`. The cell names `over`: Period (a quarter or year to its months) or a dimension with a hierarchy (a parent to its leaves at the period's end; `hierarchy` names the link type when there are several). Leaves the links do not allow with the rest of the cell (`ledger.valid_members`) keep what they hold and are left out; the parent ends at the total. Profiles: existing (default; in proportion to what the leaves hold, evenly if nothing), even, weights, reference (another scenario, optionally years back); a credit account's negative amounts weight by size; mixed signs refused. Each line carries the difference from what the leaf holds, kind `spread`, through `ledger.submit` (rights, locks, combinations, fence). A retry is matched on what was asked (cell, total, profile, kept in the receipt), not on the lines. An agent's spread is a proposal | `ledger.spread_to_children`, `ledger.submit` (line `kind` input or spread), definition kind `spread_profile` | t19 spread: Q3 to months in proportion, equal to a largest-remainder split worked out here, summing to the total; retry same commit; lines are kind spread; even thirds of 100.01; ALL_CC to OpsUS's leaves (other entities' cost centres left out) with the parent exactly at the total; a weights profile 5/3/2; a reference profile from actual travel; nothing to write, month over Period, quarter over a member, a leaf, outside scope and an actual all refused | Done; the screen spreads by preview through the one door from decision 165 (planned) |
| 91 | Text, date and list cells through the ledger API (gap 6): `ledger.submit_cells(request, cells)` and `ledger.cell_values(scenario, from, to, filters, cut)`. A cell takes exactly the value its account's measure type says (text up to 4,000 characters, an ISO date, a value of the account's smart list) or `clear`. A new value closes the live one (tx_to) and starts its own; history stays and reads as of any commit. Write scope, locks, actuals refused, sensitivity and the combinations the links allow are checked as for a number; a retry with the same body returns the same commit. `ledger_owner` may set `tx_to` on `cell_value` and nothing else (the close-only trigger) | `ledger.submit_cells`, `ledger.cell_values`, `ul.api_line` (cell values), 30-roles.sql grant | t19 cells: text, date and list written and read; retry; replace and clear; the value as of the first commit; one live value per cell; no claims written; a value not in the list, the wrong type, a bad date, an amount account, an amount, outside scope, a combination the links refuse and an actual all refused; the approver reads the same cells | Done |
| 92 | Missing stays missing in a variance (your "Fix the 3 schema defects", 2026-12-20 02:14; UX review section 8.2 item 1). `ledger.pivot` no longer turns a missing observed or baseline cell into 0: a row with one side missing gets a variance whose four measures are blank, so a cell with no plan no longer shows a 100 % variance. And a trial-balance grid (decision 88) keeps a total while it has live claims (`n > 0`), so claims that net to zero read as 0, the same as the claims read; only a total with no live claims is missing (it was dropped whenever its amount was zero) | `ledger.variance`, `ledger.pivot` (variance and the TB route) | t19 defects: blank when either side is missing (function and grid: Plan against an empty Forecast gives blank on every row), 0 is a value, every Actual against Plan row worked out here; a TB cell netted to zero reads 0 from the TB totals, from the claims and after a merge; t18's variance check no longer assumes missing is 0 | Done 2026-12-22 (SolidiFi repo): t18 and t19 pass. Their first run failed on two test faults, not on the schema: t19 called `ledger.variance` through the platform's app role, which has no use of schema ledger (decision 53), and the test data had almost no row with both an actual and a plan, so the checks found nothing to work out once missing stopped counting as 0. Fixed in the tests: the call goes through a ledger login, `opex_actuals` in t18 books Rent, Travel and Other opex actuals for January to June the way actuals arrive (a load), and t19's actual-against-plan check reads the whole group (21 rows, 8 with both sides, every one worked out right) |
| 93 | No default direction (UX review 8.2 item 2). `ledger.pivot` used to give an account with no direction of its own (balance sheet, statistics) +1, so a cash fall read as unfavourable. Now: the account's own direction first (revenue higher, expense lower, decision 60); otherwise the direction the grid definition states in `variance.better` ({account: "higher" or "lower"}); otherwise none, and the row shows the difference and its percentage with favourable and favourable_pct blank. A grid may not reverse an account's own direction (refused at read), and a bad value is refused. A row without an Account key has no direction. `ledger.variance` with a null direction now returns the difference and percentage (it returned no row) | `ul.grid_direction`, `ledger.variance`, `ledger.pivot` | t19 defects: own directions for revenue, expense and cash; Cash, Receivables higher and Payables lower from the grid; balance sheet rows without a statement keep delta and pct with favourable blank; reversing Rent refused; "up" refused; a grid without accounts has no direction | Done 2026-12-22 (SolidiFi repo): t19's direction checks pass |
| 94 | Work items carry a due date (UX review 8.2 item 6). `work_item.due_at` (optional): set when the item is created, or by an event: `opened`, `assigned` or the new `rescheduled` may carry `due_at`, and `rescheduled` without one clears it; any other event carrying a date is refused. Like status and owner it is a projection of the event history (trigger `event_due`), so every change of date keeps who and when, and it cannot be updated directly. Overdue is worked out when read. Indexed by date and by owner and date | `work_item.due_at`, `event.due_at`, `event_due_at_check`, `ul.event_due`, indexes `work_item_due`, `work_item_owner_due` | t19 defects: set at creation, nearest due first, moved by rescheduled, set on assign, kept by other events, cleared, history per event, direct update refused, a date on a comment refused, both indexes present | Done 2026-12-22 (SolidiFi repo): t19's due-date checks pass |
| 95 | A grid read is pinned to one commit (Pentatope's "The four grid changes", 2026-12-22 16:49, from the DaTaKaku R4 review, its finding G01 and block B01). `ledger.pivot` takes the newest commit when a read starts (or `cut` in its parameters, or the commit its cursor names), reads every scenario as at that commit and returns it as `as_of_tx`. A TB-grain read as at an earlier commit is today's totals less every claim committed after it plus every claim retracted after it, in one snapshot, so it stays on the TB totals. `next_cursor` (null on the last page) continues the same read: same grid version, parameters, sort, page size and commit, so a page never repeats or skips a row because someone saved in between. The read counts the commits at or below its commit; if a commit numbered below it becomes visible late, a fresh read starts again at a newer commit and a cursor or explicit cut is refused (open the grid again). A calculated grid's cursor stays on the calculation its first page read and is refused once the rules change. Paging stays by position inside the pinned result: the result cannot change, so a keyset cursor would add nothing | `ledger.pivot` (parameters `cut`, `cursor`; columns `as_of_tx`, `next_cursor`) | t19 grid_contract: every page of the TB and claims routes read while another login saves between page 1 and page 2 equals the grid as it stood, all pages carry page 1's commit; an explicit cut equals the earlier read on the TB route; a retraction after the cut is put back, also after a merge; a cut in the future, a cursor after a late lower commit, after a grid change and for another grid are refused; t18: a calculated grid's page 2 by cursor is rows 6 to 10 at the same commit, refused after a rule change | Done 2026-12-22 (SolidiFi repo): t19's grid_contract checks pass (section 12 item 77 for limits) |
| 96 | A form save names the commit the screen read it at (R4 G03, B01, B17). `ledger.submit_form(request, grid, cells, read_at)`: when `read_at` is given, a cell that anything changed after that commit (a claim posted or retracted at its scenario, period, entity and account, at every dimension it names, any member of those it does not name, whatever the claim's sensitivity) is a conflict: nothing is saved, and the refusal names each conflicting cell by number and the newest commit that changed it, so the screen keeps the person's edits and re-reads. A retry of a saved request returns its commit as before (decision 54). Without `read_at` a save works as before. No version column: the claims are append-only, so "changed after a commit" is exact | `ledger.submit_form` (`p_read_at`) | t19 grid_contract: a form read at a commit, then another login changes one of its cells: the save naming that commit is refused for that cell only ("conflict: cell 2") and saves nothing; a cell on another cost centre saves; a retry returns its commit after a later change; a re-read then saves; without `read_at` as before | Done 2026-12-22 (SolidiFi repo): t19's grid_contract checks pass (section 12 item 77 for limits); the refusal gains read, now and author per cell by decision 164 (planned) |
| 97 | Every cell of a grid page has a state (R4 B03; M1.3's cell_meta). `cell_states` on each row: per column key of the read, `state` value (the read found claims there, netting to 0 included) or missing (decision 92), `hidden` (part of it is summed from detail the caller is not cleared for, decision 64), `via` for a calculated grid or form (input, rule, or contract: received from another model and read-only), and for a form `editable` and, when not, `why`: not_at_write_grain, account_not_writable, received_by_contract, calculated, not_held_by_model, scenario_not_in_form, hidden_detail or locked. Coordinates come from the row, the column, or a filter naming one member. Whether the links allow the combination is still checked at the save (decision 74) | `ul.grid_cell_state`, `ledger.pivot` (column `cell_states`, computed for the page's rows only) | t19 grid_contract: for the approver and the planner every row has a state for every column of the read, value exactly where a cell is present, missing elsewhere, hidden on a row exactly when the row is marked hidden_detail; a form's Rent cell editable and via input, its Travel cell refused as account_not_writable, Rent locked while an input lock covers OpsUS in P07 | Done 2026-12-22 (SolidiFi repo): t19's grid_contract checks pass (section 12 item 77 for limits) |
| 98 | Rounding ties go by a stable key, never by position (R4 G04). When two parts of a largest-remainder split have the same remainder, the extra unit goes to the smaller key: a target's coordinates in `ledger.allocate` (its JSON text, whose keys PostgreSQL keeps in one order), the child's code or the month's label in `ledger.spread_to_children` (which already sorted by code; now it does not rest on that), the caller's keys in `ledger.spread(total, weights, keys)`. The same split asked in another order gives every part the same amount. With no keys the position decides, as before | `ul.spread(total, weights, keys)`, `ledger.spread`, `ledger.allocate`, `ledger.spread_to_children` | t19 grid_contract: 100 and -1001 over three equal weights give the same amount per key in two orders (34/33/33, -334/-334/-333); without keys as before; a key count that differs from the weights refused; the same allocation of 1,001 over three cost centres in two orders books the same amount on each | Done 2026-12-22 (SolidiFi repo): t19's grid_contract checks pass (section 12 item 77 for limits) |
| 99 | Currency scale in every translation (Phase 0 of the 2026-12-24 architecture review (Pentatope's "Start Phase 0", 2026-12-24 00:43), item P0.1). A rate is quoted per major unit (1 JPY = 0.0067 USD) and a claim holds minor units at its unit's scale (yen at 0, cents at 2, fils at 3), so every rate the engine applies carries 10^(reporting scale - unit scale), in one place (`Engine.scale_factor`, used by `Engine.rate`); SQL readers multiply by `ul.unit_factor`. Loaders turn a source amount into minor units at its own currency's scale with `to_minor`, refusing an amount with more decimals than the currency carries (the ERP trial balance used to multiply every currency by 100 and truncate). Narratives print at the currency's scale. Before this, a yen subsidiary translated 100 times too small, and the tests agreed because they used the same formula | `ulp.engine.Engine.scale_factor`, `Engine.rate`, `ulp.engine.to_minor`, `ul.unit_factor`, `ul.dividend_breaks`, `ul.ic_pair_difference`, `ulp.ai.money`, `ulp.ai.load_erp_tb`, `ulp.ai.parse_export` | t20 unit_scale: Y1,000,000 at 0.0067 is 670,000 cents and 1.000 BHD at 2.65 is 265 cents (hand-computed); a JPY subsidiary's translated cash equals round(local yen x the stored closing rate x 100); `ul.unit_factor` 100 and 0.1; to_minor refuses 1.5 at scale 0 | Done 2026-12-24 (SolidiFi repo): t20 passes |
| 100 | Translation reads the scenario's rate set (Phase 0 of the 2026-12-24 architecture review (Pentatope's "Start Phase 0", 2026-12-24 00:43), P0.2). The engine keeps rates by rate set; a read uses the set `scenario_setting.rate_scenario_id` names, else the tenant's only set. With two or more sets and none named, the read refuses instead of letting whichever row came last win; `ul.closing_rate` takes the scenario and does the same (`ul.rate_set_of`), with no `limit 1` | `Engine.rate_sets`, `Engine.rates_for`, `Engine._group`, `ul.rate_set_of`, `ul.closing_rate(app, unit, period, scenario)` | t20 rate_sets: a second set refuses the read and SQL until the scenario names one; naming the first gives the one-set result exactly; naming the second (rates doubled) gives another; SQL reads the named set | Done 2026-12-24 (SolidiFi repo): t20 passes |
| 101 | Silence made loud (Phase 0 of the 2026-12-24 architecture review (Pentatope's "Start Phase 0", 2026-12-24 00:43), P0.3). A consolidation whose CTA differs from its exact value by more than the rounding of the lines it balances, or whose elimination residue exceeds the rounding of the elimination lines, is refused (`allow_breaks=True` returns it for diagnosis, with `breaks`); a historical rate that falls back to closing is reported in `rate_fallbacks`; a rule's division by zero is recorded in `Calc.findings`; a hierarchy deeper than 64 levels or a cycle raises (SQL `ul.closure`, Python `ancestors`, `group_share`) instead of being cut off; aggregation other than sum, none or recalc is refused at load until a reader honours it (decision 133 added avg, min and max; first and last are still refused); a member declared again with another measure, unit or aggregation is refused; a missing rate in the dividend check is an error, never zero (`ul.need_rate`) | `Engine.consolidate`, `Engine.rate`, `Calc.ev`, `ul.closure`, `ul.fail_numeric`, `ul.need_rate`, `Loader._member` | t20 loud: no breaks on good data, rate_fallbacks returned, x/0 recorded, a cycle raises, avg refused, a conflicting redeclaration refused and the same one accepted, a missing rate refused | Done 2026-12-24 (SolidiFi repo): t20 passes. Not built: weights of a contract step that do not sum to 1 are still rescaled (section 12) |
| 102 | Tenant, scope and clearance per transaction; one snapshot per consolidated read; timeouts (Phase 0 of the 2026-12-24 architecture review (Pentatope's "Start Phase 0", 2026-12-24 00:43), P0.5). `Session` sets `ul.tenant`, `ul.entity_scope` and `ul.clearance` with `set_config(..., true)` at the start of every transaction and keeps the values itself, so a pooled connection carries none into the next transaction (`set_reader` changes clearance and scope; `as_reader` and `Calc` use it). A consolidated read runs in its own REPEATABLE READ transaction when the caller has written nothing (`read_snapshot`), so its ten-plus statements see one set of commits, and ends with the read so later writes are READ COMMITTED as the period fence requires. Role settings per database: app 15 min idle in transaction, 60 s lock wait, 30 min statement; ledger_gateway 60 s, 5 s, 30 s | `ulp.db.Session` (`_set`, `_ensure`, `set_reader`, `read_snapshot`), `Engine.group`, `Engine.as_reader`, `Calc._claims`, `30-roles.sql` | t20 tenant_per_transaction: a raw app connection refuses the next transaction once the tenant was set locally; the session's connection holds no tenant between transactions; a read is REPEATABLE READ and the next write READ COMMITTED; a read after a write stays in it; the app role's three timeouts | Done 2026-12-24 (SolidiFi repo): t20 passes. A gateway login (member of ledger_gateway) must carry the gateway settings itself |
| 103 | A fiscal year's claim partitions exist before its first claim (Phase 0 of the 2026-12-24 architecture review (Pentatope's "Start Phase 0", 2026-12-24 00:43), P0.6). Inserting periods creates their years' partitions for all four scenario classes (`period_claim_years`, a trigger that runs as the schema owner: the one SECURITY DEFINER function in ul, allowed by t15 because a trigger function cannot be called directly), and the default partitions refuse every row (`claim_default_empty`), so adding a year can no longer fail on rows already in a default partition | `ul.period_claim_years`, trigger `period_claim_years`, constraints `claim_default_empty` | t20 schema: every fiscal year with periods has its four partitions; the default partitions hold no row | Done 2026-12-24 (SolidiFi repo): t20 passes |
| 104 | Claims by id use an index, and the schema rounds half to even (Phase 0 of the 2026-12-24 architecture review (Pentatope's "Start Phase 0", 2026-12-24 00:43), P0.7, P0.12). Index `claim_by_id (tenant_id, claim_id)` serves retractions and every lookup by claim id (a scan of every partition before: 117 ms per line at 3.24M claims). The 19 plain `round()` calls in the schema use `ul.round_half_even`; `scripts/check-repo.sh` refuses a new one | index `claim_by_id`, `ul.round_half_even`, `scripts/check-repo.sh` | t20 schema: the index exists and the plan uses it; -2.5, -3.5, 2.5 round to -2, -4, 2 | Done 2026-12-24 (SolidiFi repo): t20 passes; check-repo ok |
| 105 | The agent guard fails closed and a pack changes only what it may (Phase 0 of the 2026-12-24 architecture review (Pentatope's "Start Phase 0", 2026-12-24 00:43), P0.13). `ul.agent_main_line_guard` judges the open commit, else the row's own commit, and refuses a change that belongs to none (an agent's row written with no commit open passed before). A pack's `link_type_updates` may move only a link type's operational settings, quoted as identifiers; a commit hashes the whole pack, not its first 100,000 characters; a promotion whose reconciliation lists differences rolls back and is marked failed | `ul.agent_main_line_guard`, `Loader._link_type_settable`, `Loader.apply`, `apply_promotion` | t20 schema: an agent's rate row with no commit open refused; a pack changing a link type's semantic refused | Done 2026-12-24 (SolidiFi repo): t20 passes. The promotion rollback is covered by reading only |
| 106 | Tenant isolation whoever builds the schema (Phase 0 of the 2026-12-24 architecture review (Pentatope's "Start Phase 0", 2026-12-24 00:43), P0.8). The build no longer depends on the event trigger (which needs a superuser): it sets a tenant no row has while it builds, so checks and keys added later validate under forced row security, and `30-roles.sql` puts row security and the tenant policy on every tenant table at the end. A non-superuser owner (as on RDS) builds it whole; `scripts/check_rls.sh` builds it both ways and refuses any tenant table without forced row security and a policy, in CI | `v2-draft.sql` section O, `30-roles.sql`, `scripts/check_rls.sh`, CI step | t20 (runs on the checked build) and `scripts/check_rls.sh`: all 89 tenant tables isolated in both builds (it found 29 without row security before) | Done 2026-12-24 (SolidiFi repo): check_rls passes in both builds |
| 107 | Two people editing the same cells take turns (Phase 1 of the 2026-12-24 architecture review (Pentatope's "Yes commit and move to next task", 2026-12-24 02:10), P1.2). Every write locks the cells it touches before it checks or writes them: a key per (tenant, scenario, entity, account), taken in sorted order with `pg_advisory_xact_lock`, in `ledger.submit` (and its retract pass), `ledger.submit_form` (before the read-at check), `ledger.spread_to_children` (the parent cell and, when it spreads over accounts or entities, each leaf) and `ledger.submit_cells`. Two spreads of one quarter no longer both apply; the second waits and spreads what the first left. The key is the account and entity, not the whole account, so editors of other entities never wait | `ul.lock_edit_keys`, `ul.edit_key`, `ul.edit_keys`, `ul.role_member`; the four write functions in `25-v3.sql` | t19 concurrency: two spreads of Q2 Rent on one cost centre at once, the second waits and the quarter ends at 200.00 (not 300.00); two text-cell saves queue; a planner on another entity is not blocked | Done 2026-12-24 (SolidiFi repo; pushed in b80e0c1, CI green 2026-12-24 12:01 UTC) |
| 108 | Refusals carry a code and details a screen can act on (Phase 1 of the 2026-12-24 architecture review (Pentatope's "Yes commit and move to next task", 2026-12-24 02:10), P1.3). SQLSTATE UL403 (not allowed: an agent may only propose; read-only or outside scope, with the line or cell in DETAIL; not cleared), UL409 (conflict: a form cell changed since it was read, DETAIL {cells, read_at, newest_tx}; a calculated grid whose inputs changed, decision 112), UL413 (too large, decision 114), UL422 (a request id reused with another body; a claim on a member of the wrong dimension, decision 109), UL423 (locked). The gateway maps them to HTTP 403, 409, 413, 422 and 423 | `raise ... using errcode` in the `ledger.*` write functions and `ul.claim_member_check` | t19: UL409 with its cells and read_at; UL422 for a reused request id; t14 and t20 check the codes their refusals carry | Done 2026-12-24 (SolidiFi repo; pushed in b80e0c1, CI green 2026-12-24 12:01 UTC) |
| 109 | A claim names members of the right dimensions (Phase 1 of the 2026-12-24 architecture review (Pentatope's "Yes commit and move to next task", 2026-12-24 02:10), P1.15). A statement trigger on claim checks every inserted row's entity, account, counterparty, flow, origin and custom slots against the dimension each column belongs to, in one pass, and refuses with UL422 and DETAIL {column, member}. A member id from another dimension, or one that does not exist, could be written before | `ul.claim_member_check`, trigger `claim_member_check` (after insert, for each statement) | t20 claim_members: an unknown entity, an account used as an entity and a negative account id are refused with UL422; a good claim still posts | Done 2026-12-24 (SolidiFi repo; pushed in b80e0c1, CI green 2026-12-24 12:01 UTC) |
| 110 | An identity token works only in the transaction it was made for (Phase 1 of the 2026-12-24 architecture review (Pentatope's "Yes commit and move to next task", 2026-12-24 02:10), P1.4). The gateway puts `pg_current_xact_id()` in the token's payload as "xid"; `ledger.assume` refuses a token whose xid is not the current transaction, after the nonce check, so a token from a rolled-back transaction cannot be replayed before it expires (the limit decision 86 left open). The HMAC is compared in constant time (a double HMAC with a random key), and a login binding counts only once accepted | `ul.assume_identity`, `ul.caller_login` | t14 gateway: a token of a rolled-back transaction is refused; a token made for another transaction is refused; identity still ends with the transaction | Done 2026-12-24 (SolidiFi repo; pushed in b80e0c1, CI green 2026-12-24 12:01 UTC) |
| 111 | A calculation as at a commit reads everything as at that commit (Phase 1 of the 2026-12-24 architecture review (Pentatope's "Yes commit and move to next task", 2026-12-24 02:10), P1.13). `Calc` fixes its commit once when it starts (the newest one if none is given) and reads claims, rules and contracts (`ul.calc_definitions`), scenario settings, model accounts and entity currencies as at it. It hashes the rules it actually ran (`ul.calc_rules_hash(app, tx)`), the cache key uses that hash, and `build_snapshot` refuses when the rules in force at the snapshot's commit are not the ones its rule set pins and writes `rules_run_sha256` in the manifest. `cache()` and `build_snapshot()` no longer commit the caller's transaction, and a run with unsaved cells, for some entities only, or by a reader who cannot see every dimension is not cached | `ul.calc_definitions`, `ul.calc_rules_hash`, `engine/ulp/rules.py` (`Calc`, `Catalog`, `cache`, `build_snapshot`), `Engine.entity_currency` | t18 certified_publication: after a rule change, a run as at the snapshot's commit has the manifest's rule hash and reproduces its rows byte for byte, while the live run moved; a run for some entities only is not cached | Done 2026-12-24 (SolidiFi repo; pushed in b80e0c1, CI green 2026-12-24 12:01 UTC) |
| 112 | A calculated grid never shows figures older than its inputs (Phase 1 of the 2026-12-24 architecture review (Pentatope's "Yes commit and move to next task", 2026-12-24 02:10), P1.14). A fresh `ledger.pivot` read of a calculated model serves the newest cached calculation under the rules in force only if no later commit changed what the engine read for it: the scenario's claims (or those of the scenario it takes actuals from), a link, a rule or contract, the scenario's settings, a model's accounts, an entity's currency or a price's unit. Otherwise it refuses with UL409 and the two commits, and the engine calculates again. This is a version comparison (it may say changed when no figure moved, never the reverse). A read pinned by cursor or cut still reads the calculation at its pin. `ul.cache_invalidate` only saves space now | `ul.calc_inputs_changed_after`, `ledger.pivot` | t18 grids: after a form save, a fresh read of the calculated grid is refused naming both commits; the cursor still reads its page; after the engine calculates again the read serves the new commit | Done 2026-12-24 (SolidiFi repo; pushed in b80e0c1, CI green 2026-12-24 12:01 UTC) |
| 113 | Consolidated reads are bounded (Phase 1 of the 2026-12-24 architecture review (Pentatope's "Yes commit and move to next task", 2026-12-24 02:10), P1.16). Every in-process DuckDB database is opened with a memory limit, a thread count and no spilling to disk, and a process-wide gate lets two consolidated reads run at once (re-entrant in a thread); others wait up to 120 s, then fail with a message. All four are settings (UL_DUCKDB_MEMORY, UL_DUCKDB_THREADS, UL_DUCKDB_READS, UL_DUCKDB_WAIT_S). Running engine calls off the gateway's event loop waits for the gateway (M1) | `engine/ulp/duck.py`; `Engine.group`, `Engine.consolidate`, `_tb_table`; `consolidation.evaluate` | t20 duckdb_bounds: the limits read back from DuckDB; twenty reads at once, never more than two inside, all twenty finish; a full gate gives up with the message | Done 2026-12-24 (SolidiFi repo; pushed in b80e0c1, CI green 2026-12-24 12:01 UTC) |
| 114 | Limits on one request (Phase 1 of the 2026-12-24 architecture review (Pentatope's "Yes commit and move to next task", 2026-12-24 02:10), P1.8). One save holds at most 5,000 lines or cells (`ledger.submit`, `ledger.submit_form`, `ledger.submit_cells`), refused with UL413 before anything is read or locked. `ledger.explain_cell` lists at most p_limit claims (default 1,000, at most 10,000), oldest first, and puts the rest on one "more detail" line with their sum and count, so the lines still add up to the cell. The 1 MB body limit belongs to the gateway (M1) | `ul.cells_cap`, `ul.check_cells_cap`, the three write functions, `ledger.explain_cell(..., p_limit)` | t15: a 5,001-line save is refused; an explanation with p_limit 2 shows the first two claims and one "more detail" line with the rest's sum and count, and adds up to the full explanation | Done 2026-12-24 (SolidiFi repo; pushed in b80e0c1, CI green 2026-12-24 12:01 UTC) |
| 115 | Schema changes come with a migration from day one (Phase 1 of the 2026-12-24 architecture review (Pentatope's "Yes commit and move to next task", 2026-12-24 02:10), P1.12). The baseline is a commit (e118165, Phase 0), named in `db/migrations/0001_baseline.sql`; its schema is built from that commit's own parts, so no copy of the schema is kept. Every later change to `db/parts` adds `NNNN_<what>.sql`; `scripts/check_migrations.sh` (in CI, `make check-migrations`) builds baseline + migrations and a fresh build, dumps both schema-only and fails on any difference. `db/tools/migration_draft.py` drafts functions, owners, grants, triggers and indexes exactly and lists table, column and policy changes to write by hand. Still to do before customer data (M5): an applied-migrations table and runner, and an upgrade test over seeded data | `db/migrations/`, `db/tools/migration_draft.py`, `scripts/check_migrations.sh`, CI step | t20 migrations runs `scripts/check_migrations.sh`: baseline + 0002 equals a fresh build; a function added to a part with no migration fails it | Done 2026-12-24 (SolidiFi repo; pushed in b80e0c1, CI green 2026-12-24 12:01 UTC) |
| 116 | Statistics after bulk loads, and structured engine logs (Phase 1 of the 2026-12-24 architecture review (Pentatope's "Yes commit and move to next task", 2026-12-24 02:10), P1.10). `ul.analyze_claims(class, years)` runs ANALYZE on the claim year tables a load wrote (the service owns no tables, so it is the second definer function in ul, and builds the table names itself); the ERP export loader calls it after it commits. Calculation, consolidation and loads write one JSON line each on the "ulp" logger: event, milliseconds, request id, counts, and on failure the error, SQLSTATE and first line; never amounts or member names. pg_stat_statements is server configuration and waits for hosting | `ul.analyze_claims`, `Session.analyze_claims`, `engine/ulp/log.py`, `engine/ulp/ai.py` | t20 statistics_and_logs: every actual year table analyzed and its last_analyze set, a bad class refused; a log line per operation as JSON with the request id, and a failure with SQLSTATE 22012; t15 allows exactly two definer functions in ul | Done 2026-12-24 (SolidiFi repo; pushed in b80e0c1, CI green 2026-12-24 12:01 UTC) |
| 117 | Amounts in different units never add in a grid (the v0.13 review comparison, Pentatope's "Build the five", 2026-12-24 14:56; fifth item = decision 109). The v0.13 review's test (USD plus EUR) found that `ledger.pivot` summed every entity's local currency into one row when the grid had no Entity: EUR 12,131 + GBP 11,220 + USD 12,169 came back as 35,520 with no unit, on both the trial-balance and the claims path. Now every row carries its unit: the row key gets `Unit` unless Unit is a column, so the same grid shows three rows; `Unit` may be a column or a filter on every path (tb_total, claims, calc_cache). Translation stays the consolidated read's job (decisions 13, 99, 100) | `ledger.pivot` (row key, column key, filters, `ul.unit` join on all three paths); migration 0003 | t21 units: three currencies give three rows on the TB path and on the claims path, each equal to the claims worked out in the test; Unit as a column gives one row with a cell per unit and no Unit key; a Unit filter returns that unit only; a grid with a custom dimension (claims path) adds up per unit. t19's scenario_x_period check had expected the whole group's EUR, GBP and USD added into one row (the defect itself); it and three row keys in t19 now carry the unit | Done 2026-12-24 (SolidiFi repo; pushed to claude/project-thread-s5v101 for review) |
| 118 | A structure change is an access change (the v0.13 review comparison, Pentatope's "Build the five", 2026-12-24 14:56; fifth item = decision 109). Tested on v3: a planner who controls OpsUS asked to move OpsUK under OpsUS; the preview ran as the platform service and showed OpsUK's balances, the approver approved, and after the next security rebuild the planner read OpsUK. Now: `ul.cs_access(cs, with)` gives who can read what at the change set's date without it and with it (the rule `derive_security` and `entity_scope_for` apply: a responsibility link grants its member and everything under it in every hierarchy of its dimension, read or write, less deny; every dimension, not only entities) and `ul.cs_access_gain(cs)` the difference. `ul.cs_approve` refuses (UL403) a change set that would let its requester or its approver read more. `Engine.preview(..., reader=)` runs as that person with the access they have before the change; when the change brings an entity they cannot read into what it consolidates, the consolidated parts (balances, eliminations, CTA, NCI, cash flow, statement lines) are withheld and only their count and the reason are shown; the other parts, the access change itself included, run under their row security. Someone whose access does not change may still approve a change that widens a third person's: that is a grant, decided by two other people | `ul.cs_access`, `ul.cs_access_gain`, `ul.cs_approve` (20-engine.sql); `Engine.preview(reader=)`, `Engine._preview(skip=)`; migration 0003 | t21 reorg: the gain (Planner, OpsUK) found; the service's preview has balances; the planner's preview withholds them and names no hidden figure but shows the access change; approval refused for the requester's gain with UL403, and the planner still reads only OpsUS; the same move asked by the admin is approved; an approver who would gain is refused | Done 2026-12-24 (SolidiFi repo; pushed to claude/project-thread-s5v101 for review) |
| 119 | Rules that read each other in the same month are declared as one loop and solved to the cent (the v0.13 review comparison, Pentatope's "Build the five", 2026-12-24 14:56; fifth item = decision 109). `rule ... model M loop <name> [solved]`: every rule of the loop names it and exactly one is marked solved (its account is the one iterated). The database's rule graph leaves out edges inside one declared loop only, so a cycle that passes through any other rule is still refused; `ul.go_live_checks` adds `rule_loop` (one solved rule, one model). The engine runs the loop as one step: for each month in time order and each cell, the solved account starts at 0, the other rules run in their same-month order (a read of an earlier month orders nothing), then the solved rule, until its value rounded to its unit comes back unchanged; a loop that runs away, or does not settle within 200 rounds, is refused with the cell named. Each value is rounded once where it is made, as everywhere | `ulp/rules.py` (Parser `loop`, `_check_rule`, `Calc._order`, `Calc._solve`, `Calc._drive`), `ul.rule_graph`, `ul.go_live_checks`; migration 0003 | t21 loops: the same four rules without the declaration refused as a cycle; declared, accepted and go-live clean; interest on average debt with a minimum cash draw over 24 months and 2 entities (EUR and USD), 29 of the 48 cells with a draw: every interest, draw, debt and cash cell equal to the algebra worked out in the test (largest gap 0); cash never below the minimum; debt adds up; a loop made to run away refused | Done 2026-12-24 (SolidiFi repo; pushed to claude/project-thread-s5v101 for review) |
| 120 | An account mapping has to reproduce the past (the v0.13 review comparison, Pentatope's "Build the five", 2026-12-24 14:56; fifth item = decision 109). The partition law (each account on one line) stops a mapping losing money but cannot tell that travel was put under marketing; the customer's reported statement lines for closed months can. `ai.prove_mapping(accounts, lines, mapping, learn, hold)`: on the learn months each line's gap is reported less mapped; an account is moved to a line when its history is exactly what that line lacks in every learn month (or two accounts together are), else the one move that shrinks the two lines' gaps most; an account whose history another account shares is never moved; then every line is checked on held-back months the repair never saw. Accounts with no activity, or with exactly another account's history, are listed as not provable for a person. `build_erp_hr_pack(history=)` runs it per company and month (two currencies never meet in a gap), moves what history moves and flags the rest | `ulp/ai.py` (`prove_mapping`, `build_erp_hr_pack(history=)`) | t21 proof: 200 synthetic runs (80 accounts, 14 lines, 6 wrong placements, two twin accounts and about 4 idle ones, 6 months to learn, 3 held back): 159 fully repaired and proved on the held-back months, 0 passed while still wrong, 41 left open for a person; t21 erp: two revenue accounts placed under IC_Revenue are moved back to Revenue and every line ties; with the right placement the builder moves nothing and every line ties | Done 2026-12-24 on synthetic data (SolidiFi repo; pushed to claude/project-thread-s5v101 for review). The database does not recompute the proof yet (section 12 item 81) |
| 121 | Detail a reader is not cleared for is totalled only as approved (section 12 item 78; Pentatope's "Snapshots only", 2026-12-24 23:58). Decision 64 kept hidden detail in a reader's totals, and decision 95 let any commit be read, so two reads one commit apart gave one person's pay by subtraction (tested on v3: 150,039.00 then 157,384.67). Now, for a caller not cleared for some detail, the part of a total they are not cleared for is read as at the newest approved snapshot of the scenario (a publication, plan version or close pack, approved at or before the read's commit, `ul.hidden_cut`); the part they are cleared for stays live. Before anything is approved the hidden part is not included, and the read says so: `ledger.pivot` returns `hidden_as_of` per scenario (null: nothing approved yet) and `ledger.grid` marks each hidden row with its approved commit; `ledger.hidden_as_of(scenario, cut)` answers for any reader. On the trial-balance route the hidden totals are today's totals less the hidden claims committed after the approved commit (plus those retracted after it), so it stays on the TB totals; the cost is a scan of the hidden claims since the last approval, for uncleared readers only. A reader cleared for everything is unchanged. A spread or allocation that reads the grid (`ledger.spread_to_children`, `ledger.allocate`) weighs by what its caller may read, hidden detail only as approved, so the lines it writes cannot reveal it either. Covers `ledger.grid`, `ledger.rolling`, `ledger.explain_cell` and the ledger routes of `ledger.pivot`; calculated grids, consolidated reads and a calculation run as a reader follow the same rule since decision 122 | `ul.hidden_cut`, `ledger.hidden_as_of`, `ledger.grid` (column `hidden_as_of`), `ledger.pivot` (TB and claims routes; column `hidden_as_of`) | t21 leak (t15 and t19 now expect it: before an approval an internal reader gets the part they are cleared for, and t19's approver is cleared for everything): an internal planner reads OpsUS June salaries (pay by position is personal) on the TB route, the claims route, the grid, the rolling month and the cell explanation, all equal. Before approval they read only the part they are cleared for (2,500.00 of 157,326.00) and a new position's pay (7,345.67) changes nothing at any commit; after a snapshot of Actual is approved they read the approved total, and a second position's pay (5,123.01) changes nothing for them while the cleared total moves by exactly 5,123.01; a travel claim they are cleared for shows at once | Done 2026-12-25 (SolidiFi repo; pushed in bf118dc, CI green 2026-12-25) |
| 122 | Calculated and consolidated figures are approved-only too (section 12 item 82; Pentatope's "Approved only", 2026-12-25 10:46). Decision 121 left three routes that still totalled hidden detail live: a calculated grid (served from a calculation that read everything), a calculation run as a person, and the consolidated reads. Now: a calculation takes a view, a clearance below restricted; with one, claims more sensitive than the view are read as at the newest approved snapshot of their scenario (ul.hidden_cut), the rest as at the run's commit. A run as a person (clearance set for the session) takes their clearance as its view; the platform service (clearance unset) reads everything. `rules.cache_views` caches the full calculation and one view per clearance an active principal holds, each keyed by view_clearance and hidden_tx; `ledger.pivot` serves each reader the calculation made for their clearance (a cleared reader the full one) and reports its approved commit in `hidden_as_of`. A calculation is cached whole per scenario, so a model with no cells in a reader's view (all its inputs hidden, nothing approved) reads as empty, not as not calculated. The consolidated reads and the drivers (`ul.tb_cells`, `ul.claim_tb`, `ul.claim_driver`) read one trial balance, `ul.tb_rows(scenario, view)`, which takes the hidden totals as at the approved commit for a person's read, and `ul.claim_by_slot` sums claims the same way. A read is a person's when `ul.as_person` is on: `ul.bind_login` sets it for every ledger login and an engine session given a clearance sets it (`ul.reader_view`); `ul.clearance` alone cannot tell, because the functions that raise it for one read put back 'internal' when it was unset. The effect Pentatope chose: an uncleared planner sees pay-driven plan figures only after an approval, while models that read nothing hidden stay live | `ul_cache.calc_cache` (view_clearance, hidden_tx; identity index), `Calc(view=)`, `rules.cache_views`, `ledger.pivot` (calc route), `ul.reader_view`, `ul.as_person` (`ul.bind_login`, `Session`), `ul.tb_rows`, `ul.tb_cells`, `ul.claim_tb`, `ul.claim_driver`, `ul.claim_by_slot` | t11: a controller's explanation (internal) equals the unscoped one except on accounts holding personal claims and the CTA, equity and NCI lines derived from them; t04: a planner's consolidation leaves out unapproved pay while Rent (no personal claims) is the same as the admin's, and their totals by cost centre hold no unapproved pay; t21 leak_calc: one more head at a position (personal) in Plan, calculated and cached for every clearance before and after it: the planner's Opex pay grid and their own calculation do not move (both 0 before any approval), while the full Opex salaries move from 36,204,156 to 36,722,824; consolidated reads as the planner (`ul.tb_cells`, `ul.claim_tb`) of OpsUS June salaries do not move when 7,345.67 of one position's pay is posted, while the service's move by exactly that; after Plan and Actual are approved the planner reads the approved figures (hidden_as_of = the snapshot's commit), and another head moves nothing for them. t18 grids: the full, internal and personal views are cached; the approver (personal) reads every cell exactly; the planner reads their view, with no position pay before an approval; t18 rule language: a calculation run as the planner equals the service's internal view | Done 2026-12-25 (SolidiFi repo; pushed in e70171d, CI green 2026-12-25); built per decision 162 once the resident calculation exists (planned) |
| 123 | Workforce group pay is approved-only too (section 12 item 82; Pentatope's "Close the workforce leak", 2026-12-25 13:25). `ul.workforce` gave a person a group's pay live once the group had at least k positions; k stops reading one position's pay but not the difference between two reads (one person's new pay, or one position moved to another group, showed as the change in a group's total). Now, for a person's read (`ul.reader_view`), the claims more sensitive than them are read as at the newest approved snapshot, and, when they may not see a position's pay, so is the grouping: the links the path walks are read as at that commit (`ul.path_map(..., p_tx)`). Before anything is approved such a reader gets no groups. A reader cleared for positions reads the grouping live. The k rule still applies on top. Retracted claims are now left out of the group totals for every reader (they were counted before) | `ul.workforce` | t21 leak_workforce (pay by position at OpsUS, groups by cost-centre function): before an approval the planner gets no groups while the service's Cost_of_Sales group moves by exactly one person's 7,345.67; after Actual is approved the planner reads the approved group pay, and another person's 5,123.01 moves nothing for them; a position moved to a cost centre in another function after the approval moves 29,946.68 from Cost_of_Sales to Research_Development for the service and nothing for the planner. t04: the k rule on the service's figures; the planner gets no groups before an approval | Done 2026-12-25 (SolidiFi repo; pushed in 8aa2cbd, CI green 2026-12-25) |
| 124 | The rule language has logic and maths (phase G0.1 of the grid, design mode and formula plan; Pentatope's "Start G0", 2026-12-24). `if c then a else b`, `and`, `or`, `not`, `= <> < <= > >=`, `x is [not] missing`, the literal `missing`, `ifmissing(x, y)`, `divide(a, b)` (missing when b is 0, on purpose, so not a finding), `abs`, `sign`, `floor`, `ceiling`, `roundup`, `rounddown` (each with optional places), `mod`, `power(x, whole number)`, `sqrt`, `exp`, `ln` (ratios only). A condition is true, false or missing: a comparison with a missing side is missing, an `if` on a missing condition is missing, `and` and `or` follow three-valued logic. Both branches of an `if` have one type, or the rule is refused with line and column. `sqrt`, `exp` and `ln` are worked in decimal at 40 digits and kept as exact fractions, so no float enters a calculation; a calculated cell is still rounded half-even once, where it is made. Division by zero and a value outside a function's domain are findings, not errors | `engine/ulp/rules.py` (parser `expr`, `_check_rule`, `Calc.ev`, `Calc._call`) | t22 (nine rules a planner would write over two entities, four cost centres each and 24 months, compiled, activated and calculated on read; every cell is worked out independently in the test): `g_adj` (if, comparison, ifmissing); refusals for mixed branch types, a non-condition, a true-or-false target and `sqrt` of money | Done 2026-12-25 (SolidiFi repo; pushed to claude/project-thread-s5v101, Pentatope's yes) |
| 125 | The rule language reads time the way planners write it (phase G0.2). Period qualifiers `prior(n)`, `next(n)`, `ytd`, `qtd`, `htd`, `ttm`, `opening`, `first`, `last`, `year(n)`, `range(a, b)`; functions `cumulate`, `decumulate`, `movingsum(x, n)`, `movingavg(x, n)`, `days()`, `days_in_year()`, `period_index()`, `is_actual()`. Quarters come from the calendar's own quarter periods, so 4-4-5 and 13-period years work; a read outside the calendar is missing, never zero. A rule may not read its own later periods (`next`, `range` past today, `last`) unless the loop is declared (decision 119). A balance account (time balance first, last, average) is never added over periods: `ytd`, `qtd`, `htd`, `ttm`, `range`, `cumulate` and `movingsum` of one are refused at compile | `engine/ulp/rules.py` (`_ref_periods`, `_time_window`, `_cal`, checker code `time_balance`) | t22 (nine rules a planner would write over two entities, four cost centres each and 24 months, compiled, activated and calculated on read; every cell is worked out independently in the test): `g_ttm`, `g_ma`, `g_yoy` (year(-1) through divide); refusals for reading its own next period and a balance summed year to date | Done 2026-12-25 (SolidiFi repo; pushed to claude/project-thread-s5v101, Pentatope's yes) |
| 126 | The rule language looks up and totals over a dimension (phase G0.3). `Dim = via link_type` reads the member a link of that type points to from the cell being calculated (a lookup that finds two is missing and a finding, not a guess); a member-typed attribute is a link in this design (`10-link-model-delta.sql`), so `attr()` is refused with a pointer to `via`. `sum`, `avg`, `wavg`, `count`, `min`, `max` take `over Dim` (the dimension dropped) or `over Dim to link_type` (each member's parent), and land on the cell they total. The checker refuses a link type that does not point into the dimension named. Under decision 122 a view reads hidden inputs as approved, so a group total and a share of it follow the reader's clearance with no extra code | `engine/ulp/rules.py` (`_key_for`, `_agg`, `_agg_key`, `_drive`) | t22 (nine rules a planner would write over two entities, four cost centres each and 24 months, compiled, activated and calculated on read; every cell is worked out independently in the test): `g_group` (sum over CostCentre to cc_rollup at each group), `g_sharegrp` (a share of the group read back through `via cc_rollup`), `g_buddy` (a mapping link inside CostCentre); refusals for a missing `over`, a wrong-direction link and `attr()` | Done 2026-12-25 (SolidiFi repo; pushed to claude/project-thread-s5v101, Pentatope's yes) |
| 127 | The rule language allocates and has the planning finance functions (phase G0.4). `allocate(total, driver, over Dim [to link_type])` reads the total at the parent cell and splits it over the members with a non-zero driver, in the target account's minor units, by largest remainder (ties by member code), so the parts always add to the total; the parts land where the driver is, so the total drives nothing. `pmt`, `ipmt`, `ppmt`, `fv`, `pv` (rate per period, whole number of periods, the spreadsheet's sign: money paid out is negative), `npv(rate, x, n)` and `irr(x, n)` over this period and the next n minus 1, all in exact fractions (`irr` by bisection to 1e-12). A rate must be a ratio and a count a plain number, or the rule is refused | `engine/ulp/rules.py` (`_allocate`, `_fin`, `_irr`, `split_exact` from `engine/ulp/engine.py`) | t22 (nine rules a planner would write over two entities, four cost centres each and 24 months, compiled, activated and calculated on read; every cell is worked out independently in the test): `g_alloc` (every part equal to the test's own largest-remainder split, and the parts add to the pool in every entity and month), `g_pmt`; a refusal for a money rate | Done 2026-12-25 (SolidiFi repo; pushed to claude/project-thread-s5v101, Pentatope's yes) |
| 128 | A certified plan version can also be exported as one Parquet file (Pentatope's yes to install pyarrow, 2026-12-25; section 12 item 61). The export definition's format picks the file: `plan_version_csv` (decision 81) or the new `plan_version_parquet`. The Parquet file holds the same canonical rows in the same order as typed columns (model, account, entity, dims, period, unit as text; amount an exact int64 in minor units, never a float; an amount that does not fit is refused), zstd, with the snapshot id and its logical content hash in the file's metadata. The export run's content_hash is over the logical rows, so a CSV and a Parquet export of one snapshot carry the same hash; its writer records the pyarrow version, and the database's existing rule (same writer, same bytes) holds a rebuild to identical bytes. pyarrow is the engine's optional `parquet` extra: CI installs it (`make deps-parquet`, Pentatope's yes 2026-12-25) and fails the check if it is missing; elsewhere the check is skipped and says so | `ulp/rules.parquet_body`, `parquet_rows`, `export_snapshot` (format from the definition); default export `plan_version_parquet` | t18 G parquet (local, pyarrow 27.0.0): 3,582 rows read back equal the snapshot's rows; same content hash as the CSV export and the manifest; DuckDB's totals of the file equal the control totals; amount is BIGINT; a rebuild is byte-identical and recorded with its writer; 8,506 bytes against 280,388 for the CSV; runs in CI | Done 2026-12-25 (SolidiFi repo; pushed in e723a82; the Parquet check runs in CI) |
| 129 | A change recalculates only what reads it (phase G0.5, first part). `Calc.recalc(changes)` sets or removes input cells in a finished run and reruns, in the run's order, only the steps (rules, contracts, declared loops) that read an account a change or an earlier rerun step wrote, plus any other step writing the same account. Each rerun step starts from its targets as they were before the run (claims and actuals kept; what a rule, override or contract made cleared), so the result equals the full calculation's, cell for cell, findings included; the rest is not run. A calculated account cannot be changed, nor a closed period. Goal seeking (decision 78) now changes an input driver in place and recalculates only what reads it, in place of a full run per trial. Not yet in this decision: the set-based evaluator over whole columns and the 10-million-cell measure (both still G0.5), and recalculating only the changed cells inside a rerun step | `engine/ulp/rules.py` (`Calc.recalc`, `Calc._step`, `goal_seek`) | t22 recalc: a rate change reruns only the payment rule, a driver change only the allocation, a flag only the logic rule, a spend change its eight readers and none of the ten default-pack steps; forty changes at once equal a full calculation with the same changes, every cell; remove then restore and change then undo return every value; a change to a calculated account is refused. t18 goal seeking passes through it | Done 2026-12-25 (SolidiFi repo; pushed to claude/project-thread-s5v101 on Pentatope's yes); extended from whole rules to cells by decision 159 (planned) |
| 130 | A linear rule is worked a column at a time (phase G0.5, second part). A rule made only of +, -, *, negation, numbers and division by a number, over references with no qualifier but a period shift, is worked one period at a time over every cell it drives at once: exact integers over one shared denominator per column (numpy int64), missing kept as a mask with the language's own meaning (added: skipped; multiplied: missing), and each result rounded half-even to its cell's unit in integer arithmetic. A column that could pass 2**62 sends the whole rule back to the cell-by-cell path; overrides and closed periods are kept as before. Measured without a database on one rule over 12 months: 1,018,333 cells in 6.9 s against 13.2 s cell by cell (1.9 times), the same cells; 10,183,529 cells in 104 s on the column path (8.4 GB, with the test suites running on the same 4 cores), so a 10-million-cell model is minutes, not seconds, today. The gain stops at about 2 because cells are still kept one Python value at a time; keeping a run's cells as columns (the next part of G0.5) is what makes it large | `engine/ulp/rules.py` (`_linear`, `Calc._rule_columns`, `Calc.SET_BASED`) | t22 set_based: the same run both ways gives the same cells, sources and findings (three default-pack rules take the column path); all functional suites pass with it on | Done 2026-12-25 (SolidiFi repo; pushed to claude/project-thread-s5v101 on Pentatope's yes); becomes the one kernel of decision 157, cells kept as columns (planned) |
| 131 | The gateway (milestone M1.4; Pentatope's "Approve the tools" and "Gateway first", 2026-12-25; ADR 0008). FastAPI over the ledger API only: read a grid page (`ledger.pivot`), the valid members of a cell, submit a form (`ledger.submit_form`, the client's request id, so a retry gets the same commit), explain a cell, and the change feed. Every request is one transaction as the gateway's own login: it signs a token for the person signed in that names the transaction (decision 110), calls `ledger.assume` once (86), runs one call and commits; it never reads `ul.*` and computes no number. A refusal keeps the database's message, its code and the line or cell it names (409 for a conflict); no float leaves it (a numeric becomes an integer or its exact text). A development sign-in picks one of the pack's people and is off unless configured; secrets come from the environment only. The contract is `api/openapi.json` | `api/solidifi_api/app.py`, `api/openapi.json`, `api/dev_server.py` | t23 gateway: no session refused, sign-in, grid page in the planner's scope, valid members, submit and its retry (same commit), a stale submit refused naming cell 2, a non-writable account refused naming cell 1, invalid input refused, explain, the change feed, the saved value read back, no float, a forged session and a wrong gateway secret refused, sign-in off by default, the OpenAPI file equal to the app's | Done 2026-12-25 (SolidiFi repo; pushed to claude/project-thread-s5v101 on Pentatope's yes) |
| 132 | The Opex form on the gateway in the browser (milestone M1.5, first part; ADR 0007 and 0008). `web/app/` (React, Vite, TypeScript) reads the form through the generated client, shows missing as blank and 0 as 0, lets a person type only in cells the page marks editable, keeps a dirty buffer and sends "Submit N changes" with the commit it read at; each line carries the difference from what was read, since a form line is an input claim that adds to the cell. A refusal keeps the edits, marks the cell the database names and shows its message as written, then re-reads. Typed text becomes minor units exactly (no float; more places than the unit has is refused, not rounded). Open: the page does not carry each unit's scale yet (the app uses ISO 4217 minor units), keyboard parity with Excel, received rows (M1.6), budgets (M1.7) | `web/app/src/App.tsx`, `web/app/src/grid.ts`, `web/app/scripts/gen_client.mjs`, `web/app/tests/` | t23 (the gateway calls the screen makes); `web/app/tests/grid_unit.ts` (11 checks: blank, 0, places, exact parse, the difference sent); `web/app/tests/grid.spec.ts` in CI (Playwright: edit, submit, reload, persisted), a warning until its first green run because this workspace cannot download a browser | Done 2026-12-25 (SolidiFi repo; pushed to claude/project-thread-s5v101 on Pentatope's yes) |
| 133 | Rollups by account (phase G0.6; Pentatope's "Roll up first and then finish the grid", 2026-12-26 09:52). A grid cell that stands for many ledger cells folds them account by account: the parts of one ledger cell (flows, origins, books, periods) add; then each dimension the account folds differently (`agg_override`, a pack's `agg_by`), one at a time in dimension order; then the rest by the account's own way: `sum`; `avg`, `min`, `max` of the cells that have a value (an average rounded half-even to the unit; a missing cell is left out, never read as 0); `none`: the value when one cell is under it, otherwise missing; `recalculate`: the account's rule worked again from the folded values of what it reads in the same grid cell, so a margin percent is total margin over total revenue at cost centre, cost centre group, entity and group level, never a sum of percents. A rule's `rollup` clause (`rollup recalculate`, `avg`, `min`, `max`, `none`, `sum`) wins over the member's `agg_op`; the compiler refuses `recalculate` on a rule that reads another cell or period or uses a time, lookup, aggregation or finance function, because the database works it (`ul.rollup_evaluable` says the same as `_not_recalculable`). Every route of `ledger.pivot`: trial-balance totals keep summing and an account that folds another way is read from its claims; a calculated grid reads the model's inputs a recalculated account needs from the ledger at the calculation's commit and shows none of them; accounts a grid's filter does not name are read only to work the rule. A ratio over amounts in more than one currency under one cell is missing until it is read translated; a fold other than sum over detail the caller may not see is missing and marked hidden; a cell whose fold is missing reads as missing, not 0 (decision 101 unchanged). Not yet: `first` and `last` (refused by the compiler and the loader until hierarchy rows give members an order, G1); time is folded by decision 134; a recalculated account with no cell of its own under a grid cell is not shown there; the cell state does not yet name the rollup used | `ul.rollup_ops`, `ul.rollup_num`, `ul.rollup_cond`, `ul.rollup_evaluable`, `ul.rollup_refs`, `ul.unit_value`, `ul.unit_amount`, `ledger.pivot` (`db/parts/25-v3.sql`, migration 0007); `ulp/rules.py` (`rollup` clause, `ROLLUPS`, `_not_recalculable`); `ulp/pack.py` (`agg`, `agg_by`) | t24 (20 checks: avg, min, max, none and an agg_override fold on the totals and the claims route alike, equal to values worked in the test; cost centre cells equal their inputs; a two-entity total; margin, a capped margin and the gap between them recalculated at cost centre, cost centre group and entity level and equal to the engine at the cost centre; two currencies make no ratio; Account in columns; compiler and loader refusals) | Done 2026-12-26 (SolidiFi repo; pushed 2026-12-26 on Pentatope's "Push, fix months next", CI green) |
| 134 | Totals across months follow each account's time balance (Pentatope's "Push, fix months next", 2026-12-26 10:42). When a grid cell holds more than one month (a grid without Period folds its whole range; `period_grain` `quarter`, `half` or `year` shows one column per quarter, half or year of the range), each ledger cell's months fold first by `account_class.time_balance`: `flow` adds; `first` and `last` take the bucket's first or last month, passing over a missing month only when `time_skip` says missing and a zero only when it says zeros (otherwise that month's missing is the answer); `average` and `average_days` average the months that have a value, by month or by day, rounded half-even to the unit (a missing month is left out, never read as 0); `none` is the value only when the bucket is one month. Then decision 133's folds over the other dimensions, so a quarter's cash is the cash at the end of its last month summed over cost centres, not three months added, and a quarter's margin percent is the quarter's margin over its revenue. On the trial-balance route a balance or an average whose months fold is read from its claims, because an entity total has no months of its own per cost centre. A form refuses `period_grain` (it shows the months it writes). Not yet: half-year periods exist only where the calendar defines them; a bucket cut by the grid's range (to P02 in Q1) folds the months it holds | `ul.time_fold`, `ledger.pivot` (`db/parts/25-v3.sql`, migration 0008) | t24 (quarter columns on the totals and the claims route alike and a range without Period, each equal to values worked in the test for last, first, average, average by day, a flow and a ratio with no rollup; cash at a quarter is not three months added; margin percent per quarter is total over total; a form refuses quarters; the four time_skip cases and none) | Done 2026-12-26 (SolidiFi repo; pushed 2026-12-27 on Pentatope's "Push it") |
| 135 | A fact has five essentials and nothing else is required by the platform (the data foundation, Pentatope 2026-12-26 10:52 to 11:05: SolidiFi is a canvas on which any organisation builds its own planning, reporting and consolidation, so keep the basics simple, "adaptive and flexible"). Measure (what is counted; an account is a measure with a finance type), value (an exact integer in the unit's minor units), unit (currency is one kind; defaults from the measure), time (a period, or a from-date open to the future for a constant) and basis (decision 138). Everything else is a qualifier, any number of them: entity, account type, counterparty, product, cluster. Owner is a qualifier, not essential: reference data, assumptions and benchmarks have no internal owner | section 2 "The fact and its basis"; today `claim.account_id`, `amount`, `unit_id`, `period_id`, `scenario_id`; `entity_id`, `flow_id`, `origin_id` required columns | none yet | Partial: value, unit, period and basis are on every claim; entity, flow and origin are required for every claim, so a fact with no owner cannot be stored; no default unit; constants are not claims. Gap table in section 2; planned work section 12 item 83 |
| 136 | The platform stamps every fact: who, from where, recorded at. Never typed. The recorded time gives "as known on date X" (Pentatope, 2026-12-26 11:05) | `commit_log` (actor from the database login, kind, at), `claim.tx`, `load_batch_id` and `source_row`, `journal_id`, `proposal_id`, staging lineage (decision 79), `ul.claims_at(tx)` | t14 (decision 59: a claim gone after its retraction and back as at the commit before), t19 grid_contract (decision 95: a read as at a commit) | Done (already in v3 through decisions 53, 55, 59, 79 and 95) |
| 137 | Profiles declare what a measure's facts need (Pentatope, 2026-12-26 11:05 and 11:38, basis decision 6). A profile (finance, workforce, reference data, operations) names the qualifiers its measures require and the bases they may take: finance requires entity (and counterparty on intercompany accounts); reference data requires nothing beyond the five essentials; workforce requires position; a market price or HR headcount may be Observed only. Profiles are pack data, extended, never edited | section 2 "The fact and its basis"; today the claim's columns and `account_class`; decision 61 limits how actuals arrive | none yet | Not yet: requirements are the claim table's columns, the same for every measure; no allowed-basis list per measure. Three states per qualifier and the customer's tightening are decision 188. Section 12 items 83 and 90 |
| 138 | Basis is one attribute, a member of one tree with two platform-fixed roots, Observed and Projected (Pentatope's "All as suggested", 2026-12-26 11:38, basis decision 1). Customers name and nest everything beneath (Projected, Budget, 2027, v1 to v3); the platform knows the kind from the root. There is no "Actual v2": a restatement is a new observed claim, and actuals as known on a date come from the stamp (decision 136) | section 2 "The fact and its basis"; today `scenario` (classes actual, plan, forecast, whatif; flat; the class is the claim partition key) | none yet | Partial: one basis per claim and restatement by a new claim already hold; four flat classes instead of a tree with two roots. Section 12 item 83 |
| 139 | Accruals, reserves and other booked estimates are Observed with an estimate qualifier; there is no third root (basis decision 2, "All as suggested", 2026-12-26 11:38) | section 2 "The fact and its basis" | none yet | Not yet: claim kinds have no estimate marker; added with the qualifiers as the estimate role (decision 191). Section 12 items 83 and 90 |
| 140 | A new version starts as a full copy of its source (Pentatope's "Copy", 2026-12-26 11:13), and the source may be any basis, actuals included, with an optional rule such as actual +5% (basis decision 4, 11:38). The copy is stamped with its source basis and commit, so every copied number traces back | section 2 "The fact and its basis"; planned `ledger.copy_basis(source, target, as_of, rule)` | none yet | Not yet: v3 has no copy; decision 77 seeds only the month entering a rolling forecast; workspaces stay the draft and proposal layer over a base commit. Section 12 item 84 |
| 141 | An approved version is frozen; any change means copying it to a new version (basis decision 3, 2026-12-26 11:38) | snapshot and publication (decisions 1, 81); planned: a claim into an approved leaf refused | t18 certified_publication (the approved snapshot reproduces byte for byte) | Partial: the approved numbers are frozen as a snapshot, but the scenario still takes claims, and a rolling forecast rolls in place under many labels (decision 77). Section 12 item 84 says what changes in 77 and 121 to 123; decision 170 freezes the leaf at final approval (planned) |
| 142 | Blends (actual to the closed month and forecast after, a latest estimate) are customer definitions, stored as definitions only and calculated on read, never stored as facts (basis decision 5, 2026-12-26 11:38) | today `scenario_setting.inherits_from_scenario_id` and `actuals_through_period_id` (a scenario reads actuals before its start) | t18 D (decision 77: the closed month equals the actual movements cell by cell) | Partial: one built-in blend is calculated on read; a named blend of any bases is not built. Section 12 item 84 |
| 143 | Versions may differ in grain; a variance compares them at the grain they share (basis decision 7, 2026-12-26 11:38) | today `scenario_setting.leaf_grain` and `annual_after_period_id`, plan grain (decision 44), rollups (decision 133) | t13 plan_grain (decision 44) | Partial: grain may differ per scenario; a variance read that finds the shared grain of two bases itself is not built. Section 12 item 84 |
| 144 | Working versions untouched for a set time (12 months by default, a per-customer setting) are archived; approved versions are never deleted (basis decision 8, 2026-12-26 11:38) | claim partitions by fiscal year detach without deleting a row (v2 draft) | none yet | Not yet: no setting and no archive job. Section 12 item 84 |
| 145 | A variance is compare minus base, and favourable or unfavourable comes from the measure type, between any two bases (basis decision 9, 2026-12-26 11:38) | `ledger.variance`, `ledger.account_variance` (decision 60) | t14 (decision 60: revenue up 10 favourable 10, salaries up 10 favourable -10, cash refused without a direction) | Done (already in v3 through decision 60); reading the two bases in one scan is decision 146 |
| 146 | Variance and totals stay fast because the tree is only for naming (Pentatope, 2026-12-26 11:11). Every fact stores its basis as one small integer, the leaf id; a variance between any two bases is one columnar scan with both sides summed in the same pass; facts are partitioned by model, basis and period, so comparing two versions reads only their partitions; an approved version's totals are computed once, at approval; a working version is cached and only changed cells are recomputed | today `claim.scenario_id`, partitions by scenario class and fiscal year, DuckDB read path (decision 85), snapshots (decision 81), recalculation of only what reads a change (decision 129), cache cleared by operator diff (decision 5) | t07 operator_diff (decision 5), t22 (decision 129) | Partial: the integer basis, the columnar read, approved snapshots and partial recalculation exist; partitions are by class and year, not model and basis; a two-basis variance is not one call; tested only near 47M claims. Section 12 item 83 |
| 147 | One grid for any application (Pentatope's "1 and 2", 2026-12-26 16:59: build the configurable grid, server first; "Don't get stuck on 47m facts", 13:00). `ledger.grid_view(grid, view)` reads any grid definition and returns one page: a context (each `{dim, select, set}`: the member the whole grid reads at; a parent means its leaves), rows and columns written as dimension codes or `{dim, set, expand, hierarchy}` entries, member sets (a code, a list, `member(X)`, `children(X)`, `descendants(X)`, `idescendants(X)`, `leaves(X)`), hierarchy rows that open and close (`expand`: collapsed, all or a number of levels; the view's `expanded` names the members shown open), and a pivot at run time (the view moves the grid's own dimensions between rows, columns and context; any other is refused). Members are ordered by the hierarchy link's `sort`, then code, and the tree is read as it stood at the read's commit. Every number still comes from `ledger.pivot`, the one read (it now takes rows and columns from the read and object axis entries): the leaves are read with their dimension on the axis, and each visible parent is read with that dimension folded over its leaves, so each account folds by its own rollup (decision 133) and time by decision 134 once it lands, all pinned to one commit (decision 95). Accounts are the exception: a parent account is the sum of its leaf accounts by the hierarchy's weights, per unit, and is missing when a leaf under it does not simply add. A parent's cell is a total, never typed into (`not_at_write_grain`; spread it instead). The page carries the row and column headers with each member's depth, children and open state, the values as text in minor units (null is missing, never 0, decision 92), a state per cell (decision 97) and each unit's scale; the screen computes nothing | `ul.grid_dims`, `ul.grid_tree`, `ledger.grid_view`, `ledger.pivot` (`rows`, `columns` in the read; object axis entries), migration 0009; gateway `POST /v1/grids/{grid}/view` | t25 (the cost centre group equal to the sum of its cost centres' claims, open or closed; each cost centre equal to its claims; the parent account equal to its leaf accounts' claims; children in link order; cost centres on columns at run time; a foreign dimension and a dimension on both axes refused; a parent entity in the context reads its leaves; another entity reads its own; a member not in the dimension and a scenario not in the grid refused; a plain definition reads as before; text amounts and unit scales; one commit; an editable leaf, a total that is not typed into, a parent account; the planner's totals hold only what the planner sees; the Anthropic-style company's GPU hours by model family and cluster equal to their claims, opened and pivoted, with no platform code); t23 (the view through the gateway, no float) | Done 2026-12-26 (SolidiFi repo, pushed; CI 52019532365 green with the browser test) |
| 148 | What a screen needs to build a grid for any application comes from the application itself (decision 147's companion). `ledger.grid_model()`: the application's dimensions (role, sensitivity, hierarchy link types; a dimension above the caller's clearance left out), scenarios, periods, units with their scale and kind, and the grids (definition kind grid) with title, source, model and whether each is a form. `ledger.members(dimension, parent, search, hierarchy)`: a parent's children, the top of the hierarchy, or a search by code, each with its parent, whether it has children and its place; a dimension above the caller's clearance is refused. The screen's grid list, context pickers and layout come from these, so a new application needs no screen code | `ledger.grid_model`, `ledger.members`; gateway `GET /v1/model`, `GET /v1/members` | t25 (the model lists the grids, the cost centre hierarchy and the unit scales; children in link order; the top of the hierarchy; a search); t23 (both through the gateway) | Done 2026-12-26 (SolidiFi repo, pushed; CI 52019532365 green with the browser test) |
| 149 | A grid is saved by the values a person typed, never by differences (decision 132 sent the difference from what the screen read, so the browser did arithmetic on amounts). `ledger.submit_grid(request, grid, cells, read_at, context)`: each cell names its row and column keys and the new value as text of a whole number in minor units, or null for empty; the database reads what the cell held at read_at, books the change through `ledger.submit_form` (every check of a form: writable account, scenario, scope, locks, combinations, the read_at conflict of decision 96, retry by request id) and books nothing for a cell already holding the value (all unchanged is refused: nothing changed). A refusal names the cell of this request, not the line of the booking. A value at a total is refused (spread it: `POST /v1/grids/{grid}/spread` calls `ledger.spread_to_children`, decision 90). Empty clears the cell: its input is retracted, so it reads missing again (decision 154) | `ledger.submit_grid`; gateway `POST /v1/grids/{grid}/cells`, `POST /v1/grids/{grid}/spread`; `web/app/src/grid.ts` (`cellsToSend`) | t25 (the cell reads the value typed and its claims sum to it; the group moves with it; nothing changed refused; a stale cell named by its place in the request; a total, a decimal and an account the form does not write refused; an earlier commit still reads as it was); t23 (save by value, the stale cell as line 2 with 409, a spread from the cost centre group lands on its total exactly, a non-whole total refused); `web/app/tests/grid_unit.ts` (the value typed is what is sent) | Done 2026-12-26 (SolidiFi repo, pushed; CI 52019532365 green with the browser test) |
| 150 | Qualifiers have no fixed cap (Pentatope's "Go with all four", 2026-12-26 19:29, section 12 item 85): a canvas for any organisation cannot promise a number of dimensions, so a new fixed number of slots is out. The first agreed shape, a grain dictionary (one id per distinct combination of qualifiers on each fact) gated by a speed test at about 47M facts with a sorted list as fallback, failed: at 47,040,000 facts in PostgreSQL 16 the grain dictionary was 1.9 times slower than today on a grid page and 5.8 times on the close-month trial balance, the sorted list 71 times on the close month, both past the 1.5-times gate; adding 20 nullable slots took 2.9 ms, rewrote no row and kept today's speed. Chosen (Pentatope's "Add slots on demand", 20:06): qualifiers stay claim columns, a slot per qualifier per application; when an application needs one more than the table has, the platform adds a nullable column (catalogue only). Customers, the designer, rules, grids and the API name qualifiers by code, never by slot, so storage can change later without anyone noticing | section 2 "The model designer" (Qualifiers); planned: `ul.add_slot`, slot lists read from `ul.dim` wherever d1 to d10 are named by hand today; `benchmarks/grain/` (gen.sql, queries*.sql, README, results) | `benchmarks/grain/results*.txt` (the same checksums in the three shapes on every read); planned: an application with 12 qualifiers books, reads, consolidates and totals on slots d11 and d12, and old facts read them as missing | Not yet: chosen and designed, not built. Section 12 item 87 |
| 151 | Each model is one versioned definition of kind `model`, the authoring form for its measures (profile, class, type and unit, role, shape, time, rollup, direction, entry, format, notes, inline rule or received contract), materialised at apply by the loader into the tables the engine reads today (`model`, `member`, `account_class`, `agg_override`, `model_account`, `model_dimension`, rule and contract definitions, `member_attr`); packs write models in the same form. It is changed by small operations through `ledger.model_op`, each carrying the hash of the draft it read; a stale one is refused (Pentatope's "Go with all four", 2026-12-26 19:29) Changed by decision 196 (2026-12-28): the catalogue tables are the only record; the model document is produced from them and read back as change items, never stored as a second record. | section 2 "The model designer"; planned: `definition.kind` `model`, `ledger.model_get`, `ledger.model_op`, `Loader.apply_model`, gateway `/models`, `/builds` | none yet (planned: the default's five models rebuilt only through `ledger.model_op` give the same catalogue and t18 passes unchanged) | Not yet. Section 12 item 87 |
| 152 | The default's models and the company packs are templates: a customer can hide a default model or measure in an application, never delete it, so the default stays one known thing and its later versions still apply (Pentatope's "Go with all four", 2026-12-26 19:29; changes "extended, never edited" of section 5 only by adding a hide) | section 2 "The model designer"; section 5 | none yet | Not yet |
| 153 | A model change is a change set of kind `model` (the draft model, its rules, grids and new members, applied at one commit; the author and any agent cannot approve; approval signs the preview) previewed on live data with no copy: the change set is applied inside a transaction, compiled, checked and read through `Calc`, then rolled back. Development, test and production environments (decision 80) stay, and an everyday change does not need them (Pentatope's "Go with all four", 2026-12-26 19:29) Since decision 198 (2026-12-28) the model change set is the one change pipeline: `change_item` on `change_set`, with kind only a label. | section 2 "The model designer"; planned: `change_set.kind` `model`, the preview call; `ul.cs_submit`, `cs_approve`, `cs_apply` reused | none yet (planned: a stale operation, an author approving and an agent approving each refused; a preview writes nothing) | Not yet. Section 12 item 87 |
| 154 | Empty means empty, never 0 (Pentatope's "Fix the three gaps", 2026-12-27 01:50; replaces decision 149's "empty books 0"). A cell saved as null in `ledger.submit_grid` is cleared: the live input of the form's model at the cell (kind input, spread, driver or override, no journal; every claim whose keys match what the cell names, at full clearance) is retracted through `ledger.submit`'s retract, so the cell reads missing again (decision 92) and its totals lose it. A cell that also holds numbers not typed into this form (a load, a journal, a rule, another model's input) is refused (type 0 to offset them instead), as is one holding detail the caller is not cleared for. The read conflict of decision 96 covers cleared cells as typed ones (`ul.cells_changed_after`, now shared with `ledger.submit_form`). A save that types and clears writes two commits in one transaction (the input, then the retraction under a request id derived from the save's) and returns the later; a retry returns it without checking again. A 0 typed into an empty cell books nothing (a claim is never 0) | `ledger.submit_grid`, `ul.cells_changed_after`, `ledger.submit_form` (uses it); gateway `POST /v1/grids/{grid}/cells` (value null); `web/app/src/grid.ts` (`cellsToSend`, unchanged) | t25 (a cleared cell reads missing, open for input, with no live claim left; retracted, not offset; a retry returns the same commit; clearing an empty cell changes nothing; a clear read before a change is a conflict; a cell that also holds a load is refused; one save types one cell and clears another); t23 (a cell saved empty through the gateway reads missing); browser test (an emptied cell saves empty) | Done 2026-12-27 (SolidiFi repo, local commit; push waits on Pentatope's yes) |
| 155 | A form shows the rows and columns a person could fill, not only those that hold numbers (replaces section 12 item 86 a). For a grid with `writable` read with suppress `none` (now a form's default; read-only grids keep `empty`), `ledger.grid_view` adds every combination of the visible members of each axis dimension: tree members, the grid's periods from `from` to `to`, its scenarios. It adds them only when the cells' entity is one member (in the context or on an axis), for accounts the form takes or totals over one (a row nobody can fill may hold detail the reader is not cleared for, decision 122), and for members the links allow with the context's entity (`ledger.valid_members`, the same check as a save, decision 74). Each empty row carries the unit its first value will be booked in (`ul.line_unit`, taken out of `ul.api_line`; a total over accounts takes its first writable account's). An empty cell of a form gets its own state from `ul.grid_cell_state` (open for input, or why not); an empty total says it is a total. Past 5000 rows or 400 columns none are added and the page says `empty_rows: capped` | `ledger.grid_view`, `ul.line_unit`, `ul.api_line`; gateway `GridPageV2.empty_rows`; `web/app/src/Grid.tsx` (the capped note) | t25 (every cost centre and writable account is a row; every period a column; empty rows carry their unit; a row for an account the form does not take is not added; cost centres the links refuse with another entity are not rows; empty totals say they are totals; a total row has the unit of its accounts; suppress `empty` still hides them; the cleared cell shows as an empty cell open for input); t23 (`empty_rows` shown through the gateway) | Done 2026-12-27 (SolidiFi repo, local commit; push waits on Pentatope's yes) |
| 156 | Totals show what they will be before a save (replaces section 12 item 86 c). `ledger.grid_view` gives every visible member its visible ancestors and the weight it adds into each (`up`: an account's closure weight, a whole number as a number and any other as text so the page carries no float; 1 for every other dimension). The screen (`previewTotals`) shows each total on the page as its value plus every edit's change times its weight, where in every dimension the total names the same member or one of the edited member's ancestors and both are in the same unit (units never add). It is shown in italics with a mark and a tooltip, never sent: the save sends the values typed (decision 149) and the page is read again. Left to the save: a weight that is not whole, a variance column, a total whose accounts do not simply add (decision 133), totals off the page. This is the one number the screen works out (section 19.0), and it is never a number of record | `ledger.grid_view` (`_gv_up`); `web/app/src/grid.ts` (`previewTotals`), `Grid.tsx`, `grid.css` | t25 (a cost centre names its group; an account names its parent with its closure weight); t23 (members name their totals through the gateway, no float on the page); grid_unit (no preview without edits; a parent moves with its child; an emptied cell comes out; a missing total starts from nothing; units never add; a contra account subtracts; a weight that is not whole is left to the save; exact past 2^53); browser test (a total previews an edit before the save) | Done 2026-12-27 (SolidiFi repo, local commit; push waits on Pentatope's yes) |
| 157 | A calculation keeps its cells as integer columns and has one evaluator (Pentatope's "Rules editor next", 2026-12-27 00:51, and "Go with all seven", 01:50; section 2 "Rules and the calc graph"). Each (model, account, period) is an int64 column of minor units in the cell's unit with a missing mask, aligned on one interned cell index per application (a dense integer per cell key, entity and qualifier slots included); the unit is a column where money is in the entity's currency; how a cell was made is a small code, not a tuple per cell, and claim ids for explain are read from PostgreSQL when asked. Every rule, contract, loop and goal seek is worked by one vectorised kernel over the typed IR: each node a numerator column, a denominator (a number, or a column after a division by a column), a mask with the language's meaning of missing, and a bound; a node whose bound passes 2**62 uses Python-integer columns, still exact, so no rule falls back to cell by cell; sqrt, exp, ln and irr per cell in 40-digit Decimal (decision 124); the target rounds half-even once, in integers. Decision 130's column path becomes this kernel; `Calc.ev` moves to the tests as the oracle | `engine/ulp/rules.py` `Calc._rule_kernel` and `Calc._kn` (R0, first part): every rule that decision 130's integer columns do not take is worked a period at a time over all the cells it drives, each node a column of exact rationals (Python integers over a positive denominator) with a missing mask, or of conditions with three-valued logic, short-circuits kept by an active mask so a branch a cell does not take is not read for it and records nothing; plain references read their column at once, and a reference through a qualifier, a function call and an aggregation are read cell by cell through `Calc.ev`; the target rounds half-even once; `Calc.ev` is the oracle (`Calc.SET_BASED` off). Planned: `CellIndex` and int64 `Columns` for the cell store, the int64 path with Python-integer columns past 2**62 for every node, qualifiers, calls and aggregations in columns, contracts, loops and goal seek through the kernel; `benchmarks/calc/` | `benchmarks/calc/results.txt` (decision 130's rule over 10,183,688 cells: 0.43 s, 0.56 GB, 0 of 20,000 cells different from `Fraction`; a sparse `if` with a division by a column over 8,655,746 cells in 1.2 to 1.8 s, exact; allocate over 850,000 members adds up in all 2,000 groups); t22: all nine of decisions 124 to 127's rules and the pack's non-linear rules are worked by the kernel or the columns, never cell by cell, with every cell, source and finding equal to the oracle's; the full suite runs through it. Planned: every rule of every pack equal through kernel and oracle on generated data; P1 under 2 s, P4 under 25 bytes per cell | Part built (the kernel for rules, cell store unchanged, 2026-12-30); integer columns, contracts and loops not yet. Section 12 item 88 |
| 158 | The calculation is resident per application and follows the commit log (Pentatope's "Go with all seven", 2026-12-27 01:50). A calc worker, part of the engine beside the database, holds one application's columns (decision 157) at a commit; on `ul_commit` (decision 89) it reads what changed after its commit (claims, links, rules, scenario settings), recalculates only what that reaches (decision 159) and writes only the cells whose value changed to `ul_cache.calc_cell`, whose rows are valid from one commit until a later one changes them, keyed by rules hash and view; it then publishes the commit it has calculated through. `ledger.pivot`'s calculated route reads `calc_cell` as at its commit: a person's read after their own write waits up to 2 s for the worker to pass that commit, then shows the cells not yet worked as calculating, never a stale number (decision 112 kept); a pinned read reads the rows valid at its pin (decision 95). Still calculated on read in decision 1's sense: the worker holds nothing the record doesn't, a new one rebuilds from the claims, and it is rebuilt from scratch every night and its hash of every calculated cell compared with the live one (a difference is a finding). A workspace or a draft rule is an overlay on the worker's columns, never written to `calc_cell`. A snapshot at approval reads the worker's columns at that commit (decision 81). The gateway still computes nothing | planned: `engine/ulp/calcd.py` (the worker), `ul_cache.calc_cell` and `ul.calc_through` (replacing `calc_cache`'s delete and rewrite, `Calc.cache`), `ledger.pivot` (calculated route), `ul.calc_inputs_changed_after` kept for pinned checks | planned: P2 (an input edit visible in calculated cells under 500 ms at the 95th percentile, 10M calculated cells, 30 rules, through the gateway), P3 (cold start at 47M facts under 60 s), a person reads their own write, a pinned read unchanged by a later change, a killed worker rebuilt with the same hash, the nightly hash check | Not yet. Section 12 item 88 |
| 159 | A change recalculates only the cells it reaches (Pentatope's "Go with all seven", 2026-12-27 01:50; extends decision 129 from whole rules to cells). Every read in a compiled rule or contract is an edge of `ul.rule_graph` with its kind: identity, shift n, window, broadcast, gather through a link type, total over a dimension or to a parent, allocate, contract. A change is a set of cells (account, period, cell ids); each edge maps it forward (section 2 table); dirty cells are bitmaps per account and period; each step works only its dirty positions, or its whole column when more than about a fifth is dirty; a cell whose new value equals its old one stops the spread; a link, member, rate or rule change dirties the whole target account, as decision 33's effects say; a declared loop is solved again from its first dirty month. The result equals a full calculation cell for cell, findings included | planned: `ul.rule_graph` (edge kind), `ul.definition_ref` paths for the kind, `Calc.recalc` (cells), a reverse index per link type per commit | planned: t22 recalc extended: 500 random changes in random order, after each a hash of every calculated cell equal to a fresh full run; one changed headcount reaches only its own salary, bonus and total cells | Not yet. Section 12 item 88 |
| 160 | Rules are written in Build › Rules, on the gateway (Pentatope's "Go with all seven", 2026-12-27 01:50). The editor (also opened from a measure's Rule cell, decision 151) checks as you type through `POST /v1/rules/check` (every error and warning with line, column, code and a fix; type, unit and shape per node for hover; reads and cells driven), completes through `GET /v1/rules/complete` (accounts of the model with type and unit, qualifiers, link types into a dimension, functions, application functions; a read of another model offers its contract), tests a draft on live data through `POST /v1/rules/test` (decision 153's rolled-back apply, worked as an overlay on the resident calculation: cell, before, after, change, cells driven, time), explains any cell through `GET /v1/cells/explain` (the kernel on a slice of one cell, recording each node: named steps, exact and rounded values, sources down to claims and contracts; draft and active side by side), finds cells meeting a condition written in ULR (up to 500), and profiles each rule (cells driven, cells worked by the last change, time, memory). Submit is a model change set; the author and agents can't approve. The component is CodeMirror 6 (MIT), approved by Pentatope with the seven, installed only when the editor build starts | planned: `api/solidifi_api/app.py` (six routes), `ledger.rule_check`, `ledger.rule_test`, `ledger.cell_explain`, `ledger.rule_find`, `ledger.rule_profile`, `web/app` Build › Rules; `docs/oss-registry.md` (CodeMirror 6) and an ADR at install | planned: P5 (check under 100 ms at the 95th percentile for a 50-line file), P6 (test on live data for one rule over its whole scope under 5 s at 10M cells), the explain tree equal to the kernel's value for every cell of t22, a browser test writing, testing and submitting a rule | Not yet. Section 12 item 88 |
| 161 | The rule language gets a scope, named steps, case, application functions and tests (Pentatope's "Go with all seven", 2026-12-27 01:50; changes decision 75's language in place). `for` names where a rule applies: member sets of decision 147, `basis under X` (decision 138), period ranges; several rules may write one account only when their scopes cannot overlap, proved by the compiler from the member sets and again at activation against the hierarchy in force (a later structure change set that would make two scopes overlap is refused with both rules named). `let name = expr` names a step, shown in hover and explain. `case x when a then .. else .. end` over a member of the cell, a value or a `via` lookup, every branch one type. `function name(params) = expr end` is a definition of kind `function`, typed by use, versioned, no recursion, inlined at compile so the graph sees the real reads. `test "name" given cells expect cells end` inside a rule runs on every check, at submit and as go-live check `rule_tests`; a failing test blocks activation. New functions `firstvalue`, `lastvalue` over periods and `rate(pair, rate_type)`. The Essbase builder (decisions 25, 28) puts a calc script's scope into `for`. Left out: text functions, trigonometry, bond coupons, any assignment outside a rule's one target | planned: `engine/ulp/rules.py` (Parser `for`, `let`, `case`, `function`, `test`; `_check_rule` scope proof), `ul.go_live_checks` (`rule_tests`, `rule_scope`), `engine/ulp/ai.py` (Essbase scopes) | planned: t22 (a US and a German bonus rule on one account, overlap refused, a reorg making them overlap refused; `let` and `case` equal to the oracle; a function used by two rules; a failing test blocks activation) | Not yet. Section 12 item 88 |
| 162 | Views by clearance recalculate only what a hidden input reaches (Pentatope's "Go with all seven", 2026-12-27 01:50; changes how decision 122 is built, not what it guarantees). Per commit the resident calculation works out, for each clearance below restricted that an active principal holds, the accounts downstream (through decision 159's edges) of any claim more sensitive than that view; only those accounts get columns per view, read with the hidden inputs as at the newest approved snapshot (`ul.hidden_cut`); every other account is shared by all views and the full calculation. `calc_cell` carries `view_clearance` only on the accounts that differ | planned: `engine/ulp/calcd.py`, `rules.cache_views` replaced | planned: t22 and t21: for every view, each cell equal to a full calculation at that clearance (decision 122's test), and the accounts no hidden input reaches computed once | Not yet. Section 12 item 88 |
| 163 | Every planner change goes through one door (Pentatope's "Write path next" and "Go with all twelve", 2026-12-27 10:13; section 2 "The write path and workflow"). Typed, pasted, spread, adjusted, undone, merged from a draft or booked from an approved input proposal, a change reaches the ledger as values with the commit they were read at through `ledger.submit_grid`; spread, adjust and undo are previews that return values (decisions 165, 171). `ledger.submit_grid` locks the cells' edit keys before it reads anything, with or without `read_at` (today it reads first and `ledger.submit_form` locks and checks only when `read_at` is given, so two saves without it can lose an update). The gateway requires `read_at`; a service that sends none gets lock-then-read, never a blind change | `ledger.submit_grid` (every cell's edit key locked, sorted, before any read; migration 0012), gateway `POST /v1/grids/{grid}/cells` and `/submit` (`read_at` required); the gateway's booking spread route was replaced by the preview in WP1 (165) | t25 `one_door`: two interleaved saves of one cell without `read_at` end at the second typed value (20,000.00), never the sum of the two changes (25,000.00), and the second waits for the first; two saves read at one commit: the second is UL409; a clear and a typed cell in one save are both checked; t23 `write_routes_name_a_read_commit` (422 without `read_at`) | Built 2026-12-27 (WP0); spread route replaced 2026-12-29 (WP1) |
| 164 | A conflict shows both numbers and the person chooses (extends decision 96). A save stays all or nothing. The UL409 refusal's DETAIL lists every conflicting cell with its value at `read_at`, its value now and who changed it last, at what commit (under the caller's clearance: a hidden change reads "changed, detail you're not cleared for"). The screen shows you read, now and yours per cell with Keep mine (sent again with `read_at` = the commit shown) and Take now (dropped from the buffer), and for all cells at once. No live co-editing and no cell reservations: the write gate (167) makes two editors of one unit rare, and a merged number is one nobody typed | `ul.cells_changed_after` (newest commit and number of changes, so a change hidden from the caller shows as hidden), `ul.raise_read_conflicts` (DETAIL: `read_at`, `now_at`, `newest_tx`, `conflicts` with cell, row, column, yours, read, now, changed_by, commit, and `hidden: true` when the caller may not read a change; shared by `ledger.submit_grid` and `ledger.submit_form`); gateway `Problem.detail`; `web/app/src/grid.ts` (`conflictsOf`, `resolve`; a buffer saves at the commit its first edit was read at, never a later page's) and the `Grid.tsx` conflict dialog | t25 `one_door`: the refusal carries read 20,000.00, now 30,000.00, yours 40,000.00 and who; Keep mine at `now_at` saves; t23 `conflict_shows_both_numbers`; grid_unit (7 checks); browser test: Keep mine saves after the Approver's change only after the dialog, Take now drops the edit. Not yet tested: a change hidden from the caller | Built 2026-12-27 (WP0) |
| 165 | Spread and adjust are previews, with holds and kept leaves, over several dimensions at once (replaces how decision 90 books; closes section 12 item 71). `ledger.spread_preview(cell, total, profile, holds, over, read_at)` books nothing and returns each leaf's new value, and each kept leaf with its reason: held in the request, not allowed by the links, locked, in a unit the caller does not hold, holding detail the caller is not cleared for, or calculated. The rest share the total less what the kept leaves hold, by `ul.spread`. `over` takes one or more dimensions (a quarter over months by the profile and cost centres by what they hold). A total the profile cannot place says so and returns nothing. `ledger.adjust_preview(cells, by)` (+%, +amount, set) is the same shape. Holds live in the request and the buffer, never on the server. The values land in the buffer and are saved through the one door with the page's `read_at`, so a child changed by another person since is a conflict, not a silent rescale | built (WP1, first part): `ul.spread_plan` shared by `ledger.spread_preview` (books and locks nothing; each leaf's new value, and each kept leaf with its reason: held in the request or not allowed by the links) and `ledger.spread_to_children` (the booking, kept for services and agents); gateway `POST /v1/grids/{grid}/spread-preview` replaces the booking route; `ledger.adjust_preview` and `POST /v1/grids/{grid}/adjust-preview` (percent half-even to the minor unit, amount or set; a held cell and a cell holding nothing are kept and named, missing never taken as zero; an unknown member refused); `Grid.tsx` puts the values in the buffer (Spread to children, Adjust chosen cells), saved through `/cells` with the page's read commit; planned: kept leaves that are locked, in a unit the caller does not hold, hidden by clearance or calculated; several dimensions at once; dialogs to hold leaves | t23: a preview with a held cost centre books nothing, keeps and names it, and its leaves add to the total exactly; a leaf changed after the preview's read makes the spread's save a conflict (409); saved at the new commit, the group holds the total; an adjustment of 10% rounds half-even, keeps a held cell and an empty one, and refuses an unknown member. t19: the booking spread unchanged | Done in part 2026-12-29 (WP1). The rest of WP1, section 12 item 89 |
| 166 | Planning units and their path come from the links (fills `work_item` kind planning_unit). A `workflow` definition per application and scenario leaf names the unit dimension and hierarchy (Entity by default, every node or chosen levels), an optional secondary dimension, the owner link type, the checks (168) and the `final` unit. A unit is scenario leaf × entity node (× secondary member); every input cell belongs to exactly one, its nearest ancestor-or-self unit entity. Owner = the end of that entity's owner link at the action's date; reviewer = the parent unit's owner; delegation = a dated `delegates_to` link. Moving a cost centre or a controller changes the path as it changes access (decision 118). Five states (the existing ones) and seven actions: start, submit, approve, reject, reopen, delegate, take, each `ledger.unit_act`, one event under one commit; bottom-up (a parent submits after its children are approved). Separation of duties checks the approver against the last `submitted` event's actor, not `work_item.preparer_id`. `ledger.my_units()` is the inbox; the change feed wakes screens; email and mentions later | planned: definition kind `workflow`, `ledger.workflow_start`, `ledger.unit_act`, `ledger.my_units`, `ul.event_apply` (last submitter), gateway routes, Plan status screen and Send for review | planned: t26 a unit's owner and reviewer follow the links and change with a reorg; every action's from-to state; reject needs a reason; the round-2 submitter cannot approve; an agent cannot approve; a delegate holds only between the link's dates | Not yet. Section 12 item 89 (WP3) |
| 167 | Only a unit's holder writes into it. In the one door (163) and in `ledger.submit` for input, spread, driver and override claims on a scenario with an active workflow, the cell's unit must be not_started, in_progress or rejected and the writer its holder or the holder's delegate; a holder of an ancestor unit may also write into a submitted child, logged on the child. Else UL423 with the unit, its state and its holder in DETAIL, so a cell can say who holds it. Read from `ul.unit_holder(tenant, scenario, entity)`, a projection the event trigger keeps (one row per entity per scenario), once per scenario and entity per save; not lock rows per period. Loads, journals, the engine and contracts are not gated | planned: `ul.unit_holder`, the gate in `ledger.submit_grid` and `ledger.submit`, `ul.grid_cell_state` (state submitted, held by) | planned: t26 a submitted unit refuses its owner with UL423 naming the holder and accepts its reviewer; a load into the same entity passes; a rejected unit opens again to its owner | Not yet. Section 12 item 89 (WP3) |
| 168 | A unit's submit runs its checks. The workflow definition's checks (rule-language checks with decision 161's test form, and the platform's `ul.proposal_checks`) run over the unit's slice at the commit being submitted; a failing check blocks the submit unless the holder submits with reason code `checks_overridden` and a note, both stored on the event and shown to the reviewer with the checks then and now (as proposals do, decision 73). Threshold routing (a check that adds a reviewer) is a later field on the check | planned: `ledger.unit_act` (submit), event payload | planned: t26 a failing check blocks submit; an override is recorded with its note; the reviewer reads checks then and now | Not yet. Section 12 item 89 (WP4) |
| 169 | The reviewer sees a redline. Every submit records `submitted_tx` and every approval `approved_tx`; `ledger.unit_diff(unit, from_tx, to_tx)` reads the unit's slice at the last approval (or its start) and at the submission and returns only the cells that differ, with before, after, change, who and which commit, and their comments; round 2 shows what changed since round 1's rejection. Two as-of reads, no change table | planned: `ledger.unit_diff`, review screen | planned: t26 the redline equals the sum of the claims and retractions between the two commits, cell for cell, under the reviewer's clearance | Not yet. Section 12 item 89 (WP4) |
| 170 | Approving the final unit approves the version, and an approved version is frozen (closes decision 141's "partial"). The final approval writes the publication (prepared by the final unit's last submitter, approved by the approver, so `approved_by <> prepared_by` holds) and builds the snapshot (decision 81); the leaf then refuses planner claims: by a `data_lock` of level input on every period of the leaf, written in the same commit, until section 12 item 84 lets `claim_guard` refuse claims into an approved leaf itself. A change after final approval is a copy to a new version (`ledger.copy_basis`, item 84 a) with its own workflow; the approved version stays readable as approved. Reopen before final approval is the reopen action (166) | planned: `ledger.unit_act` (approve at final), publication and snapshot, `data_lock` then item 84 | planned: t26 the final approval writes a publication whose snapshot reproduces and refuses a later planner claim; a copy starts v2 with its own units | Not yet. Section 12 item 89 (WP5) |
| 171 | Undo after a save is a new commit, and every cell has a history. `ledger.undo_preview(commit)` returns, for each cell a planner commit wrote, its value just before that commit, with `read_at` = that commit; it lands in the buffer and is saved through the one door, so a cell changed since is a conflict (164). Only the commit's author or the unit's holder may undo it; undo never deletes, so the audit shows both. `ledger.cell_history(cell, limit)` lists the cell's value after each commit that touched it, with who, when, request, kind and source (decision 65's drill, by commit) | planned: `ledger.undo_preview`, `ledger.cell_history`; grid right-click History, Undo save | planned: t25 undo of a commit restores every cell it wrote; one moved since is a conflict; history lists each value with its commit | Not yet. Section 12 item 89 (WP2) |
| 172 | Comments are anchored, threaded work items (uses `work_item` kind comment as designed). A comment sits on one cell at `anchor_tx` with `anchor_value`, threaded by `parent_id`, open or resolved, never deleted, attachments through `attachment`, read under the cell's sensitivity. `ledger.comment(cell, text, parent, request)` writes one; `ledger.comments(grid, view)` gives a page its markers, stale where the value has moved since the anchor ("written about 1,000; now 1,500"). Text, date and list accounts (decision 91) stay data, never a comment. Mentions and email come with notifications | planned: `ledger.comment`, `ledger.comments`, `ledger.resolve_comment`; grid Comments drawer | planned: t25 a comment marks stale when its cell changes; a reader not cleared for the cell sees no comment; a resolved comment stays readable | Not yet. Section 12 item 89 (WP6) |
| 173 | Unsaved edits can later live on the server as a workspace (decided as later, after the units). A grid's buffer becomes a workspace (base_tx and draft claims; the table exists): it survives a refresh and a second device, and the resident calculation (decision 158) previews calculated cells as an overlay. Merging is the workspace's cells as values with `read_at` = base_tx through the one door, so it needs nothing new in the write path | planned: workspace per grid session, merge through `ledger.submit_grid` | planned: a draft survives a reload; its merge after another person's change is a conflict | Not yet, after WP5. Section 12 item 89 (WP7) |
| 174 | Periods close and reopen through the ledger API. `ledger.close(scenario, period, entity or all, level, reason)` and `ledger.reopen(lock, reason)` write and end `data_lock` rows under the fence (decision 62), by a principal whose responsibility link carries the close capability; reopening a period that has a published close pack needs a second person (a work item another controller approves), because it changes reported numbers. Each is a config commit with its reason | planned: `ledger.close`, `ledger.reopen`, gateway routes, Close screen | planned: t15 close and reopen through the API with the fence unchanged; a reopen of a published close waits for a second person | Not yet. Section 12 item 89 (WP5) |
| 175 | Every read takes one structure argument: as_was, as_of a date, or as_is (Pentatope's "Dimensions next" and "Go with all twelve", 2026-12-27 11:02; section 2 "Dimensions and hierarchies"). `ledger.pivot`, `ledger.grid_view`, reports, derived reads and consolidation roll leaves up through the tree in force at each period's end (as_was), on one date (as_of), or today (as_is); as_of and as_is hand a retired leaf's history to its successors by lineage shares, as `Engine.by_derived_range` already does. Defaults: observed basis as_was; a projected leaf as_of its structure date (set when the leaf is made, its first period's start, editable until approval); a variance reads both sides as_of the projected side's date; consolidation and statutory statements as_was. The context bar's Structure date (19.1) shows it in words ("as booked", "as of 1 Jan 2027"). Closes the grid's one-date read | `structure` in the grid view (`ledger.grid_view`, gateway `GridView.structure`, the page's `structure`: basis, date, trees): as_was reads the span's periods in groups that share a tree, each group's visible parents folded over the leaves they had at its last period's end, and sums the groups; as_of and as_is roll every period through one date's tree; the rows shown are the display date's tree; the grid screen's Structure choice and its meta line; migration 0026. Default: as_of the span's end for every grid, declared on the page, because decision 176's gate failed (2026-12-30); as_was on request; consolidation reads as_was (a projected leaf's own structure date is not kept yet). as_of and as_is hand a leaf that left the tree its history's successors (`ul.successors`) through `ul.grid_view_lineage`: each of its cells split over all its successors by largest remainder, each piece in its successor's row or the visible parent over it, one dimension's lineage at a time; `ul.tree_outside` leaves such a member out; migration 0027. Planned: a context parent and parent accounts as_was, two dimensions' lineage in one read, `ledger.pivot`, reports, `ul.rollup_ops`, `Engine.group` | t25 structure: a cost centre moved from CCG_OpsUS to CCG_OpsEU on 1 April reads its February under the old group and its May under the new one as_was, every month under the new group as of June, and under the old one as of January, each equal to the claims; the page names as_was over 2 trees; a wrong structure refused UL422; actuals and plan grids both read as_of by default; a cost centre split 70/30 on 1 April hands its February, read as of June, to its two successors' groups, equal to the claims plus the largest-remainder pieces; t23 the gateway passes it; grid.spec.ts the screen's choice. Planned: consolidation alike | Part built (the grid: structure argument, defaults, lineage, 2026-12-30); the other reads not yet. Section 12 item 92 (DH1) |
| 176 | Closures are built per structure epoch and cached by edge set. A tree is constant between the dates its links start or end and the commits that change them; `ul_cache.structure_epoch` (link type, valid, tx, edge-set hash) points at `ul_cache.hierarchy_closure` rows built once per hash, so an as_was read over 24 months with 4 reorgs reads 5 closures and equal trees share one. A link commit on a type closes that type's current epochs from its earliest changed date (a change set's carried-over earlier part of an ended link is no change); reads as at earlier commits keep them. `ul.closure` stays the one function and builds on a miss; a change set's staged links are never cached. Gate: as_was at 50k cost centres, 3 trees, 24 months and 4 reorgs at most 1.3x today's single-date read; measured 2026-12-30 (`benchmarks/structure`): one-date walk 0.10 to 0.12 s, as_was warm 0.15 to 0.17 s (1.35x to 1.63x), cold 2.8 s (24x, building 5 closures); missed, so grids default to as_of their last period, declared and labelled, and as_was stays on request and for consolidation and reports | `ul.closure_walk` (the recursive query), `ul.closure_epoch`, `ul.closure`, `ul_cache.structure_epoch`, `ul.structure_epoch_close` (statement triggers on `ul.link`); `ledger.grid_view` groups as_was periods by epoch and reads each group's tree once; migration 0028 | t25 structure: the cached closure equals the walk on five dates, current and as at a commit, read twice; a split from 1 April closes the June epoch and leaves February's open; `benchmarks/structure/bench.py` | Built; the gate missed (grids default as_of). Section 12 item 92 (DH1) |
| 177 | A model dimension names its tree. `model_dimension.link_type_id` is required once a dimension has two or more hierarchy types, and a grid may name another; the "most links" pick in `ul.grid_tree`, `ledger.grid_view` and the third place goes, and a read with two trees and none named is refused (UL422 naming the trees). Amended 2026-12-31 (shared dimensions): a model names its tree from its application's bound trees (238, 239) | built (DH0, 2026-12-29): `ul.named_tree` (the grid's or caller's name, else the model's `model_dimension.link_type_id` in force today, else the only tree; two or more and none named refused UL422 naming them), used by `ul.grid_tree`, `ledger.grid_view` (the grid's model, or its writable model) and `ledger.members`; a member read on its own that is a leaf in every tree needs no tree; the default names Entity's management tree for its seven models (pack key `model_trees`); migration 0022 | t25 `named_tree`: a grid over Entity with two trees and none named is refused naming both; naming either reads it; a leaf in the context needs no name; Opex names entity_rollup | Done 2026-12-29 (DH0) |
| 178 | No shared members inside one tree. One parent per tree per date stays (the hierarchy semantic's exclusion constraint); a member shown in a second place belongs to a second tree over the same dimension, so nothing is counted twice and no "shared" flag is needed | `link` exclusion (exists) | t04 two parents in one tree at one date are refused (exists) | Done as designed (decision recorded 2026-12-27; no code change) |
| 179 | Each tree declares its coverage. Complete: every active bookable member reaches a root on every date; one that doesn't is read under a generated "Unassigned (tree)" node and returned as a finding. Partial (presentation trees): data outside the tree reads as one "Outside (tree)" line. Complete when the link type requires a parent (`min_per_from` 1, the declaration the coverage check already reads, so no second setting), or when a model names the tree (decision 177); partial otherwise (the default's book tree leaves its adjustment books out on purpose). A named tree cannot yet be declared partial. Totals never drop data silently | `ul.tree_coverage`, `ul.tree_outside` (active members with no parent in the tree and no children in any tree of the dimension); `ul.grid_tree` adds the generated node below the tree's first root among the rows read (its leaves counted in that root) or the outside line after the rows, only where the read starts at a root, through `ul.grid_tree_coverage`; `ul.run_checks` coverage for complete trees; accounts keep their weighted rollup and the coverage finding only; migration 0024 | t25 coverage: the model's entity tree complete, the legal and cost-centre trees partial until a model names the cost-centre tree; an orphan cost centre read under "Unassigned (cc_rollup)" below the root, counted in the root and listed when the node opens, and reported by `ul.run_checks`; the legal tree read from a segment shows one outside line per unit equal to the claims of the entities outside it | Built (reads at one date; the epoch cache of decision 175 decides the rest). Section 12 item 92 (DH0) |
| 180 | Facts are booked only on leaves of the dimension's primary tree (the model's named tree, decision 177, or the only tree; with neither, the trees other models name for it) at the fact's month; a dimension with no tree has only leaves. Plan grain is allowed (Pentatope, 2026-12-29 22:36 UTC): a projected fact (any scenario class but actual) may stand on a parent up to the input level its measure sets for that qualifier (decision 194, `measure_qualifier.input_level`, levels above the leaves, 0 by default); actuals and the account itself stay on leaves. Consolidation entries the engine writes (engine origins) are not typed or loaded facts and are not checked. A parent number is otherwise a spread (165). A change that gives a booked member its first child must add a "direct" child and move the member's history to it by lineage, and its preview says so. `attr_definition.required` is enforced when a member becomes ready or active. Amended 2026-12-31 (shared dimensions): the input level is the binding's input cut (238) | `ul.claim_leaf_check` (statement trigger beside `ul.claim_member_check`, once per distinct member, model and month), `ul.claim_primary_trees`, `ul.member_height`, `ul.measure_qualifier` (loader key `measure_qualifiers`), `ul.member_state_required`; migration 0023; the first child: `ul.cs_first_children` (a staged hierarchy link to a member with facts and no child in that tree on the link's first day, and the lineage link to a new child that takes its history), listed by `ledger.cs_preview` as `first_children`, refused by `ul.cs_apply` without one; migration 0025 | t20 leaf_only_booking: a fact on a parent entity and on a parent account refused UL422, a leaf booked, a member without its required attribute cannot become ready, a plan on a parent refused until Rent declares input level 1 for Entity, then booked at a segment and refused at the top, actuals on the same parent still refused; t13 and t17 plans at product group and cost-centre group declare their input levels; a change set giving the booked entity OpsUS its first child is refused UL422 until it stages a lineage link to the new child, then applies, its preview naming the direct child; t13 merger adds Singapore_Direct under Platforms_Singapore (decision 40) and every merger check still passes | Built. Section 12 item 92 (DH0) |
| 181 | One change request for all master data (extends the change set). A change set holds change items, one per member touched (add member, label, attribute, state, link add, link end, move, reorder), each validated as it is staged; members insert as proposed with the request, and attribute and label values stage as change items (decision 198's one pipeline, which replaced staging them in `member_attr` with a `change_set_id`), as links stage in `link`. A policy definition per dimension names who may request (anyone, or a responsibility link carrying the capability request_structure on the member or a member above it), who approves (any approver, or the owner of the touched subtree: a responsibility link on the member or above it in any tree of the dimension on the effective date) and keeps four eyes and agent-drafts-only (extended by domains, roles and policy methods in 221); a dimension may stay free until the application goes live. Any hierarchy change adds a preview part: totals as booked and as restated for the last closed year. Amended 2026-12-31 (shared dimensions): a library change request fans out to every bound application through library CI (245) | `approval_policy` definition {applies_to structure, dimension, request, approve, free_until_live}; `ul.cs_policy_check` at `ul.cs_submit` (the author) and `ul.cs_approve` (the approver, an agent named first); migration 0031. A policy per link type ({applies_to links, link_type}) governs the from-end member of every link of that type a change set adds or ends; either kind of policy may name a role for a step (`request` or `approve` "role:<code>", held in `principal_role` on the effective date; the loader's `roles` key); migration 0042. Planned: the restated preview part | t03 reorg: one request holds a new cost centre, a rename and a move; an author without the capability cannot submit it, one with it can; its author, an agent and an approver who does not own the subtree cannot approve it; the subtree's owner approves and it applies; a policy on the location links takes a location steward: the subtree's owner without the role is refused, naming it, and approves once given it | Part built (the policy, a policy per link type, approval by a role, 2026-12-30); the restated preview part not yet. Section 12 item 92 (DH2) |
| 182 | Derived trees are declared and computed on read. A tree over a dimension can be a path of list attributes or mapping links (Entity: country, region, world); it rolls up through the values in force on the structure date, stores no links and so never drifts from the attributes | `link_type.derived_attrs` (list attributes, the top first) on a hierarchy link type; `ul.derived_edges` computes each member's parent (its last attribute's value) and each value's parent (the value one level up, from the first member by code that holds both) on a date and a commit; a value is a tree node named attribute:value (`ul.member_code`, `ul.tree_node`); `ul.grid_tree`, `ul.closure` (walked, never cached) and `ul.tree_outside` read it; trigger `link_not_derived` refuses a link into it; loader key `derived_attrs`; migration 0033. Planned: a path through mapping links, a check that names members whose attributes disagree on a value's parent, the Structure screen | t25: a geography tree over region and country rolls the members up through their values; a member whose country changes on 1 April sits under the new country from that date and not before; the tree holds no links and its closure reads the same edges; a link into it is refused; a grid over it shows region, country and entity rows and a region equals its entities. Planned: mapping-link paths | Part built (attributes, 2026-12-30); mapping-link paths not yet. Section 12 item 92 (DH4) |
| 183 | A plan can be built on a proposed reorg. A projected leaf may pin an unapplied change set and reads through it (`ul.links_at` with the set, as the preview does); the leaf cannot be approved until the set is applied or the pin removed and the leaf read again. The pin is a saved lens (207), which may also hold a perimeter and more than one set. Amended 2026-12-31 (shared dimensions): a pinned change set is also a scenario setting (243) | planned: basis leaf setting, the reads, decision 170's approval | planned: t26 a budget pinned to a draft reorg reads the new parents; its approval is refused until the set applies | Not yet. Section 12 item 92 (DH4) |
| 184 | Members have labels. A code never changes; label sets (name, short name, one per language, one per source system) are dated attributes with the role label, unique within a set and dimension on any date (case ignored, among live values); screens show the reader's set and search every set; a source-system label is the 1:1 crosswalk a load uses (many-to-one mapping stays with data loads) | `attr_definition.role` 'label' (loader key `attrs` takes `role`, and a member's attribute value may be a dated list of {value, from, to}); `ul.member_label_unique` (statement trigger on `member_attr`, index `member_attr_label`); `ul.member_label`; `ledger.members` takes the set (`p_labels`) and a date and returns `label`, its search matching the code or any set's label; gateway `/v1/members?labels=&date=`; the grid's member picker shows the name; migration 0030. The reader's own set: `principal.label_set`, set by `ledger.set_label_set` (gateway `PUT /v1/me/label-set`), read by `ledger.members` and `ledger.structure_export` when no set is asked; migration 0047. A label is staged in a change request as any attribute (`ci_stage`, and 215's set and rename operations). Planned: the load's crosswalk by source-system label (218) | t25 labels: a cost centre renamed on 1 April reads Ops US Main on 1 February and Ops US Central on 1 June; a search for central finds it; a second cost centre cannot take that name from 1 May (case ignored), and can take the old name once it is freed; t23 the gateway passes the set and the date; a reader who chooses the name set sees names with no set asked, an unknown set is refused and clearing it reads codes again; t23 the gateway checks and clears the set | Built (2026-12-30); the load crosswalk not yet. Section 12 item 92 (DH2) |
| 185 | Any tree imports and exports through a diff. A file (parent-child or one column per level, CSV or XLSX) is matched through the label sets and diffed against the structure as of its date into a change request with one item per changed member; any tree, derived ones included, exports as of any date and tx in the same layouts. The import maps columns with a confidence per column, takes defaults and row filters, matches before adding (219) and returns a rejected-rows file (220) | `ul.member_by_name` (code, else a label of any set, decision 184), `ul.structure_export` and `ledger.structure_export` (member, parent, depth, path, place, label, as of a date and a commit), `ul.structure_import` and `ledger.structure_import` (one change request: a member whose parent differs moves, a new member is added as proposed with its link by codes, a member put at the top loses its parent, members left out are kept or ended; unchanged rows stage nothing); gateway `GET /v1/trees/{tree}/export` (JSON or CSV, parent-child or levels) and `POST /v1/trees/{tree}/import` (CSV in either layout); migration 0032. Planned: XLSX, column mapping with confidence, defaults and row filters, a new member as parent of an existing one in one file, derived trees, the rejected-rows file, the Structure screen | t03 reorg: the cost-centre tree's file with two moves and a new member yields one request of three changes that applies; the export as of the day before equals the tree then; the same file again changes nothing; t23 the gateway exports JSON, CSV and levels and imports a CSV into a request of one move. Planned: a 5,000-member file | Part built (CSV, parent-child and levels, 2026-12-30); XLSX, mapping and rejected rows not yet. Section 12 item 92 (DH3) |
| 186 | Security and workflow read a fixed structure. Access through hierarchies reads as_is (whoever owns a cost centre now sees its history): `ul.derive_security` with no date reads today's trees, and a date given is the structure date; the allow list is by member, so the owner's read covers every period. Planning units (166) are fixed when a cycle opens, and a reorg moves them only when its change request says so, shown in the workflow preview part | `ul.derive_security` (as_is by default), migration 0029; planned: unit derivation (166) | t04 security: after OpsUS moves to another segment on 1 April, derived with no date, the new segment's controller's scope holds it (and its January claims) and the old one's does not; planned: t26 an applied reorg leaves an open cycle's units unchanged unless the request says so | Part built (access, 2026-12-30); planning units wait on decision 166 (item 89, WP3). Section 12 item 92 (DH1) |
| 187 | A qualifier always points to a member of one dimension (Pentatope's "All as suggested", 2026-12-27 21:37, qualifier decision 1; section 2 "Qualifiers"). A fact carries no free text or number in a qualifier; a yes/no flag is a dimension with two members. Free values on facts would break totals and the member check | section 2 "Qualifiers"; `ul.dim`, `ul.member`, `ul.claim_member_check` (decision 109) | t20 (decision 109: a claim naming a member of another dimension refused UL422); planned: an application whose only qualifiers are member-valued books, totals and refuses a non-member | Partial: every claim column already holds a member id checked against its dimension; nothing else to stop, since a claim has no free-value column. Section 12 item 90 |
| 188 | Per measure, each qualifier is required, optional or not allowed; a qualifier a measure does not list is not allowed (qualifier decision 2). The profile (decision 137, pack data) sets the floor and a customer can only tighten it: an optional qualifier may become required or not allowed; a required or not-allowed one set by the profile stays. Checked on every write, once per statement over the distinct combinations, refused UL422 naming the measure, the qualifier and the member | section 2 "Qualifiers"; `ul.measure_qualifier` (measure, qualifier, requirement, input level, from the profile or the customer); `ul.claim_shape_check`, a statement trigger beside `ul.claim_member_check`, refuses a projected claim (any scenario but actuals) naming a member of a custom dimension its measure marks not allowed, so every path (Explore, grids, loads) is covered; actuals keep what the ledger books, such as T&E by position for the controls (migration 0062). Planned: a qualifier a measure does not list read as not allowed, required qualifiers, the customer's tightening, written by the model definition's apply (decision 151's shape) | t29 switching: Salaries under the product Core_Platform in Larkspur Sales refused UL422 naming Salaries and Product, Subscription_Revenue under it saves. Planned: GPU hours without cluster refused UL422 naming cluster; Opex with position refused; a customer tightening region on Revenue to required is accepted, loosening finance's entity on Revenue refused; a 100,000-row load with 300 combinations checked 300 times | Partial (2027-01-01): not allowed is checked on every projected claim for the qualifiers a measure lists; unlisted qualifiers, required and tightening not yet. Section 12 item 90 |
| 189 | Missing is missing (qualifier decision 3): an optional qualifier left off is stored empty (null) and reads as a "(none)" row in totals, so a total always adds up and nothing hides in a member. The platform never invents an "Unallocated" or "Unassigned" member for it (changes section 2 "Changing a model that holds data", which named one) | section 2 "Qualifiers"; claim columns null; planned: a "(none)" row in `ledger.grid_view` and `ledger.pivot` | planned: GPU hours by region with two facts lacking region shows "(none)" with their sum, and the total equals the claims | Not yet: empty is stored as null today; the "(none)" row is not built. Section 12 item 90 |
| 190 | Entity, flow and counterparty stay physical claim columns (qualifier decision 4, as corrected 2026-12-27 09:05 CST): entity and flow become nullable (counterparty already is) and are named through the catalogue (`ul.dim`, `ul.dim_column`) like any slot, so today's trial-balance speed is kept and no reader is rewritten for the move. Origin and book stay physical columns too. Origin is not provenance: its members in `engine_origin` mark consolidation entries only the engine writes, so it stays a qualifier with the engine origin role (decision 191) and does not move into the stamp. A fact with no owner (an FX rate, a commodity price) stays out of the TB totals and is read as reference data, so the totals' keys stay not null (confirmed 2026-12-27 22:19 UTC) | section 2 "Qualifiers"; `claim.entity_id`, `flow_id`, `counterparty_id`, `origin_id`, `book_id`; `ul.dim_column`; `engine_origin` | t07 engine_origin (a posting under an engine origin refused); planned: a fact with no owner (an FX rate) books and reads, and the TB totals hold no row for it; a trial balance and a consolidated read at 3.7M claims within the run-to-run drift of today's after entity is nullable | Not yet: entity, flow and origin are not null today, and `ul.dim_column` does not map flow or origin. Section 12 items 83 and 90 |
| 191 | Five platform roles tell the engine what a qualifier means (qualifier decision 5): owner (translation, ownership, consolidation, entity scope), counterparty (eliminations), flow (movements, cash flow, CTA), estimate (accruals and other booked estimates on observed facts, decision 139) and engine origin (consolidation entries only the engine writes). Anything else is plain analysis. A customer may give a role to their own qualifier when it is created, such as owner on "fund" for an asset manager; one qualifier per role per application; owner, counterparty, flow and engine origin are stored in their physical columns, estimate and plain qualifiers in slots (these two details confirmed 2026-12-27 22:19 UTC) | section 2 "Qualifiers"; `dim.role` (entity, flow, origin, counterparty, book, custom, derived; one per role per application); planned: the role set above, the engine finding each role's qualifier through the catalogue | planned: an asset manager whose owner qualifier is "fund" translates and consolidates by fund; an accrual carries the estimate role's member and a report separates it | Not yet: roles exist as fixed dimension roles named entity, flow, origin and counterparty; estimate and customer-named roles are not built. Section 12 item 90 |
| 192 | Making a qualifier required on a measure that already holds facts applies to working versions created after the change (qualifier decision 6). Old facts keep their empty slot and read "(none)"; approved versions are never touched (decision 141); a copy with a rule (decision 140) maps old facts into a new version when wanted. No fact is rewritten in place for it. The reverse is the same: making a required qualifier optional again applies to working versions created after the change, never to existing or approved ones (Pentatope's "All as suggested", 2026-12-27 22:19 UTC) | section 2 "Qualifiers"; planned: the profile check reads the measure's shape in force when the basis leaf was created | planned: region made required on Revenue; a write into an existing working leaf without region accepted, into a leaf created after the change refused; old facts read "(none)"; an approved leaf unchanged; region made optional again: a write without region into the older leaf still refused, into a newer leaf accepted | Not yet. Section 12 item 90 |
| 193 | A slot is never reused inside an application, even after its qualifier is removed (qualifier decision 7), so old facts and the audit trail stay readable | `ul.dim_guard` (a slot never moves, dims never deleted), unique slot per application on `dim`; planned: `ul.add_slot` keeps the rule past d10 | t04 slot_moved (moving a slot refused) | Partial: holds for d1 to d10; slots past d10 and removing a qualifier from new facts are not built. Section 12 item 90 |
| 194 | Input level per qualifier per measure, leaf by default (qualifier decision 8). A projected leaf may take a higher level for its own facts, as plan grain does today (decision 44), so a budget is entered at region while actuals arrive at cost centre; comparing them uses the grain they share (decision 143). A fact below or above the level is refused UL422. The level per projected leaf was confirmed 2026-12-27 22:19 UTC | section 2 "Qualifiers"; today `scenario_setting.leaf_grain`, plan grain (decision 44); `ul.measure_qualifier.input_level` (built with decision 180, levels above the leaves of the qualifier's primary tree) checked in `ul.claim_leaf_check` for projected facts above the leaf; planned: the level on the basis leaf and the refusal below the level, in the profile check | t13 plan_grain (decision 44, a pair of dimensions only); planned: Opex budget at region accepted and at cost centre refused for that leaf, actuals at cost centre accepted; the variance at region equals the claims | Part built: the upper bound (a plan above its input level refused, t20 leaf_only_booking); a fact below the level is not refused yet. Section 12 item 90 |
| 195 | Identity is immutable; every property of a catalogue object is a dated row (Pentatope's "All twelve", 2026-12-28 10:15 UTC; section 2 "The metadata catalogue"). Application, model and model_dimension get two clocks; a member's measure type, default unit and default rollup move to dated platform attributes, so a measure's type can change from an effective date (refused while facts exist unless a conversion is given, as decision 151 says). Amended 2026-12-31 (shared dimensions): dated identity rows include `app_dimension` (238) | section 2 "The metadata catalogue"; 25-v3.sql section "Metadata catalogue, steps C0 and C1" (migration 0013): `application` and `model` keep every earlier version in `catalogue_version` (trigger `catalogue_versioned`; identity never changes; read with `ul.catalogue_row_at`); `model_dimension` has both clocks and close-only rows (`ul.model_dimensions_at`); `measure_type`, `default_unit`, `default_rollup` are platform attributes (`attr_definition` with no dimension) in `member_attr`, written by `ul.member_set_prop` and read by `ul.member_prop`, which `ul.line_unit`, `ul.api_line`, `ledger.submit_cells`, `ul.rollup_ops`, `ledger.grid_view`, Engine, Calc, the loader and the Essbase builder now use; `definition_ref` already frozen per definition version | t26: the application as at the commit before a rename; a model's default member as at last month, after the change date and as known before the change; a quantity type and unit on a new measure from 2027-01-01 (money the day before); a rollup from 2027-03-01 read by `ul.rollup_ops`; a type change on an account with facts refused (UL422) | Done 2026-12-28 (C0). Open: application and model have the commit clock only, section 12 item 91 (e) |
| 196 | The catalogue tables are the only record. Decision 151's model document is a projection produced from them and read back as change items, never stored as a second record (changes where 151 keeps the document, not its screens or operations) | section 2 "The metadata catalogue" and "The model designer"; built (C4): `ul.model_doc` builds the document (kind, dimensions with tree and default member, and per measure its role, type, unit, rollup, class and meaning card) from the tables; `ul.model_doc_stage` stages only the items that make the tables say what a changed document says (a measure's role in a model is the new item kind `model_account`); gateway `GET /v1/models/{model}` (`ledger.model_get`, with the document's hash) and `POST /v1/change-sets/{cs}/model` (`ledger.model_stage`, refused 409 on a stale hash); a measure's class is set when it is added, and changing the class of one that exists is 151's reshape, refused until built; planned: 151's small operations and screens (C5) | t26: the default's five models read and staged back give no item; a changed Opex document (a new measure with its class and card, a rollup, a measure retired) stages five items and after apply the tables give that document; a class change refused. t02: the five models in each of the four company builds give no item. t23: through the gateway, the document as read stages nothing and a stale hash is refused (409) | Done 2026-12-29 (C4). The packs still write models in the loader's keys; a `model_docs` key is open, section 12 item 91 |
| 197 | A kind registry declares, for each kind of catalogue object, its identity, fields and where each is stored, versioning, effects (words of `ul.link_effect`), policy, editors, actions and lint; definition bodies are validated against their kind's schema when drafted | section 2 "The metadata catalogue"; built: C0's body check (`ul.json_check`, trigger `definition_body_check`) and C3's platform table `ul.object_kind` (19 kinds: identity, fields and where each is stored, versioning, effects, approver, editors, actions, lint; platform data the service role cannot write), read by `ledger.catalogue_kinds` and gateway `GET /v1/catalogue/kinds` (migration 0015) | t26: a materiality body with a missing field, a wrong type and a value outside its enum each refused (UL422), a matching one accepted; the registry holds 19 kinds and refuses the service role's insert; t23 `catalogue_kinds`: 19 kinds with their fields through the gateway | Done 2026-12-28 (C0, C3). The inspector built from a kind's fields is C5 |
| 198 | One change pipeline for every kind of catalogue object: `change_item` on `change_set`; decision 153's model change set and the dimensions work's change request are this one table; activation is an item; pack installs, vendor upgrades, promotion packages and the AI builders produce change sets; catalogue tables take writes only from `ul.cs_apply` and migrations; policy per kind or subtree decides approval; an application can be free before go-live. Amended 2026-12-31 (shared dimensions): library change sets become numbered library versions (244) | section 2 "The metadata catalogue"; built (C1): `change_item` (part 10) on `change_set`, staged by `ul.ci_stage` (application, model, model_dimension, member, member property, attribute, attribute definition, member state, definition activation) and by `ul.cs_add`/`ul.cs_end` for links; the approver signs every item (`ul.cs_fingerprint`); `ul.cs_apply` writes them in item order (`ul.ci_apply`); trigger `catalogue_guard` refuses (UL403) any write to application, model, model_dimension, member, member_attr, member_state, attr_definition and any activation outside an approved change set once the tenant is live; free before go-live. C4: `Loader.apply` on a live tenant stages the pack as a submitted change set (members with their classes, attributes and states, meanings, links of freely changed types, trees, definition activations), so the Essbase and ERP/HR builders' packs arrive as change sets; anything else in such a pack is refused; planned: policy definitions | t26: after go-live a direct member, attribute, application change and activation each refused (UL403), drafting still free; one reorg change set with a new cost centre and its state, a new account, a model's tree, a moved cost centre and a definition activation applies at one commit; its author and an AI agent cannot approve it; items are frozen once submitted; t26 `live_pack_becomes_change_set`: an agent's pack on a live tenant writes nothing until a person accepts its items and a second person approves | Done 2026-12-28 (C1, C4's loader). Policy per kind and vendor upgrades are open, section 12 item 91 |
| 199 | Each change item records the object version it read; at apply a stale item is refused with UL409 naming the item, its value then and now and who changed it, and the preview offers rebase onto current | section 2 "The metadata catalogue"; built (C1): `change_item.base_tx` and `before`; `ul.ci_check` in `ul.cs_apply` (UL409, detail: item, value then and now, who changed it and at which commit); `ul.cs_rebase` re-reads every stale item and sends an approved change set back to submitted (only a rebase may) | t26: two change sets set one attribute; the second to apply is refused with UL409 naming item 1, its value then (none) and now (kg) and Admin; the rebase moves one item, clears the approval; approved again, it applies and the earlier value is kept | Done 2026-12-28 (C1) |
| 200 | A compiled catalogue image per application and metadata commit, built inside the apply (a compile error rolls the apply back), hashed and stored; every Python reader uses the newest image at or before its commit; an approved snapshot pins one catalogue hash; NOTIFY and `ledger.changes` name metadata commits and the objects they touched; SQL keeps reading the tables. Gated by a speed test (compile at most 2 s at 100k members and 200 rules; load at most 50 ms warm, 500 ms cold; at most 50 MB at 1M members). Amended 2026-12-31 (shared dimensions): one image per application and pinned library version (244) | section 2 "The metadata catalogue"; 25-v3.sql section "Metadata catalogue, step C2" (migration 0014): `catalogue_image` (application, metadata commit, hash, body, size, compile time); `ul.catalogue_compile` (dimensions, members and dated properties, account classes, units, link types, the application, models and their dimensions, definitions in force, checked: a default member of its dimension, a tree that arranges its dimension) and `ul.catalogue_publish`, called by `ul.cs_apply`; `ul.catalogue_image_at` and `ul.catalogue_last_change`; `engine/ulp/catalogue.py` (cache by tenant, application, metadata commit); `Engine(s, app, tx)` reads account classes from the image and rates as at tx; `rules.Catalog` reads accounts, types and time balances from it; `snapshot.catalogue_hash`; `ledger.changes` names structure commits; the commit notice stays empty (decision 89: no tenant learns another's commits from it); speed gate `benchmarks/catalogue/` | t26: the image compiled at a change set's commit holds its new member and the image before it does not; hash is the body's; a tree that does not arrange its dimension rolls the apply back (UL422) and leaves the set approved; Engine and the rule compiler read one image at a commit and a newer one after a class change; a warm read under 50 ms; `benchmarks/catalogue/README.md`: compile 0.28 s at 100k members, 4.6 MB, cold 185 ms, warm 23 ms; 46.9 MB at 1M | Done 2026-12-28 (C2). Open: links, trees and the rule graph not in the image yet; 1M-member loads miss the load targets, section 12 item 91 (i), (j) |
| 201 | One catalogue API on the gateway: kinds, objects, search, where-used, history as of, health, actions per object, change sets and items, preview, submit, approve, apply, with the generated client; it replaces the per-block routes designed in 151, 160 and the dimensions work | section 2 "The metadata catalogue"; built (C3): gateway `GET /v1/catalogue/kinds`, `/v1/catalogue/search`, `/v1/catalogue/health` over `ledger.catalogue_kinds`, `ledger.catalogue_search`, `ledger.catalogue_health`, in `api/openapi.json` and the generated client; built (C4): `POST /v1/change-sets` (open: catalogue, model or structure), `POST .../items` (stage), `GET /v1/change-sets/{cs}` (the preview with its fingerprint), `POST .../submit`, `.../items/{item}/decide`, `.../approve` (signs the fingerprint), `.../apply`, over `ledger.cs_*`; `ledger_owner` writes the catalogue tables only through `ul.cs_*` and `ul.ci_*`, whose guards all hold; deciding and approving need a login allowed to approve (until 181's policy); planned: objects, where-used, history as of, actions | t23: kinds, a search for "debtors" finds Receivables by synonym, health lists findings, an empty search refused (422); a meaning drafted, submitted, refused to its author and to a stale fingerprint, approved and applied through the gateway; an onboarding change set refused through the API. t17: the same through the ledger API on a live tenant, and a direct write still refused | Done in part 2026-12-29 (C3 read routes, C4 change set routes). Objects, where-used, history and actions come with C5 |
| 202 | Every catalogue object carries a meaning card: description, synonyms, business owner, example; required on measures and qualifiers before go-live (health warns before); searched by code, label and synonym with PostgreSQL full-text search | section 2 "The metadata catalogue"; built (C3): table `meaning` (description, synonyms, owner, example; one current card per measure or qualifier, closed never edited), `ul.meaning_set`, change item kind `meaning`, pack key `meanings` (`engine/packs/meanings.py`: cards for the default's 99 accounts and 23 dimensions and the four industry packs' 25 accounts and 7 dimensions, Pentatope's "Every measure", 2026-12-28 22:54 UTC), `ul.catalogue_search` (code, synonym, PostgreSQL full-text search over the card); go-live refused while a measure or qualifier has no card (`ul.catalogue_health` errors in `ul.go_live_checks`) | t26: the default has no measure or qualifier without a card; "debtors" finds Receivables by synonym, "cash" by code, "bank accounts" by the card's words, "department" finds CostCentre; go-live refused while one account has no card and accepted once it has one; a card set through a change set is searchable and clears its finding; a direct card once live refused (UL403) | Done 2026-12-28 (C3) |
| 203 | AI changes metadata through the same door as people: agent tools are the catalogue API's read, draft and preview routes; never approve or apply (decision 27); evidence (70) and per-item outcomes (71) extend to change items, so acceptance is measured per agent and kind; the Essbase and ERP/HR builders emit change sets | section 2 "The metadata catalogue"; built (C4): `change_item.evidence`, `outcome`, `decided_by`; `ul.ci_decide` (a person other than the author accepts or rejects an item while the set is submitted; a rejected item is left out at apply and the approver signs the outcomes); view `v_change_item_acceptance` (accepted and rejected items per author and kind); a pack the loader stages carries its source and hash as each item's evidence; built (C4): the agent door is the change set routes: an agent with the capability propose_structure opens, stages, previews and submits; it never decides, approves or applies (refused) | t26: an agent's builder pack of five items; the agent cannot decide an item; one link rejected and left out; acceptance for the agent: link 1 of 2, meaning 1 of 1, member 3 of 3 ; t17: an agent without propose_structure cannot draft, and an agent cannot approve | Done 2026-12-29 (C4) |
| 204 | Model health: lint findings compiled with the image (no meaning, nothing reads a measure, a rule nobody reads, a member in no tree, a required attribute missing), shown in Build with a fix action each; errors block go-live (extends decision 83) | section 2 "The metadata catalogue"; built (C3): `ul.catalogue_health` worked out from the tables now: errors no_meaning and required_attribute_missing (block go-live), warnings measure_unused and member_in_no_tree, each with a fix in words; `ledger.catalogue_health`, gateway `GET /v1/catalogue/health`; planned: a rule nobody reads, findings compiled with the image, fix actions as buttons | t26: health flags a new measure with no card and a new cost centre in no tree; go-live refused on an error; t23 `catalogue_health_lists_findings` | Done in part 2026-12-28 (C3). Rule findings and compile with the image open, section 12 item 91 (m) |
| 205 | One Build workspace: explorer, editors (metadata in the same grid component as numbers, writing change items), an inspector generated from the kind's schema, the change tray always open, health and As of; Explain cites the change item behind a structure step | section 2 "The metadata catalogue"; section 19.17; built (C5, first part): `web/app` Build mode (`src/Build.tsx`): explorer with catalogue search and health; a measures editor that pastes rows (code, type, rollup) into a model's document and stages them as change items (196); the change tray always open (gateway `GET /v1/change-sets`, `ledger.cs_list`) with the preview's items and fingerprint, Submit, Approve this preview and Apply; planned: an inspector generated from the kind's schema, metadata in the grid component, the structure tree (moving a member), As of, and Explain citing the item | `tests/build.spec.ts`: paste three measures, preview six items, submit, the author's approval refused, approve as another person, apply, the model shows them; search finds Receivables by "debtors". t23: the tray lists an open set and not an applied one | Done in part 2026-12-29 (C5). The rest of the workspace, section 12 item 91 |
| 206 | A vendor upgrade of the default or a pack is a three-way change set (old default, new default, the customer's extensions), previewed like any other change set, so a default extended and never edited survives an upgrade | section 2 "The metadata catalogue"; built (C4): `ul.vendor_upgrade` checks both manifests against published releases and that the base is installed, then merges the model documents in the manifests' `model_docs` three ways per measure and field: changed by the vendor only, staged; by both, a conflict item (marked in its evidence) that applies only if a person accepts it; measures the customer added are never touched; applying records the new release's install (`change_set.source`) | t26: release 2 changes a measure the customer edited (a conflict item, left out without acceptance, so the customer's rollup stays), changes another (taken) and adds a measure; the customer's own measure survives; an upgrade from a version not installed is refused | Done 2026-12-29 (C4) for model documents. Link types and definitions a pack declares are still installed by `ul.vendor_pack_begin`, section 12 item 91 |
| 207 | A lens on every read: the structure argument (175), an ordered list of unapplied change sets and a perimeter, so the same leaf facts read through another closure and other properties with nothing copied (Pentatope's "Core and differentiators", 2026-12-28 11:48 UTC; section 2 "Master data"). A lens is a saved definition (kind `lens`) or an argument, shown in words in the context bar; sets apply to the overlay in order and two touching one object are both shown and marked; it reads with the reader's access before the change (118). Decision 183's pin is a saved lens | section 2 "Master data"; `ledger.grid_view` takes `{"lens": {"with": [change set, ...]}}` and reads through open requests' structure in order (`ul.grid_tree` and the grid's closure read `ul.links_at_sets` and `ul.closure_lens`: the main line less what any set ends, plus what the sets add, the later set winning where two give a member a parent in the same tree; the sets pass as the transaction setting `ul.lens_cs`; a set named twice is refused), refused with as_was; the page's structure names the set and the grid screen has a Lens picker and says "with <request> (status)"; gateway `GridView.lens`; migrations 0039 and 0045. Planned: clashes between sets marked on the page, the perimeter (210), the saved `lens` kind, `ledger.pivot` and reports, the closure cache taking change sets, a context parent read through the lens | t25: a draft request moving one cost centre makes its group read without it through the lens and unchanged without; the page names the lens; nothing is applied; a lens with as_was and an unknown set are refused; two sets read together leave both moved cost centres out, and where two sets move the same one the later in the list wins; t23 a grid through an imported request names it and leaves the moved cost centre out; the grid's browser test. Planned: t27 a lens with two draft sets; the reader without access gets the consolidated figure withheld | Part built (several sets in order on grids, 2026-12-30); clashes marked, perimeter, saved lenses and reports not yet. Section 12 item 93 (MD2) |
| 208 | Compare structure: any grid or report shows Today, After and change per basis, and every change set's preview gains "before and after by basis" (the last closed year of actuals restated, the current budget, the latest forecast) at the top two levels of each tree the set touches, so the approver sees business totals and not only link changes | section 2 "Master data"; `ledger.grid_view` takes `{"compare": {"with": [change set]}}`: it reads the page through the request (207) and then today's, and adds `compare` with the after value and the change of every cell today's page shows (no change where a side is missing, never read as zero), the cells that change and the rows only the request shows; gateway `GridView.compare` and `GridPageV2.compare`; the grid screen's "Compare with today" marks each changed cell and gives its after value and change in the cell's title; migration 0040. The preview's part: `ul.cs_basis` in `ledger.cs_preview` (`by_basis`): for each tree a set moves whose dimension a claim names in a slot, at the top two levels on the set's date, the net result (revenue and expense, per unit) of the last fiscal year of actuals ended before the set's date, the plan and the latest forecast of its year, before (today's structure) and after (through the set), with the change; a side with no claims has no value and no change; migration 0055. Planned: Today, After and change as columns per basis on grids, reports | t25: today, after and change of a group a draft request moves a cost centre out of, the moved cost centre today only, the request named and the changed cells counted, today's values the plain page's; t23 today against the imported request through the gateway; the grid's browser test. Planned: t27 the Americas reorg by basis with group totals unchanged; t25 the preview's by basis moves the cost centre's plan out of its group and into the other, missing (not zero) where that group had no figure in that unit, the top of the tree unchanged | Part built (per cell on grids, the preview's by basis, 2026-12-30); columns per basis on grids and reports not yet. Section 12 item 93 (MD2) |
| 209 | A change set that changes properties (statement class, rate type, time balance, a rule) is previewed through a preview image (200) and the calc worker (158) on the compared slice only, cached by (set fingerprint, slice) and dropped when the set changes or applies. Gate: 3 bases x 12 months x 5,000 rows read in at most 2x the live read; if not, After shows structure moves at once and property effects at the top two levels, saying so | section 2 "Master data"; planned: preview image by fingerprint, calc worker slice request | planned: t27 a reclass of one account from expense to revenue moves operating profit in After only; benchmark of the gate | Not yet. Section 12 item 93 (MD3) |
| 210 | Perimeter is derived from ownership links, live or in the lens, never typed: as reported, continuing (drops entities whose disposal is in the lens or held for sale from a date), like-for-like (only entities in scope through both compared periods), pro forma (acquired entities for the whole period, pre-deal months from the deal leaf, 211) | section 2 "Master data"; planned: perimeter on the lens, entity scope per date from ownership | planned: t27 the Brasil disposal reads 3,900 as reported and 3,600 against 3,420 continuing; the Gulf acquisition reads pro forma growth from the deal leaf | Not yet. Section 12 item 93 (MD2) |
| 211 | Deals before close: the target's history and its own budget load through the crosswalk into Projected › Deals › <target> leaves (138), never Observed; facts on proposed members are allowed only in a projected leaf whose lens includes the set that proposes them, and decision 180's lifecycle refuses them everywhere else; the acquisition record is drafted in the set; at close the set applies and actuals load from the close date | section 2 "Master data"; planned: deal leaves under Projected, the proposed-member check reading the leaf's lens, Deal room page | planned: t27 Gulf Offshore's 2026 P&L loads into its deal leaf and is refused in Actual; at close goodwill 400 + 76 - 380 = 96 matches the drafted record | Not yet. Section 12 item 93 (MD3) |
| 212 | Merge and split hand history to successors in the SQL read path, not only in Python (`Engine.by_derived_range`): a merge reads the merged members' facts under the survivor in as_is reads; a split divides by fixed shares or a driver measure per period declared on the lineage link (largest remainder); a plan on successors is built in a lensed leaf | section 2 "Master data"; built with decision 175's second part: `ul.successors` and `ul.grid_view_lineage` hand a merged or split member's facts to its successors in grid reads as of a date or as is (fixed shares on the lineage link, split by largest remainder), and as_was keeps them where they were booked. Planned: a split by a driver measure per period, lineage in `ul.links_at` and the closure, `ledger.pivot` and reports, a plan on successors in a lensed leaf | t25: a split 70/30 hands February on by its shares, largest remainder; a merge from 1 May hands the merged cost centre's February to its survivor in the other group as of June, and as_was keeps it under the group it was booked in. Planned: a driver split; pivot and reports | Part built (grid reads, fixed shares and merges, 2026-12-30); driver splits and the other reads not yet. Section 12 item 93 (MD3) |
| 213 | One property definition for every property of every member or link, a kind in the registry (197): applies to a role or a dimension; type text, decimal with unit (never float), percent, date, bool, list, multi-list or member; source value, inherit along one named primary tree, or rule; checks (allowed values, live lists from a member set, range, required when, unique within, code format, set only at creation, cross-checks); contextual properties. A platform minimum per role (account, entity, cost centre, any dimension) is marked platform and may be tightened, never loosened, renamed or removed; `account_class` stays where it is and is named through it; time balance and normal sign default from the statement class. Amended 2026-12-31 (shared dimensions): a property's value scope is org, application or model, with an overridable flag (241) | `attr_definition` gains `checks` (min, max, format, unique, set_once), `source` (value, or inherit along `inherit_tree`), `default_value` and `platform`; types gain percent and decimal; `ul.attr_definition_guard` lets a definition change only by tightening (its code, dimension, type and source never change; a platform one may be narrowed and never widened or loosened, and none is deleted); `ul.attr_value_check` checks every typed value as it is written; change item `attr_definition` `set` tightens through a change set; loader keys `checks`, `inherit`, `default`, `platform`, `required`; migration 0035. Planned: the `property_definition` registry kind, multi-list and member types with live lists, required when, cross-checks, contextual properties, the platform minimum per role | t27 (new): a percent with range 0 to 1 refuses 1.2 and a word; a code format, a unique value and a set-once value are each refused when broken; a platform list narrowed is accepted and widened refused; a required platform attribute may not be loosened; a definition's type never changes and none is deleted | Part built (checks, platform tightening, 2026-12-30); the registry kind, contextual properties and the platform minimum not yet. Section 12 item 93 (MD0) |
| 214 | Values resolve at apply, never on read: typed, then the source (inherit or rule), then the default; `ul.cs_apply` writes a dated row with its origin (typed, inherited from an ancestor, rule version, default, source system, proposed) and adds follow-on items in the same set for every member whose result changes. A live rule reads member fields and properties, never facts; a typed value that disagrees with its tree is a health finding (204) | `member_attr.origin` (typed, inherited, default) and `origin_member_id`; `ul.attr_resolve` (each member without a typed value takes its nearest ancestor's typed value in the named tree, else the default, piecewise between the dates where the tree or a typed value changes, through a change set for a preview), `ul.attr_reresolve` (writes the result as dated rows with their origin from a date, returning the members changed), `ul.cs_resolve` called from `ul.cs_apply` for every inherited attribute whose tree or typed values the set changes, `ul.attr_resolve_all` for direct loads, `ul.cs_follow_ons` in `ledger.cs_preview` and the change tray; migration 0035. `ul.health_typed_values` (in `ledger.catalogue_health`): a typed value of an inherited attribute that differs from its parent's typed or inherited value is a warning that offers to clear it; migration 0046. Planned: rule sources, follow-on items staged in the set (today the preview lists them and apply writes them) | t27: a leaf inherits its group's region and a member with no typed ancestor takes the default; moving a leaf on 1 Apr is previewed as one follow-on and changes its region from 1 Apr and not before, members not moved keep theirs; a group's new typed value on 1 Jun flows to its members from 1 Jun; history at an earlier commit is kept; the preview writes nothing. Planned: 1,204 statement classes; a cost centre typed a region other than its group's from 15 June is a health warning on 30 June naming both values, and not on 14 June | Part built (inherit along a tree, default, the health finding, 2026-12-30); rules and staged follow-on items not yet. Section 12 item 93 (MD0) |
| 215 | Select, act, preview, stage: a selector in the one expression language (225) or a pasted list or clipboard, an action (set, set by formula with case and a lookup table, clear to inherited, copy, make it the rule), a preview (counts, sample, follow-ons, checks, lens compare) and one `change_op` holding one change item per member (198); the selector runs again at apply and a different match is refused with UL409 naming the difference; load files use the same items with keywords and a status per row. Targets, not measured: select 50,000 in 300 ms, preview in 3 s, apply in 10 s | `change_op` (selector, action, matched count, hash and codes, author and actor kind, evidence) and `change_item.change_op`; `ul.cs_stage_op` and `ledger.cs_stage_op` stage one item per member a selector (225) or a pasted list ("list:" and codes or labels; an entry naming no member is refused, named; kept as the selector code in (...)) picks on the set's date: set an attribute, set it by a formula (a case of conditions in the selector language, each with its value, and an optional else; a member meeting none is left as it is without one), clear it to inherited (214), copy it from another attribute of the same member, set it from a lookup table keyed by member code (a table that leaves out a selected member is refused, naming it), or retire the members; `ul.cs_ops_check` in `ul.cs_apply` runs each selector again and refuses a different match with UL409 naming the members added and gone; `ledger.cs_preview` lists the operations; gateway `POST /v1/change-sets/{cs}/operations`; the Structure workspace stages a move from its Select box; migration 0037. Planned: the clipboard on the screen, make it the rule, the preview's counts, sample, checks and lens compare, load files with keywords and a status per row, member properties such as the statement class, the 50,000-member targets | t27: one operation stages an item per member that region = EMEA picks; a member that comes to match before apply makes the apply refuse, naming it; staged again it applies from its date; a clear operation returns the values to inherited; a pasted list of two codes and a label stages three members, one naming no member refused; a formula's case sets EU on the cost centres it matches and leaf on the rest; a copy, a lookup table (and the refusal of one that misses a member) and a retire, each from its own date; t23 an operation through the gateway is previewed with its match and links; the Structure screen's browser test stages a move. Planned: t27 50,000 accounts by two operations | Part built (set, set by formula, clear, copy, lookup table, retire, move under, level in and out, pasted lists, 2026-12-30); make it the rule, the clipboard, load files and the targets not yet. Section 12 item 93 (MD1) |
| 216 | Hierarchy operations are the same operations on trees: move under, reparent by rule or table, insert or remove a level, merge into, split into, sort, copy a subtree to another tree, rebuild from attributes, retire, rename by pattern, add like (a new member copied with its properties and placement) | Move under: an operation (215) whose action is `move_under` {parent, tree} stages one `ul.cs_move` per selected member in the set; the moved members inherit from their new parent at apply (214); migration 0037. Insert a level: `insert_level` {tree, code, parent} adds the new member under the parent and moves the selected members under it; remove a level: `remove_level` {tree} moves each selected member's children to its parent, ends its own link and retires it (a member and its parent in one selector are refused). Retire: `retire` (215). Reparent by a table: `reparent` {tree, table of member to parent} (a table that leaves out a selected member is refused). Add like: `add_like` {code} adds a member copied from the one member selected, with its typed properties other than labels and unique ones and its place in every tree of the dimension. Rename by pattern: `rename` {attr, pattern, replace} rewrites a label set's value by a regular expression (the code never changes, 184). Copy a subtree: `copy_subtree` {from_tree, to_tree, parent} places each selected member (under the parent, or at the top) and every member below it in the other tree as in the source. Planned: reparent by rule, merge into, split into, sort, copy a subtree, rebuild from attributes, | t27: children of one group moved under another from 1 Oct by one operation, the old group empty from that date and unchanged before, and the moved members inheriting the new parent's region; the Structure screen's browser test. a level inserted under a group from 1 Dec and removed again from 15 Dec leaves the tree exactly as it was, the inserted member retired. a second group's cost centres reparented by a table, one left out refused; a cost centre added like another takes its parent and note but not its unique legacy code; a label set renamed by a pattern changes the one member it matches; a group copied to a second tree has the same members under it as in the first. Planned: t27 1,200 cost centres reparented by a table | Part built (move under, reparent by a table, insert and remove a level, retire, add like, rename by pattern, copy a subtree, 2026-12-30); merge, split, sort and rebuild from attributes not yet. Section 12 item 93 (MD1) |
| 217 | AI in master data goes through the catalogue API's read, draft and preview routes only (203): plain words to an expression shown and tested on sample members, classifying new members with evidence and confidence (70, 71), drafting a deal's crosswalk as items, explaining a lens compare citing only the table (24), lint, a read-only explorer, plain-language guidelines as advisory findings. The actor kind stays on every item after a person edits an agent's draft; no AI or email approval (27) | section 2 "Master data"; planned: agent tools on the catalogue routes, actor kind on `change_item` | planned: t27 an agent's selector draft is shown with its test; the agent's approve call is refused; an edited draft keeps actor kind agent | Not yet. Section 12 item 93 (MD5) |
| 218 | Source systems and the crosswalk: each member keeps dated (source system, source key) rows and the source's golden id; each property names its owner system; a value from a source that does not own the property is a finding and a source label, never an item; accepted matches are remembered per source | section 2 "Master data"; `attr_definition.source_system_id` (a label set that holds one source system's keys, the crosswalk) and `owner_system_id` (the system that owns the property); `ul.member_by_source` and `ul.map_inbound_member` (a load's map step: the one mapping table first, then the source's keys; the `Stager` uses it); `ul.source_value`: a value from the owner, or for a property no system owns, is staged as an item, a value from another system is a `source_finding` and, for a label, kept in that system's label set; loader keys `source_system` and `owner_system`; migration 0048. Planned: the source's golden id, accepted matches remembered per source (219), findings on the health board and the member page, feeds (220) | t27: HR's name for a cost centre HR owns is an item; the ERP's name for it lands as the ERP key label and a finding, not an item; a load finds the member by the ERP key from that date, case ignored; a source label set takes a label only | Part built (crosswalk label sets, owned properties, findings, 2026-12-30); golden ids, remembered matches and the screens not yet. Section 12 item 93 (MD4) |
| 219 | Match before add and before import: candidates by source key, code pattern and normalised name, ranked with AI; accept, reject or skip; auto-accept and auto-exclude scores still land as items a person approves; merge, map and deduplicate are three uses; a duplicate found later is merged by a lineage link, so unmerge ends one link | section 2 "Master data"; `ul.norm_name`, `ul.norm_code`, `ul.match_candidates` and `ledger.match_candidates` (by a source key 100, a label equal once normalised 90, the code's pattern 70, on a date), gateway `GET /v1/members/match`; migration 0049. Planned: ranking with AI, accept, reject or skip and the auto scores as items, the match step in the change set and imports, lineage kind merge and unmerge | t27: adding "Freight & Haulage" finds "Freight and haulage" (90); a code written in capitals with dashes finds its member (70); a source key ranks first (100); nothing like it finds nothing; t23 the gateway's match. Planned: t27 a merge and its unmerge leave the facts where they were | Part built (candidates, 2026-12-30); AI ranking, decisions, the match step and merges not yet. Section 12 item 93 (MD4) |
| 220 | Inbound master data feeds: a registered source (file, pull from a hub's API, pushed change events) runs land, map, identify, diff, authority and policy into one change set per run; hub merges become lineage, end dates and deletes become retirements (delete handling off, safe or forced); unknown columns are reported; a feed may be scoped to one branch; pending hub records are never taken; new members from an owning source arrive active under Unassigned (179) with a placing task. Decision 185's import gains column mapping with a confidence per column, defaults, row filters and a rejected-rows file | section 2 "Master data"; planned: feed definition over staging (79), mapping definition, `ledger.feed_run` | planned: t27 a daily HR feed with 14 differences yields one set: 3 new under Unassigned and 2 renames auto-applied by policy, 7 owner moves and 1 tree move waiting | Not yet. Section 12 item 93 (MD4) |
| 221 | Domains, roles and workflow: a domain has an owner and stewards; function roles (request, steward, approve, audit) are separate from data access; a change set gains collaborators, send back, reject with reason, recall, withdraw approval and per-item accept or reject; an edit after approval clears it; frozen after final approval. Policies name a method (parallel, serial, ownership with old and new owner on a move, management chain), filters, reminders, escalation on timeout and deadlock (found at submit) and delegation, with the policy plan shown before submit; the author and agents never count; turning a policy off never approves what waits. Replaces the single `approved_by`. Amended 2026-12-31 (shared dimensions): library stewards by subtree; application owners adopt (244, 252) | section 2 "Master data"; planned: `domain` kind, policy definition extending 181's, `change_set_approval` rows | planned: t27 a move needs the old and new owners in parallel; an edit after one approval clears it; a policy turned off leaves the set waiting | Not yet. Section 12 item 93 (MD5) |
| 222 | Approval by money: a policy may route on the lens's priced effect, such as a change moving more than 500k of budget or reported EBITDA between segments needing the segment controller and more than 5m the CFO, with thresholds from the `materiality` definition (73); the owner of the touched subtree stays the floor | section 2 "Master data"; planned: money conditions in policy filters reading the preview's compare | planned: t27 the Americas reorg (1,044k out of Ops-EU) routes to the subtree owner and the EU segment controller and not the CFO | Not yet. Section 12 item 93 (MD5) |
| 223 | Structure assertions: master data rules written as tests in the rule language's test form (161), such as every leaf under Ops-US has country US, or a reorg never changes the group total of any basis; they run on every preview and nightly, with a severity per stage (226) | section 2 "Master data"; planned: `assertion` kind, run in `ul.cs_preview` and the nightly job | planned: t27 moving CC-4100 (country DE) under Ops-US fails the country assertion with its fix action; the group-total assertion passes on three bases | Not yet. Section 12 item 93 (MD5) |
| 224 | Master data reconciled with the numbers and the sources, nightly: codes a load booked that SolidiFi does not know (79), members with no data for 18 months, actuals on a member a source retired, members with data under Unassigned, and drift between each feed's last state and SolidiFi's trees; shown on the health board (204) with a fix action that becomes an operation, plus open requests by owner and age and governance measures (cycle time, stage time, aging, exceptions, automation rate) | section 2 "Master data"; `ul.md_reconcile` and `ledger.md_reconcile` (on a date, for each dimension a claim names in a slot: members with no claim in 18 months of periods, with retire as the fix; claims in a period ending while the member is retired; claims on a member in no tree, read under Unassigned (179), with a placement as the fix; each fix an operation (215)); migration 0052. Planned: codes a load booked that are unknown (79), actuals on a member a source retired (218), feed drift (220), open requests by owner and age and governance measures, the nightly job and the health board | t25: a new cost centre with no data is found with a retire fix, a cost centre with recent data and a group are not; a cost centre retired from January with data in P01 is found, and not once it is active again. Planned: t27 a load booking CC-4999 yields a finding whose fix stages an add | Part built (three checks with their fixes, 2026-12-30); unknown load codes, feeds, governance measures and the nightly job not yet. Section 12 item 93 (MD6) |
| 225 | One expression language: the rule language (161) extended with member fields (code, name, labels, level, leaf, parent, ancestors, origin, state, changed since) is the only language for selectors, property rules, checks, assertions, policy conditions, feed filters, survivorship and naming; data conditions only in one-time selectors | `ul.sel_tokens`, `ul.sel_parse` (a selector into a tree: member fields code, name, label(set), level, leaf, parent, ancestor, state, any attribute and origin(attribute); = <> < <= > >= like in, is [not] missing; and, or, not, brackets; changed since a date (properties, state or tree place written by a commit on or after it); the set functions member, children, descendants, idescendants, leaves), `ul.sel_sql` (SQL written only from the tree, names looked up, literals quoted), `ul.member_select` and `ledger.member_select` on a date and a tree; gateway `GET /v1/members/select`; the Structure workspace's Select box; migration 0036. migration 0053 for changed since. Planned: data conditions in one-time selectors, the same selectors in bulk edits (215), policies, feeds, survivorship and naming, and the rule compiler sharing the parser | t27: leaves under a group, the set functions, an inherited property on a date, a value's origin, code patterns with brackets and not, level and in each select what the tree and the values say; a broken selector names its fault, an unknown attribute and text outside the language are refused, and a quote inside a value stays a value; t23 the gateway selects through a selector and refuses a broken one; the Structure screen's browser test. Planned: t22 the rule compiler reads the same selectors; a bulk edit and a feed filter by the same expression; changed since today picks the members written today and changed since two days ahead picks none; changed since needs a date | Part built (selectors with changed since, 2026-12-30); bulk edits, policies, feeds and the rule compiler's use not yet. Section 12 item 93 (MD0) |
| 226 | Validation by stage: each check and assertion has a severity per stage (warn at submit, error at approve), acknowledged warnings are recorded with who and when, "my issues" lists a person's open findings, and duplicate codes are checked across all open change sets | `ul.cs_findings` (value_check from `ul.attr_value_problem`, duplicate_code across open change sets, required_missing), `check_severity` with `ul.check_severity` (an application's own off, warn or error per stage, else the platform's: a refused value is an error at both stages, a missing required attribute warns at submit and stops an approval, and a duplicate across open requests warns, since the other request may be withdrawn), `ul.cs_stage_gate` in `ul.cs_submit` and `ul.cs_approve`, `cs_ack` with `ul.cs_acknowledge` (a warning only, recorded with who, when and a note), `ul.my_issues`; `ledger.cs_acknowledge`, `ledger.my_issues`, findings in `ledger.cs_preview` and the change tray with an Acknowledge button; gateway `POST /v1/change-sets/{cs}/findings/{item}/{check}/acknowledge`, `GET /v1/my-issues`; migration 0038. Planned: assertions (223) and property checks such as required when and cross-checks as findings, severities per check in the catalogue | t27: a set's findings with their severity at submit; an error stops the submit and cannot be acknowledged; an acknowledged warning is recorded with who and the note; my issues lists the open ones; warnings let a submit through; an application that makes a duplicate an error at approve is refused there, and a missing required attribute stops an approval; an application's own severities let it through; t23 a duplicate across two requests is a warning, acknowledged through the gateway, and leaves my issues | Part built (three checks, 2026-12-30); assertions and catalogue-defined checks not yet. Section 12 item 93 (MD1) |
| 227 | Certification by owners: each period a policy names (quarterly by default), the owner of a subtree or domain gets every change since their last certification from the two clocks (structure, properties, access, with who approved each) and attests it or raises a question; the attestation is the owner's own act, never an agent's (27), and either answer is recorded with the diff's hash (Pentatope's "Write all six", 2026-12-28 13:13 UTC; section 2 "Master data") | section 2 "Master data"; `owner_certification` (tree, subtree top, the commit window, the diff's hash and count, attested or a question with its note, who, when); `ul.cert_diff` (since the owner's last certification of the subtree on today's tree: structure links added or ended, typed property values, responsibility links, each with the request that applied it and its approver, or loaded), `ul.certify` (the subtree's owner or someone above it; an agent refused), `ledger.cert_diff`, `ledger.certify`, gateway `GET` and `POST /v1/trees/{tree}/members/{root}/certification`; migration 0050. Planned: the period a policy names and reminders, a domain's subtrees (221), the screen | t27: the first diff of a group lists structure, property and access changes with their approvers and loads; an agent and a person who does not own the group are refused; a question needs a note; the owner attests with the diff's hash; the next diff holds only the one change applied since, with its request and approver; a question is recorded too; t23 the gateway reads the diff and refuses a certification by someone who does not own the subtree | Part built (diff since the last certification, attest or question by the owner, 2026-12-30); policy periods, domains and the screen not yet. Section 12 item 93 (MD6) |
| 228 | A consumer registry and outbound changes: a registry says which systems, extracts and reports read each domain, so every preview lists what a change reaches; each consumer gets incremental extracts with an action code (add, change, move, retire) since its own watermark, or a flattened extract with one column per level, and every run is recorded with what it sent | section 2 "Master data"; `consumer` definition {system, dimension, tree}; `ul.cs_consumers` and `ledger.cs_consumers` (the consumers a change set reaches, for its preview); `ul.consumer_changes` (since the consumer's watermark: add, move, retire and change, each with its parent or detail and commit), `ul.consumer_run` and `ledger.consumer_run` (record what was sent in `consumer_run` and advance the watermark), `ul.flat_extract` (one column per level); gateway `GET /v1/change-sets/{cs}/consumers` and `POST /v1/consumers/{consumer}/runs`; migration 0051. Planned: systems, extracts and reports per domain (221), extract files and delivery, the consumers on the preview screen | t27: a reorg's preview names the ERP extract; that consumer's next run sends 2 moves and 1 add, each under its new parent, and its watermark advances; a second run sends nothing; the flattened extract lists the new member under its levels; t23 a run of an unknown consumer is refused through the gateway | Part built (registry, changes since a watermark, runs, flattened extract, 2026-12-30); files, delivery and domains not yet. Section 12 item 93 (MD6) |
| 229 | Structure freeze windows: like `data_lock` for numbers (174), recurring and fiscal-aware, per domain or tree, with named exemptions (a role, an emergency policy with its own approvers); a set touching a frozen object can be drafted and submitted but not applied, and is validated again on release before apply. Amended 2026-12-31 (shared dimensions): freeze windows apply per application to pin moves (244) | `freeze_window` definition {dimension or tree; from and to, or recurring period_end with days before and after every period end of the application's calendar; exempt_role}; `ul.cs_frozen_by` (the windows and members holding a set on a day) and `ul.cs_freeze_check` in `ul.cs_apply` (UL423, naming the window, the member and when it closes); migration 0043. Planned: per domain (221), an emergency policy with its own approvers, the windows on the preview and the Structure screen | t27: a set touching a frozen dimension is drafted, submitted and approved but not applied while the window is open; the window and the member are named; a person given the exempt role applies it; a recurring period-end window on a tree holds a move three days before a period end and not mid-period, and a set that touches no link of the tree is not held | Part built (one-off and period-end windows on a dimension or a tree, a role's exemption, 2026-12-30); domains, emergency policies and the screens not yet. Section 12 item 93 (MD6) |
| 230 | Domain packs, built once the core runs on a first customer: for a company with no hub, a pack per domain (chart of accounts, legal entities, cost centres, products, projects, assets) with its minimum properties, checks, assertions, roles, policies and freeze calendar, extended and never edited, upgraded three-way like the default (206) | section 2 "Master data"; planned: packs in the pack format | planned: a cost-centre pack loads with its assertions and policies, a customer extends a property, and a pack upgrade keeps the extension | Not yet, later. Section 12 item 93 (MD7) |
| 231 | Master data screens beyond the core, built once the core runs on a first customer: the Deal room (the set, the record draft, the deal leaves, the crosswalk, the three lenses), the health board (224), the master data inbox (mine, unclaimed, due, coloured by age) and the two-clock tree compare (a tree as of two dates or two commits side by side), in the Build workspace (205) | section 2 "Master data"; planned: web screens over the catalogue API | planned: browser tests per screen | Not yet, later. Section 12 item 93 (MD7) |
| 232 | A new organisation starts empty: only what every organisation needs (its people, reporting currency, calendar and fiscal years, one application, the dimensions Entity, Account, Flow and Origin, one flow and one origin, entity currency, a file source and the plan-lines contract). Everything else (its own dimensions, measures, models, rules, contracts, people's scope and plan data) comes through the platform's normal paths, with no code or SQL per organisation; the default model (11) is a template it may pick (Pentatope, 2026-12-30) | `ulp/onboard.py` `create_org` (an organisation document: `template`, `model` in the pack format, `plan_files` through the stager (79)); `engine/tests/orgs/*.json` | t28: a software company (Larkspur Software) and a manufacturer (Ridgeline Components) built from empty with their own dimensions and models, and one (Harbor Analytics) that picked the default; an empty organisation opens with only the essential dimensions | Done (G1) |
| 233 | Explore opens an application with no grid chosen: every dimension of the application is in the point of view at its top, Account on rows and Period on columns, the scenario with the newest data and its fiscal year; any dimension (Model and Scenario too) moves to rows, columns or the point of view, its tree opens one level at a time, and every model of the application reads in one grid | `ledger.explore_catalogue`, `ledger.explore`, `ul.explore_dims/_members/_defaults`; gateway `GET /v1/apps/{app}/catalogue`, `POST /v1/apps/{app}/query`; screen `web/app/src/Explore.tsx` | t28 (catalogue, default view numbers, pivots, refusals); browser tests explore_larkspur, explore_ridgeline, explore_harbor | Done (G1) |
| 234 | A cell whose measure does not carry a dimension shown off its top reads as not applicable (`·`), never as zero or blank: the measure's shape is its model's dimensions less the qualifiers it does not allow and less the dimensions a contract drops on the way in; at that dimension's top the measure's value shows | `ul.explore_shape`; state `n/a` with its reason | t28 (cash by department, depreciation by cost centre); the three browser tests | Done (G1) |
| 235 | One page reads in one pass: claims and calculated values at the read's commit are joined to every open tree once, weights applied, time folded (134), rounded half-even, and only rows with a value (or a `·` for a measure that has one somewhere) are kept; a page of three open trees reads in under 300 ms (500 ms on GitHub's shared CI runners, which missed 300 ms twice on 2026-12-31 with no code change; Pentatope's "Raise it for CI", 2027-01-01) | `ledger.explore` (temp tables, one grouped bridge join, `read_ms` in the answer) | t28 speed check (about 110 to 140 ms on each organisation, 3 trees open); browser tests read `read_ms` | Done (G1) |
| 236 | A change reaches the models that receive it on the next read: a save in Explore names the model each cell is typed into (a cell that is calculated or received is refused); a calculation worker listens for commits and refreshes every scenario whose newest calculation is older than its newest claim, for each clearance in use, and the page says "Calculating…" until it is current | `ledger.submit_grid` and `ledger.submit_form` with no grid; `ulp/calcd.py` (LISTEN `ul_commit`); `POST /v1/apps/{app}/cells` | t28 (headcount in Workforce moves salaries, benefits and cash payroll after catch-up); the three browser tests save a headcount and read the moved numbers | Done (G1) |
| 237 | Dimensions, members, org trees and org property values belong to the organisation (tenant library), not to an application. An application may own local dimensions and trees and promote them to the library later without data loss. Dimensions are structural or operational, with different change policies (Pentatope, 2026-12-31) | section 2 "Shared dimensions"; `ul.dim_def` (the dimension: one row per organisation and code, `owner_application_id` null for a library dimension, set for an application's own), `ul.dim` now a view over `dim_def` and `app_dimension` so every reader keeps working, `ul.library_dimension` (a dimension in the library before any application binds it), `ul.library_dimensions` (the library as one list: owner, members, every binding with its slot), `ul.dim_write` (a write through `ul.dim` that would make a second dimension with a code the library has is refused and names the one there), `ul.dim_guard` (promotion to the library only, never back); migration 0058. Planned: the structural or operational class; the Library page (Build bar › Library, `web/app/src/Library.tsx`) over `ledger.library` and `GET /v1/library`: every dimension the person is cleared for, its owner, members and the applications that use it with their claim column, a dimension of the signed-in application opening in Structure; migration 0059 | t29 library: every dimension of an onboarded application is a library dimension; Region sits in the library unbound; a second Entity and a second Department are refused; a local dimension of one application cannot be bound by another until promoted, and never moves back; t29 library_page (ledger.library as a planner: two applications, Department in d1 and d3); browser test library.spec.ts | Partial (SD0, the Library page, 2026-12-31 and 2027-01-01): library, unique codes, local dimensions, promotion, the page and adding a dimension from it (`ledger.create_dimension`, `POST /v1/library/dimensions`, administrators) built; the class not yet |
| 238 | One binding per application and dimension (`app_dimension`): application role, slot, primary and other trees, member scope, input cut, default member, adoption mode and pinned library version; one conformed role per application; dated on two clocks. The claim's six custom slots take their meaning from the binding | section 2 "Shared dimensions"; `ul.app_dimension` (application, dimension, role, slot d1..d10, primary tree, adoption, bound at), `ul.bind_dimension`, `ul.app_dimension_guard` (never removed, a slot never moves, the role follows the dimension's), one conformed role per application (`dim_one_conformed_role` on the binding); the claim's slots read the binding through `ul.dim`; migration 0058. Planned: other trees, scope, input cut, default member, the pinned version (SD1, SD2) and dated rows; the dimension picker: Library › New application (`web/app/src/Library.tsx`) over `ledger.create_application` and `POST /v1/applications`: an administrator names an application, picks its calendar and reporting currency, names its first model (plan, close or report, carrying every dimension the application uses) and its first scenario (Plan unless changed; plan, forecast or actual), so Explore opens the new application; the first model takes typed values (every account nothing sums into in the tree the application reads is an input there), Explore's Empty rows tick shows every line to type into, and Explore looks for the model a measure is typed into inside its own application (migration 0062); each binding names the library's tree for its dimension (`primary_link_type_id`, set by `ledger.create_application` and `ledger.link_dimension` through `ul.library_tree`), which `ul.named_tree` and `ul.explore_tree` read after a model's own tree, so a new application's totals add up and its parents are not typed (migration 0063) and ticks library dimensions, entity, account, flow and origin always come with it, each ticked custom dimension takes the next claim column; and on the Library page links a library dimension to an application in its next free column (`ledger.link_dimension`, `POST /v1/library/links`); before go-live only (after it, the catalogue guard asks for a change set); migration 0060; switching between applications: the top bar's Application picker over `ledger.my_applications`, `ledger.switch_application`, `GET /v1/applications/mine` and `POST /v1/applications/{code}/switch` (an administrator may use every application of the organisation, anyone else only the one their sign-in is bound to; a switch moves the sign-in's binding, so it stays after a reload), Explore opening the signed-in application rather than a fixed one, and Explore saying so when an application has no scenarios yet (one made outside the form); migration 0061 | t29 binding: Larkspur Workforce binds Entity, Account, Flow, Origin, Department and Region from the library and reads the same dimension ids and members; Department is slot 1 in main and slot 3 in workforce; binding twice, removing a binding, moving a slot, slot 11 and a second entity dimension are refused; t29 dimension_picker (a planner refused, an unknown dimension, a bad code, an unknown currency and no first model refused, Larkspur Sales reports in EUR with its Pipeline model carrying every bound dimension, Product in d1 and Region in d2 with the four conformed dimensions, the same code twice refused, Channel linked in the next free column, a planner cannot add or link, linking twice refused); browser test library.spec.ts (the administrator creates Larkspur Sales in EUR with its Pipeline model and Product, then adds Channel and links Channel and Region); t29 switching (an administrator sees three applications, switches into sales and reads its dimensions, Explore opens sales on its Plan scenario with months across and no rows, an application with no scenario says so, switches back; a planner sees only their own and cannot switch; an unknown application refused); browser test library.spec.ts (the administrator switches into Larkspur Sales, opens Explore on its Plan scenario, and back; a planner has no switcher); t29 data entry (with Empty rows and a company chosen Salaries can be typed in sales, the value is kept in sales, nothing lands in main); browser test library.spec.ts (the administrator ticks Empty rows in Larkspur Sales, types Salaries for January, saves, reloads and sees it); t29 account tree (Personnel is Salaries plus Benefits, Revenue is a total, typing Personnel refused); browser test library.spec.ts (Benefits typed under Personnel, Personnel and Operating_Expense show 1,500.00) | Partial (SD0, the Library page and the picker, 2026-12-31 and 2027-01-01): the binding with its slot, guards and the picker built; the picker with calendar, currency and first model, links from the Library, switching between applications, typing into a new application, and its library trees; scope, trees, input cut, pins and creation after go-live not yet |
| 239 | A model narrows its application's binding (tree, scope, input level) and never widens it | section 2 "Shared dimensions"; `model_dimension` now references `app_dimension` (`model_dimension_bound_fkey`); `ul.link_type_check` accepts a dimension bound in the link type's application ("not bound in this application" otherwise); migration 0058. Planned: a model narrowing its application's trees, scope and input level | t29 models_and_trees: a workforce model uses the library Department; a dimension not bound in workforce is refused for a model and for a tree; workforce keeps its own tree over the library Department | Partial (SD0, 2026-12-31): only bound dimensions in models and trees; narrowing not yet |
| 240 | Numbers live on leaves; every tree is a lens on read. Four kinds of tree: primary, alternate org, alternate app (regroups bound org members, never edits an org tree), derived. Eight rules: input on primary leaves; one member once per tree; coverage; every complete tree's grand total equals the others; rollup by account type the same in every tree; dated (actuals as booked, a plan at one tree date); a plan may pin a future tree; ownership on Legal links only | section 2 "Shared dimensions"; planned: `link_type.owner_application_id` (null = org tree); `link_type_check` accepts dimensions bound in the owner application; totals check in health (204) | planned: five trees over one Entity, every complete tree's total equal; an app tree cannot change an org tree | Not yet |
| 241 | Property values resolve model, application, org, inherited, default, with their origin; app-only property definitions; an `overridable` flag; finance-critical account properties are never overridable; every application override needs a reason and a review date; when three or more applications override the same way the assistant drafts a promotion | section 2 "Shared dimensions"; planned: `attr_definition.value_scope`, `owner_application_id`, `overridable` (replaces `per_model`); `member_attr.application_id`, `override_reason`, `review_on` | planned: an override shows its origin and reason; an override on statement class is refused; three equal overrides produce a drafted promotion | Not yet |
| 242 | Economic and voting % are organisation facts on the Legal tree's links; consolidation method and consolidation % are per-application dated relationship values, defaulted from an organisation method catalogue | section 2 "Shared dimensions"; planned: `link_attr` (link, attr, application, value, dated) | planned: JV-7 equity in one application and proportional in another, from one ownership | Not yet |
| 243 | A scenario borrows structure, and so ownership, by pinning a change set through `scenario_setting`, beside its rate, price-case and actuals sources; links get no scenario column | section 2 "Shared dimensions"; planned: `scenario_setting.structure_pin_change_set_id` (extends 183) | planned: Budget 2027 reads a step acquisition; actuals keep the legal truth | Not yet |
| 244 | The library is versioned like code: each applied library change set is a library version with a diff and a per-member history; each application pins a version per bound dimension (lockfile); follow mode moves the pin in the apply only on a CI pass; review mode moves it on the owner's word; rollback moves it back unless the application booked to a member only the newer version has; no cherry-picking; unadopted members show as Unassigned; lag limit and freeze windows (229) per application | section 2 "Shared dimensions"; planned: `library_version`, `app_dimension.pinned_version`; reads of org objects at the pinned version's transaction | planned: a reorg one application follows and another adopts a week later; the same Q1 total once both pin the same version; a pin moved back | Not yet |
| 245 | Library CI: before a library change set applies, every bound application's checks run (trees compile, totals as booked vs restated, rules, grids and load maps resolve, security, workflow units) and return pass, warn or block per application in plain words; a block stops the apply; application owners sign only for impacts on their closed or locked periods, or by adopting. Gate: a change at 100k members bound to 5 applications runs CI in under 2 s | section 2 "Shared dimensions"; planned: `library_ci_result`; the preview of 198 fanned out per application through the usage index (251) | planned: a change that removes a member a saved grid names is blocked for that application only; the 2 s gate | Not yet |
| 246 | Application settings are dated rows with a change rule per key (fixed, from a fiscal year start, from an open period, one way, free, never); only the application code, the calendar choice once data exists and bound roles are fixed at creation; closed periods keep the setting they were closed under | section 2 "Shared dimensions"; planned: `app_setting`; change rules in the kind registry (197) | planned: CTA location changed from the next fiscal year; closed periods unchanged | Not yet |
| 247 | Organisation catalogues for currencies, rate types, calendars and consolidation methods with ownership ranges; applications pick from them, and their settings are not library objects | section 2 "Shared dimensions"; planned: `method_catalogue`; existing currency, rate type and calendar tables become org-level | planned: two applications pick different methods from one catalogue | Not yet |
| 248 | Onboarding merges a customer's per-application copies into one library through the assistant and match (219), before any data, with differences proposed as overrides, application trees or label sets | section 2 "Shared dimensions"; planned: the Essbase builder (16.3) emits library change sets | planned: an Essbase outline and its Planning copy merged with no member lost | Not yet |
| 249 | Actuals loaded once and readable by every application that binds their members, through the image's slot map. Hold: the slot map is designed now so it stays possible; built when a second application is real | section 2 "Shared dimensions"; planned: slot map in the catalogue image (200) | planned: one load read by two applications | Not yet |
| 250 | Default topology: one application per organisation with Plan, Close and Report models; a second application only for a different calendar, a separate security domain (personal data), a different lifecycle or a sandbox | section 2 "Shared dimensions"; documentation of the default; `ulp/onboard.py` creates one application | planned: a new organisation opens one application with three models | Not yet |
| 251 | A usage index: every member, subtree root and property knows which grids, rules, roles, reports, workflows and load maps read it, per application; written when each object is saved and rebuilt in the image compile; library CI checks only what a change touches | section 2 "Shared dimensions"; planned: `member_usage`; extends where-used of the catalogue API (201) across applications | planned: the index agrees with a full compile on every test organisation; a property selector is found by a property change | Not yet |
| 252 | Library stewards by subtree, defaulted from responsibility links; a change spanning branches needs each branch's steward; organisation-wide items (a new dimension, property definitions, platform properties, the method catalogue) stay with the library owner; four eyes; the agent never approves | section 2 "Shared dimensions"; planned: `library_steward`; routing in the policy of 221 | planned: an EMEA move is approved by the EMEA steward; a move across EMEA and Americas needs both | Not yet |
| 253 | One identity per member across source systems: dated label sets per source system in the library; a load from a known source maps itself through its label set; the assistant matches duplicates across sources on onboarding | section 2 "Shared dimensions"; planned: label sets (184) at library level with a source system per set | planned: a GL and an HR file load with no manual map; two codes found as one member | Not yet |
| 254 | Meaning on members: links to a standard taxonomy (an IFRS or US GAAP element on an account, a legal entity identifier, an ISO code); Account first with the 99 default meanings, others later; the taxonomies' licence terms checked before build | section 2 "Shared dimensions"; planned: `member_meaning`; extends the meaning card (202) | planned: a revenue tree checked complete against its meanings | Not yet |
| 255 | An alternate parent's full total shows only to a reader who can see all its leaves; otherwise the cell shows the sum of the permitted leaves with a mark, never computed by subtracting hidden ones (Pentatope's pick, 2026-12-31) | section 2 "Shared dimensions"; planned: the grid's cell state `partial` with the count of permitted leaves | planned: a reader with 3 of 5 entities sees a marked partial total; no hidden number can be derived from two cells | Not yet |
| 256 | No weighted parents in trees: a split across two parents is an allocation rule onto leaves, so every tree stays a plain sum (Pentatope's pick, 2026-12-31) | section 2 "Shared dimensions"; the link core's one parent per tree per date stays; splits through rules (157) | planned: a 60/40 split written by a rule; every tree's total still agrees | Not yet |

---

## 4. Core: 10 semantics and one link table

Each semantic fixes the rules for every link type built on it: what it may connect, whether it may
form a cycle, how weights behave, and which engines read it. A company never adds a semantic. It adds
link types on top of these.

| Semantic | Connects | Weights | Cycles | Engines that read it | Example |
|---|---|---|---|---|---|
| hierarchy | member → member, same dimension, one parent | sign and share | forbidden | aggregation, security inheritance, elimination point, statements | cost centre → parent cost centre |
| ownership | member → member | fraction (economic share); props: voting, method, NCI measurement | forbidden | consolidation, NCI, elimination point, impact | Gulf_Offshore held 80% by Upstream_Holdings |
| mapping | member → member, exactly one at a date | none | forbidden | derived dimension, plan grain, statements, checks | cost centre → function |
| assignment | member → member or principal | must sum to 1 at every date | forbidden | derived dimension, workforce, checks | position → cost centre 60/40 |
| allocation | member → member | sum to 1, or a driver read from claims | allowed, solved reciprocally | allocation, impact | shared services → business units |
| membership | member → member, many to many | none | allowed | checks, security, scope | entity in a tax group |
| equivalence | member → member or principal, one | none | forbidden | elimination pairing, identity | counterparty IC_X is entity X |
| responsibility | member → principal, optional qualifier | none | forbidden | security, workflow, separation of duties | account × entity → preparer |
| dependency | member or definition → member or definition | none | forbidden | impact, critical path | close task needs another task |
| lineage | member → member, same dimension | sum to 1 | forbidden | restatement, history, impact | old cost centre split 70/30 into two new ones |

The link table, as text:

```
link
  link_id, tenant_id, link_type_id ──► link_type ──► link_semantic (one of the 10)
  from:  from_member_id | from_definition_id
  qualifier_member_id                (optional second key, e.g. entity for a recon preparer)
  to:    to_member_id | to_principal_id | to_definition_id
  weight, props (typed by the link type)
  valid      daterange, day level           (business time: when it is true)
  tx_from, tx_to                            (system time: when we knew it)
  change_set_id, cs_op, ends_link_id        (staged change, not yet applied)
  exclusion constraint: no two live rows for the same key overlap in time
```

Two clocks on every link mean the platform can answer "what was the structure on 15 April, as we
knew it at the March close" and "as we know it today". That is what makes restatement, as-was
reporting and approved snapshots exact.

### What a change triggers (decision 33)

Each semantic declares what a change of its links can move. A link type inherits that set or narrows it,
and can never widen it. The impact preview computes only the parts the touched types declare.

| Semantic | Effects it can have |
|---|---|
| hierarchy | eliminations, cta, nci, cfa, mappings, statements, claims, plans, security, checks, definitions |
| ownership | eliminations, cta, nci, cfa, journals, claims, checks, definitions |
| mapping | mappings, claims, plans, journals, eliminations, security, checks, definitions, allocations |
| assignment | mappings, claims, plans, checks, security, definitions, allocations |
| allocation | allocations, plans, journals, checks, definitions |
| membership | mappings, security, checks, definitions |
| equivalence | eliminations, cta, nci, security, checks, definitions, mappings |
| responsibility | security, checks, definitions, workflow |
| dependency | workflow, checks, definitions |
| lineage | mappings, claims, plans, journals, eliminations, checks, definitions |

The words, and the preview part each one gates (`ul.link_effect`):

| Word | Preview part | What it shows |
|---|---|---|
| eliminations | consolidation | consolidated balances, the consolidated entity set, elimination entries |
| cta | cta_by_entity | CTA by entity |
| nci | nci | NCI in equity and income |
| cfa | cash_flow | cash flow lines, acquisitions and disposals net of cash |
| mappings | derived | totals re-keyed through a path of links (segment, function, region) |
| statements | statement | lines of a presentation tree |
| claims, plans | claims_touching | actual, and plan and forecast, claims on the touched members (shown, never moved) |
| journals | journals | journals that move claims booked under the old structure |
| allocations | allocations | what each allocation rule over the changed links lands, by receiver |
| security | access | access granted or removed |
| checks | checks | findings raised or cleared (only checks that read a touched type) |
| definitions | definitions | definitions that reference a touched member or read a changed link type |
| workflow | workflow | critical path of each workflow, and what depends on the touched members |

```
  change set ──► link types it touches ──► union of their effects ──► parts computed
                                                                        │
  verify=True ──► every part computed ──► parts that moved ─ declared ──┴─► 'undeclared' (a finding)
```

In the default, a classification (cost centre to function, location, profit centre; entity to segment) is
narrowed to mappings, claims, plans, checks and definitions: its preview never consolidates. A cost centre
moving entity adds journals and security. A chart of accounts move is narrowed to statements, checks and
definitions. Everything else inherits.

### Which links decide plan input (decision 74)

A plan number may only sit on a combination the links allow. Nobody keeps a list of valid cells: the rules are
read from the link types the application already declares.

| Semantic | Constrains plan input? | Why |
|---|---|---|
| mapping, assignment, membership | yes, when both ends are booked dimensions (`input_check` auto); a pack can switch one off | they say where a member belongs |
| allocation | only if the type opts in (`input_check` on) | a share of cost is not where the member is booked, unless the pack says so |
| equivalence | as a bridge only: a rule from the equivalent dimension holds for the booked one | the same thing under another name |
| hierarchy, ownership, responsibility, dependency, lineage | never | they say how members roll up, who owns, who answers, what follows; lifecycle and access already cover the rest |

The rules each application gets, derived, as t17 checks them:

```
 default (every company)     cc_entity                                CostCentre (d1) -> Entity
                             position_cc                              Position (d4)   -> CostCentre (d1)
                             position_cc > cc_entity                  Position (d4)   -> Entity          when d1 is blank
 oil and gas adds            asset_operator                           Asset (d5)      -> Entity
                             afe_asset                                AFE (d6)        -> Asset (d5)
                             afe_asset > asset_operator               AFE (d6)        -> Entity          when d5 is blank
 Meta-like adds              nothing (its mappings end in dimensions that are not booked)
 Apple-like adds             cc_location, position_location           CostCentre, Position -> Location (d6, promoted by the pack)
                             store_cc > store_channel                 CostCentre      -> Channel (d5)    a store's cost centre only
                             store_cc > store_location                CostCentre      -> Location
                             and the three through position > cost centre
 Anthropic-like adds         model_product                            Model (d5)      -> Product (d2)
                             project_model (optional)                 Project (d3)    -> Model (d5)
                             researcher_run (optional)                Position (d4)   -> Project (d3)
                             and the three paths through them
```

How a line is checked (the claim trigger, `ledger.submit` and `ul.proposal_checks` call the same function):

```
 line: period, entity, account, counterparty, book, d1..d10
   │
   ├─ actual? ── yes ──► never refused (a journal proposal shows it as a flag)
   │
   ▼  for each rule whose two dimensions the line names (and whose middle dimensions it leaves blank)
 quick test: do the first member's own links, valid in any day of the period, reach the second member?
   │ yes ─► allowed                                                   (nearly every line ends here)
   ▼ no
 full test: the first member and everything under it in its trees
   ├─ a member with no link of an optional type, or that is no store ─► not constrained by this rule
   ├─ allowed set = where the links lead + approved exceptions in force that period
   └─ second member in the set, or above or below a member of it ─► allowed
                                         otherwise ─► refused: "line 2: CostCentre CC_OpsUS_00 with Entity OpsEU
                                                       in FY2026 P07 is not a combination the links allow
                                                       (cc_entity: CC_OpsUS_00 goes to OpsUS); an exception is a
                                                       cc_entity_exception link with an end date, approved in a
                                                       change set"
```

An exception is a link too: a membership of an exception type (`input_check` allow) between the same two
dimensions, staged in a change set of kind `plan_exception`, approved by someone other than its author and never
by an agent, with a reason and an end date. When it lapses, the rule applies again.

---

## 5. Universal default and how a company extends it

The default is a template: an organisation starts empty (decision 232) and may pick it. Picked, it gives any business, on day one, with no configuration:

```
Trees (hierarchy):    account, entity, cost centre, product, project, location, book
Ownership:            ownership (entity → investor), counterparty_entity (equivalence)
Mappings:             entity → segment, cost centre → entity / function / location,
                      function → P&L line, location → region, product → segment,
                      position → location
Workforce:            position → cost centre (assignment), person → position (assignment),
                      person → principal (equivalence)
People:               entity controller, cost centre owner, recon preparer, recon reviewer
Allocation:           cost centre allocation (shared services)
Membership:           entity group
Lineage:              cost centre lineage, entity lineage
Accounts:             balance sheet, P&L, IC accounts, CTA, NCI, Goodwill, Investment,
                      Dividend_Income, IC_Diff_BS, IC_Diff_PL, IC_Diff_Dividend, statistics
Flows:                F_OPEN, F_MVT, F_ACQ, F_DISP, F_RECLASS, F_FX, ...
Scenarios:            Actual, Plan, Forecast. Models: Close, Plan
Profit centres:       cost centre → profit centre (required), profit centre → segment, profit centre tree, owner
Counterparties:       kind: customer, vendor, intercompany, partner, other (intercompany exactly when it is an entity)
Close:                9 standard close tasks with hours and "needs" links; workflow close_calendar (critical path)
Controls:             processes (record to report, order to cash, procure to pay, hire to retire); a control
                      covers an account in an entity and sits in a process; Cash, Receivables, Payables and
                      Revenue are key accounts
Rules:                rule_after (a definition runs after another); what a rule reads comes from its body
Checks:               position location agrees with its cost centre; recon separation of duties; pay on a cost
                      centre with no position; IC account against a non-group counterparty or the entity itself;
                      intercompany kind agrees with the entity link; every key account an entity books has a
                      control; a control's account is in its process
```

What the four companies added, by extension only:

| Company | Added link types | Added allocations | Core edits |
|---|---|---|---|
| Oil and gas | asset tree; asset → field → basin; asset → operator; working interest (allocation); AFE → asset (mapping, checked against capex claims); crew → field (assignment); operator of record (responsibility); well tie-in (dependency) | field overhead; joint interest billing | none |
| Meta-like | app tree; app → segment; data centre → location; cost centre → data centre; ad market → region (mapping); engineer's position → product team (assignment); app → capitalised software project (dependency) | infrastructure → apps | none |
| Apple-like | channel tree; store → channel; store → location; store is a cost centre (equivalence); customers and vendors as counterparties; supply plan runs after demand plan (dependency between rules) | components → SKUs | none |
| Anthropic-like | model family tree; model → product; project → model; cluster → location; cost centre → cluster (allocation); customer → tier (mapping); researcher's position → training run (assignment); compute requester and approver (responsibility, kept apart); training run → cluster (dependency) | compute → clusters → models (chained) | none |

---

## 6. How a number is stored, by version state

```
                         WORKING VERSION                         APPROVED / LOCKED VERSION
                         (Actual open, Plan draft)               (close signed, plan approved)

  claims (record) ─────► read through links at a date ─────►    snapshot (content addressed)
                         │                                       stamped with:
                         ├─ aggregation: on read                   rule_set_hash   (rules)
                         ├─ consolidation entries: engine output   structure_hash  (hierarchy,
                         │   (never posted; O_ELIM refused)                          ownership, mappings)
                         ├─ cache: speed only, never the record    rates_hash      (FX rates)
                         │   cleared by operator diff              as_of_tx        (what we knew)
                         └─ TB totals: running sum of claims       structure_basis (as-was or as-is)
                             (exact, rebuildable)
                                                                 = the point-in-time export
  consolidation_record ── frozen at the effective date, read by both sides, never recomputed silently
```

A working number can change whenever a claim, a link, a rule or a rate changes. An approved number
cannot, and its stamp lets anyone prove later which rules, structure and rates produced it.

---

## 7. Consolidation records: lifecycle

```
  ownership change approved (change set)
            │
            ▼
  ul.consolidation_requirements(date) ──► "Gulf_Offshore needs an acquisition record"
            │
            ▼
  ul.record_create(kind, entity, investor, effective, basis, lines, preparer, approver)
     refused if: same person prepares and approves; approver is an AI agent; lines do not
     balance per unit; goodwill negative (a bargain purchase is a gain); no ownership link;
     a live record already exists
     kinds: acquisition, step_acquisition, equity_transaction, loss_of_control, impairment.
     Engine.draft_record(kind, ...) drafts the basis and lines from the ledger; a person approves
            │
            ▼
  FROZEN (version 1) ─── lines written once, hash stored ─── read by consolidation
            │
            │  ul.record_breaks(record) runs on every close:
            │    basis      net assets at the effective date changed (late correction)
            │    price      consideration on the investor's books changed
            │    integrity  a line was altered, or the lines no longer sum
            │    goodwill   negative, net of the entity's other records (impairments)
            │    structure  the ownership link the record rests on was ended
            ▼
  BROKEN ──► ul.record_fix: only "recompute" (new figures, needs a break) or "redate" (date only)
            │
            ▼
  version 1 SUPERSEDED, version 2 FROZEN; history kept, both readable
```

---

## 8. TB totals: write path and read path

```
 writer: insert claims ──► statement trigger ──► tb_write_log  (one row per key per statement)
 writer: retract claims ─► statement trigger ──► tb_write_log  (negative rows)
                                                     │
 merger every 0.5 s: ul.tb_merge()  ──── delete from log, upsert into tb_total, one transaction,
                                         one merger at a time (advisory lock)
                                                     │
 reader: ul.tb_read(scenario, period) = tb_total + unmerged log, one snapshot  ──► exact at any moment

 key: scenario, period, entity, account, flow, counterparty, book, unit, sensitivity
 row security on both tables: entity scope and sensitivity, same rules as claims
 ul.tb_rebuild() recomputes everything from claims (the record) after a restore
```

Measured at 32,197 claims in one period: TB from claims 74 ms, from totals 0.4 ms.

A consolidated read (decision 85) does not sum in Postgres: `ul.tb_cells(scenario, through)` returns the totals and
the unmerged log as they are, under the same raised clearance as `ul.claim_tb`, and the read copies them out in
binary and sums them in DuckDB. At 3.7M claims that is about 1.2 to 1.7 s, parallel scan included, for 857,129 rows.

---

## 9. The 20 platform scenarios

**Done** = supported by the default or by extension and tested. **Partial** = the structure exists
but a piece is not built or not tested. **Not yet** = not built.

| # | Scenario | How the platform carries it | Status |
|---|---|---|---|
| 1 | Joint arrangements | Joint operations: working interest allocation plus joint interest billing (oil and gas pack), and ownership with method proportional (decision 41). Joint ventures: ownership with method equity, equity pickup role | Done (t02 JIB; t13 proportionate) |
| 2 | Segments | entity → segment, product → segment mappings; segment view at a date | Done (t02 Meta-like, t05) |
| 3 | Pillar Two | jurisdiction and GloBE sub-group links, rates as a definition, ETR, SBIE, top-up, QDMTT or IIR (decision 46) | Partial: core computation tested (t13); GloBE income adjustments, deferred tax recast, UTPR and safe harbours not built |
| 4 | Multi-GAAP | book on every claim, adjustment books, GAAP views by membership, statutory entity tree (decision 43) | Done (t13 multi_gaap) |
| 5 | Hyperinflation and change of functional currency | approved entity events, price indexes, close check (decision 45) | Done with limits (t13; events on the first day of a period; no records for a hyperinflationary entity) |
| 6 | IC disputes | IC_Diff lines, elimination points per pair, dividend break check, dispute workflow with owner, status and ageing (decision 47) | Done (t13 ic_disputes) |
| 7 | Transfer pricing | service cost centre to entities (allocation with markup) and a check on what was charged (decision 48) | Done (t13 transfer_pricing) |
| 8 | Account rec ownership | recon preparer and reviewer (responsibility, qualified by entity) | Done (default; separation of duties check) |
| 9 | SOX and separation of duties | approver ≠ creator, no agent approvals on change sets and records; recon SoD check | Done (t03, t07) |
| 10 | Close task dependencies | dependency semantic: default close calendar (task → task with hours), critical path and slack; controls cover key accounts per entity; impact of a change on the calendar in the preview | Done (t01, t03, decision 34) |
| 11 | Driver coverage | allocations by driver read from claims; coverage checks | Done (t02 allocations conserved in all four companies) |
| 12 | Allocation cycles | allocation semantic allows cycles, solved reciprocally | Done (t02 Meta-like reciprocal) |
| 13 | Position control | position → cost centre, person → position, sums to 1 | Done (t01, t04, t05 workforce) |
| 14 | Price, volume, mix | `Engine.pvm` over a quantity statistic and a grouping path (decision 49) | Done (t13 price_volume_mix) |
| 15 | ESG | emissions by scope, operational control or equity share (decision 50) | Partial: emissions only (t13 emissions); no other ESG measures, no evidence trail for assurance |
| 16 | Member readiness | lifecycle states; a member is not ready until its required links exist | Done (t03, t04) |
| 17 | Source chart of accounts changes | lineage semantic (rename, merge, split with shares); as-is reads follow it (decision 39); an ERP chart mapped end to end and reconciled (decision 52) | Partial: rename, merge and split restate reads exactly (t12); an ERP chart is mapped and reconciled (t13); a change in the ERP chart between two extracts is not tested |
| 18 | Carve-out | disposal through change set, gain and CTA recycling | Partial: disposal done (t03); carve-out financial statements not built |
| 19 | Acquisition day one | change set plus acquisition record, goodwill, CFA | Done (t03, t07) |
| 20 | Entity merge | entity lineage plus an approved merger event; consolidation merges the two, intercompany into the merger reserve (decision 40) | Done (t13 merger) |

Count: 16 Done, 4 Partial (Pillar Two, ESG, source chart changes, carve-out), 0 Not yet. Was 9, 6, 5.

---

## 10. Your scenarios

| Scenario | How it works | Proof | Status |
|---|---|---|---|
| Workforce: employee → location → cost centre → function → account | person → position (assignment), position → cost centre (assignment), position → location (mapping), cost centre → function → P&L line (mapping). `ul.workforce` and path maps walk the chain at any date | t01, t04, t05: headcount and pay by location and function; small groups suppressed for privacy | Done |
| T&E booked to the wrong cost centre or location | declared links compared with what claims show (`ul.observe`, `ul.run_checks`) | t01: planted misbookings found, no false positives; t05: 200 of 200 and 500 of 500 found | Done |
| Which level actuals arrive at, where they meet the plan, suggested planning level | `ul.plan_grain` for any pair of dimensions (decision 44; `ul.actuals_grain` is the one-dimension case): per tree level, how many nodes carry actuals, how many are material, how many have a plan, actuals with no plan above, suggested level | t07: Plan covers every cost centre (gap 0); Forecast covers half (gap 6), both counted independently; t13 plan_grain: four pairs on each of four companies equal a reference | Done; the "suggested level" rule (deepest level where 80% of nodes are material) is my heuristic and has not been checked with a planner |
| Process gaps | missing links, members not ready, coverage findings, actuals with no plan, record breaks, dividend breaks | t01, t04, t05, t07 | Done |
| TB and elimination reports | `ul.tb_read` (exact TB at any moment); `ul.ic_elimination_points` (where each IC pair eliminates); engine elimination lines | t07: elimination points agree with the engine for every pair checked | Done |
| AI that finds where eliminations, translation, CTA, CFA and journals are needed | `ul.consolidation_requirements(date)`: for each entity, method, share, translation needed, where CTA arises, NCI, equity pickup, record needed. Graph views for navigation. `Engine.consolidation_journals` drafts the elimination, CTA and cash flow adjustment journals from it as an agent's proposal (section 16.4) | t07: before acquisition says "acquisition record needed"; after a 20% sale says "equity transaction" with NCI; t11 journals: drafts equal the engine to the cent at 4 months, agent cannot approve, stale drafts refused | Done |

---

## 11. Test results on the final schema

All run on PostgreSQL 16 on the one consolidation engine, 2026-12-18, after the open items (decisions 40 to
52): every test t01 to t13 on its own fresh database (three at a time), then t08 at all three sizes, t08 L
again with JIT off, t05 at 50k, each alone. All pass. That run found the currency close check reading every
claim on each consolidated read (3 s at 3.7M claims); it now reads the TB totals, and t13, t01, t07 and t08 L
were run again on the fixed schema (sha256 begins 7a0d125c2755c3a8, 5,157 lines). All pass. After decisions 53 to
61 everything ran again on the schema with the ledger API (sha256 begins fc747c109cbc116e, 5,591 lines): t01 to
t14, t08 at all three sizes and t05 at 50k. All pass. After decisions 62 to 73 (2026-12-19, from the reviews of
schema v7 and of a schema v7 with AI features, and the slots d7 to d10) everything ran again on the schema
with sha256 beginning dff8c440ab5a5b06 (6,096 lines): t01 to t16, t08 at all three sizes and t05 at 50k. All
pass. After decision 74 (2026-12-19, valid plan combinations) everything ran again on a new container, each test
on its own fresh database, on the schema with sha256 beginning e0a923d95b523ead (6,499 lines): t01 to t17, t08 at
all three sizes, t05 at 50k and t17's scale run. All pass. t13 failed once: its plan-grain section planned a cost
centre group in the first entity of the outline, which none of the group's cost centres book to. The new check
refused it, as it should; the test now plans the group in its own entity and passes. The speed test at
18M claims was not rerun this time (its operator path is unchanged by decisions 40 to 52; item 27 in
section 12 says what it does not cover).

| Test | What it proves | Result |
|---|---|---|
| t01 day one | default works with no configuration: TB zero, CTA check, cash identity, balance sheet balances, rounding small; profit-centre P&L, close calendar, controls, counterparty kinds | all pass, 2 of 2 planted misbookings found, 0 false positives; profit-centre P&L equals the cost-centre total; critical path 28 h; 16 controls |
| t02 four companies | oil and gas, Meta-like, Apple-like, Anthropic-like built by extension only, with the four-company examples (decision 37); since decision 51 each pack is installed as a published vendor release | all pass; allocations conserved; core unchanged; 19 planted findings found across the four (payroll, intercompany, AFE, missing control, self-approved compute, untiered customer among them), 0 false positives; every example's figures as built |
| t03 scenarios | reorg, acquisition, disposal, reclass through change sets; what a change triggers (decision 33) | all pass. Every preview run as declared and with verify: 0 undeclared parts, declared output equal to verify output; widening refused; a too-narrow declaration caught; a classification, an allocation share and a close-calendar dependency each computed only their own parts. Acquisition goodwill 451,989,300 = independent figure; acquisitions net of cash and disposals net of cash equal independent figures to the cent (generated data, so the figures move between runs). Disposal gain 53,072,685 against 53,072,686 from the IFRS 10 formula: 1 cent, the formula rounds twice and the engine once per line |
| t04 integrity and security | structures that cannot be right are refused; lifecycle; sensitivity | all refusals as expected |
| t05 scale | 50k cost centres, 100k positions and people (550k links, 200k claims), rerun after decisions 40 to 52 | pass; 500 of 500 planted misbookings found; full preview timed (below); a 301-link ring refused in 0.76 s |
| t06 regression | link model reproduces the consolidation benchmark round 3; section 5 runs round 3's data through the platform engine and the record store | 0 cells different of 9,077; ownership_at matches every entity and month. Section 5: 7 records (acquisition, step acquisition, 2 impairments, 2 equity transactions, loss of control) drafted, written and frozen, 0 breaks; drafted lines equal round 3's; 1,545 cells, 0 exact and 0 cent differences; December TB zero, CTA check true |
| t07 v3 additions | records, dividends, elimination points, operator diff, as-was, change control, stamp, TB totals, engine origin, plan grain | 10 of 10 pass; record lines now drafted by the engine and equal to the test's own figures |
| t08 flow split at scale | cash flow and the CTA split by flow through the platform engine's Postgres path, at 64,574, 839,914 and 3,745,873 claims | all pass: TB totals equal a scan of the claims; split and unsplit reads equal (0 of 75,260 node-account lines differ at 3.7M); CTA split equals the plug; invariants hold; acquisition CFA equal to the claims within the rounding of its lines |
| t09 records in an earlier year | round 3's year cut at 0, 3, 4, 5, 6 and 11 months into an earlier fiscal year, against round 3's reference and a rule for where last year's P&L goes | all 6 pass, every node, account and month exact; continuity, restatement, lock and cash flow checks pass at 6 |
| t10 unrealised profit | 6 intercompany stock pairs over 7 months, against an independent reference | 84 of 84 lines exact; stock with no margin listed; invariants hold; translation rounding 0 |
| t11 AI layer | variance attribution, isolation of each step, narratives, consolidation journals, Essbase builder, agent limits, the master data graph (section 16.6) | all 6 sections pass; 161 account tables exact; 7 of 7 wrong narratives refused; journals equal the engine at 4 months; graph: structure split by change set, booking step, explanations checked for their reader, 6 of 6 forged paths and uncleared names refused; Essbase pack reconciles 3,672 cells and 184 rule cells, attributes, UDAs, shared entities, a rename and a move mapped to dated links and checked by the database, and the database's own recompute from the stored source gives the same figures for the right pack and both wrong ones; a forged "0 differences" is refused at submission, approval and activation, and a body changed after approval cannot be activated; an agent cannot load the source, approve, activate, apply or write the main line. 34 s |
| t12 gaps | reorg, reclass and disposal on all four companies; semantics on every hop; rule-graph cycle; intercompany before consolidation; lineage | all pass: 12 previews, 0 undeclared parts; a rename, merge and split restate as-is reads to within 1 cent a line; 37 s |
| t13 open items | decisions 40 to 52, 14 sections, each against figures worked out in the test from that run's claims | all 14 pass in 142 s: merger (reserve and NCI exact); record kinds on four companies (loss of control 0 or 1 cent from the IFRS 10 formula); proportionate; multi-GAAP and statutory tree; plan grain (16 pairs); functional currency change; hyperinflation (16 lines); Pillar Two (4 jurisdictions); transfer pricing; price-volume-mix; emissions; IC disputes; vendor packs (four releases installed, extended, protected, upgraded); ERP and HR import (392 cells and 128 HR facts reconciled, 7 planted payroll differences found, 5 wrong packs found, 576 trial balance cells read back exact, group consolidated) |
| t14 ledger API | decisions 53 to 61: logins bound to principals, the ledger API, live commits, keys, sensitivity, rounding, direction, journals | all 46 checks pass in 7 s (plus a Meta-like build for the allocations): 5 identity, 21 writes, 6 reads, 9 numbers, 5 integrity; since decision 72 its agent is given its capabilities and its proposal carries evidence |
| t15 schema v7 review | decisions 62 to 69: period fence, least privilege, complete totals, drill-through, allocate, access exceptions, one insert per submission, slots d7 to d10 | all 46 checks pass in 7 s: 7 fence (with two sessions racing a close), 8 privilege, 4 totals, 4 drill-through, 5 allocate, 9 access, 1 bulk input, 6 slots |
| t16 AI proposals | decisions 70 to 73: evidence, outcomes and accuracy, capabilities, checks when proposed and when approved | all 38 checks pass in 3 s: 7 evidence, 10 outcomes, 12 capabilities, 9 checks |
| t17 plan combinations | decision 74: rules derived from the links on the default and the four companies; refusals named by line; tree ends; a dated move; a missing required link; exceptions through change sets only; a rule switched off and on; actuals flagged, not refused; an agent refused when it proposes and at approval after a reorg; what `valid_members` offers is accepted; the trigger for every writer; rule conflicts | all pass in 35 s: rules as written for all five (3, 6, 3, 10, 9); 62 checks on the default and 31 on the four companies; each company's own rules both ways; two Apple-like stores whose location is not their cost centre's found. Scale run below |
| t18 capability gaps | decisions 75 to 84: five models joined by six contracts on the default and the four companies, the rule language and its compiler, goal seeking, the rolling forecast, staging and lineage, promotion across three environments, certified publication, percentage variance, close status, go-live checks, grids | all 205 checks pass in 171 s: 28 contracts on the default (1,851 calculated cells, every one equal to the figure the test works out), 60 on the four companies (every cell exact, all six contracts reconcile on each), 23 rule language (13 compile errors at the right line, column and code), 12 goal seeking, 13 rolling forecast (157 closed cells equal to the actuals), 11 staging, 15 promotion, 13 publication (3,582 rows, built twice, byte-identical re-export), 16 variance, close status and go-live, 14 grids |
| t19 interface gaps | decisions 87 to 94 (92 to 94 added 2026-12-20, section "defects"): multi-column grids, TB-grain grids from the TB totals, change feed, spread to children, text, date and list cells | all 37 checks pass in 9.2 s; full run 2026-12-19 15:45 through tests/run_all.py: 21 of 21 runs pass on schema sha256 75e59939e723219f, t05, t08 S M, t08 L and t17 scale included. 2026-12-20: the defects section (decisions 92 to 94, about 30 checks) and the corrected t18 variance check are written but not yet run: this container has no psycopg, and you said not yet to installing it (2026-12-20 02:36) |
| speed vs old operator | the one operator against the one it replaced, round 3 data with records, 18,018,438 claims | same 10,112 cells, 0 different; both 0 exact and 0 cent differences from round 3's reference (10,088 cells) |

Scale timings at 20k cost centres on v3: load links 22.2 s, run all checks 5.8 s, observe a month 3.8 s,
preview fingerprint 0.06 s, path map 0.4 s, AI 3 hops 0.07 s, ring check 23.5 s.

Scale timings at 50k cost centres and 100k people after decisions 33 to 39 (this machine ran the earlier 50k
load 1.4 to 3 times slower than the one before it, so compare within a column, not across runs):

| Step | Before | After 33 to 39 | After 40 to 52 |
|---|---|---|---|
| Run every check (now including payroll, intercompany, key-account and counterparty checks) | 9.4 s | 12.6 s | 11.0 s |
| Preview: move one cost centre to another entity, as declared | 37.5 s (every check twice, journals rereading the structure per line) | 16.8 s | 15.1 s |
| Preview: the same, with verify (every part) | | 51.6 s | 45.9 s |
| Preview: reclassify one cost centre's function, as declared (no consolidation, checks scoped) | 24.9 s | 8.4 s | 7.2 s |
| Bulk ring check (a 301-link ring in one insert) | 82.4 s (110 s on this machine) | 0.8 s | 0.76 s |
| Neighbours, 3 hops | 0.25 s | 0.35 s | 0.32 s |

The last column ran on a different container from the middle one, so small changes are the machine, not the
design; decisions 40 to 52 did not touch these paths.

A declared preview is 2 to 6 times faster than verify, because it skips the parts the change cannot move and
runs only the checks that read a touched type.

Consolidation read at 18,018,438 claims (DuckDB, 4 cores, median of 5):

| Read | Old operator | One operator | Change |
|---|---|---|---|
| December close, total | 0.130 s | 0.139 s | +7% |
|   TB from claims | 0.082 s | 0.078 s | |
|   compile operator | 0.034 s | 0.045 s | +0.011 s |
|   product | 0.015 s | 0.016 s | |
| All 12 months | 0.316 s | 0.352 s | +11% |
| Operator rows, 12 months | 160,419 | 160,131 | |

The cost is the compile step reading roles from the account map instead of hard-coded numbers.
The platform engine's own path (Postgres TB totals, operator applied in Python with every amount split by
flow for cash flow and CTA), measured by t08, December read through Postgres 16:

| Claims | Entities | TB cells | TB from totals, 12 months | Group build | Flow split | Consolidate | Cash flow |
|---|---|---|---|---|---|---|---|
| 64,574 | 27 | 26,669 | 0.11 s | 0.22 s | 0.23 s | 0.48 s | 0.002 s |
| 839,914 | 52 | 204,984 | 0.54 s | 1.42 s | 1.95 s | 3.7 s | 0.008 s |
| 3,745,873 | 92 | 856,103 | 2.9 s | 7.6 s | 10.2 s | 19.4 s | 0.05 s |
| 3,745,873, rerun after decisions 29 to 39 | 92 | 856,103 | 2.1 s | 5.7 s | 7.5 s | 14.9 s | 0.04 s |
| 64,574, after decisions 40 to 52 | 27 | 26,669 | 0.08 s | 0.24 s | 0.30 s | 0.53 s | 0.001 s |
| 839,914, after decisions 40 to 52 | 52 | 204,984 | 1.3 s | 3.0 s | 1.3 s | 4.5 s | 0.008 s |
| 3,745,873, after decisions 40 to 52 | 92 | 856,103 | 2.9 s | 8.7 s | 8.0 s | 18.5 s | 0.04 s |
| 3,745,873, the same with JIT off | 92 | 856,103 | 3.1 s | 8.6 s | 7.9 s | 18.2 s | 0.03 s |
| 3,745,873, after the currency check fix | 92 | 856,103 | 3.0 s | 6.1 s | 7.8 s | 15.4 s | 0.03 s |
| 64,574, after decisions 53 to 61 | 27 | 26,669 | 0.10 s | 0.25 s | 0.24 s | 0.48 s | 0.001 s |
| 839,914, after decisions 53 to 61 | 52 | 204,984 | 0.66 s | 1.4 s | 1.9 s | 3.3 s | 0.007 s |
| 3,745,873, after decisions 53 to 61 | 92 | 856,103 | 2.6 s | 5.9 s | 7.5 s | 15.6 s | 0.03 s |

JIT off made no measurable difference to the 3.7M read (18.2 s against 18.5 s): the read is Python building the
group and splitting flows, not a large SQL plan, so item 18 in section 12 is now answered for this read. The
first run after decisions 40 to 52 was 3.6 s slower than before them; 3 s of that was the new currency close
check (decision 45) scanning every claim for the units each entity books. It now reads the maintained TB
totals: 0.77 s instead of 3.2 s on the same database, same findings, and the read is back to 15.4 s. The
TB-totals column for S and M here is the read of the TB from claims after ANALYZE, not the 12-month totals of the
earlier rows. M's group build (3.0 s against 1.4 s earlier) I have not profiled; the same entity-event and
currency queries run per read there too. After decisions 53 to 61 M's group build is back to 1.4 s on this run,
so the 3.0 s was the earlier run's machine or the currency check, not the design. The new keys and the
live-commit check cost the bulk load of 3.7M claims about 8% (220 s against 200 to 204 s); reads are unchanged.
At 50k cost centres every timing is within a few percent of the run before (checks 10.8 s, declared reorg
preview 14.6 s, verify 44.8 s, ring check 0.76 s), and 500 of 500 planted misbookings are still found.
After decisions 62 to 73 the period fence adds one shared lock per period and one check of the locks per insert
statement: the 3.7M bulk load took 228 s (220 s before, about 4% more; 232 s on the run in between), the read
with cash flow 15.0 s (15.6 s), S 0.44 s and M 3.7 s. At 50k cost centres: checks 8.5 s, declared reorg preview
14.8 s, verify 46.0 s, ring check 0.78 s, 500 of 500 planted misbookings found. Through the ledger API, 1,000
input lines took 0.25 s and 5,000 took 1.11 s (0.41 s and 1.97 s on the same build before decision 68).

After decision 74, on a new container (so compare within a run): the 3.7M bulk load of actuals took 228.7 s and the
read with cash flow 16.1 s (S 0.50 s, M 3.7 s), all exact; actuals pass the new trigger's first test and nothing
else. At 50k cost centres: checks 8.2 s, declared reorg preview 14.7 s, verify 44.7 s, ring check 0.83 s, 500 of
500 planted misbookings found. t17's scale run on the same 50k cost centres and 100k positions:

| Step | Without the check | With it |
|---|---|---|
| Plan load: a year of salaries by position, 1,200,000 claims in one statement | 93.3 s (trigger switched off for the measurement) | 98.3 s (+5%) |
| The same load with 0.5% planted in the wrong entity | | refused whole in 103.9 s, naming the first line "and 5999 more" |
| Ledger API: 1,000 input lines (cost centre and position) | | 0.41 s |
| Ledger API: 5,000 input lines | 3.3 s with the trigger off too: the check is about 0.1 s of it; the rest is resolving lines one at a time (section 12 item 43) | 3.3 s |
| Ledger API: 5,000 lines with the last one wrong | | refused in 2.7 s: "line 5000: CostCentre XCC_044991 with Entity E00 ..." |
| `ledger.valid_members`: which of 50,000 cost centres entity E03 may plan | | 1.6 s, 2,511 (2,500 cost centres, its 10 groups and ALL_CC) |

After decisions 75 to 84 (2026-12-19, the capability gaps) everything ran again on a new container, each test on
its own fresh database, on the schema with sha256 beginning af7cfd03a768c863 (7,194 lines): t01 to t18, t08 at all
three sizes, t05 at 50k and t17's scale run. I reported that all passed, and that was wrong: every test exited
normally, but three wrote a failing check into their own result file (t07 as-was, t12 rule-graph order and lineage,
t17 default and three companies). All three were the tests' own expectations left behind by decisions 75 and 84,
not the platform: section 12 item 65. Fixed in the tests on 2026-12-19 at about 11:10 and everything ran again on
fresh databases (same schema, sha256 af7cfd03a768c863): t01 to t18, t05 at 50k, t08 at all three sizes and t17's
scale run; every check passes, and every other check gave the same answer as the 05:43 run. This container is slower than the last one, so I ran the
50k and 3.7M runs again here on the code as it stood before decision 75 (the project copy of 03:46) to tell the
machine from the design:

| Step | Before decision 75, this machine | After decision 84, this machine |
|---|---|---|
| 3.7M bulk load of actuals | 298.4 s | 312.0 s (+5%: the new statement check that a model holds what is booked) |
| 3.7M consolidated read with cash flow, in the test run | 18.5 s | 21.9 s |
| The same read, both engines on one database (three reads each, twice) | 16.6 to 17.1 s | 16.0 to 17.2 s |
| 50k cost centres: run every check | 11.9 s | 13.4 s |
| 50k: declared reorg preview | 18.3 s | 17.9 s |
| 50k: the same with verify | 55.4 s | 54.1 s |
| 50k: bulk ring check | 0.87 s | 0.81 s |
| 50k: planted misbookings found | 500 of 500 | 500 of 500 |

On one database the two engines read in the same time, so the 3.4 s between the two test runs is the run, the
schema's new triggers on other tables or the test data (headcount is now booked in heads, not currency), not the
read code; I have not separated those three. t17's scale run: a year of salaries by position (1.2M claims) 117.0 s
without the combination check and 124.5 s with it (+6%); 5,000 API lines 3.1 s; `valid_members` over 50,000 cost
centres 1.75 s. Its first attempt stalled for 12 minutes inside a link trigger while loading the 50k cost centres'
links, using all of a core; run alone again it took 115 s, and the test now analyses the member table after the
bulk member insert. The most likely cause is a plan made on the build's statistics (a few hundred members) that
scans the member table for each link: section 12 item 64. The new plan models: the default's 1,851 calculated
cells in 0.2 s, the plan snapshot of 3,582 rows built twice in 0.4 s, the calculation cache written in 0.07 s,
goal seeking in 0.6 s.

The first version of `valid_members` took 93 s at this size. Three causes, all fixed: a step written so it could not
use the link indexes, the allowed members listed once per line instead of once per member, and the dimension's column
looked up once per member. The same fixes took the full check of 50,000 lines from 89 s to 1.8 s.

After decision 85 (2026-12-19, the consolidated read set-based in DuckDB), on this container (4 cores; PostgreSQL
with shared_buffers 2 GB and work_mem 256 MB, max_parallel_workers_per_gather 2, the default). Both engines on one
database, three reads each, run twice, nothing else running; every output of both reads and the cash flow compared,
all equal:

| Claims | TB cells | Engine before decision 85 | After | Same outputs |
|---|---|---|---|---|
| 64,574 | 26,669 | 0.45 to 0.64 s | 0.46 to 0.59 s | yes |
| 839,914 | 204,984 | 2.8 to 3.7 s | 0.94 to 1.11 s | yes |
| 3,745,873 | 856,103 | 11.4 to 12.7 s | 3.1 to 3.7 s | yes |

The engine before decision 85 also gains from the parallel-safe tenant functions; on the schema before them it read
the 3.7M group in 14.1 to 16.6 s on this machine. Where the 3.4 s goes now: the TB copied out of Postgres and
summed in DuckDB 1.2 to 1.7 s (most of it psycopg handing over 857,129 binary rows one at a time), the operator
compiled for 6,435 keys 0.6 s, the DuckDB product and reading its 104,048 sums 0.6 s, rounding and the rest 0.5 to
0.8 s. Inside t08's own run the 3.7M read with cash flow took 3.25 s in the final run through tests/run_all.py (20 of
20 tests passed, the scale runs included), 3.6 s in an earlier run and 10.6 s in one before the parallel-safe
change with other tests sharing the 4 cores. The 50k cost-centre run, alone on the machine, old and new code: run
every check 9.8 s and 11.0 s, observe a month 1.2 s both, declared reorg preview 17.2 s both, verify 52.2 s and
52.3 s, classification preview 8.5 s both, ring check 1.0 s and 0.9 s; 500 of 500 planted misbookings found. Run
beside other tests the same steps took up to twice as long on both codes, so compare only runs alone. t17's scale
run passes as before.

The 3.7M row is the engine before the AI layer. Rerun after it, all three sizes pass with the same results; the
rerun shared 4 cores with other tests, so its times (L: 18.8 s read, group 10.2 s, split 5.3 s) are not a
clean comparison. Run alone, S's read went from 0.48 s to 0.58 s (split 0.23 to 0.31 s); the likely cost is
`consolidate` now keeping each elimination's exact lines for the journals, which I have not profiled.
The speed test rerun gave the same cells; both operators read slower that run (December 0.172 s old,
0.190 s merged), the same ratio as before within noise.
The 3.7M row above was the final engine before the AI layer (S and M ran on it too). An earlier run on the engine before decisions 21
and 22 took 15.2 s (split 4.9 s); I have not profiled the extra 4 s (the month-by-month uplift rates are the likely cause).
On that earlier run, reading the TB from claims took 48.7 s straight after the bulk load and 8.3 s after
`ANALYZE`; on the final run it took 4.0 s before, because autovacuum had analysed the table first. A bulk
load should end with `ANALYZE` rather than depend on that; the loader does not do it yet. The 19 s read is
the Python path; the SQL product above reads 18M claims in 0.14 s but does not split by flow.

---

## 12. Weaknesses and open gaps

1. **Pre-control corrections.** A correction to a month before an entity was controlled restates earlier
   consolidated months. The record's basis check catches it; there is no rule yet for which months move.
2. **Dividends under indirect ownership.** `ul.dividend_breaks` uses the direct owner's share. A dividend
   paid up a chain of part-owned entities is not checked.
3. **Resolved 2026-12-18: two engines.** One operator now (decision 19). Unrealised profit (decision 22)
   and records dated in an earlier year (decision 21) were added later the same day and tested. Still open:
   round 3's planted-error tests (deliberately wrong options in the old operator) were not ported; no
   deferred tax on unrealised profit; the latest margin is applied to all stock, not by purchase layer.
4. **Resolved 2026-12-18: ring check.** It took 82 to 110 s at 50k cost centres. The single recursive query
   had to choose one plan for every depth, and with nested loops off for a bulk statement it hash-joined the
   whole link table at each of 301 levels. It now walks one level at a time over a frontier that is analysed
   before each step, so each step gets the plan its size needs: 0.8 s, same refusals (t04, t05, t03).
5. **Preview fingerprint scans claims** of the touched members. Fast at 20k (0.09 s); a member with
   millions of claims would be slower. An index on max tx per member would fix it.
6. **Operator diff is conservative.** It never missed a node, but cleared 4 of 7 nodes that did not need it.
   Safe, costs cache hits.
7. **Resolved 2026-12-18: record kinds.** All five kinds are drafted by the engine, written through
   `ul.record_create` and read by the operator (t06 section 5). Equity transactions carry no lines: the
   operator derives them from the ownership links. Data is generated; no accountant has checked the kinds.
8. **Plan grain heuristic** is mine and not checked with a planner.
9. **Graph database not benchmarked.** Neo4j and AGE are not installed here. Postgres answered 3-hop
   questions in 0.07 s at 20k, so I see no case for one yet, but that is not a benchmark.
10. **Resolved 2026-12-19 (decision 85): the flow-split read took 15 to 19 s at 3.7M claims.** The time was the
    operator applied cell by cell in Python (8 s), the TB moved into Python as numeric (3 s), the cells built in
    Python (2.3 s) and the currency rule scanning the totals a second time (1.1 s); compiling the operator took
    0.45 s. The operator is now applied in one DuckDB join, exactly: 3.1 to 3.7 s at 3.7M claims against 11.4 to 12.7 s for the engine before it on the same database (14 to 16.6 s on the schema before the parallel-safe functions), every output equal (section 11). A cache for reads of a
    working version is still not built (item 66).
11. **Resolved 2026-12-18: 50k scale rerun on v3.** 500k links, 200k claims: passes; 500 of 500 planted
    misbookings found; checks 7.8 s, observe a month 12.6 s, 3 hops 0.24 s; ring check 94 s (82 s before v3).
12. **No accountant has reviewed** the records, the dividend check or the cash flow. Section 13 lists what to check.
13. **Fixed 2026-12-18:** `sql/20-engine.sql` assumed the `app` role existed; a fresh database without it failed to load. It now creates the role if missing.
14. **Five engine defects found and fixed 2026-12-18 by these tests.** A fair-value uplift's depreciation
    put its translation difference on the movement flow (cash flow out by 14,647 on round 3's data); a read
    started at the fiscal year, so last year's records were skipped; opening cells were treated as
    acquisitions; an associate's recycled OCI was dated at the read month; an upstream sale across a
    sub-group charged the seller's NCI at the sub-group. All were silent: totals still balanced. Each now has
    a test. The lesson: the remaining untested paths (section 9's Partial and Not yet) likely hide more.
15. **A bulk load needs ANALYZE.** On one run the TB read at 3.7M claims was 6 times slower (48.7 s) until
    the tables were analysed; on another autovacuum got there first. The loader should run it.
16. **Resolved 2026-12-18: t06 rerun on the final engine.** DuckDB installed in the test workspace (your
    yes); its helper now hands DuckDB numpy columns, so it no longer needs pyarrow. Same result as after
    decision 19: 0 of 9,077 cells different, section 5 exact on 1,545 cells.
17. **AI layer gaps** (section 16.7): no language model wired in; attribution depends on step order and works
    within one read window; Essbase builder tried only on a synthetic fixture; the stale-journal check is
    conservative. Fixed by decision 28: the database no longer trusts the reconciliation figures the builder
    records; it stores the source and recomputes every cell itself. Decisions 29 to 32 tie the layer to the
    master data graph; their own gaps are item 19.
18. **PostgreSQL's JIT compiler is on by default and can cost more than the query.** It made the database's
    Essbase reconciliation take 5 s instead of 0.18 s, so that function turns it off. Timed 2026-12-18 with JIT
    off for the whole session: the 3.7M-claim read is unchanged (18.2 s against 18.5 s), because its time is
    in Python, not in one large SQL plan. Other large SQL reads have not been timed with it off.
19. **AI layer and the master data graph** (decisions 29 to 32; section 16.8). The event guard checks a narrative
    against the work item's owner only: a narrative shown to anyone else is not checked for them, and an item with
    no owner is checked at internal clearance with no scope. Changing a principal's clearance is not
    approval-controlled. Builder renames are found by the same alias under the same parent; a rename that also
    moves, or changes its alias, is read as one member removed and one added. Only Account renames and moves are
    converted; entity renames are not. The lineage and history checks run only in the database (the builder's
    sandbox read does not compute them). Derived-view narratives say "on its own books", consolidation wording
    that reads oddly for a position. All of it is tested on generated data and the synthetic Essbase fixture.

20. **Scoped checks depend on `definition_ref`.** A declared preview runs only the checks that read a touched
    link type, found through the references the loader writes from a check's body (keys `link_type`, `left`,
    `right`, `roles`). A check whose body names a link type under another key, or a definition written
    without the loader, would be skipped in a declared preview. Verify runs every check, and the tests compare
    the two, so a miss shows there first.
21. **'claims' and 'plans' are shown, never judged.** They list claims on the touched members; verify cannot
    flag them as undeclared, because nothing in them moves.
22. **Company packs' own narrowings are verified only where a test changes that type.** The default's
    narrowings were all exercised; a company type with a narrow declaration that no test changes is
    unverified until a preview of it runs with verify.
23. **Apple-like's demand and supply plans are placeholders.** Their bodies are not executed; the rule graph
    orders them and refuses cycles, nothing more.
24. **Resolved 2026-12-18: entity merge inside consolidation** (decision 40). Limits: the merger date is the
    first day of a period; the SQL product path (the 18M-claim DuckDB read) does not apply entity events,
    only the platform engine's path does (item 27).
25. **The default's close calendar and controls are a starting point I wrote**, not a reviewed close
    process: nine tasks, four processes, four key accounts.
26. **Resolved 2026-12-18: plan grain for any pair of dimensions** (decision 44). The suggested level is still
    my heuristic (item 8).
27. **Entity events, proportionate consolidation and GAAP views live in the platform engine's path only.** The
    SQL product that reads 18M claims in 0.14 s compiles the operator from links and records but does not yet
    re-express a merged or re-currencied entity, restate under IAS 29, or read a GAAP view. A fast read of a
    company that uses any of them falls back to the Python path. (The platform's own read is set-based for every
    company since decision 85; only those entities' cells are built in Python, and they go into the same product.)
28. **Generated data moves between runs.** The generator reads positions without an order, so the same
    company gets different figures on different databases. Every test compares with a reference it works out
    from that run's claims, so the tests hold; the figures quoted in this document are from one run.
29. **Pillar Two is the core computation only** (decision 46): GloBE income is the ledger's profit less
    excluded dividends; no other GloBE adjustments, no deferred tax recast at 15%, no UTPR, no transitional
    safe harbours, no blending of a jurisdiction across the year's ownership changes. Rates and thresholds are
    a definition I wrote from the rules; a tax specialist has not checked them.
30. **Hyperinflation limits** (decision 45): the event takes effect on the first day of a period; consolidation
    records (an acquisition, say) for a hyperinflationary entity are refused, not restated; the price index
    is entered by a person, not fed.
31. **Functional currency change limits** (decision 45): the change takes effect on the first day of a
    period; one change per entity per date.
32. **Vendor packs** (decision 51): a release is identified by the SHA-256 of its manifest in a table only the
    platform operator writes; there is no signature from outside the database. An upgrade can add types,
    narrow settings and version definitions; it cannot remove a vendor type or definition, and there is no
    rollback to an earlier release.
33. **Intercompany disputes** (decision 47): no notification or escalation; the threshold is given when a
    dispute is raised, not a policy per pair; ageing counts calendar days.
34. **ESG is emissions only** (decision 50): scopes 1 to 3 from activity accounts and factors; no water, waste
    or social measures, no evidence trail an assurer would need, factors entered by a person.
35. **ERP and HR onboarding is tested on my synthetic files only** (decision 52): one layout, plain
    comma-separated fields (a quoted field is refused), account placement by English description keywords
    plus the ERP's account type, no segment, profit centre or region in the files (flagged for a person).
    The database's reconciliation took 6 s for a 600-line trial balance (correlated subqueries); a real
    trial balance of a million lines needs it rewritten as joins first.
36. **Definitions that name an account read that account only, outside the checks.** Onboarding found that the
    payroll check named Salaries and missed the ERP wage accounts placed under it; checks that read claims now
    cover the named account's statement subtree. Price-volume-mix's revenue accounts, the emission factors and
    the transfer pricing exclusions still read the named account only, so a company that books revenue or
    fuel on accounts placed under the default ones must name its own accounts there until they are changed
    the same way.
37. **Carve-out financial statements are not built.** A disposal through a change set is (t03); statements
    for the carved-out part as a group of its own are not.
38. **The ledger API covers numeric writes and reads only** (decisions 53 to 61). Consolidation, change sets,
    records, the AI layer and the engine's reads still run through the platform service's login, which is trusted
    to set the tenant itself. That is the usual shape for an application server, but it means the service is the
    one place a tenant boundary can still be crossed; a person, a BI tool or an integration must never get it.
39. **Some SQL functions still round with PostgreSQL's `round`, which goes half away from zero** (for example
    the IC dispute difference). Ties are rare where they sit, but the rule of decision 58 is not yet everywhere.
40. **Schema v6's and v7's coordinate registry, per-cell grants and slice rules were left out on purpose**
    (decisions 53 and 67 keep access on links, with exceptions on the same links). More than six custom
    dimensions is now built (decision 69). Valid combinations for plan input are built from the links (decision 74).
41. **The period fence asks something of every writer** (decision 62): main-line claims and retractions are
    written at read committed (repeatable read is refused); a transaction that closes two periods while
    another posts into both can deadlock, and Postgres ends one of them; the fence is per tenant, scenario and
    period, so closing one entity's June also waits for postings to other entities' June.
42. **A hidden-detail row is at the trial balance grain** (decision 64). Where an entity has one employee, its
    salaries row is that person's pay, as it already is in the trial balance everyone reads. The workforce
    view suppresses small groups; the grid's hidden rows do not.
43. **Lines are still resolved one at a time** (decision 68): 5,000 lines take about 1.1 s. A grid save of tens of
    thousands of cells needs the code-to-member lookups done as one join first.
44. **Access exceptions narrow the entity scope only** (decision 67). A deny on a cost centre or a product is
    stored but nothing reads it yet; the platform service's login is held to a write scope only when it sets one.
45. **Agent evidence is what the agent says it used** (decision 70). The hashes prove which prompt and context
    were recorded, not that the model saw only those; the cited sources are checked, the model's reasoning is not.
    No language model is wired in yet, so the evidence in t16 is written by the test.
46. **Proposal checks are four kinds** (decision 73): locks, member state, combinations the links do not allow (every
    rule since decision 74, not only a cost centre's entity) and materiality. Allocation rules, intercompany pairing and the generic anomaly engine are not run on a proposal
    yet; the approver sees them only after booking.
47. **Capabilities are by entity subtree** (decision 72). A structure proposal that starts at a cost centre or an
    account needs propose_structure somewhere, not over that member's own subtree; an explanation on an item with
    no entity needs explain somewhere.
48. **The rules are derived, so a link type's meaning decides** (decision 74). A mapping between two booked
    dimensions becomes a rule whether or not it says where the cost is booked; a pack must switch off one that does
    not (an operator that is not where the cost lands). I went through the four packs and none needed it, but
    Apple-like's promoted Location brought seven rules with it, and the conflict check found two of its stores whose
    location is not their cost centre's location (the fixture picks them separately). A planner would meet that as
    a refusal of every location for those cost centres; `ul.input_rule_conflicts` lists it first. It is a function,
    not yet part of `ul.run_checks` or the go-live control.
49. **A what-if is checked against the main line's links** (decision 74). Workspaces carry no change set, so a
    what-if of a reorg not yet approved is refused on the moved cost centres. Today the reorg has to be approved
    with a future date, or the planner gets an exception; a workspace that overlays its own change set would fix it.
50. **Paths are chained only through booked dimensions left blank and through an equivalence**, at most three rule
    steps. A path through a dimension that is not booked (cost centre > function > P&L line) is never a rule: that
    mapping is how statements present, not where cost is booked. The paths have no exception type of their own; an
    exception on the direct pair (a position's cost centre) covers them.
51. **Granularity choices** (decision 74): a member at a parent node is allowed where anything under it is; an
    entity above or below an allowed one is allowed (planning at a segment node passes); a move inside a month allows
    both sides for that month. These are my choices, not checked with a planner.
52. **`ledger.valid_members` tests every member of the dimension asked about** with the same check as a write. At
    50k cost centres it takes the time in section 11; a dimension of millions would need the reverse walk instead.
53. **The database checks what stops a contract, not its amounts** (decision 75). `ul.contract_breaks` finds a source
    member with no link of the grain's type, shares that do not add to one and an account a model no longer holds;
    the amounts themselves are recomputed by the engine (`Calc`), which reconciles every contract exactly. A database
    recompute of contract amounts, as decision 28 does for Essbase, would need the rules evaluated in SQL.
54. **Calculation on read for the plan is Python** (decisions 75 and 76). At the test's plan sizes (1,851 calculated
    cells on the default) it takes 0.1 s; it has not been measured at millions of cells. SQL readers see calculated
    cells only through the calculation cache the engine writes (`ledger.pivot` refuses when the rules changed since).
55. **The rule language is small on purpose** (decision 76): arithmetic, percents, min, max, round, qualifiers on a
    dimension, prior months and year to date. It has no conditionals, no sums over a hierarchy's children, no
    allocation functions and no cross-period loops beyond a rule reading its own earlier months. A rule reads the cell
    it calculates at; driving cells come from its unqualified references.
56. **Actual months reach the plan models by account** (decision 77): every model that holds an account reads that
    account's actual movements in the ledger book. Opening balances, acquisitions, GAAP adjustment books and
    eliminations are left out; drivers that have no actuals (price per unit) are simply missing in closed months.
57. **The rolling forecast seeds by carrying forward** (decision 77): the month entering the horizon copies the input
    drivers of the month before. Seeding from a plan, a trend or a driver rule is not built.
58. **Goal seeking solves one driver cell for one target cell** (decision 78). It assumes the target moves with the
    driver; several drivers, constraints or an optimum are not built.
59. **Staging posts line by line** (decision 79), so a file of tens of thousands of rows takes the time section 12
    item 43 describes; HR files (roster, payroll) are still read by the builder, not staged.
60. **Promotion moves definitions, accounts and what models hold** (decision 80), not link types, trees, members of
    other dimensions or master data, and it does not delete what only the target has (the diff lists it). There is no
    demotion or rollback of an applied package other than promoting the earlier content again.
61. **Certified publication writes canonical text rows** (decision 81). Resolved for Parquet 2026-12-25 (decision 128):
    a plan version also exports as one Parquet file of the same rows, read back exactly and byte-identical on rebuild,
    tested with pyarrow 27.0.0 locally and in CI. Still open: the snapshot's
    parts per entity and period (`snapshot_part`) and content-addressed Parquet chunks are not written for a plan
    version yet (its content hash covers every row), and reader-side security over Parquet files is designed, not built.
62. **Grids have one column dimension and no hierarchy expansion** (decision 84): rows are booked members, not
    parents through a tree, and there are no screens. A form writes through `ledger.submit`, so item 43 applies.
63. **Found and fixed while building** (2026-12-19): the test data generator posted headcount in each entity's
    currency, and the views that add accounts together (profit-centre and functional P&L, the derived views' preview)
    added those counts into money totals when no accounts were named (t01's profit-centre P&L was 1,200 too high: the
    heads). A quantity is no longer translated and such a view now adds money accounts only. The test scripts also
    built the schema file once per database in parallel, which corrupted it once; the build now writes aside and moves
    the file into place, and parallel runs build once. Found and fixed 2026-12-26: t11's check that a controller's
    explanation equals the unscoped one off the personal-pay accounts (decision 122) failed in about 1 of 3 full runs.
    It let a derived account (consolidation equity, CTA, NCI lines, which nobody books) differ only when the unscoped
    explanation listed it; leaving out the unapproved pay can move Consol_Equity_Adj by a cent so that only the
    controller's explanation lists it. The check now lets a derived account differ in either explanation, and names
    the accounts and the first field that differ when it fails. Why that cent shows in some runs and not others is
    not pinned down. Also fixed on the way: `explain` ordered a booking step's lines by size alone, so lines of the
    same size took the database's row order; ties now go by entity, account and place, as decision 98 has it.
64. **A bulk master-data load can stall on stale statistics** (seen 2026-12-19, t17 scale): the link triggers look
    up each new link's members; once 150k members were inserted in one statement, a plan made on the build's
    statistics could scan the member table per link, and the 50k cost-centre link insert ran 12 minutes instead of
    about 10 s. Rerun alone it took the usual time, so I have not reproduced it. The tests now analyse after a bulk
    member load; the loader does not yet do this itself, and the triggers' lookups are not forced onto the index.
65. **Three tests failed at 05:43 and were reported as passing** (found 2026-12-19 11:00, fixed in the tests, no
    platform change). The run judged each test by its exit code, but every test exits normally and writes its pass
    or fail into its result file; t01 to t05 and t08 write no single pass flag at all, so a reader has to judge
    them. What the three tests got wrong:
    - t07 as-was and t12 lineage worked out their expected functional totals from every claim on a cost centre,
      heads included; since item 63 the functional view adds money accounts only, so each before-move month was
      short by the cost centre's headcount (300). The tests now add money accounts only, as the view does. t07 also
      labelled each month with an account's name (a period id looked up as a member id); it now shows the period.
    - t17's direct writer took "the plan model" as the last model of kind plan; since decision 75 that is CashFlow,
      which holds none of the accounts the test books, so the claim trigger refused them. It now takes the first
      model of each kind, as `ul.api_line` does (t14 and t15 made the same pick by row order; now by model id).
    - t12 expected the rule order to hold only the two Anthropic-like allocations; since decision 75 it also holds
      the default's rules and contracts. It now checks the two allocations' order among them.
    - Run beside other tests, t07's snapshot stamp failed once: the sealer waits for every transaction in the
      cluster that was running when it marked, other databases' too, and the test gave it 4 s, then wrote a
      snapshot with as_of_tx 0. The test now waits up to a minute and records whether history was sealed. On a
      shared cluster one tenant's long transaction delays sealing for every tenant; that is how the sealer (`ul.seal_advance`) is
      designed, not a defect, but it is worth knowing before many tenants share one database.
    Every check now passes on fresh databases. Fixed the same day (your "Fix the test runner", 11:38):
    `tests/run_all.py` runs each test on its own fresh database and passes it only when it exits 0 and every result
    file it wrote in that run says pass (or ok) at the top; a file with neither, or no file, is a failure. Every test
    now also exits 1 when it fails. t01 to t05 and t08, which recorded only their figures, now write a pass flag and
    the checks that failed (`tests/common.verdict`): every true-or-false they record must be true, except the few that
    must be false (a valid allocation split is not refused) or are figures (whether an allocation was reciprocal,
    whether a workforce group was suppressed), plus explicit checks (planted misbookings all found, no false
    positives, nothing computed that a preview did not declare, personal data hidden from the planner, groups under
    k suppressed, actuals refused on a proposed or retired member). Run through it: every test passes. The runner
    shown the 05:43 t07 file reports it as failed. One thing the new t04 check shows: a proposed cost centre with no
    entity link cannot be planned (decision 74 refuses it for the missing link), though the member-state rule lets a
    plan target a proposed member; it can be planned once its entity link is in force.
66. **The read is not cached** (decision 85). Every read copies the TB and compiles the operator again: about 3.4 s
    at 3.7M claims. Because the operator is linear in the cells, a cache keyed on the operator's inputs (structure,
    rates, records, read month) and the TB's write position could answer an unchanged read at once and a read after
    new postings with only the new cells; not built. Copying 857,129 rows costs 1.2 to 1.7 s of the 3.4 s through
    psycopg's row-by-row copy; DuckDB's own Postgres reader would be faster but is an extension to install, which
    you have not been asked for.
67. **The currency rule at a read checks the read's own scenario** (decision 85). Before, the read's check counted
    units booked in any scenario; now it takes the units of the scenario it reads. The full check
    (`ul.currency_close_check` without units, the close checks) still reads every scenario.

68. **A token used in a transaction that rolls back can be used again** (decision 86). The nonce is written by the
    transaction that spends it, so a rollback removes it and the same token is accepted again until it expires (two
    minutes at most). It needs the gateway's own database login as well as the token. The rule that closes it: the
    gateway commits every transaction it opens, reads included. Not enforced by the database. Key rotation is by
    adding a key and setting the old one inactive; there is no rotation schedule or key vault yet (the secret sits
    in `ul.gateway_key`, readable by ledger_owner and the superuser). The signature compare is not constant-time.

69. **A whole-group grid still takes seconds** (decision 88). From the TB totals a 70,308-row grid over 12 months
    at 3.7M claims takes 7.7 s (55 s from the claims); one entity takes 0.1 s. The time is in shaping 840k cells,
    not in reading. A screen pages and filters; a pre-shaped grid cache keyed by commit is not built.
70. **The change feed wakes every listener of the cluster** (decision 89). The notice carries nothing, so it leaks
    only that some tenant committed; each screen then asks `ledger.changes`. With thousands of open screens that is a
    burst of small reads per commit. A per-tenant channel name derived from a secret, or a gateway that fans out, is
    not built.
71. **A spread over a dimension runs one month at a time** (decision 90). A quarter over cost centres is two calls
    (spread the quarter over Period, then each month over the cost centres). The leaves are those at the period's end.
72. **Text, date and list cells have no workspace, proposal or approval path yet** (decision 91): main line, by a
    person with write scope; an agent cannot propose one.
73. **Balance sheet lines have no direction unless a grid states one** (decision 93). A report of balance sheet
    variances shows the difference and its percentage but not favourable or unfavourable until its grid definition
    says `better` per account. Oracle Planning, as far as I know, defaults asset, liability and equity accounts to "non-expense", which
    is higher is better; this design does not, because a rise in payables or debt is not good news. Your choice: keep
    no default (recommended), or give balance sheet classes a default (assets higher, liabilities lower). There is no
    direction per account in master data yet, only per grid.
74. **The due date is not yet readable through the ledger API** (decision 94). The UI calls only `ledger.*`, and
    no `ledger.*` function lists work items, so Home and the Inbox still cannot read or sort them (UX review action
    13: `ledger.work_items(kinds, status, owner, due_before, page)`). Close tasks kept as `close_task_event` (the
    critical-path model of decision 82) have hours, not a due date; the two close-task models are not merged
    (review 8.2 item 4). No priority column was added.
75. **A grid's variance rows are judged per row** (decision 92). A row with Actual in some months and Plan in others
    over a range sums each side over the months it has, so a range can still compare a 6-month actual with a 12-month
    plan. A grid that must not do that should show months as rows.
76. **Closed 2026-12-22: decisions 92 to 94 are tested.** t18 and t19 pass in the SolidiFi repo after two test fixes (decision 92's status says which). What follows is the item as it stood on 2026-12-20. **Decisions 92 to 94 are untested** (2026-12-20). The schema loads with them, and `ledger.variance` was checked
    by hand in psql (a missing side gives four blanks; a null direction gives delta and percentage only). The new t19
    "defects" checks (about 30) and the corrected t18 variance check have not run, and nor has the rest of the suite
    on this schema (sha256 4fb2f4a33ed6ab8e; the last full pass, 21 of 21, was on 75e59939e723219f). They need the
    Python libraries psycopg, duckdb and numpy, which this computer does not have; you said not yet to installing
    them (02:36). The TB-grain change (a net-zero total now kept) touches the decision 88 grids, so t19's pivot
    section and the t08 and t05 scale runs should be rerun with it.

77. **Decisions 95 to 98: tested, with limits** (2026-12-22). t19's 24 grid_contract checks pass (13 pages of 88 rows read
    while another login saves between pages 1 and 2, on both routes); the first run caught a name clash that decision
    98's own change put into `ledger.allocate`, fixed in place. Limits by design: a pinned read as at an older commit on the TB route
    subtracts every claim committed since, so a cut far in the past costs as much as reading those claims; the conflict
    check (96) is on `ledger.submit_form` only, not on `ledger.submit`, `submit_cells` or `spread_to_children` (decisions
    163 and 165 send every planner change through it, planned); cell
    states (97) do not say whether the links allow a combination (checked at the save) and list only the column keys the
    read found, so a period with nothing booked in any row has no column; a cursor is plain base64, not signed: it
    can be altered, but only to ask for a read the caller could ask for anyway, under the same row security.

78. **Hidden detail can still be worked out by subtraction** (found 2026-12-24 by the v0.13 review comparison; tested on v3;
    closed for the ledger reads by decision 121, Pentatope's choice (a), "Snapshots only"). Decision 64 showed money whose
    grain the reader may not see, at any commit (decision 95), so two reads one commit apart gave one person's pay
    (150,039.00 then 157,384.67 for OpsUS salaries). Now the hidden part is read only as at the newest approved snapshot.
    What it costs: a reader not cleared for some detail sees no live movement in it between approvals, and nothing of it
    before the first approval. In the demo data every Salaries and Travel_Expense claim is booked by person (personal),
    and every principal but the service is internal, so an internal planner sees those accounts only as approved. What
    is still open: the difference between two approvals is still the sum of what changed between them, one person's
    pay if only one changed (approve often and it narrows). Calculated and consolidated figures follow since decision 122.
79. **The re-org check covers change sets** (decision 118). A responsibility link written by the loader outside a change
    set (the admin's own path) is not checked; nor is a person's clearance change (section 12, decision 30). The
    requester's preview withholds consolidated figures as a whole when any hidden entity is involved, rather than
    showing the part they could read.
80. **A declared loop stays at one cell** (decision 119). Its rules are solved cell by cell; a loop whose rules read
    other cells of the same month (a total over entities inside the loop) is not supported, and the compiler does not
    yet refuse one. Each round recomputes the whole loop for the cell; the test loop settles in a few rounds.
81. **The mapping proof is the builder's, not yet the database's** (decision 120). Decision 28's rule (the
    reconciliation that decides is the database's) is not yet applied to it: the reported statement lines are not
    stored as an import source and the proof is not recomputed at approval. The proof needs the customer's reported
    lines for closed months; without them it does not run. Real charts will have more accounts it cannot place.
82. **Calculated and consolidated figures, as approved** (decision 122, Pentatope's "Approved only", 2026-12-25 10:46;
    found as the gap decision 121 left). Closed for calculated grids, a calculation run as a person and the consolidated
    reads (`ul.tb_cells`, `ul.claim_tb`, `ul.claim_driver`, `ul.claim_by_slot`), and by decision 123 the workforce
    view (group pay and grouping as approved). Still open: the functions the service runs for checks
    (`ul.ic_pair_difference`, `ul.dividend_breaks`, the record and currency checks) read everything live: they report
    breaks to the controller, not figures to a planner, but a gateway that showed them to uncleared readers would reopen
    the leak. A view is cached for each clearance a principal
    holds, so the engine calculates once per clearance (three times at most). A view does not move when something is
    approved: it is read again when the engine next calculates. A form's read-at check (decision 96) and a calculated
    grid's freshness check (decision 112) still refuse when a hidden claim changed, which says when (not how much); the
    change feed (decision 89) says that already. Row security still treats an unset clearance as internal (decision 102);
    only the approved-only rule asks whether a read is a person's (ul.as_person).
83. **Planned: the claim takes the foundation's shape** (decisions 135 to 139, 146; agreed 2026-12-26, not built). One
    change to the claim table, made once, together with the qualifier decision (item 85), because each part moves the
    same columns and partition keys. (a) Entity, flow and origin become qualifiers that the finance profile requires,
    so a fact with no owner (an FX rate, a commodity price, a tax rate, a benchmark) is a claim like any other. They
    stay physical columns, made nullable and named through the catalogue; origin keeps its engine-only members as the
    engine origin role (decisions 190, 191; item 90 (a) has the speed check this needs).
    (b) Profiles as pack data: per measure, the required qualifiers and the allowed bases, checked on every write
    beside decision 61's check. (c) Basis as a tree: a parent for every basis member and the two fixed roots Observed
    and Projected; the four classes actual, plan, forecast and whatif become members under them (Actual under
    Observed; the rest under Projected), and everything that branches on the class today (the API's actuals rule, the
    loader, the default model) reads the root instead. (d) Partitions by model, basis and period instead of class and
    fiscal year, with the empty-default guard of decision 103 kept. (e) A default unit on each measure; a from-date
    open to the future for a constant; a qualifier with the estimate role on observed facts (decision 191). Size: large. It edits the v2 draft's
    claim table (a reference part so far), needs a migration from day one (decision 115) and touches every reader of
    `claim`. Benchmark the two-basis variance read at Google-like volume before calling it done (about 47M claims is
    the most tested).
84. **Planned: the version lifecycle** (decisions 140 to 144; agreed 2026-12-26, not built). (a)
    `ledger.copy_basis(source, target, as_of, rule)`: a full copy of a basis as at a commit into a new leaf, from any
    basis including actuals, with an optional rule in the rule language (actual +5%), each copied claim stamped with
    its source basis and commit. (b) An approved leaf refuses new claims; a change is a copy. This changes decision 77:
    a rolling forecast's roll becomes a copy of the approved cycle into the next cycle's leaf, instead of rolling one
    scenario in place under many publication labels; and decisions 121 to 123 then read hidden detail as at the
    leaf's approved snapshot. Workspaces (changes only, over a base commit) stay what they are: the draft and
    proposal layer, not versions. (c) Blends as named definitions over any bases, calculated on read, generalising
    `inherits_from_scenario_id`. (d) A variance read that finds the grain two bases share. (e) A per-application
    archive setting (12 months untouched by default) and a job that detaches a working leaf's partitions, never an
    approved leaf's. Size: medium, after item 83.
85. **Decided 2026-12-26: qualifiers and model definitions** (decisions 150 to 153; Pentatope's "Go with all four",
    19:29, and "Add slots on demand", 20:06). Qualifiers have no fixed cap and are stored as slots added on demand,
    named by code above storage; each model is one versioned definition changed through a model change set and
    previewed on live data; default models can be hidden. The grain dictionary and the sorted list were measured and
    rejected (decision 150, `benchmarks/grain/`). Items 83 and 84 can now change the claim table once. How a qualifier
    behaves was decided on 2026-12-27 (decisions 187 to 194, item 90): member-valued only, required, optional or not
    allowed per measure with a profile floor, missing reads "(none)", physical columns kept for the roles, five platform
    roles, required-from-now on new working versions, slots never reused, input level per measure.
86. **Open: what the configurable grid does not do yet** (decisions 147 to 149, 2026-12-26; a, c and g closed by
    decisions 155, 156 and 154 on 2026-12-27). (a) Closed: a form lists the rows a person could fill (decision 155);
    open still: empty rows for a parent entity in the context, or past 5000 rows or 400 columns, are not listed, and the
    links are checked against the entity only, not against every pair of dimensions. (b) Each visible parent is one more
    `ledger.pivot` read (with two hierarchy dimensions open, the reads multiply); fine for a working grid, not measured
    at scale (Pentatope set scale aside, 13:00). (c) Closed: totals preview the edits before a save on the screen
    (decision 156); open still: a total off the page, a variance column, a non-whole weight and an account that folds
    another way wait for the save. (d) A parent account adds its leaves by weight; an account that folds another way
    (avg, recalculate) under a parent makes the parent missing. (e) Period is not a context dimension: the span is
    `from` and `to`. (f) Totals show above their children only; first and last folds still wait (decision 133). (g)
    Closed: empty retracts the form's own input (decision 154); open still: a cell that also holds a load or a journal
    cannot be made empty, and a 0 typed into an empty cell books nothing. (h) Members picked in the context are walked
    from the hierarchy (400 at most), no search box yet. (i) The browser tests run in CI only: this workspace has no
    browser. (j) Decision 134 (time totals) also replaces `ledger.pivot`; when it lands, migrations 0009 and 0010 are
    drafted again on top of it.
87. **Planned: the model designer** (decisions 151 to 153, 2026-12-26, not built). (a) Slots added on demand
    (decision 150): `ul.add_slot` and the slot list read from the catalogue wherever d1 to d10 are named by hand,
    before a customer can add a qualifier past d10; the profile check (decision 188) reads the same list. (b) Reshape at
    volume is unmeasured: since decision 192 nothing is rewritten in place, but mapping a year of working facts to a
    new qualifier is a copy with a rule (decision 140) in one commit.
    (c) A preview holds one transaction open while it reads; fine for one grid page, not tested on a large
    application. (d) New code should stop branching on `model.kind` and read profile and basis instead. (e) Building
    from a file and an agent's draft need a language model, not wired yet (section 16.7). (f) Decision numbers 150 to
    153 were taken from branch head 9fef6ad; another thread's unpushed decisions above 149 would need renumbering at
    merge. Build order, recommended with the four decisions: the working grid first, then slots on demand (with item 83's claim change), then the designer:
    MD1 server (definition kind, operations, apply, preview; size M), MD2 gateway and Build › Models (L), MD3 shape on
    write and reshape (M to L), MD4 from a file, templates and the agent (M), MD5 dependency map, notes and size per
    measure (M).
88. **Planned: rules and the calc graph** (decisions 157 to 162, Pentatope's "Go with all seven", 2026-12-27 01:50, not
    built; R0 started 2026-12-30: rules are worked by one kernel over columns of exact rationals, `Calc.ev` the oracle).
    Order, chosen with the seven: R0 the integer columns and the one kernel, `Calc.ev` to the tests as the
    oracle (2 to 3 weeks); R1 edge kinds and cell-level recalculation, the property test, views by downstream
    closure (2 weeks); R2 the resident calculation, `calc_cell`, reading your own write (3 weeks), all right after the
    working grid; then the model designer server (item 87's MD1); then R3 the language (2 weeks), R4 the gateway
    routes (1.5 weeks), R5 Build › Rules with CodeMirror 6 (3 to 4 weeks), R6 reading a rule aloud from the IR,
    drafts from words as proposals, fixes, Essbase scopes (1.5 weeks): 15 to 17 weeks in all, about 6 to R2. Open:
    (a) loading 47M facts into columns is unmeasured (P3); if it fails, load by entity partition in parallel, then
    keep the columns on local disk between restarts, checked by commit and hash; (b) the reverse index per link type
    for `via` and contracts is unmeasured; (c) numpy works on one core for most of this, so past about 100M cells the
    columns need partitioning by entity; (d) decision 122's guarantee under decision 162 is proved again by the view
    test; (e) scope overlap after a reorg needs decision 33's effects to name rules; (f) the worker is a new process
    to run and watch beside the database (ADR 0003's one machine still holds); (g) decision numbers 157 to 162 were
    taken from branch head 161fbc1 (first written as 154 to 159 on e1bd392; the grid task took 154 to 156 first),
    with 134 left for the time-axis totals; another thread's unpushed decisions above 156 would need renumbering.
89. **Planned: the write path and workflow** (decisions 163 to 174, Pentatope's "Go with all twelve", 2026-12-27 10:13,
    not built). Order, chosen with the twelve: WP0 lock before read in `ledger.submit_grid`, `read_at` required at the
    gateway, the conflict DETAIL and dialog (163, 164; 1 to 2 days, first, because it is a data bug); WP1 spread and
    adjust previews with holds, kept leaves and several dimensions, the booking spread off the gateway (165; 3 to 5
    days); WP2 undo of a save and cell history (171; 1 to 2 days); WP3 the workflow definition, units, the seven
    actions, the holder projection and the write gate, the inbox and Plan status (166, 167; 2 to 3 weeks); WP4 checks
    at submit and the redline review (168, 169; 4 to 6 days); WP5 final approval to publication, snapshot and freeze,
    close and reopen (170, 174; 4 to 6 days); WP6 comments (172; 4 to 6 days, beside WP3 to WP5); WP7 server drafts
    (173; later). About 6 to 8 weeks for WP0 to WP6. Tests to add (t25 and a new t26, expected values worked out from
    claims): two interleaved saves without `read_at` end at one typed value; a spread after another person's child
    change is a conflict at the save; held and locked leaves kept and named; a quarter over months and cost centres
    adds exactly; a submitted unit refuses its owner (UL423 naming the holder) and accepts its reviewer; the round-2
    submitter cannot approve; a failing check blocks submit and an override is recorded; the redline equals the claims
    between two commits; the final approval's snapshot reproduces and later planner claims are refused; undo restores
    every cell and conflicts where one moved; a comment goes stale when its cell changes. Open: (a) the lost update of
    163 was found by reading the order of statements at e9564f2, not by running; WP0's first test proves it (WP0 built
    2026-12-27: t25 `one_door`, migration 0012; WP1's first part 2026-12-29: the spread and adjust previews and the booking route
    off the gateway, migrations 0019 and 0020); (b) the edit
    key (scenario, entity, account) makes planners on different cost centres of one entity and account wait for one
    save each: unmeasured, left until it is; (c) the clean freeze waits on item 84; (d) bottom-up only: Oracle's
    distribute and free-form paths, threshold routing and email are later; (e) undo of a commit that also touched
    cells the caller cannot see is refused, not done in part; (f) decision numbers 163 to 174 were taken from branch
    head e9564f2; another thread's unpushed decisions above 162 would need renumbering.
90. **Planned: qualifiers** (decisions 187 to 194, Pentatope's "All as suggested", 2026-12-27 21:37 UTC, not built).
    Order, recommended: Q0 the catalogue for every slot and for flow and origin, with item 87 (a) (S); Q1
    `measure_qualifier` and the profile check in the one write door and the loader, set-based, UL422 (188, 194; M);
    Q2 entity, flow and origin nullable with item 83's claim change (190; M, gated by the speed check in (a)); Q3 the
    engine finds owner, counterparty, flow and engine origin through roles instead of column names, and the estimate
    role (191; M); Q4 the "(none)" row in `ledger.grid_view` and `ledger.pivot` (189; S); Q5 required-from-now on new
    working leaves (192; S). Sizes are estimates. Settled 2026-12-27 22:19 UTC ("All as suggested"): a fact with no owner
    stays out of the TB totals and is read as reference data (decision 190), and making a required qualifier optional
    again applies to new working versions only (decision 192). Open: (a) a nullable entity needs a speed check on
    partitions and the consolidated read before item 83 lands (the TB totals keep `entity_id` and `flow_id` not null,
    since a fact with no owner never enters them); (b) reshape at volume is unmeasured (item 87 (b)): decision 192 rewrites nothing,
    but mapping old facts is a copy with a rule over a year of working facts; (c) roles are one more idea to explain to
    a customer; (d) closed: relaxing a requirement, see above; (e) input level (194) must
    agree with the dimensions work's rule on which members are bookable when decisions 175 to 186 land; (f) decision
    numbers 187 to 194 were taken from branch head 0f5dadc with 175 to 186 left for the dimensions and hierarchies
    work (committed elsewhere, not on this branch); if that work also numbers a section 12 item 90, one of them is
    renumbered at merge.
91. **Planned: the metadata catalogue** (decisions 195 to 206, Pentatope's "All twelve", 2026-12-28 10:15 UTC, not built).
    Order, recommended, after the working grid and the save fix and beside the dimensions build (DH2 is decision 198):
    C0 history on application, model and model_dimension, dated member properties, definition bodies validated
    (195, 197 in part; S); C1 `change_item`, the write guard and conflict check, with links, members, attributes,
    states and activation through it, free before go-live (198, 199; M); C2 the catalogue image and service behind the
    speed gate, Engine and Calc reading it (200; M); C3 kind registry, catalogue API, meaning cards, health (197, 201,
    202, 204; M); C4 builders, packs, vendor upgrades and promotions emitting change sets, agent tools and evidence on
    items (196, 203, 206; M); C5 the Build workspace (205; L). C0 and C1 can start without the rest. Sizes are
    estimates. Built 2026-12-28 (backlog build, t26): C0 (195, 197's body check) and C1 (198, 199), migration 0013;
    C2 (200), migration 0014, speed gate in `benchmarks/catalogue/`; C3 (197, 201 read routes, 202, 204 in part),
    migration 0015, with meaning cards for the default's 99 accounts and 23 dimensions and the industry packs' (Pentatope's "Every
    measure", 2026-12-28 22:54 UTC); C4's first part (198's loader and builders, 203's evidence and per-item outcomes),
    migration 0016; the rest of C4 (196's model document, 201's change set routes, 203's agent door, 206's vendor
    upgrades), migration 0017, 2026-12-29. Left from C4: packs writing models as `model_docs`, and three-way upgrades
    of the link types and definitions a pack declares. C5's first part (205): Build mode with search, health, a measures
    paste editor and the change tray, migration 0018, 2026-12-29.
    Open: (a) that `Engine` reads account classes and rates as known now while `Calc` reads as at a commit
    was found by reading the code, not by a test; C2's first test confirms or rules it out; (b) the speed gate is a
    target, not a measurement; (c) moving the database's write check onto a compact profile table written by the
    compile is a later, measured choice; (d) decision numbers 195 to 206 were taken from branch head 235ab87 with 175
    to 186 still reserved for the dimensions work, whose bundle may also number a section 12 item; renumber at merge
    if they clash; (e) C0 gave application and model the commit clock only: their calendar and reporting unit are read
    in place by about fifteen readers, so a change from a valid date waits for those readers to read the image (C2);
    model_dimension has both clocks; (f) member properties are read as valid today where a reader has no date (booking
    a line, Engine's money accounts) and at the read's date where it has one (rollups); the readers take the image's
    value in C2; (g) the guard covers the tables C1's items write; dimensions, units, scenarios, calendars, account
    classes and link types join it with their kinds in C3, and link types marked free stay free (their own policy);
    (h) a conversion that lets a measure with facts change type or unit (decision 151) is not built: such a change is
    refused; (i) the image holds catalogue objects, not links, trees (closures by structure epoch) or compiled rules,
    so a snapshot keeps its structure and rates hashes beside the catalogue hash, and the SQL readers and most of Engine
    (members, trees) still read the tables; moving trees in needs the dimensions work's structure epochs; (j) the speed
    gate passes at 100k members (compile 0.28 s, cold 185 ms, warm 23 ms) and at 46.9 MB for 1M, but at 1M a cold load
    takes 2.1 s and a warm one 63 ms: a large flat dimension read by page (dimensions D15) is the fix, not built; (k)
    the guards trust the platform service role (`app`), which can set the applying change set itself: screens reach
    only `ledger.*`, so the guard stops platform code that forgets the pipeline, not a hostile service login; (l) the
    change set routes of decision 201 run as `ledger_owner`, which today only reads and appends claims and receipts:
    they need insert on change_set and change_item and the apply's writes on the catalogue tables, a wider grant to
    decide with C4; (m) health has no rule-nobody-reads finding yet and is worked out on read, not compiled with the
    image; (n) the default's meaning cards were written for a generic company and are a starting point a customer's
    controller should review; a tenant upgraded by migration 0015 gets them only when its pack is applied again.
92. **Planned: dimensions and hierarchies** (decisions 175 to 186, Pentatope's "Go with all twelve", 2026-12-27 11:02,
    not built). Order, chosen with the twelve, after the save fix (163, 164) and the working grid (item 83): DH0 named
    trees, coverage, leaf-only booking, required attributes (177 to 180; 2 to 3 days); DH1 the structure argument, the
    epoch cache and fixed structures for security and units (175, 176, 186; about a week); DH2 change requests and
    labels (181, 184; 1.5 to 2 weeks); DH3 import and export (185; about a week); DH4 derived trees and the what-if org
    (182, 183; about a week); DH5 the Structure screens of section 19.17 (large). Built: DH0's named trees (177),
    2026-12-29, migration 0022. Leaf-only booking and required attributes (180), 2026-12-29, migration
    0023, with plan grain allowed up to each measure's input level (194, Pentatope's "Allow plan grain"); tree coverage
    (179), migration 0024; a booked member's first child needs a direct child (180), migration 0025. DH0 is done. DH1
    started: the grid's structure argument, defaults and lineage (175), migrations 0026 and 0027; the epoch cache (176),
    migration 0028, whose gate (a) missed on 2026-12-30 (1.35x to 1.63x warm, 24x cold), so grids default as_of; access
    as_is (186's access part), migration 0029. DH1 is done but for 186's planning units, which wait on 166. DH2 started:
    labels (184), migration 0030; the change request's policy (181), migration 0031. DH3 started: tree export and
    import through a diff (185), migration 0032. DH4 started: derived trees from list attributes (182), migration 0033.
    DH5 started: the Structure workspace (a third mode beside Plan and Build): the dimension list with each tree's
    coverage, a tree as of a date with a slider over the period ends and a compare of two dates, a member's page
    (labels, dated attributes, placements, open requests), a pasted tree file staged as one request, and the request
    inbox showing a request's staged links (`ledger.structure_dimensions`, `ledger.member_page`,
    `ledger.structure_compare`; gateway `/v1/structure/dimensions`, `/v1/dimensions/{dimension}/members/{code}`,
    `/v1/trees/{tree}/compare`; web `Structure.tsx`, browser test `structure.spec.ts`), migration 0034. Not yet:
    editing in the tree (drag to move, add or end a member there), the side-by-side compare and the label editor.
    Gates: (a) the epoch cache passes
    only if an as_was read at 50k cost centres, 3 trees, 24 months and 4 reorgs takes at most 1.3x today's
    single-date read; otherwise grids default to as_of their last period, declared and labelled, and as_was stays for
    consolidation and reports; (b) before a million-member dimension (customers, SKUs) is promised, load 1M members with
    2 trees and 3 attributes and time the load, the closure and a grid; if the link table's exclusion constraints and
    triggers cannot take it, such a dimension keeps no stored tree, only attributes and derived trees (182). Open: (c)
    the grid's one-date read was found by reading `ledger.grid_view` and `ledger.pivot` at 257f7ce, not by running;
    DH1's first test proves it; (d) the as_was default for actuals changes what an existing multi-month grid shows
    after a reorg, which is the point, but screens must show the structure line before it ships; (e) OneStream's
    pages refused automated reading, so its rows in the report are from product knowledge; (f) decision numbers 175
    to 186 were taken from branch head 257f7ce; another thread's unpushed decisions above 174 would need renumbering.
93. **Planned: master data** (decisions 207 to 231 and 80's amendment, Pentatope's "Core and differentiators",
    2026-12-28 11:48 UTC, and "Write all six", 13:13 UTC, not built). Order, recommended, after the save fix, the working grid, the dimensions build (item 92, DH2 change
    requests) and the catalogue's change items (item 91, C1), because the lens extends 175's structure argument and
    176's closure cache and every operation is change items: MD0 property definitions, resolve at apply and the
    expression language (213, 214, 225; 1.5 to 2 weeks); MD1 select, act, preview, stage, tree operations and
    validation by stage (215, 216, 226; about 2 weeks); MD2 the lens, compare and perimeter with structure-only sets
    (207, 208, 210; about a week); MD3 property previews behind their gate, deals, merge and split in SQL (209, 211, 212;
    2 to 3 weeks); MD4 crosswalk, match and feeds (218 to 220; about 2 weeks); MD5 domains, roles and policies, approval
    by money, assertions, reconciliation and the AI tools (217, 221 to 224; about 2 weeks); MD6 freeze windows,
    certification, the consumer registry with incremental extracts, and promotion as a catalogue diff (229, 227, 228,
    80; about 2 weeks); MD7, only once the core runs on a first customer, domain packs and the further screens (230,
    231). Screens come with each step
    in the Build workspace (205). MD0 started: property checks and platform tightening (213) and inherited values
    resolved at apply with their origin and follow-ons in the preview (214), new suite t27, migration 0035; and the
    selector language with its one evaluator (225), migration 0036. MD1 started: operations (215: a selector and an
    action staged as one item per member, checked again at apply) with set, clear to inherited and move under (216),
    migration 0037; validation by stage with acknowledgements and my issues (226), migration 0038. MD2 started: a
    grid read through one open request (207's lens), migration 0039; today against a request per cell (208), migration 0040.
    MD3: merges and splits already hand history on in grid reads (212, with 175), checked in t25. Sizes are estimates, about 12 to 14 weeks to MD6 for one person with AI help, not confident.
    Gates: (a) 209's 2x read; (b) 215's targets at 50,000 members. Open: (c) certification records an owner's
    attestation and is not itself a SOX control; whether an auditor accepts it as one is untested; (d) money-based approval and propagation at
    apply are untested ideas, and auditors may want an object-based floor, which 222 keeps; (e) EDM's capabilities
    were read by eight readers whose notes I checked against official pages, not by using EDM; (f) decision numbers
    207 to 231 were taken after 175 to 186 were replayed onto 2855b15 in this commit's parent; the report's draft
    numbers 219, 220, 221, 224, 225, 226, 227, 232 and 233 became 218 to 226, and 228, 229, 230, 231 and 218
    (screens) became 227 to 231.
94. **Planned: shared dimensions** (decisions 237 to 256, Pentatope's "Both hold, fold all in", 2026-12-31 12:11 UTC,
    and "All, push when green", 12:57 UTC, not built). Order, recommended: SD0 the key change and the binding (237 to
    239, 247; a migration that turns each application's dimensions into library dimensions with one binding each, and
    refuses where two applications hold a dimension with the same code); SD1 trees and properties across applications
    (240 to 242, 255, 256); SD2 versions, pins and adoption (244, 243); SD3 the usage index and library CI (251, 245);
    SD4 settings and catalogues (246, 247); SD5 stewards, identity and meaning (252 to 254); SD6 onboarding merge (248);
    249 held until a second application is real. Built: SD0 (237 to 239), 2026-12-31: `ul.dim` is a view over
    `ul.dim_def` (the dimension, organisation-level, codes unique) and `ul.app_dimension` (the binding with its slot), so
    every existing reader works unchanged; a second application binds library dimensions and reads the same members;
    local dimensions and promotion; models and trees take only bound dimensions; suite t29, migration 0058. Currencies
    and calendars were already organisation-level, so 247 needs only the method catalogue (SD4). Not yet in SD0: a
    screen or gateway door for the library, and readers that pick a dimension by its id alone may see two rows once a
    dimension is bound in two applications (found by reading, none failed in the suite). The Library page (237),
    2026-12-31: Build bar › Library lists the organisation's dimensions with owner, members and the applications that
    use them (claim column each), and opens one in Structure; `ledger.library`, `GET /v1/library`, migration 0059,
    browser test library.spec.ts. Larkspur Software's demo gets a second application, Larkspur Workforce, so the page
    shows sharing; Explore on Larkspur reads the same with it (checked). Not yet: creating or binding a dimension from
    the page, and the dimension picker in the new-application wizard. The dimension picker (238), 2027-01-01:
    Library › New application, an administrator names it, ticks library dimensions (entity, account, flow, origin always
    included; custom ones take d1, d2 ... in the order ticked), Create; `ledger.create_application`,
    `POST /v1/applications`, migration 0060, browser test library.spec.ts. Then, in the same step: the wizard picks the
    calendar and currency and names a first model carrying every dimension the application uses; the Library page lists
    the applications with calendar, currency and models, adds a dimension to the library and links a library dimension
    to an application in its next free column (`ledger.create_dimension`, `ledger.link_dimension`). Switching (238),
    2027-01-01: the top bar's Application picker moves an administrator's sign-in to any application of the
    organisation (others see only their own), every screen then reads it, and it stays after a reload;
    `ledger.my_applications`, `ledger.switch_application`, migration 0061. Not yet: who may use which application
    beyond administrators (the access model, stage 6), adding calendars or currencies, more models and scenarios after
    the first, and creation after go-live through a change set. A new application now starts with a first scenario
    (Plan by default), so Explore opens it: months across, no rows until data is loaded or typed. Its first model takes
    typed values, and Explore's Empty rows tick shows every line to type into. Each dimension it binds takes the
    library's tree, so totals such as Personnel add up and are not typed. Choosing another tree is not built yet. Screens in Build: Library, the binding matrix in the new-application
    wizard, application adoptions, library versions and health. Sizes not estimated yet. The five proofs that earn
    design 9.5 as proven: (1) a 100,000-member library bound to 5 applications runs library CI on a change in under 2 s;
    (2) one real customer-shaped application migrated: an Essbase outline and its Planning copy merged into one library
    with no member lost; (3) an application owner sees in plain words what a library change does to their application
    before it applies, and rolls back by moving the pin; (4) an accountant checks that planning and consolidation read
    one Entity through two trees correctly, including NCI on an 80% subsidiary and a 50% joint venture; (5) a grid
    reading five trees over 100,000 members on read, timed against the grid's page gate. Open: (a) the usage index must
    agree with a full compile, or CI passes a breaking change; (b) review mode shows two applications two versions of a
    member for a while, so the pin must show in the context bar; (c) OneStream's cube and scenario pages and Tagetik's
    documentation could not be read, and no vendor source on cross-application impact analysis was found, which is not
    proof that none exists; (d) the schema was read at Phase 0 (e118165) and the dimensions work at 257f7ce; later
    migrations may have changed `dim`, `link_type` or `attr_definition`, so SD0 starts by reading the head.

---

## 13. What an accountant should check

Nothing in this design has been reviewed by an accountant. The tests prove the engine does what is
written here, to the cent, against references I wrote from the same reading of IFRS. They cannot prove
that reading is right. These are the entries and judgments a reviewer should look at first, with where
each one shows in a consolidated read (`Engine.consolidate`, `Engine.cash_flow`) and the test that
exercises it. "Judgment" marks a policy choice the platform makes for every company today.

| # | Area | What the platform does | What to check | Shows in | Test |
|---|---|---|---|---|---|
| 1 | Translation | P&L at each month's average rate; balance sheet at the read month's closing rate; equity and investments at the historical rate of the month they happened | Average rate by month is acceptable for the group; which equity lines are historical | `tr`, `lines` | t01, t08 |
| 2 | Translation (judgment) | Goodwill, fair-value uplift and its deferred tax are assets of the foreign subsidiary, translated at closing rate | Matches IAS 21.47 for every acquiree | `Goodwill`, `FV_Uplift` lines by F_FX | t06, t09 |
| 3 | CTA | CTA is the sum of every amount's translation difference (F_FX), not a plug; NCI's share is moved to NCI (`CTA_NCI_Reclass`) | NCI's share of CTA is right under indirect ownership | `cta_check`, `CTA_NCI_Reclass` | t08, t10 |
| 4 | Year-end close (judgment) | Earlier years' P&L, NCI income included, closes into retained earnings on read, never booked; NCI equity is always the NCI's share of net assets at the read | That putting NCI income through retained earnings and taking NCI equity as a share of net assets gives the same equity split as a booked close | `Retained_Earnings`, `NCI_Equity` | t09 |
| 5 | Opening balances | This year's opening is last year's close at last year end's closing rate; the change in rate shows as F_OPEN on CTA | Opening equals last year's signed-off close | F_OPEN flow | t09 continuity |
| 6 | Restatement (judgment) | A correction posted to a closed year changes this year's opening retained earnings on the next read; once the year is locked (`ul.data_lock`) the correction is refused | Whether unlocked prior years should be allowed at all, and who may lock | `Retained_Earnings` F_OPEN | t09 restatement, lock |
| 7 | Acquisition | Goodwill = consideration + fair value of interest held before + NCI - share of fair value of net assets; NCI proportionate or at fair value, chosen per record | Consideration includes contingent and deferred parts (the record takes one figure); NCI choice per deal | record basis, `Goodwill` | t03, t06, t07 |
| 8 | Fair-value uplift (judgment) | Straight-line over `uplift_life_months` from the acquisition month, the acquisition month charged in full; deferred tax on it at the record's rate, unwinding with it | First-month convention; one life per acquisition (not per asset class); tax rate source | `Uplift_Depreciation`, `DTL_Unwind` | t06 section 5, t08 |
| 9 | Step acquisition | Interest held before re-measured at fair value, gain to P&L; an associate's OCI recycled; the associate's carrying amount derecognised at the month before control | Gain sign and amount; which OCI recycles and which goes to retained earnings | `Assoc_OCI_Recycled`, step gain | t06, t09 |
| 10 | Impairment | Goodwill written down against P&L; under full goodwill the NCI bears its share | Impairment is never reversed (the platform has no reversal record) | `Goodwill`, impairment line | t06 |
| 11 | Ownership change, control kept | No lines: the engine derives it from the dated ownership links; difference to `Ownership_Change_Equity` | That nothing goes to P&L | `Ownership_Change_Equity` | t06, t07 |
| 12 | Loss of control | Net assets, NCI and the investor's share of CTA leave through P&L lines; interest kept re-measured at fair value and equity-accounted after | Gain formula; that only the investor's share of CTA recycles | disposal lines | t03 (engine within 3 rounding units of the IFRS 10 formula), t06 |
| 13 | Intercompany | Eliminated at the lowest common parent, P&L by the month the flow happened; mismatches go to IC_Diff_PL, IC_Diff_BS, IC_Diff_Dividend, not to either side | Who clears an IC difference, and by when | `elims`, IC_Diff lines | t06, t07 |
| 14 | Dividends | Checked against the direct owner's share; difference line | Dividends paid up a chain of part-owned companies are not checked | `ul.dividend_breaks` | t07 |
| 15 | Unrealised profit (judgment) | The seller's latest margin (share of the selling price) applies to all the buyer's stock from it; a change in margin is charged in the month it changes | Latest margin on all stock, not margin by purchase layer (FIFO). Material if margins move | `Unrealised_IC_Profit`, `IC_Inventory` | t10 |
| 16 | Unrealised profit, NCI (judgment) | Upstream: the seller's NCI bears its share; downstream: the parent bears all; charged where the profit is held back | Upstream allocation is the policy you want | `NCI_Income`, `NCI_Equity` | t10 |
| 17 | Unrealised profit, gaps | No deferred tax on it; stock bought before control is a sale to an outsider; stock with no margin claimed is listed (`urp_no_margin`) and not adjusted; no unrealised profit with associates | Deferred tax on unrealised profit is usually required; who must claim margins | `urp_no_margin` | t10 |
| 18 | Cash flow | Indirect method from the flow split; acquisitions and disposals net of cash; FX on cash separate; each line rounded once, so a line can differ from a hand figure by rounding units (3 at 3.7M claims) | Classification of dividends paid to NCI and interest; that rounding units are acceptable | `cash_flow` | t01, t03, t08, t09 |
| 19 | Rounding | Exact fractions throughout, rounded half-even once per line at the end (one rule since decision 58); an allocation's lines split by largest remainder so they add to the sender's total | A total is the sum of rounded lines, not a rounded sum | every read | all, t14 |
| 20 | Not modelled | Deferred tax on unrealised profit; Pillar Two beyond the core computation; carve-out statements | Which of these your first customers need | none | none |
| 21 | Entity merge (judgment) | From the merger date the merged entity's balances move into the survivor's currency at one frozen cross rate; intercompany between the two is extinguished into a merger reserve in equity; the merged entity's NCI keeps its share through the survivor | Whether the reserve should go to retained earnings; that one cross rate on the date is acceptable | `Merger_Reserve` | t13 merger |
| 22 | Proportionate consolidation | A joint operation's lines at the investor's share; intercompany with it eliminated at the partner's share; no NCI | That the joint arrangements so marked are joint operations under IFRS 11 | operator lines | t13 proportionate |
| 23 | Change of functional currency | Earlier balances re-expressed at the rate on the change date (IAS 21.37); CTA stops for them | The change date and rate | F_FX lines | t13 currency_change |
| 24 | Hyperinflation (judgment) | Non-monetary items restated by the index from their month; gain or loss on the net monetary position to P&L; all at the closing rate (IAS 21.42) | Which accounts are monetary (an attribute on the default accounts); the index | `Hyperinflation_NMP` | t13 hyperinflation |
| 25 | Pillar Two | ETR per jurisdiction, SBIE, top-up, QDMTT or IIR, de minimis | Every simplification in section 12 item 29 | `Engine.pillar_two` | t13 pillar_two |
| 26 | Closing a period, and totals with hidden detail (decisions 62 and 64) | A close waits for postings already open and refuses postings that arrive during it; a total read by someone not cleared for its detail is complete, with the hidden part at trial balance grain | That a close in your process is one lock per scenario and period (entity locks are finer), and that showing an entity's salaries total at trial balance grain is acceptable where an entity has very few employees | `ul.close_fence`, `ledger.grid` | t15 fence, totals |

---

## 14. Verified and not verified

Verified on PG16 today:
- schema-v3.sql loads clean from nothing and every test above passes on it.
- Four companies built with no core edits.
- Acquisition, disposal, reorg and reclass produce figures equal to independent calculations (disposal within 1 cent).
- One consolidation operator: the platform engine and the benchmark both run on it, exact against round 3,
  with all five record kinds written through the store; its speed at 18M claims is within 11% of the old one.
- Cash flow and the CTA split by flow are exact at 3.7M claims (split equals unsplit, CTA equals its F_FX parts).
- Records dated in an earlier fiscal year: exact at six year cuts; opening equals last year's close; a late
  correction restates opening retained earnings exactly; a locked year refuses it.
- Unrealised profit on group stock: exact against an independent reference across upstream, downstream,
  sub-group, pre-control and no-margin cases.
- The link model reproduces the consolidation benchmark exactly.
- Records cannot be edited, deleted, added to or self-approved, and a changed basis or price is caught.
- TB totals stay exact under 8 concurrent writers and retractions, and obey entity scope and sensitivity.
- Change control after go-live refuses every direct write and only takes an approved change set.
- An approved snapshot carries hashes of rules, structure and rates, and the stamp verifies.
- AI layer (t11): variance attribution exact on 161 account tables around every round-3 event, each step
  isolated by a change whose answer is known; drafted narratives pass the database check and 7 kinds of
  wrong narrative are refused; consolidation journals equal the engine to the cent at 4 months; the Essbase
  builder's pack reconciles 3,672 cells and 184 rule cells on the synthetic fixture and wrong mappings are
  refused; an agent cannot approve, activate, apply or write the main line.
- The AI layer reads the master data graph (decisions 29 to 32): the structure step splits by change set and
  names it; misbookings against the declared links are their own step, or a note where they change no figure;
  steps still add up exactly; an explanation and its narrative are checked for the reader's scope and
  clearance (pay data refused to a reader without personal clearance); every path a narrative cites is a link
  valid on its date, and forged or late paths are refused; the builder's attribute, UDA, alternate entity,
  rename and move links reconcile and the database checks the rename and move against both outlines.
- The database recomputes the Essbase reconciliation from the stored source itself (decision 28): it agrees
  with the sandbox on the right pack and both wrong ones, refuses a forged "0 differences" at every step,
  and activates only the body a person approved; an agent cannot load or change the source.

- What a change triggers: in 19 previews (four scenarios, three extra change kinds, three change kinds on
  each of the four companies) nothing moved outside the declared effects, and the declared preview equals the
  full one on every part it computed (t03, t12); a too-narrow declaration is caught.
- The close calendar's critical path, the rule graph's order and cycle refusal, dependents, the key-account
  control check, payroll and intercompany checks, profit centres and counterparty kinds (t01, t02, t03, t12).
- Rename, merge and split restate as-is reads exactly (t12).
- Decisions 40 to 52 (t13): an entity merge consolidated with its intercompany in the merger reserve and NCI
  exact; every record kind exact on all four companies (loss of control within 1 cent of the IFRS 10 formula);
  proportionate consolidation equal to full consolidation's attributable profit; GAAP views differing from
  local by exactly their adjustments and a statutory sub-group; plan grain for four pairs on four companies; a
  functional currency change and IAS 29 restatement against calculations in the test; Pillar Two, transfer
  pricing, price-volume-mix and emissions against references; the dispute workflow's refusals; vendor
  releases installed, extended, protected and upgraded on all four packs; an ERP and HR extract proposed,
  reconciled by the database, approved by a person, loaded to the cent and consolidated.

- Decisions 53 to 61 (t14): a bound login cannot read the tables or call internal functions and cannot widen its
  tenant, scope or clearance by setting them; writes are retry-safe; manual actuals are refused; proposals,
  reviews and approvals keep author and approver apart and re-check the author; reads carry their claims and
  read as at any commit; a claim cannot be written under another transaction's commit.
- Decisions 62 to 69 (t15): with two sessions racing, a close waits for an open posting, and a posting that
  meets a close waits and is refused, so nothing lands in a closed period (before, one claim did); the ledger
  role can only read and append; totals through the API are complete when detail is hidden; drill-through,
  allocate-and-post, read-only and deny exceptions and slots d7 to d10 each against figures written in the test.
- Decisions 70 to 73 (t16): an agent's proposal without evidence, with a made-up claim or with a wrong figure is
  refused; outcomes and reasons are recorded and measured per model; capabilities hold per subtree; the checks
  find a wrong cost centre, a closed period and an inactive member, and an approval must override them.

- Decision 74 (t17): plan input on the default and the four companies only on combinations the links allow, as
  at the period, through the API, the service's own writes and an agent's proposals; exceptions only through an
  approved change set and only inside their dates; actuals flagged, never refused; what `valid_members` offers is
  accepted by a write; at 50k cost centres a 1.2M-claim plan load and 5,000-line submissions (section 11).

Not verified for decision 74: a planner's view of the granularity choices (section 12 item 51); a real company's
master data (only the fixtures, which already held two conflicting store locations); a what-if of an unapproved
reorg (refused today, item 49).

Not verified for decisions 62 to 73: a real language model's proposals (the evidence in t16 is written by the
test); the fence under many writers at once (two sessions only); deadlocks between a multi-period close and
postings (expected, ended by Postgres, not provoked).

Not verified:
- Accounting review by a person.
- Real company data (all data is generated).
- The records on real data or with an accountant (they are tested only on generated data).
- That the accounting policies in section 13 are the ones you want (the references share my reading of IFRS).
- The flow-split read fast enough for an interactive close: 3.1 to 3.7 s at 3.7M claims since decision 85 (11 to 16
  s before); fine for a close, not yet for a grid that rereads on every click (section 12 item 66).
- Deferred tax on unrealised profit; margins by purchase layer; unrealised profit with associates.
- The open parts of the 4 "Partial" scenarios (Pillar Two beyond the core, ESG beyond emissions, a change in
  an ERP chart between extracts, carve-out statements).
- A real ERP or HR export (only my synthetic files), a tax specialist on Pillar Two, an accountant on IAS 29
  and the merger reserve.
- That the default close calendar, processes and key accounts match a real close.
- A graph database comparison.
- A real language model's narratives against the check (none is wired in), and a real Essbase application.
- That a stored import source is the customer's real application: the database checks the pack against the
  source, and a person vouches for the source.
- That the attribution step order (volume, booking, structure by change set, closing rate, average rate) is the
  one finance wants.
- The narrative graph check for anyone other than the work item's owner.
- The ledger API under sustained concurrent load (only the retry and conflict cases are tested), and the
  live-commit check against a sealed commit.

---

## 15. Rating

**8 out of 10** as a platform foundation, unchanged after testing the unchecked parts (was 7.5 before
decision 19). The consolidation engine on its own: 8.5.

Why not lower: every decision from today is in the schema, enforced by the database rather than by
convention, and tested; the universal default plus extension held across four very different
companies with no core edits; consolidation is exact against the benchmark, now also across fiscal
years, for unrealised profit, and for cash flow and CTA at 3.7M claims.

Why it did not move: testing the unchecked parts found five silent engine defects. They are fixed, but
they show that untested paths in this engine are wrong more often than I assumed, and 12 of the 20
platform scenarios are still partial or not built. The flow-split read takes 19 s at 3.7M claims, the ring
check is slow at scale, and no accountant or real company data has touched it.

The step to 8.5: an accountant works through section 13; one real company's year runs through it; the
flow split moves into SQL.

Rechecked after the coverage gaps (decisions 33 to 39): **still 8.** The design now does what you approved
at 13:39 to 13:45 in 51 of 64 points (39 before), every semantic has engines reading it, and the preview
obeys what each change can trigger, which also made it 2 to 3 times faster at 50k cost centres. The ring
check went from 110 s to 0.8 s. None of that is the evidence the 8.5 needs: no accountant, no real company's
data, and the 15 s flow-split read at 3.7M claims is still in Python. The default's close calendar and
controls are my own starting point, not a reviewed close.

**AI layer: 7.5 out of 10** (was 4 before section 16, 7 before decision 28; unchanged by decisions 29 to 32,
see below). Every number an AI shows now
comes from the engine and reconciles to the cent, text that does not cite it correctly is refused by the
database, no agent can approve, activate or write the main line, and an imported pack passes only on the
database's own recompute from a source no agent can touch. That is the part that has to be right first, and
it is tested. Why not higher: no language model is wired in, so how often a real model's text passes is
unknown; the Essbase builder has only met my own synthetic Essbase; attribution is one fixed step order
inside one read window. The step to 8: run a real model against the narrative check on a month of real
variance questions, and one real Essbase outline and export through the builder. It does not move the platform's 8: the AI layer was not what held it
back.

**The AI layer's use of the master data graph: 7.5 out of 10** (was 5 before decisions 29 to 32). An
explanation now says which change set moved a number and by which link path, shows misbookings against the
declared links, and is checked for the person reading it; the builder brings an Essbase application's
attributes, UDAs, shared members and outline history into the graph as links. I gave the AI layer 7.5 before
I had counted the graph; counted, it would have been about 6.5. These decisions bring it back to 7.5, they do
not lift it past. Why not higher: the guard checks the owner only; clearance changes are not approval-
controlled; `ul.neighbours` still returns members without their semantic or link type (section 17 G8, the
coverage task's); the AI has not been asked to explain a company graph it was not written for; everything
runs on generated data and my own Essbase.

Rechecked after the open items (decisions 40 to 52): **still 8.** The scope moved a long way: 16 of the 20
platform scenarios done (9 before), 60 of 64 design points built and tested, an entity merge, every record
kind on four companies, proportionate consolidation, GAAP views, IAS 21.37 and IAS 29, the four packs as vendor
releases, and onboarding from ERP and HR files with the database reconciling them. Each was tested against
figures the test works out itself, and building them found one more silent defect (a check that named
Salaries missed the accounts placed under it). What the 8.5 needs is unchanged and none of this supplies it:
an accountant on section 13 (now 25 items), one real company's year (the ERP and HR files are mine), and the
flow-split read in SQL. Several of the new pieces are simplified on purpose (Pillar Two's core only, emissions
only, events on the first day of a period) and are listed in section 12, items 27 to 37. Onboarding from ERP
and HR on its own: 7, because it has only met my own files.

Rechecked after the schema v6 review (decisions 53 to 61): **still 8**, with one risk retired. v3 trusted the
tenant and clearance any connection set for itself; a bound login can no longer read or write anything except
through the ledger API, which works out who is calling from the login. The platform service's own login is
still trusted, as an application server's is, so it must never reach a person or a tool. The other eight
items are hardening and exactness (retries, live commits, keys, sensitivity, one rounding rule, lineage,
direction, journals), each tested. None of them is the accountant, the real company or the faster read the
8.5 needs.

Rechecked after the schema v7 reviews (decisions 62 to 73): **still 8**, with one more real defect closed. The
period fence fixes a hole I showed on v3 (a posting open during a close committed into the closed period). The
rest is hardening and the AI controls you asked for: least privilege, complete totals, drill-through, access
exceptions on links, ten custom slots, and agent proposals that carry checked evidence, measured outcomes,
capabilities per subtree and checks before approval. The AI layer moves from 7.5 to **8**: an agent can now be
held to what it may do and where, its evidence is checked and its accuracy is measured, which is what a real
model needs before it is trusted. It does not reach 8.5 until a real model runs through it. The platform's 8.5
still needs the accountant, one real company's year and the faster consolidated read.

Rechecked after valid plan combinations (decision 74): **still 8.** Plan input now meets the same master data as
everything else: the rules are read from the links each application already declares, so the default and the four
companies got theirs with nothing to configure, an exception is an approved, dated change like any other structure,
and every writer is checked, not only the API. It found a real defect in my own test data (two Apple-like stores
whose location is not their cost centre's). The feature on its own: **7.5**. Why not higher: whether a mapping
means "booked here" is inferred from its semantic, and a pack has to switch off one that does not (section 12 item
48); a what-if of a reorg not yet approved is refused (item 49); the conflict check is not yet in the checks run
before go-live; the granularity choices are mine (item 51). None of this is what the platform's 8.5 needs.

Rechecked after the capability gaps (decisions 75 to 84): **still 8.** The design was missing an application layer
above the ledger: models that are components with declared contracts between them, a rule language with a
compiler, promotion between environments, publication as one certified flow, grids. All of it sits on what was
already there (claims, definitions, the rule graph, workspaces, snapshots, the ledger API), so nothing was a second
store or a second engine, and building it found two defects in the existing design (headcount added into money
totals; the schema build racing itself). The twelve subsystems and the contracts are rated one by one in section
18.2: contracts 8, consolidation 8, metadata 8, variance 8.5, temporal 7.5, orchestration 7.5, publication 7.5,
calculation studio 7, planning 7, data integration 7, deployment 7, AI 6.5, grid 6.5. The platform does not move
because the 8.5 still needs the same three things (an accountant's review, one real company's year, a faster
consolidated read), and the new calculation on read for plan models is Python that has not been measured at
millions of cells (section 12 item 54).

Rechecked after the set-based read (decision 85): **still 8.** The consolidated read at 3.7M claims takes 3.1 to
3.7 s instead of 11 to 16 s on the same machine, exactly the same figures, with Postgres still the record and
DuckDB holding nothing past one read. That answers most of the third condition for 8.5; a grid that rereads on
every click still wants the cache in section 12 item 65. The other two conditions are untouched: no accountant has
worked through section 13 and no real company's year has run through it. Consolidation on its own moves from 8 to
**8.5** (section 18.2).

---

## 16. The AI layer

Added 2026-12-18 (decisions 23 to 27; decision 28 and decisions 29 to 32 the same day). The rule the whole layer follows:

```
   the engine computes every number           a model may only write words around them
   ─────────────────────────────────          ─────────────────────────────────────────
   exact, from the one operator                every figure cites a line of the engine's table
   checked to the cent by tests                the database checks the citations and refuses the text
   an agent proposes                           a person approves, activates, applies
```

So a model can be swapped, retrained or wrong without a wrong number reaching a person: text that does
not reconcile is refused by the database, and nothing an agent writes reaches the main line until a
person who is not the agent approves it. No language model is called anywhere in this design today.
`ulp/ai.py` drafts text with a fixed template (`draft_narrative`) that stands in for one, so the checks
are tested against both good and deliberately wrong text.

### 16.1 Exact variance attribution (decision 23)

Question it answers: why did this consolidated cell move between two reads (two months, two scenarios,
a read and a staged change set, the same month before and after a rate restatement or an adjustment book)?

```
 read A ───────────────────────────────────────────────────────────────────────────────► read B
   S0                 S1                 S2                  S3                  S4
   A's claims    ──►  B's claims    ──►  B's claims     ──►  B's claims     ──►  B's claims
   A's structure      A's structure      B's structure       B's structure       B's structure
   A's rates          A's rates          A's rates           B's closing         B's closing
                                                             A's average         B's average
        └── volume ──┘    └─ structure ─┘     └ rate_closing ┘    └ rate_average ┘
                                                                  (historical goes with average)

 each state is one evaluate() of the one operator (ulp/consolidation.py, attribution_states)
 each step = state(i+1) - state(i), split by the cell entity that produces it, on its own books or as an elimination
 the steps telescope: their exact sum is the engine's exact change, by construction and checked every time
```

"Structure" is everything that is not a claim or a rate: ownership links, consolidation records (an
acquisition's goodwill, an impairment, a loss of control), hierarchy. A's ownership and rates past A's month
are held at A's month, so a later month read under A's structure means "as if nothing had changed".

Since decision 29 two steps are finer (section 16.8): a booking step sits between volume and structure,
and structure is split into structure_1 .. structure_n, one per change in effective-date order, each naming
its change set. The sum is the same exact change.

`Engine.explain(A, B, node)` returns one table per account that moved:

```
 Assoc_OCI at TOTAL                                    cents, natural sign
 ┌─────┬──────────────┬────────┬──────────────┬──────────────────┐
 │ id  │ step         │ entity │ place        │ amount           │
 ├─────┼──────────────┼────────┼──────────────┼──────────────────┤
 │ L1  │ volume       │ B      │ elimination  │    -3,547,203.02 │
 │ L2  │ volume       │ P      │ elimination  │    +3,502,701.76 │
 │ L3  │ structure    │ P      │ elimination  │    -3,196,882.70 │
 │ ... │              │        │              │                  │
 │ R   │ rounding     │        │              │   at most 3 cents│
 ├─────┼──────────────┼────────┼──────────────┼──────────────────┤
 │ T   │ total        │        │              │    -5,109,793.68 │  = B's reported line - A's
 └─────┴──────────────┴────────┴──────────────┴──────────────────┘
 checks: exact_steps_equal_engine (Fractions, no tolerance); table_sums_to_reported (with the rounding line)
```

Lines are rounded half away from zero; one rounding line per account makes the table add to the change the
engine reports. The rounding line is bounded by the database (`table_rounding`: at most one cent per line).

### 16.2 Narrative that can only cite the table (decision 24)

```
 Engine.explain ──► table ──► model (today: draft_narrative template) ──► text with [T] [step] [Ln] citations
                       │                                                       │
                       └──────────────► ul.narrative_check(table, text) ◄──────┘
                                         refuses:  figure_mismatch     a cited figure is not the line's amount
                                                   sign_mismatch       "rose" on a fall, "added" on a cut
                                                   uncited_figure      a money figure with no citation
                                                   unknown_citation    [L999], a line the table does not have
                                                   material_step_not_cited  a step with 25% or more of the movement left out
                                                   table_total / table_lines / table_step / table_rounding
                                                                       the table itself does not add up
                                                   percent_of_zero     a percentage of a zero base
 event 'explained' on a variance item ──► trigger event_ai_guard: needs the table and text, a passing check,
                                          and the table's end value equal to the item's anchored value
 event 'approved'                     ──► refused for an agent and for the preparer (existing event_apply)
```

### 16.3 Essbase-to-vNext config builder (decisions 25 and 28)

```
 person or service: ai.load_source ──► ul.import_source + ul.import_file (outline, calc, export, retrieve as text)
                                         append-only, files written only in the loading commit, an agent refused;
                                         fingerprint = SHA-256 of the four files (ul.import_source_hash)
                                 │
 outline.csv + calc.csc ──► ulp/ai.build_pack ──► extension pack (proposal only; the default is never edited)
                                 │                 accounts (reused when name and class match, else ESB_ prefix),
                                 │                 essbase_account and essbase_account_alt hierarchies with
                                 │                 signed weights, entities, period map, rules (expression in
                                 │                 vNext codes) from member formulas and calc assignments,
                                 │                 display sign, source_names (Essbase name -> code), flags
                                 ▼
 builder's own check, ai.reconcile: sandbox tenant = default pack + the proposed pack, level-0 export loaded
                                 as claims and read back through the platform (a cross-check; decides nothing)
                                 │
                                 ▼
 ai.propose (agent): draft definition kind extension_pack: pack, source_id, source fingerprint, figures
                                 │
 ul.import_pack_check(body), run by the database itself at each of these steps:
   submitted, approved  (trigger event_ai_guard)          activation  (trigger definition_activation_guard)
     1. body.source_id names a stored source of the body's origin, and body.source is its fingerprint
     2. ul.essbase_reconcile(source, pack): parse the stored outline, export and retrieve in SQL; recompute
        every stored account x entity x month, quarter and year through the pack's links, weights, display
        signs and each account's time balance; each rule expression against the retrieve (half to even at 2
        places) or the stored export; unmapped export cells and unknown codes count as differences
     3. refused unless cells > 0 and differences = 0, and unless the figures the body records equal these
   approval: records the body's SHA-256 and the database's figures in the event
   activation: refused for an agent, and for any body other than the one a person approved
                                 │
 person: approve (not the preparer, not an agent) ──► activate ──► apply_pack: Loader.apply in a commit
         of kind 'proposal' that names the work item ──► event 'applied'
```

What the database recomputes is the same arithmetic as the sandbox read, written a second time in SQL:
on the fixture both give the same figures for the right pack and for both wrong ones. The check runs in
0.18 s (0.27 s on the extended fixture of decision 32); with PostgreSQL's query compiler (JIT) on it took 5 s,
so the function turns JIT off.

What it converts and what it leaves to a person:

| Essbase | vNext | Status |
|---|---|---|
| Account hierarchy, + and - consolidation | account rollup with signed weights | converted; reconciled |
| Shared members (alternate rollup) | second hierarchy `essbase_account_alt` | converted; reconciled |
| Shared entities (alternate entity rollup) | hierarchy `essbase_entity_alt` under its own root, flagged `entity_alternate_root` | converted; reconciled (decision 32) |
| Attribute dimension (Market_Size on Entity) | derived dimension `ESB_Market_Size`, mapping link type `essbase_entity_market_size` | converted (decision 32) |
| UDAs (Flash, HR_Owned, Local_GAAP) | derived dimension `ESB_UDA`, membership link types `essbase_account_uda`, `essbase_entity_uda`; the class UDA still sets the class | converted (decision 32); a UDA used inside a calc script is not |
| Rename since the previous outline | old member retired at the fiscal year start, its links ended; lineage link `essbase_account_lineage` new to old {kind: rename}; old name kept in `source_names` | converted, Account only; checked by the database (decision 32) |
| Move since the previous outline | old parent link ended, new one started, at the fiscal year start | converted, Account only; checked by the database (decision 32) |
| Label only with no child | dropped, flagged | flagged |
| Time balance (flow, last, balance sheet) | account time balance | converted; reconciled |
| Expense reporting, display sign | definition `essbase_view` display_sign | converted; reconciled |
| Dynamic calc ratio (Gross_Margin_Pct) | rule, calc on read, half-even to 2 places | converted; reconciled to the retrieve |
| Calc script assignment (Bonus_Accrual) | rule, stored, flagged `stored_rule` | converted; reconciled to the stored export |
| CCONV, DATACOPY | not converted, flagged `calc_not_converted` | left to a person (translation and copies are the engine's own job here) |
| Entity currencies, ownership | every entity in reporting currency, flagged `currency_assumed`, `ownership_missing` | left to a person |
| Cash flow category of balance sheet lines | flagged `cash_flow_missing` | left to a person |

### 16.4 Consolidation journals (decision 26)

```
 ul.consolidation_requirements(date) ──► blockers (a record needed and not frozen yet)
 Engine.consolidate ──► elims_exact (kind, investor, entity, node, exact lines) and translation (F_FX) lines
 Engine.cash_flow   ──► acquisitions and disposals net of cash, FX on cash, non-cash add-backs
            │
            ▼
 Engine.consolidation_journals(scenario, period, node)
    elimination journals, one per kind, entity and node: ic_bs, ic_pl, ic_div, investment, nci, associate,
                          record, disposal, ownership_change; lines rounded, one line per journal absorbs
                          the rounding so it balances, its imbalance on Consol_Equity_Adj
    translation journals, one per entity: the F_FX lines, CTA included
    cash flow adjustments
    checks: journals_balance, eliminations_equal_engine, journals_rebuild_tb, cash_flow_identity, cfa_equal_engine
    tb_hash: the consolidated TB the drafts were made from
            │
            ▼
 ai.propose (agent): draft definition kind consolidation_journal with as_of_tx ──► proposal work item
 trigger event_ai_guard on 'approved': refused if any check is not true, and refused as stale if anything
         other than a publication, an export or this proposal was committed after as_of_tx
 posting an elimination as a claim stays refused (engine origin O_ELIM, decision 2): the journals are a
 review and export document; the numbers stay engine output (option B)
```

### 16.5 Agents propose, never write (decision 27)

`ul.agent_main_line_guard` (trigger on member, link, link_type, account_class, member_attr, member_state,
rate, definition) refuses any insert or update by an agent principal on the main line. An agent may stage a
link in a change set, write a draft definition, open a proposal or a variance item and record events that
are not approvals. Claims were already guarded (an agent needs a workspace). Every approval, activation and
apply is a person's, and the person approving cannot be the preparer.

Since decisions 70 to 73 a proposal through the ledger API has a life of its own, all in the database:

```
agent (capabilities on its responsibility links, decision 72)
  |  ledger.submit('propose' | 'propose_input', lines, evidence)      or ledger.allocate(..., evidence)
  v
evidence checked (decision 70): model version, prompt and context SHA-256, cited claims readable,
                                cited cells equal to the ledger now        -> refused if not
plan input (decision 74): every line on a combination the links allow        -> refused if not, by line
checks run (decision 73): locks, member state, combinations, materiality -> stored, never refused
  |  receipt (body incl. evidence, in the hash chain) + proposal_evidence (checks when proposed)
  v
person allowed to approve, not the author: ledger.review -> lines, evidence, checks then and now
  |-- approve as proposed            -> outcome accepted, lines booked
  |-- approve other lines + reason   -> outcome modified, difference kept, those lines booked
  |-- reject + reason                -> outcome rejected, nothing booked
  |   (checks failing now: reject, or approve with reason checks_overridden; plan input the links no longer
  |    allow cannot be overridden: reject it, or approve the exception first)
  v
proposal_decision (decision 71) -> v_agent_accuracy, v_agent_rejections: acceptance by agent and model
```

### 16.6 Results (tests/t11_ai_layer.py, round 3's group)

| Section | What it proves | Result |
|---|---|---|
| attribution | 7 pairs of months around every round-3 event (step acquisition, acquisition, NCI purchase, loss of control, partial sale, impairments) and January to December; every account that moved | 161 account tables, all four steps used; exact sum of steps = engine's exact change on every one; largest rounding line 3 cents; 0.8 to 1.6 s a pair |
| isolation | three changes where the answer is known in advance | EUR closing rate +1% in December: only rate_closing moves (10,287,824.20), volume and structure 0. H's ownership 80% to 90% from P07 staged in a change set and previewed: only structure moves, NCI equity -60,700,746.17. A EUR 1,234,567.89 revenue correction in the MGMT_ADJ book, LEDGER read against MGMT read: only volume moves, revenue by exactly 1,369,779.00 = amount x H's December average rate, rounded once; the LEDGER read is unchanged |
| narrative | the template's text passes; wrong text is refused with the right reason | 161 of 161 drafted narratives pass; 7 of 7 kinds of wrong narrative refused with the expected code; the explained event takes a checked narrative and refuses a bad one, one with no table and one ending at another number than the anchor; an agent's approval refused; a person's accepted |
| journals | P03, P06, P09, P12 | all 5 checks true each month, no blockers; 129 to 213 journal lines, 0.24 to 0.33 s a month; agent approval and activation refused; a person approves a fresh draft; posting an elimination refused for a person and for an agent; after a later correction the draft is stale (tb_hash) and a person's approval is refused |
| essbase | the synthetic fixture against the round-3 tenant | 3,672 of 3,672 exported cells equal to the cent; 184 rule cells (136 ratio, 48 calc) equal; 0 export cells unmapped; two wrong mappings (Returns added, accumulated depreciation added) found 544 and 136 differences and were refused at submission and at activation; the agent could not apply the pack itself, approve or activate it; a person approved, activated and applied it; core catalog, the 11 reused default accounts and the round-3 consolidated TB unchanged after applying |
| database reconciliation (decision 28) | the database recomputes; a recorded figure is never enough | database figures equal the sandbox's for the right pack (0 of 3,672 and 0 of 184) and both wrong ones (544 and 136), 0.27 s. Refused: the wrong pack carrying the right pack's "0 differences" at submission, at approval and at activation; the right pack recording one cell more than the database finds; no source named; a source not stored; a source with only some files; a fingerprint that is not the source's; the agent swapping the wrong pack in after submission (refused at approval); the agent adding an account after approval that still reconciles (refused at activation as not the approved body). The source: an agent cannot load one; a file cannot be edited or deleted, nor added after the loading commit; the stored fingerprint equals the files'. The approval event carries the database's figures |
| essbase graph mapping (decision 32) | attributes, UDAs, shared entities, a rename and a move become links | Market_Size is a mapping link on 4 entities; 6 UDA links; the class UDA still sets the class; E_CA and E_DE shared under an alternate root; Service_Revenue renamed Sales_Services: lineage link new to old from 2026-01-01, old member retired; Freight moved from Opex to Cost_of_Sales: one link ended and one started on 2026-01-01; database: 1 rename, 3 ended links, 0 lineage and 0 history errors. Refused: a forged rename, a forged move, the alternate entity rollup dropped (database and sandbox alike). After a person applies it: Freight under Opex in 2025 and Cost_of_Sales in 2026, the old name retired, E_US Large |
| graph (decisions 29 to 31) | a company built for it (t01's outline, 3 planted misbookings, 4 change sets on one day, a Europe controller with internal clearance and an HR lead with personal clearance) | consolidation view (0.7 s): structure_1 (ownership) and structure_2 (segment move), each naming its change set; the cost centre booked to the wrong entity is the booking step, cited with its declared path; position misbookings are notes there, not steps; the controller's figures equal an unscoped read and the total is refused to them. Function view d4 (0.1 s): the position move moves $19,347.00 between functions through its path. Pay view d1: position misbookings are booking lines with paths; refused to the controller. Lineage: the split cost centre's line carries its path. Refused: a forged path in text, a booking line cited without its path, a forged path in the table, a path after the as-of date, a personal member or attribute named to the controller; the same text passes for HR; the explained event refuses the HR narrative on the controller's item and accepts it on HR's. All exact |

The Essbase fixture (`tests/essbase_fixture.py`) is synthetic: a small emulator I wrote of an outline, a
calc script, a level-0 and upper-level export and a retrieve for one ratio. It shares no code with
`ulp/ai.py`, but it shares my reading of how Essbase aggregates. It is not a real Essbase export.

### 16.7 What the AI layer does not do yet

1. **No language model is wired in.** The template is deterministic. The checks are what make a model safe
   to add; how often a real model's text passes them is not measured.
2. **Attribution depends on step order.** Volume, structure, closing rate, average rate: another order gives
   other step amounts with the same total. The order is fixed and stated, not proven best. Interaction effects
   (a volume change in a month whose rate also moved) land in the later step.
3. **Within one read window only.** Both reads must start in the same month of the same fiscal year; a
   year-on-year comparison is refused today.
4. **Constant-rate convention for new months.** Under A's rates, a month after A's month is held at A's
   closing rate. This is one convention for "constant currency"; another (prior year average) is not offered.
5. **The database cannot tell a real Essbase export from an invented one.** Since decision 28 it recomputes
   every cell from the stored source and an agent can neither load nor change that source, so a forged figure
   no longer passes. What remains is a person's judgement: the person or service that loads the source vouches
   that it came from the customer's application, and the approver checks what the source does not cover
   (cash flow categories, currencies, ownership, extra members), now pinned to the body they approved.
   The SQL recompute and the sandbox read share my reading of Essbase's rules (time balance, signs, shared
   members); two codings of one reading, not two readings.
6. **Synthetic Essbase only.** Attribute dimensions, UDAs, shared entities and Account renames and moves are
   now mapped (decision 32), on my own fixture. Real outlines also carry UDAs used in calc scripts, two-pass
   calcs, time-balance skip missing, varying attributes, currency databases and partitions; none are handled.
7. **The stale-journal check is conservative.** Any commit after the draft (other than a publication, an
   export or the proposal itself) makes it stale, even one that does not touch the node.
8. **`journals_rebuild_tb` is close to tautological** (the journals are cut from the engine's own lines); the
   independent checks are the balance check and the cash flow identity.
9. **CCONV, DATACOPY, entity currencies and ownership** from an Essbase application are left to a person.
10. **The graph gaps of decisions 29 to 32** are section 12 item 19: owner-only guard, clearance changes not
    approval-controlled, the alias-and-parent rename heuristic, Account-only history, database-only history check.

### 16.8 The master data graph in the AI layer (decisions 29 to 32)

Added after you asked whether the AI layer uses the graph (link table, path rules, observed links, change
sets, sensitivity, lineage). It used the link table only through the engine; these four decisions make it
read the graph directly.

```
 claims ──► volume ──► booking ──► structure_1 .. structure_n ──► rate_closing ──► rate_average
                         │              │
                         │              └─ one change set (or dated link, or record) each, effective-date order,
                         │                 each item names its change set; line path = the route the link table
                         │                 gives on the change's date ({OpsUS -> S_Europe})
                         └─ ul.claim_booking: claims whose booked pair is not a declared link (link types with an
                            observed declaration); a step only where the read groups by the booked member,
                            otherwise booking_notes; line path = the declared route ({CC_OpsUS_02 -> OpsUS})

 Engine.as_reader(reader) ──► the read under the reader's scope (ul.entity_scope_for) and clearance
                              (principal.clearance); a read needing an entity outside the scope is refused

 ul.narrative_graph_check(app, table, text, reader)        run by event_ai_guard for the item's owner
   entity_out_of_scope   an entity the reader may not see
   not_cleared           a slot, member, link type or attribute above the reader's clearance
   path_not_in_links     a hop that is not a link of the named type valid on the path's date
   path_after_as_of      a table path dated after the table's as-of date
   path_not_written      a cited structure or booking line whose path the sentence does not write
```

Two calls I made where the brief left a choice. A move is not lineage: lineage says a member descends from
another (a rename, a split); a move keeps the member and changes its parent, so it is two dated parent links.
A booking issue becomes a step only in a read that groups by the member that was booked: in a consolidation
read a misbooked position lands in the same entity either way, so it changes no figure there and listing it
as a step would show a movement that is not one.

Builder mapping (decision 32), from the outline to links:

| Essbase | Links in the pack | Checked by |
|---|---|---|
| Attribute dimension Market_Size on Entity | derived dim `ESB_Market_Size`; link type `essbase_entity_market_size` (mapping) | sandbox read; t11 |
| UDA, not a class | derived dim `ESB_UDA`; `essbase_account_uda`, `essbase_entity_uda` (membership) | t11 |
| Shared entity under Growth_Markets | `essbase_entity_alt` (alternate hierarchy), root flagged | database and sandbox reconcile the alternate rollup |
| Rename (same alias, same parent, old gone, new added) | old member `retired` from the fiscal year start, its links end; `essbase_account_lineage` new to old {kind: rename} | database: lineage_errors against both outlines and the alias |
| Move | old parent link ends, new parent link starts, at the fiscal year start | database: history_errors, every ended link a parent and child pair in the previous outline |
| Previous outline | stored as `outline_previous` in `ul.import_file`, part of the source fingerprint | `ul.import_source_hash` |

---

## 17. Coverage of earlier design points

Checked 2026-12-18 against the code and tests in this folder, not against this document's own claims.
Source: the replies Pentatope pasted back at 20:33 (from 13:37, 13:39, 13:43 and 13:45) with "make sure
above are included or implemented or confirm you have considered in architecture design". Both sides of
that conversation are in `../conversation.md`.

Status words: **Built and tested** = in the schema or code and a test proves it. **Partial** = some of
it is built or tested, the rest is not. **Considered, not built** = written down as a choice or a gap
before today's check, not built. **Missing** = in the approved plan but neither built nor listed as a
gap until this check.

### 17.1 Two layers and the semantic set (13:39)

| # | Point | Where it lives | Test | Status |
|---|---|---|---|---|
| 1 | Platform semantics fixed and small (stop at 9 to 12) | `ul.link_semantic`: 10 rows (hierarchy, ownership, mapping, assignment, allocation, membership, equivalence, responsibility, dependency, lineage) | t01, t02 load them; t04 refuses an edit to the semantic registry | Built and tested |
| 2 | Application content: each link type declares one semantic | `ul.link_type.semantic` (foreign key), packs in `packs/` | t02 four companies | Built and tested |
| 3 | Engines read semantics, not company names (aggregation, consolidation, allocation, security, checks, impact preview, AI navigation) | `ul.structure_at`, `ulp/consolidation.py` (operator compiled from ownership and equivalence links), `ul.derive_security`, `ul.run_checks`, `Engine.preview`, `v_graph_edge` | t01 to t04, t06 | Built and tested |
| 4 | Ownership row: JV working interest, acquired subsidiaries, foreign subsidiaries, legal entities | default `ownership` (change set controlled); oil and gas `working_interest` | t03 acquisition (oil and gas), disposal (Apple-like); t06; t13 proportionate, records | Built and tested (2026-12-18, decision 41): a joint operation consolidates proportionately; working interest billing stays an allocation |
| 5 | Allocation driver row: wells to lease opex, data centre to apps, supplier cost to SKU, GPU hours to model | `overhead_asset` (driver BOE), `infra_app` (Compute_Units), `procurement_sku` (Units_Shipped), `cluster_model` (GPU_Hours) | t02 allocations conserved in all four | Built and tested (oil and gas drives by BOE per asset rather than by well count) |
| 6 | Assignment row: crew to field, engineer to product team, employee to org, researcher to training run | default `person_position`, `position_cc`; oil and gas `crew_field`, Meta-like `position_team`, Anthropic-like `researcher_run` | t02: shares per field, team and run as declared (a split position 0.5/0.5 and 0.7/0.3, a split crew 0.6/0.4) | Built and tested (2026-12-18, G3) |
| 7 | Mapping row: AFE to asset, ad revenue to region, App Store to channel, API usage to customer tier | Apple-like `store_channel`; oil and gas `afe_asset` (observed against capex claims); Meta-like `admarket_region`; Anthropic-like `customer_tier`; default `function_line`, `entity_segment` | t02: AFE map; ad revenue by region with nothing unmapped; API tokens by tier with the untiered customer shown; a capex line on the wrong well found | Built and tested (2026-12-18, G3) |
| 8 | Responsibility row: operator of record, budget owner, reconciler, approver of compute spend | default `cc_owner`, `entity_controller`, `pc_owner`, `task_owner`, `control_owner`, recon types; oil and gas `operator_of_record`; Anthropic-like `compute_requester`, `compute_approver` | t01 recon SoD, t04 derived security; t02: operator of record grants access to its wells; a self-approved compute spend found | Built and tested (2026-12-18, G3). Operator of record: the accountable person is a responsibility; which company operates stays a mapping to an entity, because a company is not a person |
| 9 | Dependency row: rule graph, capitalised software to asset, demand plan to supply plan, compute commitment to forecast | default `task_after`, `control_covers`, `rule_after`; packs: `asset_tie_in`, `capitalised_from`, supply plan after demand plan, `run_needs_cluster`; `ul.critical_path`, `ul.dependents`, `ul.rule_order` | t01 critical path; t03 close-calendar change; t02 dependents and rule order; t12 rule cycle refused | Built and tested (2026-12-18, G2, decision 34) |

### 17.2 What each semantic declares (13:39)

| # | Point | Where it lives | Test | Status |
|---|---|---|---|---|
| 10 | Cardinality: exactly one, many, one per date | `link_type.max_per_from`, `min_per_from`, `max_per_to`; exclusion constraint on the valid range | t04 refusals; `ul.run_checks` coverage and cardinality | Built and tested |
| 11 | Cycles: allowed for allocations, forbidden for hierarchies | `link_semantic.cycles`, `link_type.cycles`, ring check | t02 Meta-like reciprocal; t04 hierarchy cycle refused | Built and tested |
| 12 | Weights: none, free, sum to 100% | `link_type.weights`, sum-to-one check | t04 refusal; t05 workforce | Built and tested |
| 13 | Time: valid dates plus transaction history | `link.valid` daterange, `tx_from`, `tx_to`; `ul.links_at(date, tx)` | t06 ownership_at, t07 as_was | Built and tested |
| 14 | Endpoints: member, person, definition | link endpoint kinds in `10-link-model-delta.sql` | t01 recon preparer (person), t04 | Built and tested |
| 15 | Sensitivity: personal or restricted | `link_type.sensitivity` (forced to personal for identity dimensions), attribute sensitivity, row security | t04 planner cannot see pay | Built and tested |
| 16 | Change handling: what a change triggers in the impact preview | `ul.link_effect`, `ul.link_semantic.effects`, `ul.link_type.effects`, `Engine.preview(verify=)`, `ul.run_checks(p_only)` | t03 effects; t03 and t12: 0 undeclared parts in 19 previews | Built and tested (2026-12-18, G1, decision 33): declared per semantic, narrowed per type, never widened; the preview computes only declared parts; verify lists undeclared movement |

### 17.3 Platform-level cases (13:39)

| # | Point | Where it lives | Test | Status |
|---|---|---|---|---|
| 17 | Reorg, acquisition, disposal, reclass through one change-set mechanism with preview and approval | `ul.cs_*`, `ul.cs_fingerprint`, `Engine.preview` | t03; t12; t13 records | Built and tested: reorg, reclass and disposal on all four companies (t12); acquisition and every other record kind on all four (t13, decision 42) |
| 18 | Declared against observed: T&E | `ul_cache.observed_link`, `ul.observe`, `link_type.observed` on `position_cc` and `cc_entity` | t01; t05: 500 of 500 planted misbookings found at 50k cost centres | Built and tested |
| 19 | Declared against observed: payroll | check `payroll_has_positions` (template observed_needs_link) beside `position_cc` observed | t02: pay on a cost centre with no position planted and found in all four companies | Built and tested (2026-12-18, G5) |
| 20 | Declared against observed: intercompany | check `ic_partner_is_group_entity` (observed_needs_link, also the booking entity itself), `ic_counterparty_kind`; IC_Diff lines in the operator for amounts | t02 all four companies; t12: found from claims and links alone in 0.07 s | Built and tested (2026-12-18, G7): the same generic engine, before consolidation runs |
| 21 | Declared against observed: usage | Anthropic-like `cluster_model` observed as a statistic | t02 planted usage mismatch | Built and tested |
| 22 | Coverage and readiness: every X needs exactly one Y, any type | `min_per_from`, `ul.missing_links`, `ul.set_state`, `ul.run_checks` | t03 and t04: not ready until links exist | Built and tested |
| 23 | Actuals-to-plan grain for any dimension pair | `ul.plan_grain(app, side a, side b, ...)`, each side a tree or a link path; `ul.actuals_grain` wraps it | t07; t13 plan_grain: four pairs on four companies | Built and tested (2026-12-18, decision 44) |
| 24 | Allocation cycles, impact analysis, lineage, derived security for any type | reciprocal solve; `ul.claim_impact`, preview; `cc_lineage`, `entity_lineage`, `ul.successors`; `ul.derive_security` | t02, t03, t04; t12 lineage; t13 merger | Built and tested: rename, merge and split restate as-is reads exactly (t12); an entity merge consolidates (t13, decision 40) |
| 25 | AI navigation reads semantics, so it can explain a graph it has never seen | `v_graph_node`, `v_graph_edge`, `ul.neighbours` (now with via member, link type, semantic, direction) | t12: an oil well's 2-hop graph described from semantics alone; t05 3 hops at 50k | Built and tested for the projection (2026-12-18, G8, decision 38); `ulp/ai.py` does not call it yet |

### 17.4 Pushback points (13:39)

| # | Point | Where it lives | Test | Status |
|---|---|---|---|---|
| 26 | Industry packs ship as vendor definitions | `vendor_pack_release`, `vendor_pack_install`, `ul.vendor_guard`; the four packs are vendor releases | t13 vendor_packs; t02 | Built and tested (2026-12-18, decision 51) |
| 27 | Essbase builder as onboarding reading ERP, HR and Essbase | `ulp/ai.py` builders, `ul.import_source` (kinds essbase, erp_hr), `ul.erp_hr_reconcile` | t11 on a synthetic Essbase fixture; t13 erp_hr_import on synthetic ERP and HR files | Built and tested on synthetic files (2026-12-18, decision 52) |

### 17.5 Universal default and day one (13:43)

| # | Point | Where it lives | Test | Status |
|---|---|---|---|---|
| 28 | Entity owns Entity; Entity uses Currency | `ownership` link; Entity attribute `currency` | t01, t06 | Built and tested |
| 29 | Person holds Position at Location; Position charges Cost centre in Function maps Account | `person_position`, `position_location`, `position_cc`, `cc_function`, `function_line` | t01, t04, t05 | Built and tested |
| 30 | Account carries statement class, rate type, cash flow category | account attributes in `packs/default.py` | t01 statements, t08 cash flow | Built and tested |
| 31 | Counterparty: customer, vendor, intercompany partner | Counterparty attribute `kind` (customer, vendor, intercompany, partner, other); `counterparty_entity`; check `ic_counterparty_kind` | t01, t02: kinds set in all four companies, 0 false findings | Built and tested (2026-12-18, G4) |
| 32 | Product, Project, Calendar, Scenario | Product d2, Project d3, `month_12`, Actual, Plan, Forecast, Rates | t01 | Built and tested |
| 33 | Day one statements: TB, P&L, balance sheet, cash flow with CFA | `Engine` statements and cash flow | t01 blank company | Built and tested |
| 34 | Day one consolidation: translation, CTA, eliminations, NCI, acquisition records | `ulp/consolidation.py` | t01, t06, t07 | Built and tested |
| 35 | Day one checks and change sets | `ul.run_checks`, `ul.cs_*` | t01, t03 | Built and tested (payroll check added 2026-12-18) |
| 36 | Day one planning: actuals-to-plan grain and allocations | `ul.plan_grain`, `shared_services` allocation | t02, t07, t13 | Built and tested |
| 37 | Extensions attach through a declared semantic; the default is never edited | pack loader, tenant ownership of types | t02: four companies, no core edits (the three forced changes of 14:43 were absorbed into the core) | Built and tested |

### 17.6 The 11 improvements and the test plan (13:45)

| # | Point | Where it lives | Test | Status |
|---|---|---|---|---|
| 38 | Universal default including cost and profit centres | `ProfitCentre` (derived), `cc_profit_centre` (required), `profit_centre_segment`, `pc_rollup`, `pc_owner` | t01: profit-centre P&L equals the cost-centre total; t04: a cost centre is not ready without one | Built and tested (2026-12-18, G4) |
| 39 | About 10 semantics including membership and equivalence | as row 1 | t01, t02 | Built and tested |
| 40 | One typed link table replacing `edge` and member-type attributes; links connect members, people and definitions | `ul.link` | t01 to t07 | Built and tested |
| 41 | Extension mechanism with no core code changes | as row 37 | t02 | Built and tested |
| 42 | Change sets with dated, approved ownership at day level | `ownership` with change_control, `ul.ownership_at` | t03, t06 day-level | Built and tested |
| 43 | Checks as path rules plus the observed cache | definitions (path_agreement, recon SoD), `ul.observe` | t01, t05 | Built and tested |
| 44 | Member lifecycle: proposed, ready, active, retired | `ul.member_state`, `ul.set_state` | t03, t04 | Built and tested |
| 45 | Book on claims for multi-GAAP | book on every claim, book tree, book in TB totals, GAAP views (decision 43) | t11 isolation; t13 multi_gaap | Built and tested |
| 46 | Sensitivity and attribute-level security | as row 15 | t04 | Built and tested |
| 47 | AI navigation as a read-only projection, Postgres first, Neo4j or AGE only if a benchmark justifies it | graph views, `ul.neighbours` | t05 timing in Postgres | Partial: projection built; the benchmark against AGE or Neo4j never ran (neither is installed) |
| 48 | Carried over: acquisition record, dividend line, write-log totals, sale-month eliminations | `25-v3.sql`, `ulp/consolidation.py` | t07 records, dividends, tb_totals; t06 | Built and tested |
| 49 | Test: four companies by extension only | t02 | t02 | Built and tested |
| 50 | Test: day one on a blank company | t01 | t01 | Built and tested |
| 51 | Test: change-set previews covering claims, journals, CTA, CFA, plans, security and mappings | `Engine.preview` (balances, eliminations, CTA, NCI, cash flow, derived views, checks, access, definitions, claims in all scenarios, reclass journals) | t03 | Built and tested (one scenario per company) |
| 52 | Test: T&E, payroll and intercompany mismatches | rows 18 to 20 | t01, t05; t02: payroll and IC planted in all four companies | Built and tested (2026-12-18) |
| 53 | Test: readiness, actuals-to-plan grain, allocation cycles, segment coverage, dividends | rows 22, 23; t02 segment view; t07 dividends | t02, t03, t04, t07, t13 | Built and tested |
| 54 | Test: integrity refusals, as-at before and after, approved snapshots still reproduce | t04, t06, t07 | t04, t06, t07 | Partial: snapshot stamp verified; Parquet export not re-tested in v3 (needs pyarrow, not approved) |
| 55 | Test: planner cannot see pay; access derived from responsibility | `ul.derive_security` | t04 | Built and tested |
| 56 | Test: scale at about 100k people and 50k cost centres, checks and impact previews | t05 at 50k cost centres, 100k positions, 100k persons, 500,388 links, 200k claims | t05: run_checks 9.4 s, observe 8.6 s, fingerprint 0.205 s, checks with a change set 8.3 s, bulk ring check 82.4 s | Built and tested (2026-12-18, G12): the full preview is timed at 50k cost centres (section 11); the bulk ring check is rewritten (section 12) |
| 57 | Test: graph traversal in Postgres against AGE or Neo4j | none | none | Considered, not built |
| 58 | Test: consolidation regression to the cent | t06 | 0 of 9,077 cells differ | Built and tested |

### 17.7 The 20 scenarios and their schema consequences (13:37)

| # | Point | Where it lives | Test | Status |
|---|---|---|---|---|
| 59 | The 20 platform scenarios | section 9, one row each | per row in section 9 | Partial: 16 Done, 4 Partial (Pillar Two, ESG, source chart changes, carve-out), 0 Not yet |
| 60 | Link ends cover members, people and definitions | as row 14 | t01 | Built and tested |
| 61 | Link types carry their own rules (cardinality, cycles, weights) | as rows 10 to 12 | t04 | Built and tested |
| 62 | Members need a lifecycle state | as row 44 | t03, t04 | Built and tested |
| 63 | Claims need a book | as row 45 | t11, t13 | Built and tested |
| 64 | Impact preview covers definitions, mappings and security, not only claims | `Engine.preview` definitions (`ul.cs_definitions`), derived views, access granted and removed | t03 | Built and tested |

### 17.8 Counts

| Status | At the check (20:40) | After the gaps (decisions 33 to 39) | After the open items (decisions 40 to 52) |
|---|---|---|---|
| Built and tested | 39 | 51 | 60 |
| Partial | 21 | 12 | 3 (rows 47 and 54 need installs you have not approved; row 59 has 4 partial scenarios) |
| Considered, not built | 2 | 1 (row 57, the graph database benchmark: needs an install) | 1 (row 57) |
| Missing | 2 | 0 | 0 |
| Total | 64 | 64 | 64 |

The 20 scenarios count as one row here (row 59); section 9 keeps their own count. The two Missing
rows (profit centre; customer and vendor counterparties) and the approver of compute spend inside row 8
were things the check found that no earlier part of this document listed; all three are now built.

### 17.9 Gaps, what building each would take, and size

Sizes: **S** = under a day of work, **M** = one to three days, **L** = a week or more. Each goes into this design
in place. The status column was added when the gaps were built (2026-12-18, after Pentatope's "Build the gaps first").

| # | Gap (rows) | What building it would take | Size | Status |
|---|---|---|---|---|
| G1 | Change handling per semantic, and the preview obeying it (16) | Add a default `effects` set to `ul.link_semantic`; a link type may only narrow it. `Engine.preview` reads the touched types' effects, computes those parts, and flags anything that moved outside them as a finding. Test in t03 that a mapping change never moves CTA and an ownership change does | M | Built (decision 33) |
| G2 | Dependency semantic unused (9, section 9 row 10) | Default link types close task → task and control → account, plus definition → definition from `definition_ref`; a critical-path function over dependency links; a check for key accounts with no control; one dependency type in each company pack from the four-company table | M | Built (decision 34) |
| G3 | Four-company assignment, mapping and responsibility examples (6, 7, 8) | Pack link types: crew → field, engineer → product team, researcher → training run (assignment, weights sum to one); AFE → asset, ad revenue → region, API usage → customer tier (mapping); approver of compute spend (responsibility); operator of record as responsibility. Rerun t02 with no core edits | S to M | Built (decision 37) |
| G4 | Profit centre and customer and vendor counterparties in the default (31, 38) | Profit centre dimension with cost centre → profit centre mapping (min one per cost centre); counterparty kind attribute (customer, vendor, intercompany) and a check that every intercompany counterparty is an entity. Rerun t01 and t02 | S | Built (decision 35) |
| G5 | Payroll declared against observed (19) | Observed expense by cost centre from claims compared with active positions: cost on a cost centre with no position, and positions whose cost lands elsewhere. Plant both in `tests/companies.py` for all four companies | S | Built (decision 36) |
| G6 | Actuals-to-plan grain for any pair of dimensions (23, 36, 53) | Generalise `ul.actuals_grain` to take two dimensions or a link path, not one hierarchy slot; test on all four companies | M | Built (decision 44) |
| G7 | Intercompany through the generic anomaly engine (20) | Observed counterparty → entity links from claims compared with declared `counterparty_entity`, so an unmatched or non-related-party partner shows as a finding before consolidation runs | S to M | Built (decision 36) |
| G8 | AI navigation by semantic (25) | `ul.neighbours` returns semantic and link type per hop; a t11 case where the AI layer explains a company pack it was not written for | S | Built for the projection (decision 38); the AI layer does not call it yet |
| G9 | Vendor industry packs (26) | Ship one industry pack as owner 'vendor', test a tenant extending it, and test a vendor pack upgrade that leaves tenant additions untouched | M to L | Built (decision 51) |
| G10 | Builder reading ERP and HR (27) | ERP chart of accounts and trial balance plus an HR roster as stored import sources; the builder proposes members, link types and links as one change set and the database reconciles the trial balance to the cent, as decision 28 does for Essbase. Synthetic fixtures first, as for Essbase | L | Built on synthetic files (decision 52) |
| G11 | Graph database benchmark (47, 57) | Install Apache AGE and Neo4j, project `v_graph_node` and `v_graph_edge`, run the same 3-hop, lineage and variance-path queries, compare time and answers. Needs your yes before anything is installed | M | Open: needs your yes to install |
| G12 | Full impact preview at scale, and the ring check (56) | Time `Engine.preview` for each change-set kind at 50k cost centres and 100k people; rewrite the bulk ring check (82 s) as one recursive pass over the touched component | M | Built: preview timed at 50k with scoped checks; ring check rewritten as a level-by-level walk (section 11) |
| G13 | Lineage tests (24, section 9 rows 17 and 20) | Tests for rename, merge and split with shares on cost centres and entities: restated history, cache invalidation, and a merge of two entities whose intercompany balances disappear | M | Built: reads (decision 39) and the entity merge inside consolidation (decision 40) |
| G14 | Multi-GAAP layer (45, 63) | A GAAP adjustment book on top of local books, a book tree that adds them, and a test that IFRS and local GAAP reads differ by exactly the adjustments | M | Built (decision 43) |
| G15 | Snapshot reproduction in v3 (54) | Re-run the Parquet export and replay against v3. Needs pyarrow, which needs your yes to install | S | Open: needs your yes to install pyarrow |
| G16 | Working interest as ownership with proportionate consolidation (4) | A proportionate method in the operator for joint operations, alongside full and equity | M to L | Built (decision 41) |
| G17 | Each change-set scenario on all four companies (17, 51) | Loop t03 over all four packs for all four scenarios | S | Built: reorg, reclass and disposal on all four (t12); acquisition and every record kind on all four (t13) |
| G18 | The five scenarios not built (59) | Pillar Two (L), hyperinflation and change of functional currency (M), transfer pricing (M), price-volume-mix (M), ESG (L), as section 9 describes | L in total | Built (decisions 45 to 50): hyperinflation, functional currency, transfer pricing and price-volume-mix done; Pillar Two and ESG partial |

Top gaps, in the order I would build them: G1 (it is the one per-semantic declaration you listed that the
engine does not obey), G2 (a whole semantic sits unused), G3 and G4 (the four-company table and the default
you approved are not fully there), G5 (payroll was in the approved test list), then G11 once you say yes to
the installs.

Built 2026-12-18 in that order: G1 to G5, G7, G8 and G12, G17 for three of the four change kinds, and G13 for
reads. Open, in the order I would take them next: G13's entity merge inside consolidation, G6 (plan grain for any
pair of dimensions; its function sits in the file the AI layer's thread was editing, so I left it), G17's acquisition on all four, G14 (multi-GAAP layer), G16
(proportionate consolidation), G9 (vendor packs), G10 (ERP and HR readers), G18 (the five scenarios), and
G11 and G15 once you say yes to the installs.

Built 2026-12-18 after "Build the open items" (decisions 40 to 52): G13's entity merge, G17's acquisition on
all four, G6, G14, G16, G9, G10 and G18 (Pillar Two and ESG partial). Still open: G11 and G15 (need your yes to
install Neo4j or AGE, and pyarrow), carve-out statements, and the parts of Pillar Two and ESG in section 12.

### 17.10 Items from the schema v6 and v7 reviews (2026-12-19)

The 64 rows above are the design points of 2026-12-18. These are the items the reviews of the schema v6 and v7
files you uploaded brought in, each with your answer, where it lives and its test.

| # | Item | Your answer | Where it lives | Test | Status |
|---|---|---|---|---|---|
| R1 | Identity from the database login, a narrow ledger API | "Fold them in" (00:05) | decision 53 | t14 | Built and tested |
| R2 | Retry-safe writes with receipts | "Fold them in" | decision 54 | t14 | Built and tested |
| R3 | Claims only under a commit open in their own transaction | "Fold them in" | decision 55 | t14 | Built and tested (the sealed case is not tested on its own) |
| R4 | Missing keys | "Fold them in" | decision 56 | t14 | Built and tested |
| R5 | A claim's sensitivity never lowered | "Fold them in" | decision 57 | t14 | Built and tested |
| R6 | One rounding rule, allocation lines that add up | "Fold them in" | decision 58 | t14, t02 | Built and tested (section 12 item 39: some SQL still rounds half away) |
| R7 | The claims behind every number read | "Fold them in" | decision 59 | t14 | Built and tested for the API; the engine's consolidated reads cite steps and paths instead |
| R8 | The direction of a variance | "Fold them in" | decision 60 | t14 | Built and tested |
| R9 | Actuals only from loads or approved journals | "Fold them in" | decision 61 | t14 | Built and tested |
| R10 | More than six custom dimensions | "Add d7 to d10" (01:36) | decision 69 | t15 | Built and tested |
| R11 | Valid combinations for plan input, from links | "Build it" (02:36) | decision 74 | t17 | Built and tested |
| R12 | Period fence | "Keep folding 1-7" (01:36) | decision 62 | t15 | Built and tested (two racing sessions) |
| R13 | Least privilege | same | decision 63 | t15 | Built and tested |
| R14 | Complete totals when detail is hidden | same | decision 64 | t15 | Built and tested |
| R15 | Drill-through | same | decision 65 | t15 | Built and tested |
| R16 | Allocate and post | same | decision 66 | t15 | Built and tested |
| R17 | Read-only and deny exceptions on link access | same | decision 67 | t15 | Built and tested (entity scope only: section 12 item 44) |
| R18 | One insert per submission | same | decision 68 | t15 | Built and tested |
| R19 | Evidence on agent proposals | "Add the 4 Ai items" (02:05) | decision 70 | t16 | Built and tested (no real model yet) |
| R20 | Outcomes of proposals, measured | same | decision 71 | t16 | Built and tested |
| R21 | Agent capabilities on links | same | decision 72 | t16 | Built and tested |
| R22 | Checks when proposed and when approved | same | decision 73 | t16, t17 | Built and tested |
| R23 | Per-cell grants, a tenant-wide lock, scope "all" (v6); coordinate registry, slice rules as the access model, dropping the clearance raise on retraction (v7) | left out, as advised | none | none | Considered, not built (on purpose) |

All 22 items you said yes to are built and tested; nothing from the two reviews is open.

### 17.11 Your 12 subsystems and cross-model contracts (2026-12-19 03:36)

| # | Item | Your answer | Where it lives | Test | Status |
|---|---|---|---|---|---|
| S1 | Cross-model contracts: workforce, revenue, opex, capex and cash flow as connected components | "build all the gap our way" (03:39) | decision 75 | t18 A | Built and tested |
| S2 | Calculation Studio: typed rule language, compiler, debugger, dependency analysis | same | decision 76 | t18 B | Built and tested (the debugger is the cell trace; no step-through) |
| S3 | Temporal Intelligence: rolling forecasts, fiscal calendars, cross-year | same | decisions 76, 77 | t18 B, D | Built and tested (seeding by carry-forward only) |
| S4 | Financial Consolidation | already built | decisions 1 to 52 | t01 to t13 | Built and tested |
| S5 | Planning Intelligence: drivers, spreading, allocations, goal seeking | same | decisions 75, 76, 78 | t18 A, C | Built and tested (one driver per goal seek) |
| S6 | Data Integration: staging, mapping, transformation, reconciliation, lineage | same | decision 79 | t18 E, t13 | Built and tested (HR files not staged) |
| S7 | Process Orchestration: dependencies, approvals, locks, close | same | decisions 82, 83 | t18 H | Built and tested |
| S8 | Enterprise Metadata | already built | decisions 1 to 74 | t01 to t17 | Built and tested |
| S9 | Grid Engine: pivot, filter, sort, drill-down, bulk write-back | same | decision 84 | t18 I | Built and tested server side; no screens |
| S10 | Variance Intelligence: absolute, percentage, favourable | same | decision 82 | t18 H, I | Built and tested |
| S11 | AI Intelligence: supervised rule generation, simulation, insights | same | decisions 23 to 32, 70 to 73, 76, 78 | t11, t16, t18 | Built and tested; no real model yet |
| S12 | Deployment Management: dev, test, prod | same | decision 80 | t18 F | Built and tested |
| S13 | Publication Engine: certified snapshots, immutable manifests, export reconciliation | same | decision 81 | t18 G | Built and tested (CSV and Parquet, decision 128) |


---

## 18. The 12 subsystems and cross-model contracts (decisions 75 to 84)

Added 2026-12-19 after your list of 12 required subsystems and explicit contracts for cross-model data movement
(03:36) and your "build all the gap our way" (03:39). Each gap is built into this design in place: the one schema,
the one engine (the rule part is `ulp/rules.py`, called by the same code that consolidates), the one loader.

### 18.1 Five models as one application

```
                  ┌─────────────────────────── one claim store, one application ───────────────────────────┐
                  │                                                                                         │
  WORKFORCE       │  input: Headcount, Avg_Salary, Benefit_Rate      calc: Salaries, Benefits               │
   (position)     │         │ wf_to_opex: Salaries, Benefits; Position -> CostCentre via position_cc        │
                  │         ▼ same month                                                                    │
  OPEX            │  input: Rent, Other_Opex, Travel_Expense   receives: Salaries, Benefits, Depreciation   │
   (cost centre)  │         │ opex_to_cash_payroll: pay, same month   opex_to_cash_suppliers: a month later   │
                  │         ▼                                                                               │
  CASH FLOW       │  receives: CF_Payroll_Paid, CF_Supplier_Paid, CF_Capex_Paid, CF_Receipts   calc: CF_Net │
   (entity)       │         ▲                         ▲                                                     │
                  │         │ capex_to_cash: same month│ rev_to_cash: 60% after 1 month, 40% after 2          │
  CAPEX           │  input: PPE (project) ──capex_to_opex: straight line 36 months from the next──▶ OPEX     │
  REVENUE         │  input: Units_Sold, Price_Per_Unit   calc: Revenue = -(Units_Sold x Price_Per_Unit)     │
                  └─────────────────────────────────────────────────────────────────────────────────────────┘
```

A contract, in the rule language:

```
contract rev_to_cash "Customers pay 60% a month after the sale and 40% two months after"
  from Revenue to CashFlow
  move Revenue -> CF_Receipts negate
  grain all -> none
  timing profile (1: 60%, 2: 40%)
end
```

What a contract guarantees, and where:

| Guarantee | Where it is enforced |
|---|---|
| A model reads only what it holds; another model's account arrives only through a contract | the compiler, and the database again when the definition is activated (`ul.compiled_check`) |
| Nothing is copied: the target's cells are calculated on read from the source's | `ulp/rules.Calc` (no claim is ever written for a received account: `claim_model_scope` refuses it) |
| Every amount is placed or reported: source = placed + after the window + replaced by actuals + unplaced | `Calc._contract`, exact integers by the one rounding rule (largest remainder) |
| A break refuses approval | `ul.contract_breaks` (unmapped source member, shares not adding to one, an account a model no longer holds, timing) and `publication_contracts` |
| An approved plan shows which contract version fed it | a plan snapshot's rule set pins every rule and contract in force (`snapshot_pins_models`); the rule set hash covers them |
| Contracts and rules run in one order across models | `ul.rule_graph` (edges between (model, account) cells) and `ul.rule_order`; a cycle is refused |

### 18.2 What each subsystem has now

| Subsystem | Before (03:37) | Built now | Rating before, now |
|---|---|---|---|
| Calculation Studio | rules as structured definitions, rule graph | typed rule language and compiler with line and column errors, the database's own check, cross-model ordering and cycle refusal, cell trace, upstream and downstream analysis (decision 76) | 4, **7** |
| Temporal Intelligence | fiscal calendars, cross-year reads | rolling forecast as a process, actuals replacing forecast, year-to-date and prior-year rules across fiscal years (decisions 76, 77) | 6, **7.5** |
| Financial Consolidation | FX, NCI, goodwill, eliminations, ownership changes | unchanged; every test reran. Later the same day, decision 85: the read set-based in DuckDB, exact, 3.7M claims read in 3.1 to 3.7 s instead of 11 to 16 s (section 11) | 8, **8.5** |
| Planning Intelligence | allocations, spreading, driver claims | driver-based rules with types, five connected models, goal seeking as an approved proposal (decisions 75, 76, 78) | 5, **7** |
| Data Integration | contracts, mapping, ERP builder | staging with recorded steps, control totals per currency, lineage from claim to file row; the ERP load uses it (decision 79) | 6, **7** |
| Process Orchestration | close calendar, approvals, locks | close status with what each task waits for and the critical hours left; checks before go-live (decisions 82, 83) | 7, **7.5** |
| Enterprise Metadata | shared dimensions, default extended | what each model holds is declared and enforced (decision 75) | 8, **8** |
| Grid Engine | filtered read, drill-down, bulk write | grid and form definitions, pivoted, sorted, filtered and paged query over ledger and calculated models, variance columns, form write-back (decision 84) | 4, **6.5** |
| Variance Intelligence | absolute, direction, attribution | percentage of the baseline's size, favourable percentage, zero baseline handled, variance columns in grids (decisions 82, 84) | 8, **8.5** |
| AI Intelligence | supervised rule generation, narratives, evidence | rules an AI writes now have a typed target that the compiler and database check; goal seeking is a simulation the engine runs (decisions 76, 78) | 6, **6.5** |
| Deployment Management | environments declared | promotion with diff, approval, reconcile, dev to test to prod (decision 80) | 3, **7** |
| Publication Engine | snapshot design, manifest, export run | certified publication as one flow with a recomputable certificate (decision 81) | 6, **7.5** |
| Cross-model contracts | none | five models joined by six contracts on the default and four companies (decision 75) | 3, **8** |

Why none is higher, in one line each: the rule language has no conditionals or allocation functions yet and its
evaluator is Python (fine at plan sizes, not measured at millions of cells); the rolling forecast seeds by carrying
forward only; goal seeking solves one driver at a time; staging posts line by line (section 12 item 43's cost) and
HR files are not staged yet; workflows other than the close are still declared only; grids have one column
dimension and no hierarchy expansion, and no screens; the AI layer still has no real model behind it and the Essbase
builder still writes its own expression form; promotion moves definitions, accounts and what models hold, not link
types, trees or master data; publication writes CSV because Parquet needs pyarrow; a contract's amounts are
recomputed by the engine, the database checks only what stops it placing them.

---

## 19. Interface and UX build instruction (Pentatope, 2026-12-19 14:08)

Added in your words. Bound to this design (schema-v3.sql); updated here in place, never as a second file.
The screens on the design canvas (Platform UI/UX design) follow it. Section 19.14 is my check of every
back-end name it uses against schema-v3.sql as of decision 85.

### 19.0 Ground rules (non-negotiable)
- The UI calls only ledger.* through the gateway. It never reads or writes ul.* or ul_cache.* tables.
- Screens are definitions (kind grid/form/report/book/member_set): versioned, draft -> active, activated by a
  person. There is no other view store.
- The UI never computes a number of record. Display rounding only. Splits use ledger.spread (largest remainder).
  The one number a screen works out is a total's preview before a save (decision 156): shown as unsaved, never sent.
- Amounts travel as integers in minor units; display scale comes from unit.scale. No floats anywhere.
- Missing is not zero (decision 59): null renders blank, 0 renders "0". Never coalesce.

### 19.1 The two clocks: global context bar
Every screen carries one context, shown and shareable as URL:
  Application · Model · Scenario(s) · Period range
  As-of:   Live | commit tx | sealed_tx | publication vN
  Structure date (valid): which hierarchy/links apply
  Line:    Main line | Workspace <title> (base_tx)
  Clearance badge (none/internal/personal/restricted)
Rules: as-of other than Live makes the screen read-only. Show "N commits since your view" when the tx moves.
Changing structure date re-reads links, never claims.
Changed 2026-12-20 (Pentatope, "Remove it everywhere"): the context row is not shown on any screen of the UI design.
Context still travels in the URL and in each screen's own title line, and it can be shown again if needed.
19.13's "never show a number without its as-of context" now rests on that title line, plus a banner for any read
that is not Live (read-only). That banner was drawn 2026-12-20 (Pentatope, "Draw the banner"; see 19.13).
Changed again 2026-12-20 02:36 (Pentatope: "I want to include suggestion by the fresh designer", UX review in
docs/ux-review.md): context comes back as ONE compact control in the shell's top bar, not as a heading row. It reads
"Scenario · Period · Entity · Live, tx N" on one line and opens to selectors (scenario, period, entity, currency) and
the as-of choice. Live and the commit are always shown, which meets 19.13 without a banner. Section 19.15 records the
other review changes.

### 19.2 Modules and their back-end calls
```
Inbox      work_item (break, planning_unit, close_task, comment, proposal, ai_finding, variance_item),
           event timeline, ic_dispute_ageing
Grid       ledger.pivot, ledger.grid, ledger.rolling, ledger.submit_form, ledger.valid_members
Explain    ledger.explain_cell -> ul.claim_lineage -> staging rows -> file; journal; request; actor
Close      close_status (critical path), consolidation_requirements, currency_close_check,
           dividend_breaks, record_breaks, roll_forecast
Structure  graph (v_graph_node/edge, neighbours, dependents, path_map), link types, member lifecycle,
           change sets + impact preview
Studio     definitions: grid, form, rule, check, member_set; impact via v_member_impact / definition_ref
Data in    staging_batch/step/line, mapping, load_batch, control totals, reconcile results
Publish    snapshot -> publication (versions chain) -> export_run -> certification
Admin      responsibility links (security is a graph), clearance, promotion dev->test->prod, vendor packs,
           go_live_checks, audit_ok
```

### 19.3 Grid
3.1 Source: a grid definition. source = ledger | calculated. calculated + no cache under current
calc_rules_hash -> state "Calculating", never an error page.
3.2 Paging: server pages (max 1000 rows); the canvas virtualises within a page; sort is server-side
(row:/col:/variance:).
3.3 Cell state taxonomy. Every cell has exactly one SOURCE and any number of FLAGS. Encode with glyph +
pattern, never colour alone.
  SOURCE: fact | reported | reconciling | topside | input | spread | driver | override | bridge | calculated |
          received (contract) | missing (null)
  FLAGS:  locked-input | locked-all | read-only (scope) | not-in-model (model_account) | invalid-combination |
          hidden_detail | in-workspace | proposed (pending) | anchored-comment (live/stale) | finding | dirty
3.4 hidden_detail rows: one aggregate row, labelled "Detail you're not cleared for", amount shown, no drill.
The visible rows plus this row always add up to the total.
3.5 Variance: ledger.variance / benefit_sign. Favourable/unfavourable comes from the account's benefit_sign,
never from the sign of the number. Where benefit_sign is null (balance sheet, statistics), show the plain delta
and let the user choose a direction. The percentage is of the baseline's size; a zero baseline shows blank,
never ∞.
3.6 Pickers: every member dropdown for an input cell calls ledger.valid_members(period, cell, dimension). The
UI never offers a member the write path will refuse.
3.7 One grid for any application (decisions 147 to 149, 154 to 156). The screen opens any grid the application lists
(ledger.grid_model) and reads it through ledger.grid_view; context pickers walk ledger.members. A save sends the values
typed (ledger.submit_grid; null empties a cell, 154); a total is spread, never typed into. A form lists the rows a
person could fill (155), and a total shows the unsaved edits under it before the save (156). The screen in web/app is one component: rows and
columns virtualised (TanStack Virtual), header and row labels fixed while cells scroll, server data cached and
refreshed by TanStack Query, the edit buffer and undo in React state. The contract:
```
  GET  /v1/model                      dimensions, hierarchies, scenarios, periods, units {code: scale}, grids
  GET  /v1/members?dimension=&parent=&search=        a picker's members, in hierarchy order
  POST /v1/grids/{grid}/view
       in   context {dim: member}, rows [dims], columns [dims], expanded {dim: [members]}, from, to, cut, suppress, page, page_size
       out  as_of_tx, hidden_as_of, context, axes {rows, columns, movable}, total_rows,
            rows [{key {dim: member}, nodes {dim: {depth, leaf, children, expanded, up {ancestor: weight}}}}], columns [same],
            values [[minor units as text | null]], states [[{state, editable, why, via, hidden}]], units {code: {scale}},
            empty_rows shown | capped | not_shown
  POST /v1/grids/{grid}/cells         request_id, read_at, context, cells [{row {..}, column {..}, value text | null}]
  POST /v1/grids/{grid}/spread        request_id, cell {scenario, period, entity, account, dims, over}, total text
```
  Keys: arrows, Tab and Shift+Tab, Enter and Shift+Enter, Home, End, Page Up, Page Down, Ctrl with an arrow or Home
  and End to the edge, Shift to select, F2 or a digit to edit, Esc to cancel, Delete to empty, Ctrl+C and Ctrl+V as
  tab-separated text (a single value pasted over a range fills it; closed cells are skipped and counted), Ctrl+D to
  fill down, Ctrl+Z to undo before submit. Glyphs: ● changed, ○ a total before saving (italic), ◐ holds detail you are not cleared for, hatched closed
  cells, bold totals, never colour alone.

### 19.4 Write flow
  edit cells, paste, or take a preview (spread, adjust, undo a save: decisions 165, 171) -> local buffer of VALUES
  (dirty) -> "Submit N changes" -> client makes request_id ONCE per batch
  -> ledger.submit_grid(request_id, grid, cells, read_at) (the one door, decision 163; read_at required)
  -> receipt tx -> re-read grid at that tx.
  On network failure: resend the SAME request_id (the database returns the same commit; it is idempotent).
  On refusal: errors name the cell -> show the message verbatim, plus the fix path
  (e.g. combination refusal -> "Request exception" opens a plan_exception change set).
  On UL409: the conflict dialog shows you read, now and yours per cell with who changed it; Keep mine resends with
  the commit shown, Take now drops the edit (decision 164). Never resend silently.
  Locks, fence and the unit: a cell that becomes locked, or whose planning unit is submitted, is flagged before
  submit, not after; its tooltip names the holder (decision 167).

### 19.5 Explain (every number in at most 2 clicks)
  Cell -> claims (who, when, request, kind, origin) -> journal | load batch -> staging line -> steps
  -> raw source rows (+ hash) -> file.
  Variance narratives: render citations [L3] [T] [volume] as chips that highlight their attribution-table line;
  render paths {A -> B -> C} as clickable graph routes. Text that fails narrative_check never reaches the screen.

### 19.6 Structure and change sets
  Draft -> stage links (add/end/move) -> Preview -> Submit -> Approve (signs the preview fingerprint) -> Apply.
  Preview tabs are gated by link_type.effects:
   eliminations→Consolidation  cta→CTA by entity  nci→NCI  cfa→Cash flow  mappings→Derived totals
   statements→Statement  claims/plans→Claims touching  journals→Journals  allocations→Allocations
   security→Access  checks→Checks  definitions→Definitions  workflow→Critical path
  If cs_fingerprint changes after a preview, show a banner: "Preview out of date — preview again". Approve
  stays disabled until it is refreshed.
  Member lifecycle: proposed -> ready -> active -> retired, with a readiness checklist from missing_links.

### 19.7 Separation of duties in the UI
  Never show Approve/Apply/Write-off to the preparer, author or owner where the database refuses it. Hide it;
  don't disable it with a tooltip. Agents never get approve, activate, apply, roll or certify actions.

### 19.8 AI surface
  An AI output is always a proposal. The proposal card shows: lines; author; model_version; prompt/context
  hashes; cited sources (each clickable into Explain); checks when proposed vs now; materiality flag.
  Actions: Approve | Modify (edit lines -> diff + reason_code) | Reject (reason_code). Show the agent-accuracy
  view (v_agent_accuracy) beside the inbox.

### 19.9 Publish and certify
  Snapshot: building -> built (determinism passed) -> approved via publication. Show the version chain
  (supersedes / restates). Export must match the snapshot's content hash, rows and totals; show the
  certificate hash so anyone can recompute it.

### 19.10 Performance budgets (CI fails if breached)
  Context change -> first paint: < 300 ms cached, < 1 s cold
  Scroll: 60 fps within a page of 1000 rows
  Submit -> refreshed grid at the receipt tx: < 1 s
  Explain cell -> claims list: < 500 ms
  INP < 200 ms everywhere

### 19.11 Standards
  WCAG 2.2 AA; WAI-ARIA APG grid pattern; tokens in W3C DTCG format; IBCS notation for charts and variance;
  keyboard parity with Excel (F2, Ctrl+arrows, fill, range paste); Intl formatting and ISO 4217 codes.

### 19.12 Schema gaps to close before the UI can meet this
  1. bind_login uses session_user: one DB login and one connection per person. Choose: a pool per person at
     the gateway, or a gateway-signed identity (this reverses decision 53).
  2. ledger.pivot columns are only Period | Scenario; make columns an array of dimensions.
  3. No change feed: add NOTIFY on seal advance or tail commit_log.
  4. pivot reaggregates claims on every call: route grids that need only trial-balance detail to tb_total.
  5. No server-side spread from a parent cell: add ledger.spread_to_children(request, cell, total,
     spread_profile).
  6. No ledger write for text/date/list cells (cell_value).

### 19.13 Never
  - Show a number without its as-of context
  - Coalesce null to zero
  - Offer a member or action the database will refuse
  - Retry a write with a new request_id
  - Keep a second copy of definitions, links or security

  Read-only banner (2026-12-20, "Draw the banner"): shown only when a screen reads anything but Live (a commit,
  sealed_tx or publication). It says "Read-only", names the as-of point and how many commits have landed since,
  offers "Back to live", stays at the top while scrolling, and hides every edit and submit action. It never
  shows on Live, because there is nothing to warn about. Since 2026-12-20 01:52 ("Add it to every screen") it is on
  every screen and on the phone layout. The as-of point is picked from a clock control at the foot of the side
  panel (the clock in the top bar on a phone), and every write button is hidden while the banner shows.

### 19.14 Checked against schema-v3.sql (2026-12-19 14:10, after decision 85)

| Item | In schema v3 now | Note |
|---|---|---|
| ledger.pivot, grid, rolling, submit_form, valid_members, explain_cell, spread, variance | yes | ledger.spread takes a total and weights (largest remainder) |
| work_item, ic_dispute_ageing, close_status, consolidation_requirements, currency_close_check, dividend_breaks, record_breaks, roll_forecast | yes | |
| v_graph_node, v_graph_edge, path_map, v_member_impact, definition_ref, missing_links | yes | |
| staging_batch, load_batch, export_run, certification, go_live_checks, audit_ok, v_agent_accuracy | yes | |
| benefit_sign, cs_fingerprint, calc_rules_hash, sealed_tx, base_tx, unit.scale, model_account, hidden_detail, narrative_check, plan_exception, spread_profile | yes | |
| Gap 1: bind_login resolves the caller from session_user | closed 14:16 by decision 86 | you chose signed identity; ledger.assume, tested in t14 |
| Gap 2: ledger.pivot has one column dimension | closed by decision 87 | columns are up to four dimensions |
| Gap 3: no NOTIFY or change feed | closed by decision 89 | NOTIFY ul_commit and ledger.changes |
| Gap 4: pivot reaggregates claims | confirmed 14:53, closed by decision 88 | it read the claims on every call; TB-grain grids now read the TB totals |
| Gap 5: ledger.spread_to_children | closed by decision 90 | |
| Gap 6: no ledger write for cell_value | closed by decision 91 | ledger.submit_cells and ledger.cell_values |

No schema or engine file was changed for section 19 itself. Gap 1 is closed by decision 86 (your choice at 14:16); gaps 2 to 6 by decisions 87 to 91 (your "Build all five" at 14:52).

### 19.15 Changes from the independent UX review (2026-12-20, docs/ux-review.md, rated 4.5/10)

Pentatope asked to include the reviewer's suggestions (02:36). Built into the canvas in place, from the one generator:

| Review item | What the design does now |
|---|---|
| Context and search (4.2, 6.1) | Top bar on every screen: search box (accounts, cost centres, grids, reports, work and actions; Ctrl K is the intended shortcut) and the one context control above. Phone: clock and search buttons in the top bar, a More tab for every module |
| Rail (4.2) | Icons and labels, no 00 to 11 numbers; opens after a 0.35 s hover or on focus (Pentatope asked for hover), and the pin keeps it open |
| Grid (4.1, 6.2) | One tab stop (role grid, aria-activedescendant); arrows, Ctrl+arrows, Home, End, Page up and down; Shift+arrows or drag to select; type a number, Enter or F2 to edit in the cell; Enter and Tab keep it and move; Esc cancels; Ctrl+C copies the range; Ctrl+V pastes a range with a preview that lists refused cells and why; Ctrl+D fills down; Ctrl+Z and Ctrl+Y over the local buffer; Ctrl+Enter submits; + and - collapse groups. 28 px compact or 34 px rows; header and first column stay in view. Units or thousands. Spread an H1 total over March to June by largest remainder (even or 20/30/30/20). Totals that include unsubmitted changes are italic and called provisional. Variance is forecast minus budget with favourable from the account's direction; a zero budget shows blank. Send for review is a real step that says who it waits for |
| Two registers (4.4) | Home, Publish and AI keep paper, dot grid and big type. Every other screen: no texture, 24 px title, sentence-case labels, 34 px table rows, ink primary button, no drawn marks on figures |
| One meaning per colour (4.4) | Red: needs action, unfavourable, failed. Green: favourable, passed. Blue (new, #2F5D8A, 6.2:1 on paper): your unsubmitted change and the selection. Ink: in progress |
| Cell tiers (4.10) | White: you can edit. Paper: calculated or received. Hatched: locked actual. Marks: blue dot, comment corner. The 12 sources and 11 flags stay in the details panel and in what a screen reader hears |
| Read-only (4.9) | By capability: actions that change data stay visible but switched off with the banner's reason; navigation stays live |
| Inbox decision (6.3) | One decision control: Approve as proposed (switched off while a check fails, with the reason), Approve anyway (reason recorded), Modify the lines (new price, the revenue difference shown, reason), Reject (reason and a required comment). Items sorted by due date; 6 need you, 1 waits on others |
| Content (4.6) | Counts agree (6 need you on Home, the rail and Inbox; 2 AI items waiting); Home has no strike-through or scribble on figures; Home and Close agree on which day FX falls; Explain's narrative no longer credits a June-to-April move with an H1 variance; Consolidation shows Japan's local revenue, says Partial (4 of 5 entities), and March net income fits the Q1 total; six models, not seven; Publish shows v2's finished certificate as done and v3's steps with who may do each; close tasks in progress are not red |
| Plain language (4.12) | Captions no longer name database objects or decision numbers |
| States (4.11) | Design system section 06: empty, loading, calculating, partial, stale, refused, lock arrived, network retry, no access, read-only, each with its wording |

Not done yet (review "next" and "later"): Explain as a drawer over the grid; the other four planning grids;
journals, FX rates, ownership and intercompany workbenches; structure tree editor; studio editor; data-in upload and
mapping rules; admin people search and audit log; bulk inbox actions; user number formats beyond units and thousands.
Ctrl K and the as-of choice are drawn, not wired to the back end. The UI still has no way to reach the ul.* workflow
functions (review section 8): that is the schema thread's, listed in section 19.14 terms as "exists, not reachable".


### 19.16 Screens finished 2026-12-20 (Pentatope: "Finish the next screens")

| Screen | What it does now | Schema it needs (not built; the schema thread owns schema-v3.sql) |
|---|---|---|
| Planning grids: Opex, Workforce, Revenue, Capital spending, Cash flow | One grid component (src/grid.js) fed by src/grids/<name>.json; same keys, edit, paste, spread, submit, send for review | ledger.pivot returning a per-cell cell_meta (tier, source, contract, comment, pending); pivot must keep a missing budget as null, not 0, and read benefit_sign from the account |
| Explain drawer | Opens over the grid (x key or button); claims add up to the cell; hidden detail shown as one row | ledger.explain_cell (exists, gateway-callable) |
| Journals | List by state; lines with live debit/credit totals; Submit only when balanced; preparer cannot approve; reversing/recurring shown as type | a journal write + approve pair callable through the gateway (today only submit_cells/submit_form) |
| Intercompany matching | Pairs with difference; match with reason or dispute; Japan pair cannot compare until JPY rate | ul.* IC pair read, match and dispute events through the gateway |
| FX rates | Rates table; missing JPY entered by hand; >5% move against February blocks submit; enterer cannot approve | rate entry + approval with separation of duties |
| Structure | Hierarchy tree with staged move (blue in, struck out), stage/unstage, staged link edits, preview goes stale on change | change_set stage, preview, approve, apply through the gateway; v_graph_node / v_graph_edge reads |
| Studio | Draft source editable; compile check with line errors; diff against active version; test run in sandbox; editing a draft makes you unable to activate it | definition list, compile check, sandbox run, activate with separation of duties |
| Inbox | 9 items; checkboxes; bulk approve only for items whose checks all pass (failing ones are named and left out); j/k move, x selects | ledger.work_items and ledger.act, with due_at on work_item |
| Top-bar context and search | One compact control | ledger.context and ledger.search |

Still not drawn on 2026-12-20: allocations, forecast roll, security graph, promotion diff (all four drawn 2026-12-24, see 19.17), wiring to the real gateway. The compile check and test run in Studio are mock logic in the page, not the real rule compiler.

### 19.17 The whole platform: two modes, one action catalogue, every menu (Pentatope, 2026-12-26 11:38: "Push and write both")

Designed 2026-12-24 for Pentatope's ask to design the whole platform (every menu, item and action, and what each click
changes); the full spec, with all 150 actions, 14 click-by-click flows, screen states, keyboard and phone, is
`solidifi/reports/SolidiFi platform UI and UX design.md` in the project folder. Drawn on the canvas from the one
generator (`web/canvas/gen.py`, `src/`). This section is the part that binds the build; it changes 19.2 in place
for navigation and adds to 19.7 and 19.13.

Rules:
1. **Two modes in one shell.** Use mode (Work: Home, Inbox · Plan: Planning per model, Allocations, Forecast roll ·
   Close: Close tasks, Loads, Journals, Intercompany, FX rates, Consolidation · Report: Reports, Boards, Publish ·
   Intelligence: AI). Build mode (Application: Overview, Models, Structure, Rules, Screens, Releases ·
   Administration: Access, Admin). One top bar in both: application and environment switcher, search and actions
   (Ctrl K), the context control of 19.1 (now with Line and, under Advanced, Structure date), Use | Build (only for
   people with a build action), New, Ask, notifications, account. Monthly loads are close work and sit under Close;
   connections and mapping rules stay in Build › Admin. Studio is split: Rules (rules, checks, access rules, member
   sets) and Screens (grids, forms, reports, navigation).
2. **The server decides every button.** Menus, buttons, right-click items, Ctrl K results and shortcuts render from
   one action catalogue: for an object and a context the server returns each action as allowed, switched off with a
   reason code and text, or hidden. The screen never decides permissions; this is how 19.7 and 19.13 hold on every
   screen. Not built: it needs `ledger.actions(object_kind, object_id, context)` over the same guards the writes use
   (separation of duties, scope, clearance, fence, locks, agent capability). It becomes a decision when built.
3. **Every noun has one object page** (account, member, entity, person, definition, journal, load batch): Overview,
   Numbers, Links, History, Used by, Access, opened from any row header, search result or Explain chip.
4. **Environments are visible.** Test and Development show a coloured band on every screen; Production never does.
5. **States are one set** on every screen: empty, loading, calculating, partial, stale, read-only, locked, no access,
   refused, conflict, network, environment, view as; refusal codes UL403, UL409, UL413, UL422, UL423 and check
   violations each map to one behaviour (spec section 7).

New canvas screens: Menus and actions (page "Menus and flows"), Models, Rules (Studio revised in place), Screens grid
designer, Boards, Allocations, Forecast roll, Access, Releases; every screen has the new top bar.

What the foundation serves (checked at branch head 094e0fe, after decisions 131 to 133): of the 150 actions, 28 have a
`ledger.*` function the gateway may call; the gateway's routes serve 12 end to end and 2 in part. 57 need a gateway
route over a `ul.*` function that exists, 19 wait on the gaps plan (G0 to G3), 39 need one of 14 new pieces, led by
the action catalogue, gateway wrappers, `due_at` on work items, notifications, a navigation definition kind,
delegation, view as and the board definition kind (spec section 11.3). Decisions 121 to 123 are drawn: the hidden
row reads "Detail you're not cleared for · as approved". Decision 126 is drawn: lookups in rules use `via link_type`.

Changed 2026-12-27 and 2026-12-28 (Pentatope: "Brand: SolidiFi"; the live canvas ported back into the generator):
the brand is SolidiFi. The rail is always open, 88 px, one icon with its name per area, and no hover or pin: Use
areas Home, Inbox, Plan, Close, Report, AI; Build areas Overview, Models, Structure, Rules, Screens, Releases, Access,
Admin. An area's pages are tabs under the top bar (Plan: Operating expenses, Workforce, Revenue, Capital spending,
Cash flow, Allocations, Forecast roll · Close: Close tasks, Loads, Journals, Intercompany, FX rates, Consolidation ·
Report: Reports, Boards, Publish). This replaces the groups and sub-items of rule 1; the modes are unchanged. Front
door screens (page "Front door"): Landing, Sign in, Choose a workspace, No access, Page not found; sign out goes to
Sign in. The Menus screen is now "Menus and clicks" (clicks per task, what each level shows, the main menu, the top
bar). Front door screens have no shell and are kept whole in `src/<name>.page.html`.
