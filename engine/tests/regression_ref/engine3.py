"""Round 3's benchmark, now run on the platform's one consolidation operator (ulp/consolidation.py).

Until 2026-12-18 this file carried its own copy of the operator. That copy is gone: compile_op below hands
round 3's structure (model3.Struct, or the LinkStruct t06 reads from the link store) to ulp.consolidation.Group
through a role map, and the operator the platform engine calls compiles it. What stays here is round 3's
own test material: its account numbers, its acquisition and impairment records drafted from its TB, and its
break checks. The historical copy is in benchmark-gaps-3/engine3.py (superseded, kept as evidence).
"""
import os, sys
from collections import defaultdict
from fractions import Fraction as F
import numpy as np
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
from ulp import consolidation as C
from model3 import (ACC, NE, PE, EID, ENT_CUR, REC, REC_OUT, acc_class, Struct, PARENT_NODE)

SC = C.SC
A_, B_, D_ = EID['A'], EID['B'], EID['D']
ACQ = (A_, B_)

# round 3's account numbers -> platform consolidation roles, and the roles' output accounts
ROLE = {2: 'ic_revenue', 4: 'ic_cost', 13: 'ic_dividend_income', 14: 'disposal_proceeds', 15: 'cost_of_investment_sold',
        101: 'ic_receivable', 102: 'ic_payable', 200: 'share_capital', 201: 'retained_earnings', 202: 'investment',
        203: 'ic_dividend_paid', 213: 'investment_sold', 215: 'investment_bought_nci', 900: 'fv_retained_interest',
        106: 'goodwill', 107: 'fv_uplift', 108: 'dtl', 210: 'nci_equity', 205: 'preacq_earnings', 206: 'share_capital',
        207: 'retained_earnings', 209: 'investment', 212: 'prevheld_fv', 8: 'goodwill_impairment'}
OUT = {'cta': 300, 'ic_diff_pl': 301, 'ic_diff_bs': 302, 'ic_diff_dividend': 314, 'nci_equity': 303, 'nci_income': 9,
       'cta_nci_reclass': 304, 'consol_equity_adj': 305, 'ownership_change_equity': 311, 'preacq_earnings': 204,
       'acq_investment_diff': 310, 'investment': 202, 'equity_pickup': 7, 'assoc_oci': 306, 'assoc_oci_recycled': 322,
       'prevheld_carrying': 321, 'disposed_ops_transfer': 308, 'disposal_net_assets': 16, 'cta_recycled': 17,
       'retained_fv_gain': 18, 'nci_derecognised': 19, 'uplift_depreciation': 11, 'uplift_acc_dep': 131,
       'deferred_tax_credit': 12, 'dtl_unwind': 132, 'cost_of_investment_sold': 15}
REC_OUT = {106: 106, 107: 107, 108: 108, 210: 303, 205: 204, 206: 200, 207: 201, 209: 310, 212: 323, 8: 8}

def group(st: Struct):
    """Round 3's structure as the operator's Group: ownership month by month (after D's loss of control, the
    associate it became), parent nodes, account rate classes and roles, rates, acquisition months."""
    own = {}
    for x in range(NE):
        if x == PE:
            continue
        for m in range(0, st.T + 1):
            meth = st.method(x, m)
            if x == D_ and m >= st.L:
                own[(x, m)] = (PE, F(st.retained_bp, 10000), 'assoc')
            elif meth != 'none':
                own[(x, m)] = (st.owner[x], st.dshare(x, m), meth)
    acct = {}
    for a, (n, cls) in ACC.items():
        r = ROLE.get(a, 'none')
        acct[a] = {'cls': cls, 'role': r, 'out': REC_OUT.get(a, a),
                   'elim': cls == 'hist' and r in ('share_capital', 'retained_earnings', 'ic_dividend_paid', 'none')}
    acct[204] = {'cls': 'hist', 'role': 'preacq_earnings', 'elim': True, 'out': 204}
    return C.Group(st.T, own, getattr(st, '_parent', PARENT_NODE), acct, OUT, st.rc, st.ra, st.rh0,
                   acq={A_: st.d, B_: st.d2}, gw_method=st.gw_method, life={A_: st.life, B_: st.life}, default_life=st.life)


def compile_op(st: Struct, keys, rps):
    return C.compile_op(group(st), keys, rps)


def _half_even(num, den):
    qt, rem = divmod(num, den)
    if 2 * rem > den or (2 * rem == den and qt % 2 == 1):
        qt += 1
    return qt


def _pre_acq(st, tb, x):
    d = st.acq_period(x)
    sc0 = -sum(v for (e, a, q, cp), v in tb.items() if e == x and a == 200 and cp < d)
    re0 = -sum(v for (e, a, q, cp), v in tb.items() if e == x and a == 201 and cp < d)
    pre0 = -sum(v for (e, a, q, cp), v in tb.items()
                if e == x and cp < d and (a == 203 or (a in ACC and acc_class(a) == 'avg')))
    return sc0, re0, pre0


