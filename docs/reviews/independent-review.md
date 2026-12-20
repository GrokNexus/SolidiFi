# Independent review: Universal Ledger vNext proposed schema (83 table groups)

Reviewer inputs, and only these: `review/schema-83-input.md` and `docs/schema/v1.sql`.
I did not read other design documents, notes or threads, so some of my points may already be answered elsewhere. Where that is likely I say so.

Date: 2026-12-17

---

## 0. Verdict in five lines

1. **The core is good. The periphery is a feature list, not a design.** The append-only `claim` table, the hash-chained commit clock, bitemporal members and edges with exclusion constraints, and the event-sourced breaks with preparer/approver separation are better than what most EPM products ship. Roughly 15 of the existing tables are 7-8/10 work.
2. **83 is not an absurd number for a full EPM suite. 61 groups (about 70 physical tables) marked T1 is.** v1.sql's own header says the first product is a shadow close. The T1 tag now covers close, planning, workflow, variance, KPIs, AI proposals and governance. T1 is not a tier any more.
3. **About 20 of the 83 are near-duplicates or store things that should be derived** (journal_line vs claim, workspace_claim vs claim, form vs report_layout, verification_check/check_result vs break_record, variance_item, change_impact, agg_cache, model_map vs mapping_line, rule_dependency, four separate event logs).
4. **There are real correctness defects in v1.sql that will hurt the oil and gas client specifically**: the `period_id = yyyymm` encoding clashes with 13-period calendars and with the adjustment period, the claim table cannot hold a barrel, a price per mcf or a working-interest percent, and the claim `kind` list has no planning kinds at all.
5. **Recommended: about 46 tables for the full scope, about 32-40 for a first product**, using typed tables wherever the engine computes and one versioned `definition` store for everything people author (rules, checks, forms, reports, workflows, policies). That one change also solves moving configuration between environments and shipping upgrades, which the current design does not address.

**Overall score: 5/10** (core 7.5, periphery 4).

---

## 1. Is ~83 tables normal or excessive?

What I know with reasonable confidence:

- Mature EPM products have far more than 83 tables. Hyperion Planning's relational repository (the HSP_ tables) runs to well over a hundred, and OneStream and HFM have several hundred once you count per-application tables. I am **not certain of exact counts**, and many of their tables exist because of 20 years of accretion, so the comparison flatters 83.
- A clean-sheet design with general patterns can cover close + planning + reporting in roughly 40-60 tables. I'm fairly confident of that range from how such systems decompose, but it is a judgement, not a measured fact.

What matters more than the count:

- **Cost per table for a solo builder.** Every typed config table brings a write API, validation, UI, RLS policy, audit, migrations, export/import between environments, and tests. At even 1-3 days each, 70 T1 tables is 3-6 months of plumbing before the product does anything new. That estimate is rough, but the direction is not in doubt.
- **Table-per-UI-feature locks the menu into the schema.** `form`, `report_layout`, `report_book`, `saved_view`, `kpi_definition`, `variance_definition`, `input_validation`, `approval_policy`, `ai_policy`, `retention_policy` are all "a named, versioned definition with a body that the engine reads as a whole". Ten tables for one pattern.

**Answer: the total is normal for a full suite, the T1 share is excessive, and roughly a quarter of the list is duplication.**

---

## 2. Is there a better way to organise it?

Yes. The organising rule I recommend:

| Kind of information | Store as | Why |
|---|---|---|
| Numbers the engine aggregates (claims) | One typed fact table, typed dimension slots | Speed, indexes, partitioning |
| Structure the engine walks on every read (members, edges, account class, periods, rates, ownership) | Typed, bitemporal tables (as v1 does) | Correctness constraints in the database |
| Things people author and the engine reads whole (rules, checks, forms, reports, KPIs, workflows, policies, schedules, allocations, AI policy) | One `definition` table: kind, code, version, body jsonb, schema_version, owner (vendor/tenant), bitemporal | One API, one UI pattern, one promotion path, one upgrade path |
| What happened (break events, workflow moves, comment events, check results, AI feedback, notifications) | `commit_log` as the spine plus one typed `activity` log | One audit trail instead of five |
| Anything derivable (variances, rollups, closures, impact analysis, dependency graphs) | Rebuildable caches, never source of truth | No stale copies |

