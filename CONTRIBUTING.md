# Contributing

## Branches and pull requests

- `main` is always green: the functional tests pass on it.
- Work on a branch, open a pull request, fill in the template. CI must pass before merge.
- Squash-merge. The PR title becomes the commit message: say what changed for a reader, not which files.

## Where a change goes

| You are changing | Edit | Also update |
|---|---|---|
| A table, function, policy or grant | the part in `db/parts/` that owns it | platform-v3.md (the decision and its status) and a test |
| Engine behaviour | `engine/ulp/` | a test in `engine/tests/`, platform-v3.md if a decision moves |
| A test | `engine/tests/tNN_*.py` | platform-v3.md section 3 "Test that proves it" |
| A screen | `web/` | the screen's section in platform-v3.md section 19 |
| A product or platform decision | platform-v3.md section 3 (next number) | nothing else: that is the one log |
| An engineering decision (repo, CI, tooling, stack) | a new file in `docs/adr/` | `docs/adr/README.md` index |
| The plan | `ROADMAP.md` | |
| How agents work here | `CLAUDE.md` (short) or the matching file in `.claude/rules/`, `agents/`, `skills/` | ADR if the change is hard to reverse |
| What is happening now | ROADMAP.md "Now" and `.context/threads/THREADS.md` | |

## One design, in place

There is exactly one design: `docs/design/platform-v3.md`, `db/parts/`, `engine/`. Change those files; never add a
`-v4`, a `_new`, a second engine or a parallel schema. If an idea needs trying out, do it on a branch. CI refuses
numbered copies of design files.

## Tests

- Every test writes a result file with `"pass": true` or `false` at the top. `engine/tests/run_all.py` fails a test
  whose file says false, even if it exited 0. Keep that contract in new tests (use `tests/common.finish`).
- Each test gets its own fresh database. Tests never depend on each other's data.
- Data in tests is synthetic. Never commit a real company's data, even anonymised, without the owner's written yes.

## Numbers

- Amounts are integers in minor units; scale comes from `unit.scale`. No floats for money anywhere.
- One rounding rule: half-even, and largest remainder for splits.
- Null is never coalesced to zero.

## Style

- Python: `make lint` (ruff, real errors only for now). Line length 140.
- SQL: lower case keywords, one statement per line block, comments say why.
- Docs: plain words, text diagrams in fenced blocks, tables for comparisons.

## Commit messages

Imperative and specific: "Keep a missing budget as null in ledger.pivot", not "fix pivot".
