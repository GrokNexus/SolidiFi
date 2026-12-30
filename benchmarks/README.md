# benchmarks

The scale evidence lives in the engine's own tests, so it runs against the same schema and code as everything else:

| Run | What it measures | Last recorded |
|---|---|---|
| t05 | building and reading with many cost centres and positions (`N_CC`, `N_POS`) | platform-v3.md section 11 and 12 |
| t08 S, M, L | cash flow and the CTA split by flow at 64k, 840k and 3.7M claims | consolidated read 3.1 to 3.7 s at 3.7M claims (decision 85) |
| t17 scale | valid plan combinations at 50k cost centres, 100k positions, 1.2M plan claims | platform-v3.md section 17 |
| benchmarks/grain/ | how to store qualifiers: today's columns, a grain dictionary and a sorted list at 47M facts (decision 150) | grain 1.9x slower on a grid page, 5.8x on the close month; sorted list 71x on the close month; slots grown on demand as fast as today |
| benchmarks/calc/ | a calculation's cells as integer columns, numpy only (decision 157) | decision 130's rule over 10,183,688 cells in 0.43 s and 0.56 GB, against 104 s and 8.4 GB; 0 of 20,000 cells different from exact fractions |
| benchmarks/structure/ | decision 176's closure cache: an as_was tree read over 24 months with 4 reorgs at 50k cost centres against one date | 2026-12-30: 1.35x to 1.63x warm, 24x cold, against a 1.3x gate (missed: grids default as_of) |
| tests/speed_vs_old_operator.py | the merged consolidation operator against the one it replaced, at 18M claims | platform-v3.md section 2 |

Run with `make scale` or the `scale` workflow. Results land in `engine/results/` and in the workflow's artifacts.

The earlier benchmark folders (linear consolidation on read, gaps 1 to 3) are evidence for decisions already taken.
They keep their own engines, so they are not live code here; see docs/history.md.
