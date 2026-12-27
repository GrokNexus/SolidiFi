# Thread registry

One row per thread. State: planned | active | blocked | review | merged | dropped. Active, blocked and review rows are
shown at the start of every session. Threads meet only through the `ledger.*` API, the gateway contract and the tests.

| Id | Goal | Decisions or milestone | Layers | Owns (files and folders) | Branch | State | Updated |
|---|---|---|---|---|---|---|---|
| T01-repo-home | Repo layout, CI, plan, working rules, v3 import | M0 | all (docs, CI, scripts) | everything until M0.2 lands | claude/project-thread-uxtwip | review | 2026-12-20 |
| T02-phase0 | Phase 0 safety fixes from the 2026-12-24 architecture review | decisions 99 to 106 | db, engine, tests, CI | db/parts (rates, rounding, partitions, roles), engine/ulp (db, engine, rules, pack, ai), engine/tests/t20, scripts/check_rls.sh | claude/project-thread-s5v101 | pushed | 2026-12-24 |
| T03-phase1 | Phase 1 robustness from the 2026-12-24 architecture review | decisions 107 to 116, ADR 0007 | db, engine, tests, CI, docs | db/parts/25-v3.sql (locks, codes, member check, calc pins, caps, analyze), db/migrations, db/tools/migration_draft.py, engine/ulp (duck, log, rules, engine, db, ai), engine/tests t14 t15 t18 t19 t20, scripts/check_migrations.sh | claude/project-thread-s5v101 | local commit | 2026-12-24 |
| T-ui-design | Whole-platform UI and UX design: two modes, action catalogue, every menu, click flows | platform-v3 section 19.17 | web/canvas, docs | web/canvas/gen.py, web/canvas/src, web/canvas/project, platform-v3 section 19.17 | claude/project-thread-s5v101 | pushed | 2026-12-26 |
| T-data-foundation | The data foundation every customer model stands on: five essentials, the stamp, profiles, basis | decisions 135 to 146 (134 left for the time-axis totals); section 12 items 83 to 85 | docs | platform-v3 section 2 "The fact and its basis", decision rows 135 to 146, section 12 items 83 to 85 | claude/project-thread-s5v101 | local commit | 2026-12-26 |
| T-model-designer | The model designer: how a customer builds a model with no code | decisions 150 to 153; section 12 items 85 and 87 | docs, benchmarks | platform-v3 section 2 "The model designer", decision rows 150 to 153, section 12 items 85 and 87, benchmarks/grain/ | claude/project-thread-x2eedz | local commit | 2026-12-26 |
| T-rules-calc | Rules and the calc graph: how a rule is written, checked and recalculated | decisions 157 to 162; section 12 item 88 | docs, benchmarks | platform-v3 section 2 "Rules and the calc graph", decision rows 157 to 162, section 12 item 88, benchmarks/calc/ | claude/project-thread-s5v101 | pushed | 2026-12-27 |
| T-write-path | The write path and workflow: how a change gets in and who signs it off | decisions 163 to 174; section 12 item 89 | docs | platform-v3 section 2 "The write path and workflow", decision rows 163 to 174, section 12 item 89, section 19.4 | claude/project-thread-s5v101 | pushed | 2026-12-27 |
