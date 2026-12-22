# Approval snapshot and point-in-time export

Universal Ledger vNext · application Meridian EPM (models Close and Plan over one claim store)
Status: design draft, 2026-12-18. Not adopted. The reference docs, the functional spec, `v2-draft.sql` and the diagrams page are unchanged.

Files that go with this document:
- `docs/schema/snapshot-delta.sql`: the schema changes against `v2-draft.sql` (adds 3 tables, 45 to 48).
- `docs/schema/snapshot-smoke.sql` and `.out`: the Postgres 16.15 smoke test, 17 deliberate refusals.
- `docs/snapshot-prototype/`: the scripts behind the storage and speed numbers in section 9.

---

## 0. Summary

**Decision (Pentatope, 2026-12-17): store at approval.** Working versions compute every derived value on read, with a cache that is never the record. Approved or locked versions are frozen as a snapshot. This applies to every derived value, not to consolidation alone.

**What this design does with that rule:**

1. **The snapshot becomes the record of an approved number.** Today v2's `publication` freezes by reference (as-of tx + rule set + engine hash), which only works if every engine version ever shipped stays runnable forever. With a stored snapshot, replay becomes evidence, not the record.
2. **It stores level 0 plus a thin statement layer, not every aggregate.** Every aggregate level is at least 21 times the leaf rows in a prototype. The rest is replayed by a small, frozen aggregation kernel, in 0.13 s for an ad hoc slice.
3. **Snapshots live in columnar files in write-once object storage, not in Postgres rows.** Postgres holds the manifest, the chunk index and the hashes. A 10M-row forecast snapshot is about 90 MB.
4. **Chunks are content-addressed per entity and period.** Actual months shared by a close pack, a forecast and a budget are stored once. Entity security prunes whole files.
5. **Proof has three levels:** integrity (hashes, anchored in the commit hash chain), kernel replay (upper levels from level 0), and engine replay (a determinism gate at build, and a golden replay on every engine release).
6. **A point-in-time export is a projection of a snapshot**, with a manifest, control totals and a logical content hash that survives Parquet library upgrades.

**Decided 2026-12-18 (section 2.2):** consolidation entries stay engine output while a version is working and are stored only in the snapshot at approval (option B).

**Rating: 7.5/10** for the design. The storage, hashing, kernel replay and the schema rules are prototyped and tested. The engine that must produce a deterministic level 0 doesn't exist yet, and consolidation entries for unrealised profit and ownership changes are still untested (section 12).

---

## 1. Where this starts from

| Already decided | Source |
|---|---|
| Calculated plan values are computed on read; rules versioned and pinned per approved version; deterministic calc; the cache is never the record | main chat, 2026-12-17 |
| There must be a way to export point-in-time calculated values | main chat, 2026-12-17 |
| One application, two models (Close, Plan) over one claim store | main chat, 2026-12-17 |
| Aggregation native to every hierarchy with near-zero configuration; linear core (sum / last / average per account class; ratios after rollup) | main chat, 2026-12-17 |
| Hierarchy aggregation is not consolidation; the store-or-read rule is not consolidation-specific | this channel, 2026-12-17 |
| Aggregates are not stored at all times; working = on read + cache; approved/locked = stored | this channel, 2026-12-17 ("No", "Store at approval") |

What v2-draft already has that this builds on:
- `commit_log` with a sequence tx, a sealer and a hash chain; `tenant.sealed_tx`.
- Every structural table (edge, member_attr, account_class, agg_override, rate, ownership, unit_conversion, scenario_setting, definition) is bitemporal on tx. **So `as_of_tx` alone pins all structure, rates and ownership.** Only the rule set and the engine need pins of their own. This is the property that makes the snapshot simple.
- `publication` (close_pack, plan_version), `period_promotion`, `export_run`, `data_lock`, `ul_cache.calc_cache`.

