"""Settle one decision: can a run keep its cells as integer columns (int64 minor units + a missing mask, per account and
period, aligned on one interned cell index) and work the 104-second rule exactly? numpy only (duckdb is not installed here)."""
import sys, time, resource, json
import numpy as np
from fractions import Fraction as F
N, P = int(sys.argv[1]), 12
rng = np.random.default_rng(7)
t = time.time()
hc = rng.integers(1, 41, (P, N), dtype=np.int64); hc_m = rng.random((P, N)) < 0.97          # Headcount, EA scale 0
avg = rng.integers(300000, 1200001, (P, N), dtype=np.int64); avg_m = np.ones((P, N), bool)  # Avg_Salary, cents
rent = rng.integers(1000, 900001, (P, N), dtype=np.int64); rent_m = rng.random((P, N)) < 0.8 # Rent_Contract, cents
gen_s = time.time() - t

def half_even_div(num, den):
    q, r = np.divmod(num, den)
    up = (2 * r > den) | ((2 * r == den) & (q % 2 != 0))
    return q + up

def rule(p):
    # Salaries = Headcount * Avg_Salary * 110% + Rent[prior(1)] - Rent / 12, result in cents, exact over den 60
    prod = hc[p] * avg[p] * 66; prod_m = hc_m[p] & avg_m[p]          # *1.1 = *11/10 -> *66/60
    prev = rent[p - 1] * 60 if p else np.zeros(N, np.int64); prev_m = rent_m[p - 1] if p else np.zeros(N, bool)
    cur = rent[p] * 5; cur_m = rent_m[p]                               # /12 -> *5/60
    num = np.where(prod_m, prod, 0) + np.where(prev_m, prev, 0) - np.where(cur_m, cur, 0)
    m = prod_m | prev_m | cur_m                                        # + skips missing; all missing -> missing
    return half_even_div(num, 60), m

t = time.time()
out = np.empty((P, N), np.int64); out_m = np.empty((P, N), bool)
for p in range(P):
    out[p], out_m[p] = rule(p)
full_s = time.time() - t
cells = int(out_m.sum())

# exactness: 20,000 random cells against Fraction arithmetic and Python's half-even round
def ref(p, i):
    a = F(int(hc[p, i])) * F(int(avg[p, i]), 100) * F(11, 10) if hc_m[p, i] and avg_m[p, i] else None
    b = F(int(rent[p - 1, i]), 100) if p and rent_m[p - 1, i] else None
    c = F(int(rent[p, i]), 100) / 12 if rent_m[p, i] else None
    if a is None and b is None and c is None: return None
    v = (a or 0) + (b or 0) - (c or 0)
    return round(v * 100)                                           # Python round on Fraction is half-even
bad = 0
for _ in range(20000):
    p, i = int(rng.integers(P)), int(rng.integers(N))
    r = ref(p, i); g = int(out[p, i]) if out_m[p, i] else None
    bad += r != g

# one cell changes: Headcount of one cost centre in month 5. Only that column position is worked again (cell-level dirty)
t = time.time()
i = N // 2; hc[4, i] += 1
sel = np.array([i])
prod = hc[4, sel] * avg[4, sel] * 66
num = prod + np.where(rent_m[3, sel], rent[3, sel] * 60, 0) - np.where(rent_m[4, sel], rent[4, sel] * 5, 0)
out[4, sel] = half_even_div(num, 60)
one_cell_s = time.time() - t

# a total over a hierarchy: N cost centres into 2,000 groups, exact int64 sums per period
grp = rng.integers(0, 2000, N)
t = time.time()
sums = np.zeros((P, 2000), np.int64)
for p in range(P):
    np.add.at(sums[p], grp[out_m[p]], out[p][out_m[p]])
agg_s = time.time() - t
# year to date over months: cumulative sum along time, exact
t = time.time(); ytd = np.cumsum(np.where(out_m, out, 0), axis=0); ytd_s = time.time() - t

print(json.dumps(dict(cost_centres=N, months=P, cells=cells, full_rule_s=round(full_s, 2), exact_mismatches_of_20000=bad,
                      one_cell_change_ms=round(one_cell_s * 1000, 3), hierarchy_total_s=round(agg_s, 2), ytd_s=round(ytd_s, 2),
                      max_rss_gb=round(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1e6, 2), gen_s=round(gen_s, 1))))
