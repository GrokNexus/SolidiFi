# engine

The Universal Ledger engine in Python. Postgres is the record; this code reads it and calculates on read.

```
engine/
  ulp/                 platform code: never names a company, dimension or link type
    engine.py          reads claims, links, ownership, rates and frozen records; drafts records; cash flow
    consolidation.py   THE consolidation operator, the only one (decision 19)
    rules.py           rule language and compiler, the five models and their contracts, cell trace, goal seek
    ai.py              narratives, Essbase builder and reconciliation, ERP and HR onboarding, proposals
    pack.py, db.py     loader, staging, promotion; connections (one tenant per session)
  packs/               the universal default and four industry packs (extension only)
  tests/               t01 to t19 plus fixtures; run_all.py runs each on its own fresh database
  results/             written by the tests (not committed)
```

Run (from the repo root): `make db-local` (or `make db-up`), then `make test`. One test: `make test T=t07`.

What each test proves, and what is not proven yet, is in docs/design/platform-v3.md sections 3, 12 and 17.

Until scripts/import-v3.sh has been run, only tests/run_all.py is here.