What v2-draft says that this design replaces:
- **D2**, "Same tx + same rule set + same engine = same numbers", as the way approved numbers are kept. That stays true as a property to test, but the stored snapshot is now the record.
- `export_run`'s rule that a rebuild must be byte-identical. Bytes depend on the Parquet library version. Reproducibility moves to a hash of the logical rows; byte equality is required only when the same writer produced both files.

---

## 2. Challenges to the current direction

### 2.1 Publication by reference is not enough, so "store at approval" is right (9/10)

v2 publishes by reference. To reproduce an approved number two years later you need the claims (fine, append-only), the structure at that tx (fine, bitemporal), the rule set (fine, immutable definitions) and **the exact engine binary** that ran it. Engines change: a rounding fix, a new translation rule for hyperinflation, a library upgrade. Keeping every engine version runnable for 7–10 years is a real cost, and the first time a bug fix changes an old approved number, by-reference publication has silently rewritten history.

Storing at approval removes that dependency. The snapshot is what was approved. Replaying it with a newer engine is a regression test whose difference is reported, never a change to the record.

### 2.2 Consolidation entries: engine output while working, stored rows in the snapshot (decided 2026-12-18: B)

The proposal you didn't object to was: "eliminations, CTA and NCI are posted as system claims, then roll up like any other data." There are two ways to read that, and they behave very differently:

| | A. Post into the claim store while working | B. Engine output while working, stored in the snapshot (recommended) |
|---|---|---|
| What a working read shows | the posted entries, as of the last consolidation run | entries computed on read, in claim shape, with rule and rate lineage |
| A rate, ownership or hierarchy edit | the entries are stale until a rerun posts retractions and new entries | the next read is right; the cache invalidates |
| Store-or-read rule | consolidation becomes a special case (stored while working) | one rule for every derived value |
| Auditor's entry listing | from the claim store | from the snapshot (approved/locked) or live (working), same shape either way |
| Matches v2-draft | no: v2 removed the translation, elimination and NCI claim kinds | yes |

B keeps your rule ("not consolidation-specific"): derived values are computed while working and stored at approval, whatever kind of calculation made them. The entries still exist as entries, with debit and credit lines, a rule id and a rate set, which is what auditors expect. They are simply not written into the claim store before anyone approves anything.

What stays a real claim: manual eliminations and consolidation topsides that a person posts. Those are human journals (kind `topside`) and already in v2.

**Decided: B** (Pentatope, 2026-12-18). I rated A at 5/10 (staleness, a second pipeline) and B at 8/10.

### 2.3 Do not store every aggregate level (prototype: at least 21×)

Storing every level would make approved reads trivially fast. It is the wrong trade:
- In the prototype (section 9), the distinct aggregate cells over all levels of five hierarchies, at month grain only, were **21 times** the leaf rows (66.9M aggregate cells for 3.2M leaf rows, one fiscal year, one currency view). That count leaves out the top entity level, quarters and years, so the true ratio is higher.
- At 10M leaf rows per forecast snapshot, that is over 200M stored cells, about 1.3 GB per snapshot instead of about 90 MB, and minutes to build instead of seconds.
- The cells nobody looks at dominate that count.

Instead: store level 0 in full, plus the **statement layer** (every entity node × every account node × every period, custom dimensions at their tops: 180k cells in the prototype, about 1.5 MB), plus **surfaces** declared by report books and export definitions, plus a **digest** (hash) of every aggregate cell so the unstored levels are still provable. Anything else is computed from level 0 by the frozen kernel: 0.13 s for an off-surface slice (basin × product group × quarter) over 10M rows.

### 2.4 Snapshot rows belong in columnar files, not Postgres

The benchmark already showed that a row store reading 20M rows from disk is the weak point of calc on read. A snapshot is write-once, read-mostly, scanned by column and kept for years. That is a Parquet file in object storage with write-once retention, read by DuckDB (the benchmark engine). In Postgres the same 10M rows would be, by my estimate, about 1.2 GB with tuple headers and an index, against about 90 MB of Parquet. Postgres keeps what it is good at: the manifest, the chunk index, the hashes, foreign keys and the approval rules.

