# Schema v2 draft: notes

Status: draft for review, 2026-12-17. Not adopted. `v1.sql` stays the reference until this is agreed, and the reference and functional spec are unchanged.

Files:
- `docs/schema/v2-draft.sql`: the schema (PostgreSQL 16).
- `docs/schema/v2-draft-tests/`: the smoke tests run against it, with their output.

Inputs:
- `review/independent-review.md` (scored the 83-table list 5/10)
- `review/schema-83-input.md`
- `docs/schema/v1.sql`
- today's decisions: calc on read, point-in-time export, one application with two models

## 1. Summary

- **45 tables** in schema `ul`, which is the record. **4 rebuildable caches** sit in schema `ul_cache` and are never the record.
- That is down from 83 table groups (about 95 physical tables), and inside the 40 to 46 target.
- **It loads clean on Postgres 16.15.** 20 negative tests were each refused for the right reason, and the positive paths worked: claims, retraction, as-of reads, a what-if, sealing, publication, export and rebuild. Details are in section 7.
- **Self-score 7.5/10.** The core is strong and the three v1 defects are fixed. Three things remain unproven:
  - the speed of calc on read at planning volume
  - discipline inside JSON bodies, which depends on the app extracting references
  - the split of member security between the database and the engine

## 2. Diagram

```
                       commit_log  (tx from a sequence; sealer hash-chains behind; tenant.sealed_tx)
                            │ every write names a tx
   ┌────────────────────────┼───────────────────────────────────────────────────────────────┐
   │ AUTHORED               │ STRUCTURE (typed, bitemporal)          FACTS (append-only)       │
   │ definition ──refs──►   │ dim · member · attr_definition         claim (d1..d6, unit,     │
   │  rule, rule_set,       │ member_attr · hierarchy · edge           amount, kind)          │
   │  check, form, report,  │ member_lineage · account_class         claim_retraction         │
   │  variance, export,     │ agg_override · unit · unit_conversion  cell_value (text/date)   │
   │  data_contract,        │ calendar · period · data_lock          workspace (what-if)      │
   │  member_set, policies  │ rate · ownership                       journal (header)         │
   │ definition_ref ─FK──►  │ application · model · model_dimension                           │
   │  (impact, rule graph)  │ scenario · scenario_setting                                     │
   ├────────────────────────┴───────────────────────────────────────────────────────────────┤
   │ PROCESS: work_item (break, planning unit, close task, comment, proposal, AI finding,     │
   │          variance item) ◄── event (append-only history)   attachment                     │
   │ OUTPUT:  publication (as_of_tx + pinned rule_set) ──► period_promotion · export_run      │
   │ OPS:     job_run (loads, checks, AI runs, sealing) · access_log · external_system        │
   │          load_batch · mapping (inbound / model / outbound)                               │
   │ SECURITY: principal · role · principal_role · role_grant ──► ul_cache.security_allow     │
   └─────────────────────────────────────────────────────────────────────────────────────────┘
   ul_cache (rebuildable): calc_cache · hierarchy_closure · member_set_resolved · security_allow

   Read path for a plan number (calc on read):
   claims_at(as_of_tx [, workspace]) ─► engine applies rule_set (pinned versions) ─► value
                                         └─ calc_cache keyed by (as_of_tx, rule_set_hash, cell)
```

## 3. Tables by domain (45)

| # | Domain | Tables | Count |
|---|---|---|---|
| 1 | Platform and clock | tenant, principal, commit_log | 3 |
| 2 | Security | role, principal_role, role_grant | 3 |
| 3 | Units and time | unit, unit_conversion, calendar, period, data_lock | 5 |
| 4 | Application and models | application, model, model_dimension, scenario, scenario_setting | 5 |
| 5 | Metadata | dim, member, attr_definition, member_attr, hierarchy, edge, member_lineage, account_class, agg_override | 9 |
| 6 | Authored configuration | definition, definition_ref | 2 |
| 7 | Facts | claim, claim_retraction, cell_value, workspace, journal | 5 |
| 8 | FX and ownership | rate, ownership | 2 |
| 9 | Integration | external_system, load_batch, mapping | 3 |
| 10 | Work and history | work_item, event, attachment | 3 |
| 11 | Publication and export | publication, period_promotion, export_run | 3 |
| 12 | Operations | job_run, access_log | 2 |
| | **Total** | | **45** |
| | Caches (`ul_cache`, not counted) | calc_cache, hierarchy_closure, member_set_resolved, security_allow | 4 |

