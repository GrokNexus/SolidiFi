"""Sparse inputs with their own cell sets, aligned on interned cell ids; a three-valued if; and allocate by largest remainder."""
import sys, time, json, resource
import numpy as np
from fractions import Fraction as F
N = int(sys.argv[1]); P = 12
rng = np.random.default_rng(3)
def sparse(dens, lo, hi):
    cols = []
    for p in range(P):
        ids = np.flatnonzero(rng.random(N) < dens).astype(np.int64)      # sorted cell ids present this month
        cols.append((ids, rng.integers(lo, hi, ids.size, dtype=np.int64)))
    return cols
hc, avg, rent = sparse(0.97, 1, 41), sparse(0.9, 300000, 1200001), sparse(0.8, 1000, 900001)
def align(col, ids):
    a, v = col; pos = np.searchsorted(a, ids); pos[pos >= a.size] = 0
    hit = a[pos] == ids if a.size else np.zeros(ids.size, bool)
    return np.where(hit, v[pos], 0), hit
def hev(num, den):
    q, r = np.divmod(num, den); return q + ((2 * r > den) | ((2 * r == den) & (q % 2 != 0)))
t = time.time(); total = 0; res = []
for p in range(P):
    bm = np.zeros(N, bool); bm[hc[p][0]] = True; bm[avg[p][0]] = True; bm[rent[p][0]] = True; drive = np.flatnonzero(bm)
    h, hm = align(hc[p], drive); a, am = align(avg[p], drive); r, rm = align(rent[p], drive)
    # Bonus = if Headcount > 10 then Avg_Salary * 5% else divide(Rent, Headcount)   (cents; three-valued)
    cond_m = hm; cond = h > 10
    then_v, then_m = a * 5, am                     # over 100
    safe = np.where(h == 0, 1, h)
    else_m = rm & hm & (h != 0)
    # exact: then = a*5/100 ; else = r/h. Round each branch's chosen value half-even to cents
    v_then = hev(then_v, 100); v_else = hev(r, safe)
    m = cond_m & np.where(cond, then_m, else_m)
    v = np.where(cond, v_then, v_else)
    res.append((drive, v, m)); total += int(m.sum())
if_s = time.time() - t
bad = 0
for _ in range(20000):
    p = int(rng.integers(P)); drive, v, m = res[p]; j = int(rng.integers(drive.size)); i = drive[j]
    def g(col):
        a, val = col[p]; k = np.searchsorted(a, i); return int(val[k]) if k < a.size and a[k] == i else None
    H, A, R = g(hc), g(avg), g(rent)
    if H is None: ref = None
    elif H > 10: ref = None if A is None else round(F(A) * F(5, 100))
    else: ref = None if R is None or H == 0 else round(F(R, H))
    got = int(v[j]) if m[j] else None
    bad += ref != got
# allocate: a parent total of each of 2,000 groups split over members by driver, largest remainder, ties by member id
grp = rng.integers(0, 2000, N); drv = rng.integers(0, 50, N); totals = rng.integers(10**6, 10**9, 2000)
t = time.time()
dsum = np.bincount(grp, weights=drv.astype(float)).astype(np.int64)   # driver sums (exact: < 2**53)
num = totals[grp] * drv; den = dsum[grp]
ok = den > 0; q = np.where(ok, num // np.where(ok, den, 1), 0); rem = np.where(ok, num % np.where(ok, den, 1), 0)
short = totals - np.bincount(grp, weights=q.astype(float), minlength=2000).astype(np.int64)
order = np.lexsort((np.arange(N), -rem, grp))                          # by group, biggest remainder first, then member id
g_sorted = grp[order]; start = np.searchsorted(g_sorted, np.arange(2000)); rank = np.arange(N) - start[g_sorted]
bump = np.zeros(N, np.int64); bump[order] = (rank < short[g_sorted]) & (drv[order] > 0)
parts = q + bump
alloc_s = time.time() - t
adds_up = bool((np.bincount(grp, weights=parts.astype(float), minlength=2000).astype(np.int64)[dsum > 0] == totals[dsum > 0]).all())
print(json.dumps(dict(cells_if=total, if_rule_s=round(if_s, 2), mismatches_of_20000=bad, allocate_members=N, allocate_s=round(alloc_s, 2),
                      allocate_adds_up=adds_up, max_rss_gb=round(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1e6, 2))))
