# Decision 150's speed test: how to store qualifiers

Run 2026-12-26 for decision 150 (Pentatope's "Go with all four", 19:29 UTC): the grain dictionary only if it passes a
speed test at about 47M facts; if the grid read or the close-month read is more than 1.5 times slower than today,
fall back to the sorted list.

## What was run

PostgreSQL 16.16, 4 cores, 15 GB memory, `shared_buffers` 4 GB, `work_mem` 256 MB, 4 parallel workers, JIT off, in
a throwaway database (never the ledger schema). The same 47,040,000 synthetic facts in three shapes:

| Shape | The fact holds | Size (two partitions) |
|---|---|---|
| a, today | entity, flow, origin, counterparty, book and slots d1 to d10 as columns | 4.58 GB |
| b, grain dictionary | entity and one `grain_id`; `ul_grain` holds each distinct combination as sorted member ids (1,328,688 grains, 4 qualifiers each) | 3.75 GB + 233 MB dictionary + 374 MB grain-to-member table |
| c, sorted list | entity and a sorted `int[]` of every other qualifier | 5.21 GB |

Facts: 60 entities, 250 accounts, 24 months, actual and forecast, cost centre on every fact, product on revenue and
cost of sales, project on capex, position on pay, counterparty on intercompany accounts, three flows on balance sheet
accounts. The same index on each shape (period and entity inside each scenario partition). Every read is wrapped in a
checksum (rows, total, weighted total); the three shapes returned the same answer on every read.

Files: `gen.sql` (data), `queries.sql` (first run), `queries2.sql` (better grain and list reads), `queries3.sql`
(today's shape with 20 more slots), `queries4.sql` (today against grain, interleaved), `results*.txt`.

## Results (median of 3 to 5 runs, milliseconds)

| Read | a, today | b, grain | c, sorted list | b against a | c against a |
|---|---|---|---|---|---|
| Q1 grid page: forecast, 10 entities, 12 months, accounts by cost centre | 887 | 1,708 | 1,049 (first run) | **1.9x** | 1.45x (first run) |
| Q2 close-month trial balance: actual, one month, entity by account by flow by counterparty | 269 | 1,560 | 19,185 (best form) | **5.8x** | **71x** |
| Q3 two-basis variance: a year, entity by account, no qualifier | 1,592 | 1,397 | 1,426 | 0.88x | 0.90x |
| Q4 one product's revenue, every month | 480 | 692 | 1,010 (first run) | 1.4x | 2.1x |
| Q5 full-grain trial balance totals, 12 months | 11,776 | 10,247 | 14,160 | 0.87x | 1.20x |

Q1, Q2 and Q4 for a and b come from the interleaved fourth run (a, b, a, b), because the third run showed the
machine drifting 1.2 to 1.5 times slower over an hour on an unchanged table. Q3 and Q5 come from the first run, where
the three shapes of each read ran back to back.

The first run's grain reads were naive (they unnested all 1.3M grains on every read and filtered with an array of
ids): Q2 took 2,066 ms and Q4 33,980 ms. The second run gave the grain a grain-to-member table, written once when a
grain is first made, and a semi-join for filters. That is the reading in the table above.

Growing today's slots: adding 20 nullable slots (d11 to d30) to the 47M-fact table took 2.9 ms, rewrote no row, and
left the size at 2,288 MB per partition. The grid page and close-month reads on the wider table were within the drift
measured on an unchanged table.

## What it means

- **The grain dictionary fails the gate**: 1.9 times slower on the grid page and 5.8 times on the close month. The
  reason is structural: a read that needs two qualifiers must still resolve every fact's grain, because one grain id
  carries all of them; today's columns let the database read just the two it needs.
- **The sorted list fails worse**: 71 times slower on the close month.
- It wins where no qualifier is read (two-basis variance, full-grain totals) and on size, by about 12% to 18%.
- **Growing the slots on demand keeps today's speed** and has no fixed cap. Not measured: DuckDB (the consolidated
  read path of decision 85) was not installed here, and a columnar engine joins a small dictionary far more cheaply
  than PostgreSQL does, so the grain's cost there is unknown.

Chosen 2026-12-26 20:06 (Pentatope's "Add slots on demand"): decision 150 in platform-v3.