### Definition kinds

All of these live in one `definition` table:
- rule, rule_set, check, member_set, form, report, book, variance
- data_contract, export, approval_policy, ai_policy, ai_prompt, journal_template, materiality
- allocation, spread_profile, workflow, close_task_template, notification_rule, smart_list
- consolidation_settings, test, promotion_package, json_schema

### Where the 83 went

| From the 83-group list | Now |
|---|---|
| user, sso_config | principal (SSO subject on the row; no secrets stored) |
| period_status | data_lock |
| model_hierarchy | model_dimension.hierarchy_id |
| model_map, mapping_rule, mapping_line, export mapping | mapping with direction inbound / model / outbound |
| aggregation_rule | member.agg_op, agg_override, account_class.time_balance (one job each; see 4.9) |
| smart_list, rule, rule_test, form, form_section, input_validation, workflow_step, verification_check, materiality_policy, report_layout, report_book, saved_view, variance_definition, ai_policy, approval_policy, retention_policy, journal_template, load_schedule, data_contract, export_target | definition kinds (export targets are external_system rows) |
| rule_dependency, change_impact | definition_ref plus the views v_rule_graph and v_member_impact |
| claim_value | cell_value |
| workspace_claim | claim.workspace_id |
| allocation_run, job, ai_run | job_run (an AI run is kind 'ai' with the model and the exact prompt version) |
| currency, rate_set | unit (currencies are units); a rate set is a scenario with purpose 'rate_set' |
| driver_set | claims of kind 'driver' (price decks, WI, volumes) |
| journal_line | claims with journal_id |
| planning_unit, close_task, task_dependency, break_record, break_event, check_result, comment, comment_event, proposal, ai_finding, ai_feedback, variance_item, variance_driver, audit_event | work_item + event |
| kpi_definition | a calculated account member (agg_op 'recalc') plus a target scenario |
| agg_cache, semantic_index | ul_cache.calc_cache; the search index lives outside Postgres |
| notification | a notification_rule definition; sends are job_runs |
| usage_meter, account_reconciliation, sign_off, legal_hold, distribution schedule | deferred: definition kinds or new tables when a customer asks |

## 4. What changed from v1 and why

### 4.1 Periods are surrogate ids on a real calendar

The v1 defect was `period_id = yyyymm`.

**Now:** `calendar` holds the pattern (month_12, 445, 454, 544, period_13), the fiscal year start month, the year label (start or end year) and the number of adjustment periods. `period` has a plain identity id plus:
- fiscal_year
- grain: week, period, quarter, half, year or adjustment
- fiscal_period
- position
- dates

Tested:
- A July fiscal year: FY2027 P01 starts 2026-07-01, and ADJ1 sits at position 13.
- A 13-period year: P13 at position 13, ADJ1 at position 14, no collision.
- A 4-4-5 quarter: 91 days.

`ul.add_fiscal_year()` generates a year.

**Why:** a semantic id cannot represent these calendars. The id is also baked into every claim, so this must be fixed before any data loads.

### 4.2 Concurrent commits, with a sealer behind them

The v1 defect was an advisory lock plus contiguous tx numbers, which allowed one writer per tenant.

**Now:**
- `ul.begin_commit()` takes an xid, then a tx from a global sequence. Gaps are allowed.
- The sealer runs in two steps:
  1. `seal_mark()` records the highest tx handed out and the snapshot xmax.
  2. `seal_advance()` runs once every writer from before the mark has finished. It hash-chains each tenant's commits in tx order and advances `tenant.sealed_tx`.
- `verify_chain()` recomputes the chain.
- `chain_hash` can be set only once.

Tested:
- A second writer committed in 0.03 s while the first held its transaction open.
- The sealer refused (-1) while the first writer was open, then sealed 9 commits.
- The verifier found no break.

**Rule:** official as-of reads use `tx <= sealed_tx`. A publication cannot pin an unsealed tx (tested).

### 4.3 Fixed dimension slots instead of `local_dims int[]`

