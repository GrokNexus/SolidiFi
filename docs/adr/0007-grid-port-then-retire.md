# 0007. The production grid: port the canvas grid's behaviour, then retire the canvas grid

- Status: Proposed (the owner chooses the grid base; ROADMAP "Decisions waiting")
- Date: 2026-12-24
- Rests on platform decisions: 92, 93, 95 to 98, 107, 108, 114 (and platform-v3.md section 19)

## Context

ROADMAP M1.1 recommended changing `web/canvas/src/grid.js` in place into the production grid. The architecture review
of 2026-12-24 checked that against the code and found it does not hold:

- `grid.js` cannot run outside the design tool. `support.js`, `DCLogic`, `<x-dc>` and the `sc-for`/`sc-if` templating
  it needs are not in the repo.
- Its column model is fixed (`NC = s.compare ? 10 : 7`), and it recomputes everything on each key: about 289 ms of
  JavaScript per keystroke at about 10,000 cells, measured, against a 200 ms interaction budget.
- It computes totals, variances and spreads in JavaScript floats, which section 19.0 forbids ("the UI never computes
  a number of record").
- It carries mock-only code (a 70/30 explain split, made-up receipt numbers).

An edit in place would rewrite nearly every line, and for the months it took there would be two grids in all but
name. What is worth keeping is the behaviour: the keyboard map, the parse rules, the paste planner, the cell tiers and
the `why()` messages, which follow section 19.3 and 19.4.

## Decision

1. The canvas grid becomes the behaviour spec. Its keyboard map, parse rules, paste plans and `why()` wording are
   written as test cases (browser tests at M1) before the production grid is built.
2. The production grid is built once, in `web/app/`, reading and writing only through the gateway (`ledger.pivot`,
   `ledger.submit_form`, `ledger.submit_cells`, `ledger.spread_to_children`). It computes no number of record: every
   total, variance and split comes from the ledger; amounts travel as strings of minor units.
3. In the same milestone, the canvas grid is deleted, or the canvas pages render the production component. At no
   point does the repo hold two grids that both claim to be the grid.
4. The framework and test tools (for example React with TypeScript and Vite, and Playwright) are new dependencies:
   each passes the scout gate and needs the owner's yes before it is added. ADR 0008 chose them; on 2026-12-26 the
   owner approved TanStack Virtual, TanStack Table and TanStack Query for the grid ("1 and 2"). The grid uses Virtual
   (rows and columns) and Query (server data); Table is not used, because the server builds the headers, totals and
   order, so a client-side table model would only duplicate them.
5. The grid component is SolidiFi's own, on the DOM (decisions 147 to 149, section 19.3 item 3.7). Rejected after the
   2026-12-26 research: AG Grid (pivot, grouping, tree, clipboard, range selection and server-side rows are paid
   Enterprise features, and its pivot computes in the browser), Handsontable (a commercial licence for any commercial
   use), RevoGrid (tree, server groups and undo in paid Pro, pivot in a higher tier), Glide Data Grid (canvas, weak
   accessibility by its own account, no tree) and Perspective (pivots in the browser).

## Consequences

- Easier: one grid at the end of M1, built for real data (variable columns, paging through the pivot cursor, server
  totals), with tests that pin the behaviour people liked in the canvas.
- Harder: M1.1 is larger than "edit in place" suggested; the behaviour tests come first.
- Must do now: ROADMAP M1.1 and its "Grid base" decision, and `.claude/rules/web.md`, say this in place (done with this
  ADR). The owner decides between this and the earlier recommendation before M1 starts.
