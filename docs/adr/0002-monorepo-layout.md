# 0002. One repo, laid out by the design's layers

- Status: Proposed (in the PR that creates the layout)
- Date: 2026-12-20
- Rests on platform decisions: 19 (one consolidation engine), 53 and 86 (narrow ledger API, signed identity), section 19.0 (screens call ledger.* only)

## Context

The v3 design was built in one working folder (`link-model/`) next to many superseded drafts, with tests importing
from a fixed path on one machine. A product needs one home where code, schema, tests and design move together.

## Decision

One repository with a folder per layer: `db/` (record), `engine/` (calculation on read), `api/` (the only door to the
record), `web/` (screens), plus `docs/`, `benchmarks/`, `tools/`, `scripts/`. The v3 Python keeps its top-level
packages (`ulp`, `packs`, `tests`) under `engine/` so every test runs unchanged; the fixed import path becomes the
`UL_ROOT` variable. The schema stays as six parts assembled by `db/build_schema.sh` until the first pilot (then
migrations, see db/migrations/README.md).

## Consequences

- One PR can change a schema part, the engine and the test that proves it together.
- Moving `ulp`/`packs` under a single installable package with a `src/` layout and pytest is deferred (ROADMAP M0.4)
  so the move into the repo changes no behaviour.
- The old working folders are retired once the import is verified; see docs/history.md.
