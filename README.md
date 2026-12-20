# SolidiFi

The home of the Universal Ledger platform: one ledger for close, consolidation and planning, where PostgreSQL holds
the record and every other number is calculated when it is read.

**Status, honestly:** there is no product yet. The schema, the engine and 19 test suites exist and pass on synthetic
data. The screens are drawn on a design canvas, and the grid on it runs on mock data. Nothing connects a screen to the
engine yet. The first job is one working grid; see [ROADMAP.md](ROADMAP.md).

## The idea in one picture

```
 SOURCES     ERP trial balance, HR roster, FX rates, Essbase export, people typing into grids
                    │
                    ▼
 STAGING     received → parsed → mapped → control totals → posted (lines with no home are held)
                    │
                    ▼
 ┌──────────── POSTGRES 16: THE RECORD (db/) ────────────────┐
 │ members (dated)   links: one table,     claims: append only│
 │                   10 semantics          TB totals          │
 │ definitions: rules, contracts, checks   frozen records     │
 │ pinned per version                      approval snapshots │
 └──────────────────────────┬────────────────────────────────┘
                            │ everything below reads, stores nothing
                            ▼
 ENGINE ON READ (engine/)  aggregation · consolidation (DuckDB in-process) ·
                           allocation · plan rules and contracts · checks
                            │
                            ▼
 GATEWAY (api/, to build)  ledger.* only, signed identity per person
                            │
                            ▼
 SCREENS (web/)            grids and forms (write back), explain, close, publish
```

The full design, its 91 decisions, the test behind each one and what is still open:
`docs/design/platform-v3.md` (it arrives with the v3 import, ROADMAP M0.2).

## Repo layout

```
db/            PostgreSQL schema, in parts; build_schema.sh assembles db/build/schema-v3.sql
  parts/       the six parts, in load order (edit these, never the built file)
  migrations/  empty until the first pilot freezes the schema (see its README)
  tools/       schema helpers (readable schema-v3.md generator)
engine/        Python engine: ulp/ (platform code), packs/ (default and industry packs), tests/ (t01 to t19)
api/           the gateway the screens will call (milestone M1); ledger.* only
web/           screens
  canvas/      the design canvas: generator, grid component, grid definitions, drawn screens (mock data)
benchmarks/    how the scale runs are invoked and where their evidence lives
tools/         tracker page builder
scripts/       import-v3.sh (one-off move of the v3 code), check-repo.sh (repo rules CI enforces)
docs/
  design/      platform-v3.md (the one design and decision log), conversation log, reference documents
  adr/         engineering decisions (repo, CI, tooling); product decisions stay in platform-v3.md section 3
  reviews/     independent, UX, accountant-pack and hosting reviews
  research/    competitor research
  history.md   what was left out of this repo on purpose, and where it is
ROADMAP.md     the development plan, starting from the working grid
CLAUDE.md      how a coding agent works here (loaded every session; kept short)
.claude/       rules that load by folder, agents, skills (review, handoff, vertical slice, ...), hooks (off until
               you approve them in Claude Code; ADR 0006)
.context/      handoffs, thread registry, session index; transcripts stay on your computer, never committed
```

Why this shape: the three layers of the design (record, engine, screens) each get one top-level folder, with the
gateway between engine and screens as its own folder because it is the only door into the record. Tests sit with the
engine they prove. Docs keep one design file, so there is never a second copy to drift.

## Run it on one machine

Needs PostgreSQL 16 (with `btree_gist`, part of the standard contrib) and Python 3.11 or later.

```
make deps          # psycopg and duckdb
make db-local      # local PostgreSQL 16 on /tmp:5544, no Docker   (or: make db-up, then export PGHOST=localhost)
make db            # build the schema and load it into database "lm"
make test          # t01 to t19, each on its own fresh database; judged by exit code AND result files
make test T=t07    # one test
make help          # everything else
```

The scale runs (t05, t08 S/M/L, t17 scale) take up to an hour each: `make scale`, or the `scale` workflow by hand.

## Rules this repo keeps

- **One design, updated in place.** No second version of a file, schema part, engine or document. CI refuses a new
  numbered copy (`scripts/check-repo.sh`).
- **Calculated on read.** Only claims, links, definitions, frozen records and approved snapshots are stored.
- **Missing is not zero.** Null stays null from the database to the screen.
- **Text diagrams only.** No images in docs.
- **The preparer never approves; agents only propose.**

See [CONTRIBUTING.md](CONTRIBUTING.md) for how to work here.