### 2.5 Snapshots compose, and become inputs

A working forecast inherits actual months. Today it would read them from the live claim store, so the forecast's actuals can differ from what the close pack reported. This design adds `scenario_setting.inherit_basis = 'snapshot'` (default): closed months are read from the close pack of record. Forecast snapshots then reference the close pack's chunks by hash instead of copying them, so plan-versus-actual ties by construction. Variance explanations and comments anchor to snapshot ids (`work_item.anchor_snapshot_id`) and never go stale.

---

## 3. What a snapshot freezes

### 3.1 Pins (Postgres row `snapshot`, also in the manifest)

| Pin | Why it is enough |
|---|---|
| `as_of_tx` (must be ≤ `sealed_tx`) | pins claims, retractions, hierarchies, edges, member attributes, account classes, aggregation overrides, rates, ownership, unit conversions, scenario settings, definitions, all bitemporal on tx |
| `rule_set_id`, `rule_set_hash` | the exact rule versions; hash recomputed and checked |
| `engine_version`, `engine_hash` | which engine built level 0 (recorded; not needed to read) |
| `kernel_version` | which aggregation kernel replays the upper levels (needed to replay; kept forever) |
| `encoding_version` | the canonical row encoding the hashes are over |
| `structure_basis` (`as_was` / `as_is` + date) | which hierarchy dates apply: each period's own (as was) or one date for every period (as is) |
| `scope` (+ `scope_hash`) | entities, member sets and periods frozen |
| `inputs_root` | a hash of every (claim_id, tx) the engine read: proves which inputs were used |

### 3.2 Layers (Parquet chunks)

| Layer | Rows | Grain | Purpose |
|---|---|---|---|
| **base** | every level-0 value the engine produced | full: period × entity × account × flow × origin × counterparty × d1..d6 × unit × currency view, split by source and rule | the record; everything else derives from it |
| **statement** | entity nodes × account nodes × periods (incl. quarter and year), custom dims at top | aggregate | close packs, financial statements, group KPIs; fast and provable |
| **surface** | the cells of each report book and export definition marked `materialize: true` | as defined | the numbers people sign off on, exactly as shown |
| **closure** | hierarchy closures (with weights and dates), member codes, agg_op, time_balance, recalc formulas, at `as_of_tx` | metadata | a replay needs nothing live, even if the hierarchy is later rebuilt |

Not stored: every other aggregate. Its digest is stored (`aggregate_digest`), so a kernel replay can prove the unstored levels.

### 3.3 The base row

| Column | Type | Meaning |
|---|---|---|
| period_id, entity_id, account_id, flow_id, origin_id | int32 | conformed dims |
| counterparty_id, d1..d6 | int32, 0 = none | partner and custom dims |
| unit_id | int16 | what the number measures (USD, bbl, USD/bbl, pct) |
| view_unit_id | int16 | the currency it is expressed in: local, or each currency on the entity's path to the top |
| amount | decimal(38,12) in minor units | **exact**: cents × a 12-decimal rate fits; rounding happens once, at output, half-even (as in the benchmark) |
| source | int8 | 0 claim, 1 rule output, 2 translation, 3 consolidation entry, 4 inherited from another snapshot |
| rule_ref | int32 | index into the manifest's rule list: lineage to the exact rule version |

**Consolidation entries in the base layer** (option B in 2.2): eliminations and NCI land on a system-generated elimination member under each parent (created automatically per consolidation parent, so no one configures it); CTA lands on the subsidiary in its parent's currency view. With that, every consolidated number is a plain sum up the entity tree in that node's currency. The kernel stays purely structural, which is what keeps aggregation separate from consolidation.

### 3.4 The aggregation kernel

A small, frozen specification with two implementations (DuckDB SQL and an independent `Fraction` reference, as in the benchmark):
- across non-time dimensions: `member.agg_op` and `agg_override` (sum with edge weight, avg, min, max, first, last, none);
- across time: `account_class.time_balance` and `time_skip`;
- recalc members: a closed formula set evaluated after rollup (ratios of rolled-up members, linear combinations with rational coefficients such as gas/6, driver-weighted averages);
- exact arithmetic, one rounding at output.

