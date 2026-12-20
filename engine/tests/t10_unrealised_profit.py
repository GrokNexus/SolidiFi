"""Unrealised profit on stock bought from a group company, through the one operator, against an independent reference.

The group (USD reporting):
  P   USD  the parent                     S   GBP  70% of P (its NCI bears its share: upstream sale)
  B   EUR  100% of P                      H   EUR  75% of P
  S2  GBP  80% of H (NCI 20% + 25% x 80% = 40% at the top)
  N   USD  bought 100% by P on 1 March 2026 (stock it bought from S before that was a sale to an outsider)
Segments: S_Main (P, S, B, N) and S_HG (H, S2), under TOTAL. Claims start in October 2025, so FY2025 P10-P12 are
an earlier year for every FY2026 read.

The buyer claims its stock bought from a group company on IC_Inventory with the seller as counterparty. The seller
claims its margin on those sales (share of the selling price) on the statistic IC_Margin with the buyer as
counterparty, by month; the latest month at or before the read applies, and a margin claimed before the first
claim month (September 2025) carries in. Pairs, stock movements (buyer's currency) and margins:
  S  -> B   +1,000,000 Oct-25, +250,000 Dec-25, -400,000 Feb-26, +600,000 Apr-26   25% from Sep-25, 30% from Mar-26
  P  -> B   +500,000 Nov-25, +100,000 Jan-26, -50,000 May-26                        20% from Nov-25 (downstream)
  S2 -> B   +800,000 Feb-26                                                         15% from Feb-26, 18% from May-26
  S2 -> H   +300,000 Dec-25, +120,000 Mar-26                                        40% from Oct-25 (inside S_HG)
  S  -> N   +200,000 Jan-26 (before control), +300,000 Apr-26                       22% from Jan-26
  H  -> B   +70,000 Jan-26                                                          no margin claimed

Independent reference (written from the accounting, sharing no code with the operator): for each pair and each
movement a of month c that falls while both are subsidiaries, with margin m(k) at month k, the profit held back
is U = a x m(P) in the buyer's currency. It moves by a x m(c) in month c and by a x (m(k) - m(k-1)) in a later
month k, each charged at month k's average rate. At a node that holds both buyer and seller, with n the seller's
NCI share below that node, the change against a read with no margins claimed is:
  IC_Inventory           -U x closing rate
  Unrealised_IC_Profit   + charges of this fiscal year
  NCI_Income             -n x charges of this fiscal year
  Retained_Earnings      (1 - n) x charges of earlier fiscal years
  NCI_Equity             +n x U x closing rate
  reserves               (CTA, CTA_NCI_Reclass, Consol_Equity_Adj, Ownership_Change_Equity together) the rest:
                         (1 - n) x (U x closing rate - all charges at their average rates)
Compared exactly (Fractions) at TOTAL and S_HG for every month from Dec-25 to Jun-26. Also checked: the read lists
the stock with no margin (H -> B), the rounded statements keep their invariants (TB zero, CTA check, cash flow
identity with no translation residue), and the flow split puts none of it on CTA except translation.

Runs on its own database (PGDATABASE, default lm10).
"""
import os, sys, json, time
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
os.environ.setdefault('PGDATABASE', 'lm10')
from datetime import date
from decimal import Decimal
from fractions import Fraction as F
from collections import defaultdict
from tests.common import build, node as member_node, verify
from tests.gen import Gen
from ulp.engine import Engine
from ulp.consolidation import evaluate

T0 = time.time()
R = {}
CUR = {'P': 'USD', 'S': 'GBP', 'B': 'EUR', 'H': 'EUR', 'S2': 'GBP', 'N': 'USD'}
SEG = {'P': 'Main', 'S': 'Main', 'B': 'Main', 'N': 'Main', 'H': 'HG', 'S2': 'HG'}
OWN = {'S': ('P', F(70, 100)), 'B': ('P', F(1)), 'H': ('P', F(75, 100)), 'S2': ('H', F(80, 100))}
N_ACQ = (2026, 3)
entities = [(x, CUR[x], OWN[x][0] if x in OWN else None, float(OWN[x][1]) if x in OWN else None, 'full' if x in OWN else None, SEG[x])
            for x in ('P', 'S', 'B', 'H', 'S2', 'N')]
outline = dict(entities=entities, locations={'R1': ['L1']}, ccs_per_entity=1, positions_per_cc=0, holding={x: True for x in CUR})
ext_master = {'links': [{'type': 'ownership', 'from': 'N', 'to': 'P', 'weight': 1.0, 'props': {'method': 'full', 'voting': 1.0},
                         'from_date': date(*N_ACQ, 1).isoformat()}]}
sess, e, _, core_same, L = build('urp', outline, data=False, ext_master=ext_master)
R['core_unchanged'] = core_same

