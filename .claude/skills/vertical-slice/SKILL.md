---
name: vertical-slice
description: Build one capability end to end, schema part to screen, as one integrated slice with a test at each seam. Use for any new behaviour, starting with milestone M1's Opex grid.
---
# Vertical slice

Input: the decision number(s), or the ROADMAP item. If the behaviour has no decision row yet, write it first in
platform-v3.md section 3 (ask the owner when the choice is theirs).

| # | Layer | Action | Gate |
|---|---|---|---|
| 0 | Scout | Does open source cover part of it? `oss-scout` agent (skip if the registry already answered) | registry row |
| 1 | Design | Crosses a layer or hard to reverse? `architect` agent; decision row or ADR | recorded |
| 2 | Schema | Edit the owning part in `db/parts/`; a new screen capability is a `ledger.*` function | `make db` loads |
| 3 | Engine | Logic in `engine/ulp/`, exact arithmetic, calculated on read | check in a `tNN` test, `make test T=tNN` |
| 4 | Gateway | Endpoint in `api/` calling `ledger.*` only; OpenAPI file updated | API test on a fresh database |
| 5 | Screen | `web/` through the generated client; every state handled | browser test for the journey |
| 6 | Docs | `doc-keeper` agent: decision row, ROADMAP "Now" | `make check` |
| 7 | Review | `reviewer` agent | SHIP |

Keep a task list with these rows. Commit after each green gate: `d<N>: <layer>: <what>`. If a step shows the decision
is wrong, stop and fix the decision row before going on.