```
                 ┌───────────── commit_log (the clock, hash chain) ─────────────┐
                 │                                                              │
   authored ─►  definition ──refs──► definition_ref ──► (impact, rule graph)   │
   config        (rule, check, grid, kpi, workflow, policy, allocation ...)     │
                 │                                                              │
   structure ─►  dim · member · member_attr · hierarchy · edge · account_class │
                 period · calendar · unit · rate · ownership · mapping          │
                 │                                                              │
   facts     ─►  claim (typed slots, unit, workspace) ◄── claim_retraction      │
                 claim_text                                                     │
                 │                                                              │
   process   ─►  planning_unit · data_lock · break_record · journal (header)   │
                 proposal · publication · period_promotion                      │
                 │                                                              │
   history   ─►  activity (typed events) · access_log · job_run ───────────────┘
                 │
   derived   ─►  hierarchy_closure · rollup cache · variance (on read)
```

### Trade-offs of the generic `definition` table, stated honestly

Risks:
- **No foreign keys inside JSON.** A rule that names account `4100` will not stop someone deleting `4100`. Mitigation: on every save, extract references into `definition_ref (definition_id, ref_kind, member_id | dim_id | definition_id)` with real foreign keys. This table is also your impact analysis and your rule dependency graph, which replaces `change_impact` and `rule_dependency`.
- **Schema drift on upgrades.** A body written for rule schema v3 must still work when the product is on v5. Mitigation: `schema_version` per row, validated against a JSON Schema per kind, plus a migration function per kind that runs at upgrade time.
- **Junk-drawer risk.** Generic tables rot when anything with real behaviour gets stuffed in. Rule: **promote a kind to its own typed table the moment the engine needs to query across rows by a field inside the body.** `planning_unit` and `period_status` fail that test (the write path checks them on every save), so they stay typed. Forms and reports pass it, so they go in `definition`.
- **Query speed** on jsonb is worse, but definitions are thousands of rows, not millions. Not a real concern.

Benefits:
- One code path for create, version, diff, approve, export, import, test.
- Configuration promotion between environments becomes "export definitions by code, import by code".
- Vendor content (standard IFRS checks, a standard O&G chart, standard translation rules) ships as definitions with `owner = 'vendor'`; tenants override with their own version. That is your upgrade story.

### Trade-offs of fewer, more general fact columns

Replace `local_dims int[]` with fixed typed slots `d1 … d6 int` on `claim`, with the meaning of each slot registered per model in `model_dimension(slot)`. This is the OneStream UD1-UD8 pattern. Cost: a ceiling on dimension count per model (pick 6-8, you will not need more for a mid-size client), and nullable columns. Benefit: btree indexes per dimension, GROUP BY without unnesting, optional foreign keys, and adding a dimension to a model no longer shifts the meaning of positions in old rows.

---

## 3. What is missing or wrong

Ordered by how much it will hurt.

### 3.1 Correctness defects in v1.sql