MONTHS = [(2025, 9), (2025, 10), (2025, 11), (2025, 12)] + [(2026, m) for m in range(1, 7)]
pid = {ym: e.pid['FY%d P%02d' % ym] for ym in MONTHS}
# rates to USD: closing and average by month (average between the closings), historical at September 2025
base = {'GBP': (F(125, 100), F(1, 100)), 'EUR': (F(108, 100), F(-7, 1000))}
RC, RA = {}, {}
for c, (r0, step) in base.items():
    prev = r0
    for i, ym in enumerate(MONTHS):
        rc = r0 + step * i + (F(3, 1000) if i % 2 else 0)
        RC[(c, ym)] = rc
        RA[(c, ym)] = (prev + rc) / 2
        prev = rc
for ym in MONTHS:
    RC[('USD', ym)] = RA[('USD', ym)] = F(1)
rs = sess.one("select scenario_id from ul.scenario where tenant_id = ul.t() and purpose = 'rate_set'")
actor = sess.one("select principal_id from ul.principal where tenant_id = ul.t() order by display_name limit 1")
ucode = {v: k for k, v in e.unit_code.items()}
tx = sess.begin(actor, 'load', 'rates')
for c in base:
    for ym in MONTHS:
        vals = [('closing', RC[(c, ym)]), ('average', RA[(c, ym)])] + ([('historical', RC[(c, ym)])] if ym == MONTHS[0] else [])
        for typ, v in vals:
            assert v.denominator in (1, 2, 4, 5, 8, 10, 20, 25, 40, 50, 100, 125, 200, 250, 400, 500, 1000, 2000)
            sess.q("insert into ul.rate (tenant_id, rate_scenario_id, from_unit_id, to_unit_id, period_id, rate_type, value, tx_from) values (ul.t(), %s, %s, %s, %s, %s, %s, %s)",
                   (rs, ucode[c], e.rep_unit, pid[ym], typ, Decimal(v.numerator) / Decimal(v.denominator), tx))
sess.commit()
e = Engine(sess)
SCN = e.scenario['Actual']

MOVES = {('S', 'B'): [((2025, 10), 1_000_000), ((2025, 12), 250_000), ((2026, 2), -400_000), ((2026, 4), 600_000)],
         ('P', 'B'): [((2025, 11), 500_000), ((2026, 1), 100_000), ((2026, 5), -50_000)],
         ('S2', 'B'): [((2026, 2), 800_000)],
         ('S2', 'H'): [((2025, 12), 300_000), ((2026, 3), 120_000)],
         ('S', 'N'): [((2026, 1), 200_000), ((2026, 4), 300_000)],
         ('H', 'B'): [((2026, 1), 70_000)]}
MARGIN = {('S', 'B'): [((2025, 9), F(25, 100)), ((2026, 3), F(30, 100))],
          ('P', 'B'): [((2025, 11), F(20, 100))],
          ('S2', 'B'): [((2026, 2), F(15, 100)), ((2026, 5), F(18, 100))],
          ('S2', 'H'): [((2025, 10), F(40, 100))],
          ('S', 'N'): [((2026, 1), F(22, 100))]}

g = Gen(sess, e)
for x in CUR:                                     # every company has some capital; the sellers need no stock
    g.jrn(x, pid[(2025, 10)], 'Cash', 'Share_Capital', 10_000_000)
for (s_, b_), mv in MOVES.items():
    for ym, a in mv:
        g.jrn(b_, pid[ym], ('IC_Inventory', {'cp': 'IC_' + s_}), 'Cash', a)
g.flush(); sess.commit()
e = Engine(sess)
NODES = {'TOTAL': member_node(e, 'TOTAL'), 'S_HG': member_node(e, 'S_HG')}
acc = {c: a for a, c in e.code.items() if a in e.acls}
RES = ('CTA', 'CTA_NCI_Reclass', 'Consol_Equity_Adj', 'Ownership_Change_Equity')
fl = lambda tag: e.flow[tag]


def read(ym):
    G, cells, ctx = e.group(SCN, pid[ym])
    fopen, facq = e.flow['F_OPEN'], e.flow['F_ACQ']

    def flow_rate(x, cp, f):
        if f == fopen or cp < G.y0:
            return G.rc(x, G.y0 - 1)
        return G.rc(x, cp - 1) if f == facq else G.ra(x, cp)
    X, _ = evaluate(G, cells, ctx['P'], fl, flow_rate)
    got, by_flow = defaultdict(F), defaultdict(F)
    for (n, a, f, k), v in X.items():
        c = e.code[a]
        for anc in G.ancestors(n):
            for name, nid in NODES.items():
                if anc == nid:
                    key = (name, 'reserves' if c in RES else c)
                    got[key] += v
                    by_flow[(name, c, e.flow_code[f])] += v
    return got, by_flow, ctx


READS = [(2025, 12)] + [(2026, m) for m in range(1, 7)]
before = {ym: read(ym)[0] for ym in READS}
t_before = time.time()

# the margins, claimed by the sellers on the statistic IC_Margin (unit PCT, scale 4: 25% is 250000)
pct = ucode['PCT']
for (s_, b_), ms in MARGIN.items():
    for ym, mu in ms:
        g.rows.append(('Actual', pid[ym], g.m[s_], g.m['IC_Margin'], e.flow['F_MVT'], e.origin['O_LEDGER'], g.m['IC_' + b_],
                       None, None, None, None, None, None, pct, int(mu * 100 * 10 ** 4), None))
