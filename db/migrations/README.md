# migrations

Empty on purpose.

Today every database is built fresh from `db/build/schema-v3.sql`, which is right while the design changes daily and
no one's data lives in it.

From the moment the first pilot customer's data is loaded (ROADMAP M5), the schema can no longer be rebuilt over
their data. Then:

1. The schema built at that moment is frozen as `0001_baseline.sql`.
2. Every later change is a new forward-only file, `NNNN_<what>.sql`, applied in order and recorded in a table.
3. `db/parts/` stays the readable source: each change edits the part AND adds the migration, and CI checks that a
   fresh build equals baseline plus every migration.

The tool (plain SQL files with a small runner, or sqitch, or similar) is decided then, in an ADR.
