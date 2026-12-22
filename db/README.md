# db

PostgreSQL 16 is the record. The schema is kept as six parts, loaded in a fixed order:

```
parts/v2-draft.sql             the ledger: claims, members, periods, rates, commit log, row security   (reference, unchanged)
parts/snapshot-delta.sql       approval snapshots                                                     (reference, unchanged)
parts/10-link-model-delta.sql  one typed link table, 10 semantics, change sets, sensitivity, slots d1 to d10
parts/20-engine.sql            structure at a date, path maps, checks, impact, access from links, plan input rules
parts/25-v3.sql                records, TB totals, AI guards, staging, promotion, certification, the ledger.* API
parts/30-roles.sql             role grants; ledger_owner reads and appends only
        │
        ▼  sh db/build_schema.sh
build/schema-v3.sql            one file, loads clean into an empty database (generated, not committed)
```

- `sh db/build_schema.sh` builds it; `sh db/setup_db.sh <name>` makes a fresh database from it.
- Edit a part, never the built file. Each part's own comments say what it owns.
- `tools/gen_schema_md.py` writes a readable copy (contents, tables and functions per part).

Until `scripts/import-v3.sh` has run, only `v2-draft.sql` is here and the build stops with a clear message.

Why parts and not migrations yet: the design still changes daily and every test builds a fresh database, so a single
assembled file is the simplest truth. That changes at the first pilot: see `migrations/README.md`.