- **Conformed dimensions are fixed columns** on `claim`: entity, account, flow, origin and counterparty.
- **Custom dimensions take `d1..d6`.**
  - The slot is set on `dim.slot`, per application, not per model.
  - Per application matters because all models read the one claim store, so a slot must mean the same thing in every model.
- **Meridian needs 3 slots:** Product, Asset and CostCenter.
  - Years and Period become `period`.
  - Currency becomes `unit`.
  - Version becomes publication or workspace (see open question Q4).

### 4.4 Claims hold quantities, prices and percents

- `currency char(3)` becomes `unit_id`.
- `amount` stays an integer at `unit.scale`: USD scale 2, bbl scale 3, USD/bbl and percents scale 6.
- Prices are compound units (numerator and denominator), so FX converts the money part.
- `unit_conversion` holds dated factors (mcf to boe at 1/6, basis 'energy_equivalent').

### 4.5 Calc on read: claim kinds are only things someone said

| | Kinds |
|---|---|
| Kept | fact, reported, reconciling, topside, bridge |
| Added | input, spread, driver, override |
| Removed | translation, elimination, nci |

- No calc, allocation or seed kind was added, because those are computed on read.
- Approved versions are `publication` rows of kind plan_version. Each pins `as_of_tx` plus an active `rule_set` definition. The rule set pins exact rule versions, checked when it is activated.
- `rule_set_hash` is recomputed and must match. Tested: a wrong hash is refused.
- `calc_cache` is keyed by as_of_tx and rule_set_hash, and is unlogged and disposable.
- Determinism (no now(), no randomness, integer minor units, one rounding point per rule) is a rule-language rule. The database cannot enforce it. Each rule body carries its rounding mode and plug account, exposed by `v_rule`.

**I went further than the brief:** translation, elimination and NCI are also computed on read (see 5.1).

### 4.6 Authored configuration in one `definition` table

- **Kinds:** see section 3.
- **Versioning and editing:**
  - Versioned by (kind, code, owner, version). A tenant version can override a vendor version.
  - Dated by `valid`, and active from `activated_tx`.
  - Editable as a draft. Immutable once active (tested).
  - One active version per kind, code, owner and model at any date and tx.
- **References:**
  - Bodies name things by code, so they move between environments.
  - `definition_ref` holds each reference with a real foreign key.
  - References can only change while the definition is a draft (tested).
- **What `definition_ref` gives you:**
  - impact analysis (`v_member_impact`)
  - the rule graph (`v_rule_graph`)
  - the pins of a rule set
- **Validation:** JSON Schema per kind is itself a definition (kind json_schema, owner vendor). Typed views (`v_rule`, `v_export_definition`) read common fields.

### 4.7 One `work_item` table plus one append-only `event` table

- **Work item kinds:** break, planning_unit, close_task, comment, proposal, ai_finding and variance_item. Each kind has its own required fields and allowed statuses as check constraints.
- **Status:** status, owner and class are a projection of `event`. Only the event trigger can write them (tested).
- **Separation of duties:** preparer and approver must be different principals (tested).
- **AI limits:** an AI agent cannot approve, accept or apply (tested).
- **Applying a proposal:** "applied" requires a commit of kind 'proposal' that names that proposal.
- **Anchoring:**
  - Comments and variance items anchor to the exact cell, plus `anchor_value`, `anchor_tx` and `anchor_rule_hash`.
  - The engine marks them stale when the current value differs.
  - The driver split a person saw (volume, price, FX, WI, mix, timing) travels in the event payload. It is a record of what they saw, not the number of record.
- **Breaks:** they no longer need their own tables. Their typed constraints are partial checks on work_item, and their history is events.

### 4.8 Application, then models

- **application** holds the calendar, the reporting currency, the dims (with their slots) and the roles.
- **model** is close, plan, report or custom.
- **model_dimension** picks the member set, the default hierarchy and the member written for a dimension the model does not show. For example, Plan writes Origin = Input.
- **Tree differences between models** use `mapping` with direction 'model'.
- **Scenario** is split:
  - `scenario` is the identity, and its class is the partition key.
  - `scenario_setting` is bitemporal. It holds start period, actuals_through, horizon, rolling, leaf grain, annual_after (for 10-year plans), inherits_from, rate set and price case.
  - The split means an approved version can tell what actuals_through was at its tx.