1. **Period encoding breaks with real calendars.** `period_id = yyyymm`, with `yyyy13` for the adjustment period. A 13-period calendar needs periods 1-13 *plus* an adjustment period, so 13 collides. A fiscal year that starts in July makes `202607` ambiguous (calendar July or FY27 P1). A 10-year plan wants annual or quarterly grain after year two, and treasury wants weeks; yyyymm can do neither. The proposed `calendar` table cannot fix this while the id is semantic. **Fix:** `period_id` as a plain surrogate int; columns `calendar_id, fiscal_year, fiscal_period, grain (week|month|quarter|year|adjustment), starts, ends`; partition claims on `fiscal_year` or on a derived year key, not on the id's digits.
2. **The claim table cannot store a non-currency number.** `currency char(3) not null`, `amount bigint` at the currency's scale. Oil and gas planning is mostly volumes (bbl, mcf, boe), prices ($/bbl to 2-4 decimals), percentages (working interest, royalty, NRI) and counts. The proposal adds `unit` but not on the claim, and puts price decks and WI in `driver_set`, which breaks the stated principle that claim is the only fact table. **Fix:** rename `currency` to `unit_code` referencing one `unit` table that holds currencies and units of measure, each with its own scale; prices and percents get scale 6. Price decks become claims in the price-case scenario. WI becomes a dated member attribute or an ownership-like table, not driver data.
3. **The claim `kind` list is close-only.** fact, reported, reconciling, topside, translation, elimination, nci, bridge. There is no `input` (typed by a planner), `calc` (rule output), `allocation`, `spread`, `seed` (copied into a forecast), or `driver`. This is the clearest sign the planning half of the schema has not been designed yet, only listed.
4. **Dangling references.** `commit_log.proposal_id` and `claim.proposal_id` point at a table that does not exist. `claim.module_id` points at nothing, and the proposal calls the same concept `model`. All `actor_id`, `approver_id`, `preparer_id`, `owner_id` are free text with no principal table, so the separation-of-duties check `approver_id <> preparer_id` can be beaten by spelling a name two ways.
5. **`rate` has no primary key and no rate set.** Actual and plan rates cannot coexist (the proposal adds `rate_set`, good), and nothing references `currency`.
6. **`mapping_line` has no source field.** A source code `1000` that is both a GL account and a cost centre in the same source system collides. Real mappings are conditional on several source fields (account + cost centre → account + entity). The proposed `mapping_rule` will end up as a second, overlapping mapping table. Make it one `mapping` table with `source_field`, an optional condition, target member, weight, dated.
7. **Tamper-evidence is claimed, not enforced.** `prev_hash` is stored but the trigger does not check it against the previous row's hash. That is fine if a verifier job does it, but then say so, and store the verifier's results.
8. **`close_only` lets tx_to be any number.** It does not check `tx_to > tx_from` or that tx_to exists in `commit_log`.
9. **`claim_retraction` has no foreign key to `claim`** and no index on `tx`, so every as-of read is an anti-join without an index to help.
10. **Rounding has no home.** Amounts are integers in minor units. Allocations, translation and NCI splits all produce remainders. Without an explicit rounding rule and a plug account per calc, totals will be off by a cent in ways auditors notice.
11. **Consolidation designations are missing.** Which account holds the investment to eliminate, retained earnings, CTA, NCI equity and NCI share of profit. These could be account attributes, but they need to exist and be typed for a 70%-owned subsidiary with NCI to consolidate.

### 3.2 Performance at planning scale

Rough volume for the oil and gas client, with assumptions stated so you can correct them: 17 entities, ~150 fields or assets, 3 products, 3-5 price cases, a 24-month rolling forecast refreshed monthly, a 10-year plan at monthly grain. Production alone is 150 × 3 × 120 × 5 ≈ 270k cells per version; revenue, royalties, opex, capex, tax and the P&L/BS/CF derived from them take that to a few million cells per version. A monthly re-forecast that rewrites calc outputs as new claims plus retractions adds tens of millions of rows a year. Postgres can hold that, but:

1. **One writer per tenant for the whole transaction.** `commit_contiguous` takes an advisory lock and holds it until commit. A two-million-row load or a large recalc blocks every planner's save for its full duration. In budget season this will be the first complaint. **Fix:** drop gap-free numbering. Take `tx` from a sequence (gaps allowed), let commits land concurrently, and have one background sealer build the hash chain in tx order and advance a `sealed_tx` watermark; as-of reads use `tx <= sealed_tx`. You keep ordering and tamper evidence, and lose only contiguity, which I can't see a need for. If you have a reason for contiguity, it would be worth writing it down, because it is costing you throughput.
2. **Where do calculated values live?** The principles say claim is the only stored number but do not say whether calc outputs are stored or computed on read. Computing driver chains (price × volume × WI × (1 - royalty) → revenue → tax → cash) on read over millions of cells in SQL is too slow; storing them means heavy retraction churn. You need an explicit answer: an in-memory calc engine over a snapshot, writing results as `kind = 'calc'` claims tagged with a `calc_run`, and only when a version is submitted. This is the single biggest open design question I found.
3. **No read model.** Current value = sum of claims up to tx minus retractions up to tx, rolled up through a bitemporal hierarchy resolved at the right valid date and tx. Every report pays for that. Add a rebuildable `rollup` cache keyed by (model, scenario, period, as-of tx) and a `hierarchy_closure` per (hierarchy, valid date, tx range). `agg_cache` gestures at this but is undefined.
4. **Partitioning mixes stable actuals with churning plans.** Partition first by scenario class (actual / plan / forecast / what-if) and then by year. Old forecast versions can then be archived by detaching a partition, which matters because append-only triggers mean you can never delete rows otherwise.
5. **Member-level security in row-level security will be slow.** `role_grant: model + member_set + read/write` enforced by Postgres RLS means a policy predicate that walks hierarchies at the right valid date for every claim row read. Keep RLS for tenant isolation only. Enforce member access in the engine from a precomputed per-user allow list (dimension → member ids) that is rebuilt when grants or hierarchies change.

### 3.3 Security

- Tenant isolation by session setting is fail-closed (good: `current_setting` without missing_ok errors when unset). It protects against bugs, not against a compromised app server, which can set any tenant. That is an acceptable, common choice, but state it in your security documentation. With a transaction-pooling connection pooler, the setting must be `SET LOCAL` inside each transaction.
- The RLS loop runs once at install. Tables and partitions created later get no policy. I believe a query against the parent `claim` applies the parent's policy, but a query that names a partition directly does not. I am not fully certain of every edge case here; the safe fix is an event trigger that applies the policy to every new table and partition, plus revoking direct partition access from the app role.
- `break_current` is a plain view. On Postgres 15+, create it `with (security_invoker = true)` so it is evaluated as the caller, not the view owner.
- `sso_config` and `export_target` will hold secrets. Store a reference to a secrets manager, never the secret.

### 3.4 Audit

You have, or propose, at least six trails: `commit_log`, `break_event`, `comment_event`, `audit_event`, `access_event`, `ai_feedback`, plus workflow transitions somewhere. An auditor asking "show me everything that happened to Entity 12's March close" has to union all of them. **Fix:** `commit_log` stays the spine for every change; one `activity` table (typed columns: subject_kind, subject_id, event, state, actor, tx, plus a small jsonb payload) for break events, workflow moves, comment events, check results and AI feedback; `access_log` only for reads and exports. Keep the breaks' typed constraints by using partial check constraints per subject_kind.

### 3.5 Upgrades and moving configuration between environments

This is the largest gap in the proposal: it is not mentioned.

- All config uses tenant-local integer ids (`dim_id`, `member_id`, `hierarchy_id`). Moving a rule from a test tenant to production means rewriting every id. **Fix:** treat the code as the identity for anything authored (definitions reference members by code; `definition_ref` resolves codes to ids per tenant), or use UUIDs generated once and preserved on promotion.
- Environments: make each environment a tenant under one organisation (`tenant.org_id`, `tenant.env`). Promotion = export definitions and metadata changes as a package with a hash, import as one `config` commit in the target, recorded in a `promotion_package` row (could be a definition kind).
- Vendor content vs tenant content: nothing distinguishes product-shipped configuration from customer configuration, so an upgrade cannot safely replace one without clobbering the other. `definition.owner` and `override_of` handle this.
- Hard-coded check-constraint enums on a partitioned, very large `claim` table mean every new `kind` is a migration that rescans the table unless you use `NOT VALID` then `VALIDATE`. Consider small lookup tables for kinds that will grow.