The kernel is a few hundred lines and changes only by a new `kernel_version`. Keeping every kernel version forever is cheap; keeping every engine version is not. That split is the point.

---

## 4. Build pipeline

```
 submit ──► commit 'snapshot' + input lock on scope + snapshot row (building)
              │  wait for the sealer: as_of_tx ≤ sealed_tx (seconds)
              ▼
         ┌──────────────── job snapshot_build ────────────────────────────────────────┐
         │ 1. engine run A at (as_of_tx, rule_set, scope) ──► level 0 rows            │
         │ 2. engine run B, different partition order and thread count ──► rows      │
         │    canonical sort + hash per (entity, period) ──► base_root A == B ?       │
         │    no  ► determinism = failed, status = failed (nothing can be approved)  │
         │ 3. kernel ──► statement layer, surfaces, aggregate_digest                 │
         │    close packs: reference implementation re-derives the statement layer   │
         │ 4. write chunks (skip hashes already stored), insert parts, set roots     │
         │ 5. manifest.json (pins, roots, control totals) ──► manifest_hash          │
         └─────────────────────────────────────────────────────────────────────────────┘
              ▼
         status = built ──► approver reviews the candidate ──► publication insert ──► approved
                                                               (commit payload = manifest_hash,
                                                                so the hash chain covers it)
```

Mermaid version for the docs:

```mermaid
flowchart TD
  S[Submit] --> L[Commit 'snapshot' + input lock + snapshot row: building]
  L --> W{as_of_tx sealed?}
  W -- wait --> W
  W -- yes --> A[Engine run A] & B[Engine run B: other order]
  A --> H{base_root A = B?}
  B --> H
  H -- no --> F[failed: determinism]
  H -- yes --> K[Kernel: statement, surfaces, aggregate digest]
  K --> C[Write content-addressed chunks + parts + roots]
  C --> M[manifest.json + manifest_hash]
  M --> BU[built: candidate]
  BU --> AP[Publication insert by approver] --> OK[approved: version of record]
  BU --> RJ[rejected / discarded]
```

---

## 5. Lifecycle

```
               submit: build + input lock                approve: publication vN
   WORKING ─────────────────────────────► CANDIDATE ─────────────────────────► APPROVED vN ──lock──► LOCKED
      ▲   ◄──── reject / build failed ────────┘  (unlock)                          │                  │
      │                                                                            │ reopen           │ bridge claims
      └──── working line moves on; vN stays the version of record ◄────────────────┘                  ▼
            resubmit ──► CANDIDATE vN+1 ──► approve ──► vN+1 of record, vN SUPERSEDED     RESTATEMENT (close only):
                                                         (still readable "as approved")   new pack restates vN with a reason;
                                                                                          vN stays "as originally reported"
```

```mermaid
stateDiagram-v2
  [*] --> Working
  Working --> Candidate: submit (build + input lock)
  Candidate --> Working: reject / build failed (unlock)
  Candidate --> Approved: publication vN (approver ≠ preparer, never AI)
  Approved --> Locked: data_lock 'all' (close)
  Approved --> Working: reopen (vN stays of record)
  Working --> Candidate: resubmit
  Candidate --> Approved: publication vN+1 supersedes vN
  Locked --> Candidate: restatement (bridge claims; close packs only)
```

