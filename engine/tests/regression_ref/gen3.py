"""Synthetic claims for the third gap run (integer cents, entity's own currency). Every entity-period
trial balance sums to zero (memo claims excluded) through a cash plug. Acquisition and impairment
records are not generated here: the run script posts them later, like a consolidation accountant.

Columns: tx, scenario, period, entity, account, partner, product, asset, cc, amount
"""
import numpy as np
from fractions import Fraction as F
from model3 import EID, NE, PE, IC_PAIRS, DIVIDENDS, Struct, ACC, acc_class

COLS = ['tx', 'scenario', 'period', 'entity', 'account', 'partner', 'product', 'asset', 'cc', 'amount']
PL_FILL = np.array([1, 3, 5] + list(range(20, 50)), np.int64)
BS_FILL = np.array([103, 104, 105] + list(range(110, 130)), np.int64)
SPOT = 1.0013          # a dividend is received at a spot rate 0.13% off the payer's average rate


def _loc(usd_cents, st, e, m):
    r = float(st.ra(e, m)) if m > 0 else float(st.rc(e, 0))
    return int(round(usd_cents / r))


def gen(st: Struct, rows_per_ep: int, seed: int, scenario=0):
    rng = np.random.default_rng(seed)
    T = st.T
    parts, small = [], []
    meta = {}

    def add(period, e, acct, partner, amount):
        small.append((1 + period, scenario, period, e, acct, partner, -1, -1, -1, int(amount)))

    for e in range(NE):
        for m in range(0, T + 1):
            n = rows_per_ep
            blk = np.empty((n, 10), np.int64)
            blk[:, 0] = 1 + m
            blk[:, 1] = scenario
            blk[:, 2] = m
            blk[:, 3] = e
            if m == 0:
                acct = rng.choice(BS_FILL, n)
            else:
                k = int(n * 0.8)
                pl = np.where(rng.random(k) < 0.53, 1, rng.choice(PL_FILL[1:], k))
                acct = np.concatenate([pl, rng.choice(BS_FILL, n - k)])
            blk[:, 4] = acct
            blk[:, 5] = -1
            ispl = np.isin(acct, PL_FILL)
            blk[:, 6] = np.where(ispl, rng.integers(0, 12, n), -1)
            blk[:, 7] = np.where(ispl, rng.integers(0, 120, n), -1)
            blk[:, 8] = rng.integers(0, 60, n)
            sign = np.where(acct == 1, -1, np.where(acct == 105, -1, 1))
            amt = rng.integers(1_00, 2_000_000_00, n) * sign
            if m > 0:
                bs = ~ispl & (acct != 105)
                amt = np.where(bs, rng.integers(-1_000_000_00, 1_000_000_00, n), amt)
            blk[:, 9] = amt
            parts.append(blk)
    allp = np.concatenate(parts)
    pl_sum = {}
    sel = np.isin(allp[:, 4], PL_FILL)
    key = allp[sel, 3] * (T + 1) + allp[sel, 2]
    s = np.zeros(NE * (T + 1), np.int64)
    np.add.at(s, key, allp[sel, 9])
    for e in range(NE):
        for m in range(T + 1):
            pl_sum[(e, m)] = int(s[e * (T + 1) + m])

    cap = {}
    for e in range(NE):
        cap[e] = int(rng.integers(50_000_000_00, 400_000_000_00))
        add(0, e, 200, -1, -cap[e])
        add(0, e, 201, -1, -int(rng.integers(10_000_000_00, 300_000_000_00)))
    inv = {}
    for name in ['O1', 'O2', 'O3', 'H', 'D']:
        x = EID[name]
        inv[x] = int(round(cap[x] * float(st.rh0(x)) * st.share0[x] / 10000))
        add(0, PE, 202, x, inv[x])
    S, H, A, B, D = EID['S'], EID['H'], EID['A'], EID['B'], EID['D']
    add(0, H, 202, S, int(round(cap[S] * float(st.rh0(S)) * st.share0[S] / 10000 / float(st.rh0(H)))))

    def na_local(e, upto):
        """e's net assets in local cents for claim periods <= upto, from the equity side."""
        v = -sum(pl_sum[(e, m)] for m in range(1, upto + 1))
        v -= sum(r[9] for r in small if r[3] == e and r[2] <= upto and
                 (r[4] in (200, 201, 203) or (r[4] in ACC and acc_class(r[4]) == 'avg')))
        return v

    # B: 30% associate from the start, bought at 30% of its opening net assets at the historical rate
    eB0 = -sum(r[9] for r in small if r[3] == B and r[4] in (200, 201))
    add(0, PE, 202, B, int(round(eB0 * 0.30 * float(st.rh0(B)))))

    for s_name, b_name in IC_PAIRS:
        s_, b_ = EID[s_name], EID[b_name]
        for m in range(1, T + 1):
            if not (st.method(s_, m) == 'full' and st.method(b_, m) == 'full'):
                continue
            x = int(rng.integers(2_000_000_00, 9_000_000_00))
            add(m, s_, 2, b_, -_loc(x, st, s_, m))
            add(m, b_, 4, s_, _loc(int(x * (1 + rng.uniform(-0.003, 0.003))), st, b_, m))
            y = int(rng.integers(-1_000_000_00, 1_500_000_00))
            add(m, s_, 101, b_, _loc(y, st, s_, m))
            add(m, b_, 102, s_, -_loc(int(y * (1 + rng.uniform(-0.002, 0.002))), st, b_, m))

    # B: step acquisition at d2 (30% more, for a control premium), then 20% more from the NCI at e2
    naB = na_local(B, st.d2 - 1)
    st.fv_prev_B = int(round(naB * 0.30 * 1.15))
    st.nci_fv_B = int(round(naB * 0.40 * 1.10))
    add(st.d2, PE, 202, B, int(round(naB * 0.30 * 1.25 * float(st.racq(B)))))
    meta['B_net_assets_at_d2_local'] = naB

    # A: acquisition of 75% at d: price about 20% over 75% of fair-value net assets
    na0 = na_local(A, st.d - 1)
    st.uplift = int(round(na0 * 0.12))
    fv_na = na0 + st.uplift * (10000 - st.tax_bp) // 10000
    consA = int(fv_na * float(st.racq(A)) * 0.75 * 1.20)
    add(st.d, PE, 202, A, consA)

    # dividends: payer declares X (equity), payee books its share as income at a slightly different spot rate
    for payer, m, payee in DIVIDENDS:
        p = EID[payer]
        X = int(abs(na_local(p, m - 1)) * 0.04)
        add(m, p, 203, -1, X)
        if payee is not None:
            q = EID[payee]
            sh = {('B', 'P'): 0.30, ('O2', 'P'): 1.0, ('S', 'H'): 0.70, ('A', 'P'): 0.75, ('D', 'P'): 0.30}[(payer, payee)]
            Y = int(round(X * sh * float(st.ra(p, m)) / float(st.ra(q, m)) * SPOT))
            add(m, q, 13, p, -Y)
        meta[f'dividend_{payer}_{m}'] = X

    # B: the NCI purchase at e2 (20 points at a 20% premium over carrying net assets)
    add(st.e2, PE, 215, B, int(round(na_local(B, st.e2 - 1) * 0.20 * float(st.rc(B, st.e2 - 1)) * 1.20)))

    # A: partial sale at k (15 of 75 points, control kept), at a 10% premium
    proceeds = int(round(na_local(A, st.k - 1) * 0.15 * float(st.rc(A, st.k - 1)) * 1.10))
    cost_sold = int(round(consA * 1500 / 7500))
    add(st.k, PE, 14, A, -proceeds)
    add(st.k, PE, 15, A, cost_sold)
    add(st.k, PE, 213, A, -cost_sold)
    meta['A_partial_sale'] = {'proceeds_usd_cents': proceeds, 'cost_sold_usd_cents': cost_sold}

    # D: loss of control at L, as in round 2
    na_d = na_local(D, st.L - 1) * float(st.rc(D, st.L - 1))
    proceeds_d = int(na_d * 0.50 * 1.15)
    fv_ret = int(na_d * 0.30 * 1.12)
    sold = int(round(inv[D] * 5000 / 8000))
    add(st.L, PE, 14, -1, -proceeds_d)
    add(st.L, PE, 15, -1, sold)
    add(st.L, PE, 202, D, -sold)
    add(st.L, D, 900, PE, int(round(fv_ret / float(st.rc(D, st.L - 1)))))

    allc = np.concatenate([allp, np.array(small, np.int64)])
    keep = allc[:, 4] != 900
    key = allc[keep, 3] * (T + 1) + allc[keep, 2]
    sums = np.zeros(NE * (T + 1), np.int64)
    np.add.at(sums, key, allc[keep, 9])
    cash = np.zeros((NE * (T + 1), 10), np.int64)
    idx = np.arange(NE * (T + 1))
    cash[:, 0] = 1 + idx % (T + 1)
    cash[:, 1] = scenario
    cash[:, 2] = idx % (T + 1)
    cash[:, 3] = idx // (T + 1)
    cash[:, 4] = 100
    cash[:, 5:9] = -1
    cash[:, 9] = -sums
    return np.concatenate([allc, cash]), meta


def tb_from_claims(claims, max_tx=None):
    """Plain numpy sum of claims to (entity, account, partner, period), outside any database."""
    c = claims if max_tx is None else claims[claims[:, 0] <= max_tx]
    key = ((c[:, 3] * 1000 + c[:, 4]) * 100 + (c[:, 5] + 1)) * 100 + c[:, 2]
    u, inv = np.unique(key, return_inverse=True)
    s = np.zeros(len(u), np.int64)
    np.add.at(s, inv, c[:, 9])
    out = {}
    for k, v in zip(u.tolist(), s.tolist()):
        if v:
            cp = k % 100; k //= 100
            q = k % 100 - 1; k //= 100
            out[(k // 1000, k % 1000, q, cp)] = v
    return out
