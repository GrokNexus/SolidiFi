---
name: sync-docs
description: Bring the docs back in line with the code (ROADMAP "Now", decision rows, READMEs, registry). Use when the stop hook or CI flags drift, or as a periodic check.
---
# Sync docs

1. Run `make check` and read the failures; run `git diff --stat <base>...HEAD` for what changed.
2. Hand the fixes to the `doc-keeper` agent with that list.
3. Decisions marked Done with no working test: hand to `test-engineer`, or list them in ROADMAP "Now" as a risk.
4. Re-run `make check` until it passes. Report what changed in 8 lines or fewer.
Never resolve drift by deleting a decision or a test.
