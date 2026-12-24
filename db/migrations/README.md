# migrations

Decision 115. The schema's source stays `db/parts/`; this folder records how a database built at the baseline gets to
what `db/parts/` builds today, so a database with someone's data in it can be upgraded instead of rebuilt.

- `0001_baseline.sql` names the baseline commit. The baseline schema is not copied: `scripts/check_migrations.sh`
  builds it from that commit's own `db/parts/`.
- Every change to `db/parts/` adds the next forward-only file `NNNN_<what>.sql` in the same change. Files run in order
  with `psql -v ON_ERROR_STOP=1`.
- `python3 db/tools/migration_draft.py OLD_DB NEW_DB` drafts one from two databases: functions (with owners and
  grants), triggers and indexes exactly; table, column and policy changes it lists as "write by hand". Read every draft.
- CI (`make check-migrations`) builds baseline + migrations and a fresh build, dumps both schema-only and fails on any
  difference. Role and database settings (`alter role/database ... set`) are outside that dump and are not compared.

Not done yet: a table of applied migrations inside the database and a runner that reads it, and an upgrade test that
loads seeded data at the baseline, migrates and reruns a subset of the tests. Both are needed before the first
customer's data (ROADMAP M5); the runner choice (plain psql or a tool) goes in an ADR then.
