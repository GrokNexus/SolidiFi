# History: what is not in this repo, on purpose

The repo holds one design: the live v3 files. Everything below is superseded or is evidence for a decision already
taken. It stays where it is (nothing was deleted) and is not copied here, so there is never a second copy of the
design to drift.

## How the v3 code got here

The live v3 files sat in the `universal-ledger-vnext` channel's project folder (`universal-ledger-vnext/link-model/`,
`ui/`, `tracker/`, some of `docs/`). `scripts/import-v3.sh` copies them into this layout, checks that the built schema
equals the last tested `schema-v3.sql` below its header, and replaces the tests' fixed import path with `UL_ROOT`.
Two files were rewritten rather than copied, because they only held paths: `tests/run_all.py` (now
`engine/tests/run_all.py`) and `tests/setup_db.sh` plus `build_schema_v3.sh` (now `db/setup_db.sh` and
`db/build_schema.sh`). `db/parts/v2-draft.sql` came from the main chat's folder, the same file v3 loads unchanged.

Once the import is merged and `make test` passes here, the old folders should be treated as retired: read-only
history, no further edits there.

## Left out

| What | Where it is | Why it is not here |
|---|---|---|
| architecture-v1.md, -v2.md, -v3-competitive.md | main chat folder, universal-ledger-vnext/ | superseded by platform-v3.md |
| panel/ (data model, AI-native, finance, platform, three red-team rounds) | main chat folder | inputs to earlier versions; their outcomes are in platform-v3.md |
| docs/index.html, functional-spec.html and docs/src/ (index_v03 to v11, edits_v04 to v12, fs_v01, fs_v02, found1 to 4, reply_v12.md) | main chat folder | earlier reference pages and the scripts that edited them; superseded |
| docs/schema/v1.sql, v1_partitions.sql, consol, lineage, load, neg, reads .sql, q1.pgb, v2-draft-tests/ | main chat folder | v1 schema and v2 smoke tests; v2-draft.sql itself is here as db/parts/v2-draft.sql |
| docs/golden/ | main chat folder | earlier golden checks, replaced by t01 to t19 |
| prototype/ (regions) | main chat folder | early prototype |
| benchmark/ (linear consolidation on read) | main chat folder | evidence for consolidation on read; its engine is not the platform's (decision 19) |
| review/schema-83-input.md | main chat folder | input to the independent review, which is here |
| benchmark-gaps, -gaps-2, -gaps-3 | universal-ledger-vnext channel folder | evidence; t06 runs round 3 on the one operator via tests/regression_ref |
| docs/snapshot-prototype/, docs/schema/snapshot-smoke.sql | universal-ledger-vnext channel folder | prototype and smoke test for the snapshot design; snapshot-delta.sql is here as a part |
| link-model/schema-v3.md, schema-v3.sql | universal-ledger-vnext channel folder | generated; rebuilt by db/build_schema.sh and db/tools/gen_schema_md.py |
| universal-ledger/repo (platform/ with migrations 001 to 037, studio/ with a Rust and TypeScript grid playground) | main chat folder | an earlier generation of the platform; v3 replaced its data model. Its studio grid is worth a look when M1 starts (see ROADMAP M1.1), but it is not brought in as a second grid |
| PHYSIKA, NumeriQ | elsewhere | separate products |