### 3.6 Things that are simply absent

- **Attachments / evidence** (support for a topside, a reconciliation, a variance comment). Needed by the first close.
- **Data entry at summary level and spreading** (enter a full-year number, spread by seasonality).
- **Scenario seeding and copy** semantics (what a new forecast version copies and from which tx).
- **A calc run record.** `allocation_run` exists; translation, elimination, NCI and planning calcs need the same thing. Make it one `calc_run` (or a `job_run` kind) with input tx, rule set hash and output claim count. `publication.rule_hash` already wants this.

### 3.7 Over-engineering to remove

| Proposed | Problem | Do instead |
|---|---|---|
| `application` | A third level between tenant and model adds nothing for a mid-size client | tenant = environment, model = module |
| `model_hierarchy`, `model_map` | Overlap with `model_dimension` and `mapping` | Fold in |
| `journal_line` | Duplicates `claim` | `journal` header; lines are claims with `journal_id` |
| `workspace_claim` | Duplicates `claim` | `claim.workspace_id` nullable, partial indexes |
| `rule_dependency`, `change_impact` | Derivable, will go stale | `definition_ref` + computed graph |
| `variance_item`, `variance_driver` | Stores numbers that are derivable; stale after any reload | Compute on read; store only commentary anchored to coordinate + tx |
| `kpi_definition` | A KPI is a calculated member | Calculated account member + target scenario |
| `form` vs `report_layout` | Same object, one writable | One `grid` definition kind |
| `verification_check` + `check_result` vs `break_record.comparison` enum | Two models of the same thing | Checks are definitions; a failed check opens a break |
| `aggregation_rule` vs `edge.agg_op` vs `account_class.time_balance` | Three places to say how a number rolls up | Edge weight/op for hierarchy, `account_class` for time balance; drop the third |
| `semantic_index` | Belongs in a search or vector store, not a relational table | Derived index outside the schema |

---

## 4. Scores

Scores cover the proposal as written plus what already exists in v1.sql.

| # | Domain | Score | One-line reason |
|---|---|---|---|
| 1 | Tenancy, identity, security | 5 | Tenant RLS is solid; no principal table in v1; member security via RLS is a performance trap |
| 2 | Time and versioning | 5 | Commit clock is an excellent idea; single-writer lock and yyyymm period encoding are real defects |
| 3 | Metadata registry | 7 | Bitemporal members and edges with exclusion constraints are strong; three overlapping roll-up rules |
| 4 | Application and models | 4 | Unneeded application layer, overlapping tables, model/module naming drift; scenario_def is good |
| 5 | Data | 5 | Append-only claim with retraction is right; can't hold quantities, positional local dims, no planning kinds, no read model |
| 6 | Currency and ownership | 6 | Ownership model is good; rates need sets and a key; journal lines duplicate claims; no consolidation designations |
| 7 | Integration | 6 | Contracts, file hashes and dated mapping are good; mapping lacks field context and splits into two tables |
| 8 | Rules and calculation | 4 | The heart of planning is unspecified: where calc output lives, calc runs, kinds; driver_set breaks the fact principle |
| 9 | Planning workflow | 5 | Planning unit and steps are sensible; form duplicates report layout; no spreading or seeding |
| 10 | Close and control | 7 | Strongest domain: event-sourced breaks, SoD on promotion, hashed publication; checks and breaks overlap |
| 11 | Reporting | 5 | Layout is fine; KPI as a separate table is the wrong model; book/view are reasonable T2 |
| 12 | Variance, commentary, AI | 4 | AI-only-proposes is a good principle; ten tables, several storing derivable numbers |
| 13 | Governance and audit | 4 | Audit split across six trails; change_impact is a cache posing as a table; no config promotion or upgrade model |
| 14 | Operations | 6 | Lean and fine; jobs need a lease/queue design and should absorb calc runs |
| | **Whole design** | **5** | Core 7.5, periphery 4. Fix the six correctness defects and collapse the authored config and it becomes a 7-8 |