Rules, each enforced in the schema where marked (tested):
1. **Submit** places an input lock on the scope (`data_lock.held_for_snapshot_id`), so the numbers under review can't drift. Builds need `as_of_tx ≤ sealed_tx` (tested).
2. **A candidate is the exact thing approved.** The approver reads `snapshot:<id>`; nothing is recomputed between review and approval. If anything in scope moved after `as_of_tx` (a restated actual month it inherits, say), the approval screen says how many parts differ, and the approver can still approve what they saw.
3. **Only a publication approves a snapshot** (tested). The publication must carry the snapshot's own pins (tested). Separation of duties and the AI-cannot-approve rule are inherited from v2.
4. **Versions chain.** The first is version 1; each later one must name the version it supersedes and be its number + 1; a version is superseded once (all tested). `v_publication_effective` gives each version's effective tx range; `publication_at(kind, scenario, period, tx)` answers "which version was of record then" (tested: v1 at its approval tx, v2 after).
5. **Reopen** only closes the input lock. Readers of "approved" keep seeing vN until vN+1 is approved.
6. **Restatement** is for close packs only (tested: refused on a plan version). Prior-period changes are bridge claims (existing kind); the new pack names the pack it restates and why.
7. **Status moves one way**: building → built or failed; built → approved, rejected or discarded (tested). Roots and hashes are set once (tested). Parts can be added only while building (tested).
8. **Planning-unit approvals** stay workflow (work items with input locks), not snapshots. Because chunks are per entity, a unit approval can pre-build its entity's chunks; at version approval they are reused by hash. Still one snapshot of record per version.
9. **Audit freeze**: purpose `audit_freeze` freezes a working line (or a what-if) at a tx for an auditor's request, without a publication.

---

## 6. Read routing

```
 request: model · scenario · version selector · scope · grain
      │
      ▼
 resolve selector ────────────────────────────────────────────────────────────────┐
   working            → LIVE                                                       │
   working@tx:T       → RECONSTRUCTED (live engine today, flagged, not of record)  │
   whatif:<ws>        → LIVE, workspace                                            │
   approved           → latest publication → SNAPSHOT                              │
   approved@<time>    → tx at that time → publication_at → SNAPSHOT                │
   v3 / label         → that publication → SNAPSHOT                                │
   snapshot:<id>      → SNAPSHOT (candidate review)                                │
      │                                                                            │
      ├── SNAPSHOT ─► entity scope prunes parts (chunks are per entity)            │
      │               leaf cells          → base chunks                            │
      │               statement cells     → statement chunk                        │
      │               a declared surface  → surface chunk                         │
      │               anything else       → kernel over base (DuckDB on Parquet)   │
      │               member security     → applied in the reader                  │
      │                                                                            │
      └── LIVE ─────► claims_at(tx) + engine + calc_cache (unchanged)              │
                      closed months: read from the close pack of record            │
                      (scenario_setting.inherit_basis = 'snapshot')                │
      ▼                                                                            │
 response + basis stamp: {basis, snapshot_id, version, as_of_tx, rule_set_hash, roots}
```

Every response carries a basis stamp, and the UI shows it ("Approved v3 · frozen 2 Apr 2027" or "Working · live"). Every snapshot read writes `access_log`.

**Security note.** Parquet files are outside Postgres row-level security. The snapshot reader is the only path to them (no direct bucket access for users or the app role), and it applies the same `ul_cache.security_allow` lists: entity scope by pruning whole chunks, finer member security in the reader, like the engine does for live reads.

---

## 7. Proving a snapshot

### 7.1 Canonical encoding (encoding_version 1)
- Each base row is a fixed-width big-endian record in key order: view_unit, period, entity, account, flow, origin, counterparty, d1..d6, unit, source, rule_ref, then the amount as a signed 128-bit integer scaled by 10^12.
- Rows are sorted by that key inside a chunk. A chunk is one (entity, period) for the base layer.
- `chunk_hash = sha256(encoding_version ‖ rows)`. It is over the logical rows, not the Parquet bytes, so a Parquet library upgrade does not change it. `file_sha256` separately covers the stored bytes.
- Each layer root is a binary sha256 Merkle tree over its parts in `part_no` order. The manifest holds all pins and roots; `manifest_hash = sha256(canonical manifest JSON)`.
- The publication's commit has `payload_hash = manifest_hash`, so the snapshot is anchored in the tamper-evident commit chain. Approved chunks sit under object-lock retention, so not even an admin can rewrite them before `retain_until`. That also answers v2's Q8 (a superuser rewriting rows and chain) for approved numbers.