### 4.9 Aggregation in three places, each with one job

| Where | Job |
|---|---|
| `member.agg_op` | default across all dimensions except time (sum, avg, min, max, first, last, none, recalc) |
| `account_class.time_balance` (+ `time_skip`) | across time (flow, first, last, average, average_days) |
| `agg_override` | one non-time dimension differently, dated |
| `edge.weight` | sign and share only (-1, 0.5) |

The review warned against three places that say the same thing. These four say different things.

### 4.10 Security

- **Tables:** principal, role, principal_role, role_grant (role, model, dimension, member_set definition, access).
- **In the database:**
  - Tenant isolation is RLS on every table, partitions included.
  - An event trigger puts the policy on tables and partitions created later (tested on a new 2028 forecast partition).
  - Entity-level scope is a restrictive RLS policy on claim and cell_value, fed by `ul.entity_scope`, which the app sets from `ul_cache.security_allow`. Unset means no rows (tested).
- **In the engine:** finer member security (accounts, products, assets), from the same cache.
- `principal` makes every actor column a real foreign key. Separation of duties now compares ids.

### 4.11 Point-in-time export

1. **The definition.** An export definition (kind 'export') holds scope, pin, format, target, outbound mapping (via `mapping`) and trigger.
2. **The record.** `export_run` records the exact definition version, publication, as_of_tx, rule_set_hash, engine_hash, mode (full or delta, with the base run), target, row_count, control_totals, file_hash, manifest and its hash, delivery and acknowledgement.
3. **Write-once fields.** The file and manifest fields can be set only once (tested).
4. **No duplicates.** The same request twice is refused by a unique index (tested).
5. **Rebuilds.** A rebuild (`reproduces_run_id`) must use the same definition, tx, rule set, engine and mode, and must produce the same file_hash (both tested).
6. **ERP write-back.** The run id is the idempotency key the ERP sees.

**Not in SQL:** the pull endpoint. It is an API that serves a built run and writes `access_log`.

### 4.12 Other v1 fixes from the review

- `claim_retraction` has a foreign key to claim and an index on tx.
- `rate` has a rate set (a scenario) and foreign keys to unit and period.
- `mapping` has source_field, an optional condition field, and match exact, prefix or range.
- `account_class.consol_role` names investment, retained earnings, CTA, NCI equity and income, equity pickup, IC pairs, IC inventory and URP.
- `close_only` checks that tx_to is after tx_from.
- `load_batch` is unique on (system, file_hash), so the same file twice is not double counted.
- Views use security_invoker.
- Secrets are references only (`external_system.secret_ref`).
- Claims are partitioned by scenario class, then fiscal year. Old forecast years can be detached without deleting rows.

## 5. Where I disagree with the inputs I was given

1. **Calc on read should cover consolidation too (I went beyond the brief).**
   - The brief said plan values are calculated on read. I also removed the stored translation, elimination and NCI kinds.
   - Keeping them stored would mean two truths: stored consolidation output and computed plan output, with two pinning mechanisms.
   - A close pack already pins tx, rule set and engine, so the same numbers come back.
   - Risk: consolidation of Meridian's 16 entities plus E999 on read is cheap, but an IC elimination across many partners at a 10-year monthly grain is not proven.
   - **Rating: 7/10 with a benchmark, 5/10 without one.** You should confirm this one.
2. **Member security by Postgres RLS: only partly.**
   - Entity scope is enforced in the database. The rest is enforced by the engine from a precomputed allow list.
   - A policy that walks hierarchies per claim row will be slow at planning volume. The review says the same.
   - Full member-level RLS would score 4/10 on speed. This split scores 7/10.
3. **Calendars stay typed, not a definition kind.** Every period row and every claim hangs off a calendar, so it needs real foreign keys.
4. **KPIs are not a definition kind.** A KPI is a calculated account member (agg_op recalc plus a rule) with targets as claims in a target scenario. A separate KPI object would give a second way to define a number.
5. **Variance driver splits are not stored as numbers.** Splits are computed on read, because a stored split goes stale at the next reload. What a person saw when they explained it is kept in the event payload.
6. **No separate proposal table, and no separate break tables.** Both are work_item kinds. Proposed claims sit in a workspace. Applying a proposal copies them to the main line in a commit of kind proposal.
7. **Member sets are definitions, not a typed table.** They are authored, versioned and referenced by grants and models. Resolved members go to `ul_cache.member_set_resolved`.
8. **I kept `application` against the review's advice.** You agreed to one application over two models, and it costs one table. The review called it unneeded for a mid-size client. That is true for one client, but it is the cheap way to let a second application (HR planning, say) share a tenant later.