---

## 5. Recommended structure

46 tables for the full scope; the first product needs 40 of them as marked T1 below, and about 32 if it is a strict shadow close. Derived caches are listed separately because they are rebuildable and carry no truth.

### A. Platform (5)
| Table | Tier | Notes |
|---|---|---|
| tenant | T1 | add `org_id`, `env` (prod/test/dev) |
| principal | T1 | people, service accounts, AI agents; every actor column references it |
| role | T1 | |
| grant | T1 | role → model → member_set → read/write/approve |
| commit_log | T1 | sequence tx, gaps allowed; background sealer builds hash chain; `sealed_tx` watermark |

### B. Time (3)
| calendar | T1 | 12-month, 4-4-5, 13-period, fiscal year start |
| period | T1 | surrogate id; fiscal_year, fiscal_period, grain, starts, ends |
| data_lock | T1 | open/locked by model × scenario × entity set × period (the proposed period_status) |

### C. Metadata (10)
| dim | T1 | |
| member | T1 | add measure_type, default unit, valid range |
| attr_definition | T1 | type, allowed values, required; validates member_attr |
| member_attr | T1 | as v1 |
| hierarchy | T1 | |
| edge | T1 | weight + agg op (absorbs aggregation_rule) |
| member_lineage | T1 | as v1 |
| account_class | T1 | add consolidation designations (investment, RE, CTA, NCI) and time balance |
| member_set | T1 | static list or expression (descendants of, attribute =) |
| unit | T1 | currencies and units of measure together, each with scale; conversion factors (6 mcf = 1 boe) |

### D. Models (3)
| model | T1 | |
| model_dimension | T1 | which dim sits in which claim slot d1..d6, default hierarchy |
| scenario | T1 | type, horizon, rolling window, seed source, rate set, price case |

### E. Facts (4)
| claim | T1 | typed slots, `unit_code`, `workspace_id` null = main, kinds include input/calc/allocation/spread/seed; partition by scenario class then year |
| claim_retraction | T1 | FK to claim, index on tx |
| claim_text | T2 | text, date and list cells |
| workspace | T2 | what-if over a base tx |

### F. FX, ownership, journals (3)
| rate | T1 | add rate_set, primary key, FK to unit |
| ownership | T1 | as v1, FK entities to member |
| journal | T1 | header only (topside, recurring, reversing, approval); lines are claims |

### G. Integration (4)
| source_system | T1 | secret reference, not secret |
| data_contract | T1 | as v1 |
| load_batch | T1 | as v1 |
| mapping | T1 | source_field, optional condition, target member, weight, dated (absorbs mapping_rule and model_map) |

### H. Authored configuration (2)
| definition | T1 | kind ∈ rule, check, grid (form or report), book, kpi target, workflow, approval policy, materiality, allocation, spread profile, schedule, notification rule, ai policy, retention, test, promotion package; code, version, body, schema_version, owner vendor/tenant, override_of, bitemporal |
| definition_ref | T1 | extracted references with real FKs; powers impact analysis and the rule graph |

### I. Process (5)
| planning_unit | T2 | entity × scenario, owner, state (typed because the write path checks it) |
| break_record | T1 | as v1; `check_code` replaces the comparison enum |
| comment | T1 | anchored to coordinate + tx, or to a break, journal or planning unit |
| attachment | T1 | evidence files by reference |
| proposal | T1 | any proposed change, human or AI; referenced by commit_log and claim |

### J. Publication (2)
| publication | T1 | as v1 |
| period_promotion | T1 | as v1 |