### 7.2 Three levels of proof

| Level | What it proves | Cost | When |
|---|---|---|---|
| 1. Integrity | stored chunks are the approved rows | re-hash: 0.9 s per 10M rows in the prototype | daily job; before any export |
| 2. Kernel replay | the statement layer, surfaces and aggregate digest follow from level 0 under the pinned kernel | about 0.5 s per layer at 10M rows | at build; on any kernel release; on demand for auditors |
| 3. Engine replay | level 0 follows from the claims, rules and structure at `as_of_tx` | one engine run | at build, twice (determinism gate); on every engine release, against golden snapshots |

**When an engine replay differs**, the snapshot is not wrong: it is what was approved. The Merkle tree finds the differing parts in a few comparisons, and the release is blocked unless the change is a documented, intended behaviour change. Old snapshots are never rebuilt in place.

---

## 8. Point-in-time export

An export is a projection of a snapshot: `definition (scope, grain, outbound mapping, format, target, trigger)` applied to `snapshot`. Basis `reconstructed` is allowed for working data, and is flagged as not of record in the file and the manifest.

**Pipeline:** verify integrity (level 1) → select parts by scope → kernel to the export grain → outbound mapping (codes, for example LOE_Labor → GL 6105) → rounding at the target unit's scale, half-even → write file + manifest.

**Formats:** Parquet (warehouses), CSV (ERP budget tables), JSON lines (API). Rows carry codes, not ids: scenario, version label, period label, entity, account, custom dims, currency, amount as an exact decimal string.

**Manifest (sidecar, also in `export_run.manifest`):**
```json
{
  "export": "FCST_to_Snowflake", "definition_version": 4, "run_id": "…",
  "basis": "snapshot", "snapshot_id": "…", "publication": "FC FY27 M03", "version_no": 3,
  "as_of_tx": 10452, "chain_hash_at_as_of": "…", "rule_set_hash": "9f2c…",
  "engine": "1.8.2", "kernel": "k1", "mapping_hash": "…",
  "rows": 184220, "control_totals": {"Revenue USD": "5675000000.00", "Net income USD": "569000000.00"},
  "content_hash": "…", "file_sha256": "3be1…", "writer": "arrow 26.0 zstd-3",
  "mode": "full", "delta_base_run_id": null
}
```

**Delta exports** between two snapshots compare part hashes first, so only the parts that changed are read; the cell diff includes cells that went to zero. For close restatements that is a handful of parts. For a rolling forecast most parts change, so delta saves the receiver's work, not ours.

**Reproducibility:** a rebuild must have the same `content_hash` (tested); the same `file_hash` is required only when the writer is the same (tested both ways). The run id stays the idempotency key the target sees, and asking for the same export twice returns the existing run (unique index, kept).

**API (all reads write `access_log`):**

| Call | Does |
|---|---|
| `GET /v1/models/{m}/scenarios/{s}/versions` | publications with version numbers and effective ranges |
| `GET /v1/snapshots/{id}` | manifest |
| `POST /v1/snapshots/{id}/query` `{scope, grain, format}` | streams cells (Arrow, Parquet, CSV, JSON); basis stamp in headers |
| `GET /v1/cells?scenario=FC&version=approved@2027-03-31T17:00Z&…` | resolves the selector, then as above |
| `GET /v1/snapshots/{a}/diff/{b}?grain=` | changed cells between two versions |
| `POST /v1/exports` `{definition, snapshot \| publication \| selector}` | creates or returns the export run (idempotent) |
| `GET /v1/exports/{run}/file`, `/manifest` | the built file and manifest (pull mode) |
| `POST /v1/snapshots/{id}/verify` `{level}` | integrity, kernel or replay check as a job |

---

## 9. Storage and speed at Meridian scale (prototype)