g.flush(); sess.commit()
e = Engine(sess)


def nci_below(s_, node):
    """The seller's NCI share counted at a node: the levels of its ownership chain whose node is under it."""
    n, held, x = F(0), F(1), s_
    while x in OWN:
        o, w = OWN[x]
        lvl = 'S_HG' if (o, x) == ('H', 'S2') else 'TOTAL'      # the lowest common parent of owner and owned
        if node == 'TOTAL' or lvl == node:
            n += held * (1 - w)
        held *= w
        x = o
    return n


def expected(ym):
    exp = defaultdict(F)
    window = [m for m in MONTHS if (2025, 10) <= m <= ym]        # the read opens at the first month with claims
    fy_first = next(m for m in window if m[0] == ym[0])
    full = lambda x, m: x != 'N' or m >= N_ACQ

    def mu(pair, m):
        v = F(0)
        for mm, x in MARGIN.get(pair, ()):
            if mm <= m:
                v = x
        return v
    for (s_, b_), mv in MOVES.items():
        nodes = ['TOTAL'] + (['S_HG'] if SEG[s_] == SEG[b_] == 'HG' else [])
        for ym_c, a in mv:
            if ym_c > ym or not (full(b_, ym_c) and full(s_, ym_c) and full(b_, ym) and full(s_, ym)):
                continue
            cb = CUR[b_]
            U = a * mu((s_, b_), ym)
            cy = py = F(0)
            prev = F(0)
            for k in [m for m in window if m >= ym_c]:
                ch = a * (mu((s_, b_), k) - prev)
                prev = mu((s_, b_), k)
                if k >= fy_first:
                    cy += ch * RA[(cb, k)]
                else:
                    py += ch * RA[(cb, k)]
            for node in nodes:
                n = nci_below(s_, node)
                exp[(node, 'IC_Inventory')] -= U * RC[(cb, ym)]
                exp[(node, 'Unrealised_IC_Profit')] += cy
                exp[(node, 'NCI_Income')] -= n * cy
                exp[(node, 'Retained_Earnings')] += (1 - n) * py
                exp[(node, 'NCI_Equity')] += n * U * RC[(cb, ym)]
                exp[(node, 'reserves')] += (1 - n) * (U * RC[(cb, ym)] - cy - py)
    return exp


bad, compared, flows_on_cta = [], 0, []
for ym in READS:
    got, by_flow, ctx = read(ym)
    dlt = defaultdict(F)
    for k in set(got) | set(before[ym]):
        if got.get(k, F(0)) != before[ym].get(k, F(0)):
            dlt[k] = got.get(k, F(0)) - before[ym].get(k, F(0))
    exp = expected(ym)
    for k in set(dlt) | set(exp):
        compared += 1
        if dlt.get(k, F(0)) != exp.get(k, F(0)):
            bad.append(('%d-%02d' % ym, k[0], k[1], float(dlt.get(k, F(0))), float(exp.get(k, F(0)))))
    if ym == (2026, 6):
        R['urp_no_margin'] = ctx['urp_no_margin']
        # the profit held back moves on the movement flows; CTA moves only by translation (F_FX)
        flows_on_cta = sorted((n, f, float(v)) for (n, c, f), v in by_flow.items() if c == 'CTA' and v and f not in ('F_FX', 'F_OPEN'))
R['reads'] = ['%d-%02d' % ym for ym in READS]
R['lines_compared'] = compared
R['exact_mismatches'] = len(bad)
R['mismatch_sample'] = bad[:12]
R['cta_moved_by_a_non_fx_flow'] = flows_on_cta
ex = expected((2026, 6))
R['june_at_total'] = {c: float(v) for (n, c), v in sorted(ex.items()) if n == 'TOTAL'}
# the rounded read the platform serves: statements and cash flow keep their invariants
con = e.consolidate(SCN, pid[(2026, 6)], NODES['TOTAL'])
cf = e.cash_flow(con)
R['june_invariants'] = verify(e, con, cf)
R['june_translation_rounding'] = cf['translation_rounding']
R['june_urp_lines'] = {e.code[a]: v for a, v in con['tb'].items() if e.code[a] in ('Unrealised_IC_Profit', 'IC_Inventory', 'NCI_Income', 'NCI_Equity')}
R['pass'] = (not bad and compared > 0 and R['urp_no_margin'] == [('H', 'B')] and not flows_on_cta
             and all(R['june_invariants'].values()) and core_same)
R['run_s'] = round(time.time() - T0, 1)
os.makedirs(os.path.join(os.path.dirname(HERE), 'results'), exist_ok=True)
json.dump(R, open(os.path.join(os.path.dirname(HERE), 'results', 't10_unrealised_profit.json'), 'w'), indent=1, default=str)
print(json.dumps({k: R[k] for k in ('exact_mismatches', 'lines_compared', 'urp_no_margin', 'pass')}, default=str))
sys.exit(0 if R['pass'] else 1)