## 6. How a 24-month rolling forecast number is produced

1. A planner opens the Plan model form (a form definition). The scenario is FC_Rolling. Its `scenario_setting` row says actuals_through FY2027 P03, start P04, horizon 24, inherits from Actual.
2. The engine reads `claims_at(now)`:
   - actual facts up to P03
   - forecast inputs, drivers (price deck from the price-case scenario, WI, volumes) and overrides from P04 on
3. It applies the latest active rule set, or for an approved version the pinned one, in dependency order from `v_rule_graph`. For example: revenue = volume × price × WI × (1 − royalty), rounded once at the rule's rounding point.
4. It aggregates:
   - with member.agg_op and agg_override across dimensions
   - with account_class.time_balance across time
   - with edge weights up hierarchies
5. On approval, a publication pins as_of_tx and the rule set. An export run can then ship exactly those numbers, at any time, byte for byte.

## 7. What was tested (Postgres 16.15, scratch cluster)

**Loaded clean:** 45 tables, 4 cache tables, 6 views and the functions.

**20 refusals, each for the right reason:**
- a second conformed dim of the same role
- an attribute value not in the allowed list
- a rule set pinning a draft rule
- editing an active definition
- changing the references of an active definition
- a claim whose fiscal_year does not match its period
- a claim whose scenario_class does not match its scenario
- an AI agent writing the main line
- planner input into a locked period
- updating a claim
- changing a work item's status directly
- an AI agent accepting a break
- a preparer accepting their own break
- publishing before sealing
- a wrong rule set hash
- the same export requested twice
- rewriting a built file hash
- a non-identical rebuild
- a rebuild with a different as-of tx
- a second open value for a text cell

**Positive paths:**
- July, 4-4-5 and 13-period calendars generated
- claims loaded
- reload as retraction plus a new claim
- as-of reads before and after
- an AI what-if inside a workspace (main line at base tx plus 1 draft claim)
- entity scope and tenant isolation (0 rows outside scope)
- two concurrent writers
- seal and verify
- a break through explained and accepted
- an approved plan_version publication
- an export built, acknowledged and rebuilt byte-identical
- RLS on a new partition

**Not tested:**
- speed at volume
- calc on read itself (engine code, not SQL)
- the pull endpoint

## 8. Open questions

| # | Question | My lean |
|---|---|---|
| Q1 | Extend calc on read to consolidation (translation, elimination, NCI)? | Yes, after a benchmark on Meridian's 16 entities plus E999 over 24 months |
| Q2 | Is calc on read fast enough for a 24-month rolling forecast at asset level (the review estimates a few million cells per version)? | Needs the in-memory engine and calc_cache; benchmark before R2 |
| Q3 | Six custom slots: enough? | Yes for Meridian (uses 3); revisit at the first client needing 7 |
| Q4 | Meridian's Version dimension: is live main line = Working, publication = Approved, workspace = what-if enough, or do planners need two parallel working versions of one scenario? | Enough; a second working line is a second scenario |
| Q5 | Claim insert cost: 5 foreign keys plus the guard trigger per row. Fine for planner saves; heavy for million-row loads | Benchmark; if slow, the loader validates in bulk and the guard runs per statement |
| Q6 | 53-week years in 4-4-5 calendars are not generated yet | Add when a retail-calendar client appears |
| Q7 | JSON Schema validation in the app or in Postgres (pg_jsonschema)? | App first; the database stores the schemas |
| Q8 | The hash chain protects against the app, not a superuser who rewrites both rows and chain | Publish chain_head daily to write-once storage |
| Q9 | Retention and erasure requests against append-only tables | Detach whole partitions; personal data stays out of claims |
| Q10 | Should a proposal's claims be copied to the main line on apply (now) or referenced? | Copy; simpler reads, small volume |