Synthetic data shaped like a Meridian 24-month forecast snapshot: 17 entities (9 non-USD, so they also carry a group-currency view), 276 accounts, 12 products, 120 assets, 60 cost centres, 24 months, at full leaf grain. 10.2M base rows. Amounts are random cents up to ±$5M, which is close to the worst case for compression. 4 vCPU shared cloud container, so timings are indicative. Scripts are in `docs/snapshot-prototype/`.

| Measure | Result |
|---|---|
| Base rows | 10.2M (6.2M local + 4.0M translated view) |
| Parquet size, zstd, 34 chunks | 63 MB (6.2 bytes per row) |
| Translated amounts as exact decimal(38,12) | 10.1 bytes per row instead of 5.5, so about **90 MB per forecast snapshot** in total |
| Canonical hash of all rows | 0.9 s |
| Build (sort, hash, write, Merkle root), excluding the engine | 8.2 s total |
| Statement layer (all entity nodes × account nodes × months) from Parquet | 180k cells in 0.43 s |
| Off-surface slice (basin × product group × quarter, one account section) by the kernel | 0.13 s |
| One leaf slice (entity, month, account, all custom dims) | 8 ms |
| Every aggregate level, month grain, one year, local view | 66.9M cells = **21× leaf rows** (undercounted: no top entity level, quarters or years) |

**Per tenant per year (estimate):**

| | Snapshots | New data each | Year |
|---|---|---|---|
| Close packs | 12 | about 1 month of actuals, ~2M rows, ~15–20 MB (earlier months reused by hash) | ~0.2 GB |
| Forecast approvals | 12 | ~10M rows, ~90 MB (actual months reused from close packs) | ~1.1 GB |
| Budget and long-range plan | 2–4 | ~50–150 MB | ~0.3 GB |
| **Total** | | | **about 1.5–2 GB a year** |

At roughly $0.02–0.03 per GB-month for standard object storage (a list-price order of magnitude; I didn't check today's prices), ten years of Meridian snapshots cost well under a dollar a month. Even a tenfold error doesn't matter. By my estimate, the same rows as Postgres tuples would be about 15–20 GB a year plus index and backup, and storing every aggregate level would be about 20–30 GB a year, with minutes per build.

---

## 10. Schema changes against v2-draft

Full DDL: `docs/schema/snapshot-delta.sql`. It loads on Postgres 16.15 on top of `v2-draft.sql`, and the smoke test (`snapshot-smoke.sql`) gets 17 refusals, each for the right reason, and 0 unexpected errors.

**New tables (45 → 48):**

| Table | Key | Holds | Rules |
|---|---|---|---|
| `snapshot` | (tenant_id, snapshot_id) | pins, scope, roots, control totals, manifest hash, status, determinism | starts `building`; pins checked against an active rule set and sealed history; no workspace for approvals; roots set once; one-way status; `approved` only via a publication; `built` needs determinism passed and all roots |
| `snapshot_chunk` | (tenant_id, chunk_hash) | one immutable Parquet file: layer, rows, bytes, file hash, uri, retain_until | never changes except retain_until moving later; deleted only by the retention job |
| `snapshot_part` | (tenant_id, snapshot_id, layer, part_no) | which chunk holds which (entity, period) or surface; part_no is the Merkle order | append-only; only while building; chunk layer must match |

**Changed tables:**

| Table | Change |
|---|---|
| `publication` | + `snapshot_id` (not null, unique), `version_no`, `supersedes_publication_id`, `restates_publication_id`, `restatement_reason`; check rewritten to require a built snapshot with identical pins and a correct version chain; after insert it marks the snapshot approved |
| `export_run` | + `snapshot_id`, `basis` (`snapshot`/`reconstructed`), `content_hash`, `writer`; pins must equal the snapshot's; rebuild compares content, and bytes only for the same writer; unique-once index includes the snapshot |
| `data_lock` | + `held_for_snapshot_id` (the lock a submission places) |
| `scenario_setting` | + `inherit_basis` (`snapshot` default, or `live`) |
| `work_item` | + `anchor_snapshot_id` (comments and variance explanations on approved numbers) |
| `commit_log.kind` | + `snapshot` |
| `job_run.kind` | + `snapshot_build`, `snapshot_verify`, `snapshot_replay` |