### K. History and operations (4)
| activity | T1 | typed event log for breaks, workflow moves, comment events, check results, AI feedback |
| job_run | T1 | loads, calcs (absorbs allocation_run), checks, exports; input tx, rule hash, outputs; lease for workers |
| access_log | T2 | reads and exports |
| usage_meter | T2 | billing |

### L. AI (1) and later (0)
| ai_finding | T2 | finding with the ai job_run that produced it; acceptance flows through proposal |

Export targets, reconciliations, close task lists and retention/legal hold become definition kinds or T3 tables when a customer asks for them.

**Count: 5 + 3 + 10 + 3 + 4 + 3 + 4 + 2 + 5 + 2 + 4 + 1 = 46.** T1 = 40 by the marks above; for a strict shadow-close first product you can defer data_lock, member_set, scenario's planning columns, journal and comment details and land nearer 32.

### Derived and rebuildable (not counted)
- `hierarchy_closure` per hierarchy, valid date and tx range
- `rollup` cache per model, scenario, period and as-of tx
- per-user member allow lists for security
- variance results (computed on read)
- semantic/search index (outside Postgres)

### Sketch of the two tables that change most

```sql
create table claim (
  tenant_id uuid not null, claim_id bigint not null, tx bigint not null,
  scenario_id int not null, scenario_class smallint not null,  -- actual/plan/forecast/whatif, partition key
  period_id int not null, fiscal_year smallint not null,       -- second partition key
  entity_id int not null, account_id int not null,
  flow_id int not null, origin_id int not null, counterparty_id int,
  d1 int, d2 int, d3 int, d4 int, d5 int, d6 int,             -- meaning per model_dimension.slot
  unit_code text not null, amount bigint not null,             -- scaled at unit.scale (money 2, price/pct 6)
  kind text not null,                                          -- fact, input, calc, allocation, spread, seed, topside, translation, elimination, nci, bridge ...
  model_id int not null, workspace_id uuid,                    -- null = main line
  job_run_id uuid, load_batch_id uuid, source_row bigint, proposal_id uuid, journal_id uuid,
  primary key (tenant_id, scenario_class, fiscal_year, claim_id)
) partition by list (scenario_class);   -- each list partition sub-partitioned by range (fiscal_year)

create table definition (
  tenant_id uuid not null, definition_id uuid not null,
  kind text not null, code text not null, version int not null,
  owner text not null check (owner in ('vendor','tenant')), override_of uuid,
  schema_version int not null, body jsonb not null,
  valid daterange not null, tx_from bigint not null, tx_to bigint,
  primary key (tenant_id, definition_id),
  unique (tenant_id, kind, code, version));
```

---

## 6. Top 5 issues, in the order I'd fix them

1. **Decide where calculated plan values live** (stored as `calc` claims from a calc engine on submit, or computed on read with a rollup cache). Nothing else in the planning half can be designed until this is settled.
2. **Fix the claim table for planning**: unit instead of currency so volumes, prices and percents fit; typed dimension slots instead of `local_dims int[]`; planning kinds; partition by scenario class then year.
3. **Replace `period_id = yyyymm`** with a surrogate period on a real calendar before any data is loaded, because changing it later means rewriting every claim.
4. **Remove the one-writer-per-tenant lock** by allocating tx from a sequence and sealing the hash chain in the background.
5. **Collapse authored configuration into one versioned `definition` store with extracted references**, and design environment promotion and vendor-vs-tenant content on top of it. This also deletes about 20 tables from the list.

---

## 7. Where I'm unsure

- I have not seen the design documents behind the proposal. Some of what I list as missing (calc storage, contiguity rationale, promotion) may be decided elsewhere but not reflected in these two files.
- Table counts for commercial products are from general knowledge, not checked against current releases.
- The volume estimate depends on field count and grain; if the client plans at entity level rather than field level, the planning volume drops by 10-50x and the lock and read-model issues become less urgent (but do not go away).
- RLS behaviour on partitions queried directly is worth a ten-minute test on Postgres 16 rather than trusting my reading.
