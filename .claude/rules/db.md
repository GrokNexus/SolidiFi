---
paths:
  - "db/**"
---
# Schema rules (load when touching db/)

- The schema is six parts in `db/parts/`, loaded in the order fixed in `db/build_schema.sh`. Edit the part that owns
  the object; never the built `db/build/schema-v3.sql`.
- `v2-draft.sql` and `snapshot-delta.sql` are reference parts carried unchanged. Change them only with a decision in
  platform-v3.md that says so.
- Every schema change names its decision in platform-v3.md section 3 and has a test in `engine/tests/`.
- No migrations yet: every database is built fresh (db/migrations/README.md). From the first pilot's data, changes are
  forward-only migrations as well as part edits.
- Claims and frozen records are append only; nothing updates or deletes them. Derived values are not stored.
- Amounts are integers at `unit.scale`; never `numeric` money in floats, never `coalesce(x, 0)` on an amount.
- Row security and sensitivity apply to every new table that holds claims or totals of claims.
- Logins other than the platform service reach only the `ledger` schema. A new screen capability is a `ledger.*`
  function, not a grant on `ul.*`.
- No destructive change (drop, truncate, column removal) without the owner's yes.