**New view and function:** `v_publication_effective` (each version's effective tx range and what superseded it) and `publication_at(kind, scenario, period, tx)`.

**Unchanged:** `claim` (no system claim kinds, per 2.2 B), `calc_cache` (live reads only), `period_promotion` (still points at the publication).

**Partitioning and layout:** `snapshot_part` is small (about 400 rows per forecast snapshot) and needs no partitioning. In object storage: `{tenant}/chunks/{hash[0:2]}/{hash}.parquet` (content-addressed, shared across snapshots) and `{tenant}/snapshots/{snapshot_id}/manifest.json`. Inside a chunk, row groups are sorted by (view, period, account) so min/max statistics prune reads. A local SSD cache on the reader holds hot chunks.

**Retention:** `retain_until` per chunk = the latest retention of any snapshot that uses it (approved: the tenant's policy, for example 10 years; rejected or discarded candidates: 90 days). Approved chunks get object-lock retention in compliance mode. A retention job deletes a chunk only when no part references it and its date has passed.

---

## 11. Open questions

| # | Question | My lean |
|---|---|---|
| S1 | Consolidation entries: A or B? | **Decided 2026-12-18: B** (section 2.2) |
| S2 | Which reports and exports are surfaces (stored as shown) rather than replayed? | Close pack book, board pack, and every export definition by default; others on request |
| S3 | Should a working forecast read closed months from the close pack of record (`inherit_basis = snapshot`)? | Yes, default; `live` for a scenario that wants shadow actuals |
| S4 | Outbound mapping: pinned to the snapshot's `as_of_tx`, or to the export run's own tx? | The run's tx, with `mapping_hash` in the manifest, so a mapping fix after approval applies to new exports only |
| S5 | Retention period for approved snapshots | The longer of the tenant's policy and statutory needs (often 7–10 years); a setting, not code |
| S6 | Per-unit snapshots for planning-unit approvals | No; pre-build that entity's chunks at unit approval and reuse them by hash |
| S7 | Rounding: once at output (exact level 0), or by entity before rollup if a customer insists | Once at output by default; per-entity rounding as a rule with a plug account |

---

## 12. What I could not verify, and the rating

**Verified:**
- The schema delta loads on Postgres 16.15 over v2-draft (45 → 48 tables) and the smoke test refuses 17 bad paths for the right reason with no unexpected errors. I couldn't read your main channel's copy of `v2-draft.sql` from this channel, so I rebuilt it from the session that wrote it, including its later fixes. It loads clean with 45 tables, so I believe it matches, but I didn't compare the two files.
- Storage size, hash cost, build cost, statement-layer and ad hoc read times, and the aggregate explosion ratio, on synthetic data (section 9).

**Not verified:**
- **Engine determinism.** The engine doesn't exist yet. The double-run gate is designed, not run.
- **Real Meridian leaf counts.** The prototype's 10.2M rows are a synthetic estimate from the benchmark's 20M forecast claims at about 3 lines per cell, plus rule outputs and translated views.
- **Consolidation entries for the non-linear cases** (unrealised intercompany profit, ownership changes, equity method) as base-layer rows. The benchmark's three gaps still stand.
- **Elimination members** generated per consolidation parent: designed, not built.
- **Reader-side security** for Parquet (outside Postgres row-level security): designed, not built.
- **Object-lock behaviour and storage prices**: not checked today.
- **Exact amounts:** decimal(38,12) storage size was measured, but exact half-even rounding at output was not re-run against the benchmark's reference.

**Ratings:**
- "Store at approval" as a decision: **9/10**.
- This design: **7.5/10**. Prototyped and schema-tested; it loses points for the unbuilt engine and its determinism, the untested non-linear consolidation entries, and security outside Postgres for snapshot files.
- Option B for consolidation entries: **8/10**; option A: **5/10**.
- Storing every aggregate level: **3/10**.
