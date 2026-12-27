# Decision 157's speed test: a calculation's cells as integer columns

Run 2026-12-27 for the rules and calc graph design (decisions 157 to 162, Pentatope's "Go with all seven",
01:50 UTC). Question: is decision 130's 104 seconds for one rule over 10 million cells the cost of Python, or of
keeping every cell as a `Fraction` in a dict? No database: numpy 2.5.3 only, 4 cores, 15 GB memory, nothing else
running. DuckDB was not installed in this workspace, so it was not measured.

## What was run

- `cols.py N`: decision 130's own rule, `Salaries = Headcount * Avg_Salary * 110% + Rent_Contract[period = prior(1)]
  - Rent_Contract / 12`, over N cost centres and 12 months, inputs as int64 minor units with a missing mask (97%,
  100% and 80% filled, as in `g0-wip/bench_columns.py`). Exact over one denominator (60), rounded half-even in
  integers. Then 20,000 random cells checked against `Fraction` arithmetic and Python's half-even `round`; one input
  cell changed and only its position worked again; a total over 2,000 groups; year to date.
- `sparse.py N`: each input month has its own cell set (interned cell ids), aligned through a presence bitmap;
  `Bonus = if Headcount > 10 then Avg_Salary * 5% else divide(Rent, Headcount)` with three-valued logic and a
  division by a column; then `allocate` of 2,000 group totals over N members by driver, largest remainder, ties by
  member id. 20,000 cells checked against `Fraction`.

Run: `python3 -I cols.py 850000`, `python3 -I sparse.py 850000`.

## Results

| Run | Cells | Time | Peak memory | Exact |
|---|---|---|---|---|
| Decision 130 today (its own row; test suites on the same cores) | 10,183,529 | 104 s | 8.4 GB | yes |
| `cols.py 850000`, full rule | 10,183,688 | 0.43 s first run, 0.28 s second (`results.txt`) | 0.56 GB | 0 of 20,000 differ |
| one input cell changed | 1 | 0.11 to 0.13 ms | | |
| total over 2,000 groups, 12 months | 10.2M in | 0.06 s | | int64, exact |
| year to date | 10.2M | 0.08 to 0.09 s | | exact |
| `sparse.py 850000`, `if` with division by a column | 8,655,746 | 1.2 to 1.8 s | 0.79 GB | 0 of 20,000 differ |
| allocate, 850,000 members into 2,000 groups | 850,000 | 0.15 to 0.22 s | | every group adds to its total |

A first version of `sparse.py` merged sorted id lists with `np.union1d` and took 17 s; the presence bitmap cut it to
1.8 s. The cell index has to be dense integers per application.

Not measured: loading claims from PostgreSQL into columns (decision 158's cold start, the main risk), contracts and
declared loops on the kernel, lookups through links, a whole pack of rules, several cores, DuckDB.
