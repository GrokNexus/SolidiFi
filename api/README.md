# api: the gateway

Not built yet. Milestone M1 builds it (ROADMAP.md).

What it is: the only door from the screens into the record. It calls `ledger.*` functions and nothing else
(platform-v3.md section 19.0). It never reads or writes `ul.*` tables and never computes a number of record.

```
 browser grid ──HTTPS/JSON──► gateway ──► ledger.assume(signed identity)   decision 86
                               │          ledger.pivot / grid / valid_members / explain_cell
                               │          ledger.submit_form(request_id, ...)  (idempotent: same id, same commit)
                               │          LISTEN ul_commit / ledger.changes   decision 89
                               ▼
                         one Postgres pool; identity carried per request, not per connection
```

First endpoints (M1): read a grid page, list valid members for a cell, submit changes, explain a cell, and a change
feed. Python, in the same process family as the engine so the DuckDB consolidated read can be called directly.
The framework is chosen at the start of M1 and recorded as an ADR.