def acquisition_record(st: Struct, tb, x):
    """From a TB (entity, account, partner, cp) -> local cents, as of the record's tx.
    Returns {account: local cents} for x's acquisition record lines, and the basis."""
    d = st.acq_period(x)
    sc0, re0, pre0 = _pre_acq(st, tb, x)
    na0 = sc0 + re0 + pre0
    U = st.uplift if x == A_ else 0
    DT = _half_even(U * st.tax_bp, 10000)
    fvna = na0 + U - DT
    if st.gw_method[x] == 'proportionate':
        NCI0 = _half_even(fvna * (10000 - st.share_bp(x, d)), 10000)
    else:
        NCI0 = st.nci_fv_B
    prev = st.fv_prev_B if x == B_ else 0
    cons_usd = sum(v for (e, a, q, cp), v in tb.items() if e == PE and a == 202 and q == x and cp == d)
    r = st.racq(x)
    CONS = _half_even(cons_usd * r.denominator, r.numerator)
    GW = CONS + prev + NCI0 - fvna
    lines = {206: sc0, 207: re0, 205: pre0, 107: U, 108: -DT, 106: GW, 210: -NCI0, 209: -CONS, 212: -prev}
    lines = {k: v for k, v in lines.items() if v}
    assert sum(lines.values()) == 0
    basis = {'net_assets_acquired_local': na0, 'uplift': U, 'dtl': DT, 'nci_at_acq': NCI0,
             'fv_previously_held_local': prev, 'consideration_usd_cents': cons_usd,
             'consideration_local': CONS, 'goodwill_local': GW}
    return lines, basis


def impairment_record(st: Struct, x, amount_local):
    return {106: -amount_local, 8: amount_local}


def record_claims(lines, st, x, period, tx, scenario=0):
    return np.array([(tx, scenario, period, x, a, -1, -1, -1, -1, v) for a, v in lines.items() if v], np.int64)


def acquisition_breaks(st: Struct, tb, x, record_tx=None, claims=None):
    """Cheap TB reads, run with every consolidation read, per acquired entity x:
    1 basis: x's acquisition-date equity as the claims now say = what the record eliminated
    2 consideration: the parent's investment claims at the acquisition = the record's consideration line
    3 integrity: all record lines (acquisition and impairments) still sum to zero
    4 goodwill: net goodwill after impairments is not negative"""
    d = st.acq_period(x)
    eq_now = -sum(_pre_acq(st, tb, x))
    rec_eq = sum(v for (e, a, q, cp), v in tb.items() if e == x and a in (205, 206, 207) and cp == d)
    basis_residual = eq_now + rec_eq
    cons_usd = sum(v for (e, a, q, cp), v in tb.items() if e == PE and a == 202 and q == x and cp == d)
    rec_cons = -sum(v for (e, a, q, cp), v in tb.items() if e == x and a == 209 and cp == d)
    diff = cons_usd - rec_cons * st.racq(x)
    rec_sum = sum(v for (e, a, q, cp), v in tb.items() if e == x and a in REC)
    gw = sum(v for (e, a, q, cp), v in tb.items() if e == x and a == 106)
    out = {'basis_residual_local_cents': basis_residual, 'basis_break': basis_residual != 0,
           'consideration_diff_usd_cents': float(diff), 'consideration_break': abs(diff) > st.racq(x) / 2,
           'record_lines_sum_local_cents': rec_sum, 'record_integrity_break': rec_sum != 0,
           'net_goodwill_local_cents': gw, 'goodwill_negative_break': gw < 0}
    if claims is not None and record_tx is not None:
        late = claims[(claims[:, 3] == x) & (claims[:, 2] < d) & (claims[:, 0] > record_tx)]
        out['late_claims_behind_record'] = int(len(late))
    return out


def dividend_breaks(st: Struct, tb, tol_bp=50):
    """Fifth check, a TB read like the others: every dividend paid inside the group, the payer's
    declaration x the owner's share (at the payer's average rate) against the owner's dividend income
    (at its own average rate). A gap over tol_bp of the dividend is a break: one side is wrong or missing."""
    out = []
    for (e, a, q, cp), v in tb.items():
        if a != 203 or e == PE or st.method(e, cp) != 'full':
            continue
        o = st.owner[e]
        paid = st.dshare(e, cp) * v * st.ra(e, cp)
        recv = -sum(w for (e2, a2, q2, cp2), w in tb.items() if e2 == o and a2 == 13 and q2 == e and cp2 == cp) * st.ra(o, cp)
        gap = paid - recv
        out.append({'payer': e, 'payee': o, 'period': cp, 'owner_share_usd_cents': float(paid),
                    'income_usd_cents': float(recv), 'gap_usd_cents': float(gap),
                    'break': abs(gap) * 10000 > tol_bp * abs(paid)})
    return out


# ---- SQL (portable DuckDB / Postgres) -----------------------------------------------------
TB_SQL = """
SELECT entity, account, partner, period AS cp, SUM(amount) AS amt
FROM {claim}
WHERE scenario = {scen} AND tx <= {tx} AND period <= {maxp}
GROUP BY entity, account, partner, period
"""

PRODUCT_SQL = """
SELECT c.anc AS node, o.out_acct, o.rp, SUM(CAST(t.amt AS {big}) * o.coef) AS v
FROM {tb} t
JOIN {op} o ON o.entity = t.entity AND o.account = t.account AND o.partner = t.partner AND o.cp = t.cp
JOIN {closure} c ON c.node = o.node
GROUP BY c.anc, o.out_acct, o.rp
"""


def round_cents(v):
    return _half_even(int(v), SC)

