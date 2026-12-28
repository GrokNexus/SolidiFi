# Catalogue image speed gate (decision 200, metadata catalogue step C2)

`bench.py` builds the default pack on a fresh tenant, adds synthetic cost centres and 200 active definitions, and
measures the catalogue image: `ul.catalogue_compile`, the stored size, a cold load (a new connection: one query and the
`Image` object of `engine/ulp/catalogue.py`) and a warm load (the in-process cache, after one query for the newest
metadata commit). Synthetic data only.

```
PGDATABASE=benchcat python3 benchmarks/catalogue/bench.py     # a fresh database with the schema
```

Run 2026-12-28, PostgreSQL 16, the task's cloud workspace (one run each, no repeats):

| Members | Compile | Image | Cold load | Warm load |
|---|---|---|---|---|
| 100,000 | 0.28 s | 4.6 MB | 185 ms | 23 ms |
| 1,000,000 | 3.3 s | 46.9 MB | 2,115 ms | 63 ms |

Gate: compile at most 2 s at 100k members and 200 rules (pass); warm load at most 50 ms (pass at 100k); cold load at
most 500 ms (pass at 100k); at most 50 MB at 1M members (pass, 46.9 MB). At 1M members the cold load (2.1 s) and the
warm load (63 ms, its one query for the newest metadata commit) miss the load targets: that is the case decision 200
names, a very large flat dimension that stays out of the image and is read by page (dimensions D15), not built yet.
The image holds no rules' compiled graphs yet (only each definition's version and body hash), so "200 rules" is
measured as 200 definitions.
