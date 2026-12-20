"""Regression: the round-3 consolidation benchmark, driven by structure read from the link store.

Round 3 (benchmark-gaps-3) hard-coded its group structure in Python (model3.Struct): who owns whom, at what
share, with which method, when each acquisition, step-up, partial sale and loss of control happens, and the
management rollup. Here that structure is loaded as ordinary links on a default-pack tenant (ownership links
with day-level dates, entity_rollup links), then read back with ul.links_at as at each month and turned into
a LinkStruct. The round-3 engine and its independent reference then run on LinkStruct, and every figure is
compared to the cent with the same run on the original hard-coded Struct.

Pass = (1) every structural answer the engines ask for is identical, and (2) every consolidated cell, every
acquisition record and every break check is identical.

Runs on its own database (PGDATABASE, default lm6) so it never disturbs the scale test.
"""
import os, sys, json, time
os.environ.setdefault('PGDATABASE', 'lm6')
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, 'regression_ref'))
sys.path.insert(0, os.path.dirname(HERE))
from datetime import date
from dataclasses import replace
import numpy as np
from tests.common import build
import model3
from model3 import make_struct, Struct, EID, ENT, NID, NODE_NAMES, ENT_CUR, CURS, PE
import engine3, reference3
from gen3 import gen, tb_from_claims
from common3 import duck, read, compare
from engine3 import acquisition_record, impairment_record, record_claims, acquisition_breaks

N = int(os.environ.get('N_ROWS', 30))
RPS = list(range(1, 13))
YEAR = 2026
out = {'rows_per_entity_period': N}
st0 = make_struct()
A, B, D = EID['A'], EID['B'], EID['D']
SEG = {'P': 'Corporate', 'O1': 'Seg_Americas', 'O2': 'Seg_Americas', 'D': 'Seg_Americas', 'O3': 'Seg_Europe',
       'H': 'Seg_Europe', 'S': 'Seg_Europe', 'A': 'Seg_Canada', 'B': 'Seg_Europe'}


def mstart(m):
    return date(YEAR, m, 1).isoformat()


# ---------------------------------------------------------------- 1. load the structure as links
# Constant holdings come from the company outline (ordinary master data). The dated ones are master data too,
# loaded as ownership links with valid-from / valid-to dates. Dates are days, not months: one mid-month
# check below proves the store answers inside a month, not only at its start.
entities = []
for n in ENT:
    e = EID[n]
    cur = CURS[ENT_CUR[e]]
    if n in ('A', 'B', 'D') or n == 'P':
        entities.append((n, cur, None, None, None, SEG[n]))
    else:
        inv = ENT[st0.owner[e]]
        entities.append((n, cur, inv, st0.share0[e] / 10000, 'full', SEG[n]))
outline = dict(entities=entities, locations={'R1': ['L1']}, ccs_per_entity=1, positions_per_cc=0,
               holding={n: True for n in ENT})
s = lambda b: b / 10000
dated = [
    # A: bought 75% at d (control, proportionate NCI); 15 points sold at k, control kept
    ('A', 'P', s(7500), 'full', mstart(st0.d), mstart(st0.k), 'proportionate'),
    ('A', 'P', s(6000), 'full', mstart(st0.k), None, 'proportionate'),
    # B: 30% associate, then 60% (step acquisition, NCI at fair value), then 80%
    ('B', 'P', s(3000), 'equity', None, mstart(st0.d2), None),
    ('B', 'P', s(6000), 'full', mstart(st0.d2), mstart(st0.e2), 'full'),
    ('B', 'P', s(8000), 'full', mstart(st0.e2), None, 'full'),
    # D: 80% subsidiary until loss of control at L, then a 30% associate
    ('D', 'P', s(st0.share0[D]), 'full', None, mstart(st0.L), None),
    ('D', 'P', s(st0.retained_bp), 'equity', mstart(st0.L), None, None),
]
ext_master = {'links': [{'type': 'ownership', 'from': f, 'to': t, 'weight': w,
                         'props': dict({'method': meth, 'voting': w}, **({'nci_measurement': nm} if nm else {})),
                         'from_date': fd, 'to_date': td} for f, t, w, meth, fd, td, nm in dated]}
t0 = time.time()
sess, e, _, core_same, L = build('regression', outline, data=False, ext_master=ext_master)
out['load_s'] = round(time.time() - t0, 2)
out['core_unchanged'] = core_same
ent_dim = e.dim_by_code['Entity']
code_of = e.code


def links(type_code, d):
    return sess.q("""select f.code, t.code, l.weight, l.props from ul.links_at(%s) l
                     join ul.link_type lt on lt.tenant_id = ul.t() and lt.link_type_id = l.link_type_id
                     join ul.member f on f.tenant_id = ul.t() and f.member_id = l.from_member_id
                     join ul.member t on t.tenant_id = ul.t() and t.member_id = l.to_member_id
                     where lt.code = %s""", (d, type_code))


# ---------------------------------------------------------------- 2. LinkStruct: everything from the store
NODE_OF = {'TOTAL': 'Total_Group', **{'S_' + x: x for x in model3.SEGS[:-1]}, **{n: n for n in ENT}}


class LinkStruct(Struct):
    """Round-3 Struct whose ownership, method, shares, event dates and rollup are read from ul.link."""

    def load(self):
        self._own = {}                       # (entity, month) -> (investor, share bp, method)
        for m in range(0, self.T + 2):
            d = mstart(m) if 1 <= m <= 12 else (date(YEAR - 1, 12, 1).isoformat() if m == 0 else date(YEAR + 1, 1, 1).isoformat())
            for f, t, w, props in links('ownership', d):
                meth = {'full': 'full', 'equity': 'assoc'}[props['method']]
                self._own[(EID[f], m)] = (EID[t], int(round(float(w) * 10000)), meth)
        parent = {}
        for f, t, w, props in links('entity_rollup', mstart(12)):
            parent[NID[NODE_OF[f]]] = NID[NODE_OF[t]]
        self._parent = parent
        self.owner = {x: o for (x, m), (o, _, _) in self._own.items()}

        def first(x, pred):
            return min(m for m in range(1, self.T + 1) if pred(self._own.get((x, m))))
        # event months are not configured anywhere: they are where the dated links change
        self.d = first(A, lambda r: r and r[2] == 'full')
        self.k = first(A, lambda r: r and r[1] < 7500)
        self.d2 = first(B, lambda r: r and r[2] == 'full')
        self.e2 = first(B, lambda r: r and r[1] > 6000)
        self.L = first(D, lambda r: r and r[2] == 'assoc')
        self.retained_bp = self._own[(D, self.L)][1]
        self.share0 = {x: self._own[(x, 1)][1] for (x, m) in self._own if m == 1 and self._own[(x, 1)][2] == 'full'}
        self.gw_method = {}
        for x in (A, B):
            r = links('ownership', mstart(self.acq_period(x)))
            nm = [p.get('nci_measurement') for f, t, w, p in r if EID[f] == x][0]
            self.gw_method[x] = nm
        return self

    def method(self, x, m):
        if x == PE:
            return 'full'
        r = self._own.get((x, m))
        return r[2] if r else 'none'

    def share_bp(self, x, m):
        # The consolidation share: the share held under control. Round 3 asks for it in two places where no
        # controlling link is in force, and both are answered from the store, not configured:
        #  - after loss of control (D from L): the last controlling share, which derecognises the NCI;
        #  - before an acquisition (A before d, no link at all): the share acquired, the first controlling share.
        # The current economic share of an associate (D's 30%) is retained_bp, read from the equity link.
        r = self._own.get((x, m))
        if r and r[2] == 'full':
            return r[1]
        before = [self._own[(x, j)] for j in range(m, -1, -1) if (x, j) in self._own and self._own[(x, j)][2] == 'full']
        if before:
            return before[0][1]
        if r:                                   # an associate never yet controlled: its own share (B before d2)
            return r[1]
        after = [self._own[(x, j)] for j in range(m, self.T + 2) if (x, j) in self._own and self._own[(x, j)][2] == 'full']
        return after[0][1]

    def ancestors(self, node):
        out = [node]
        while node in self._parent:
            node = self._parent[node]
            out.append(node)
        return out


t0 = time.time()
stL = LinkStruct(T=st0.T, closing=st0.closing, avg=st0.avg, hist0=st0.hist0, owner={}, share0={},
                 tax_bp=st0.tax_bp, life=st0.life).load()
out['derive_struct_s'] = round(time.time() - t0, 3)

# ---------------------------------------------------------------- 3. structural equality
diffs = []
for f in ('d', 'L', 'k', 'd2', 'e2', 'retained_bp', 'owner', 'gw_method'):
    if getattr(stL, f) != getattr(st0, f):
        diffs.append((f, getattr(st0, f), getattr(stL, f)))
share_diffs = []
for x in range(len(ENT)):
    for m in range(1, 13):
        if stL.method(x, m) != st0.method(x, m):
            diffs.append(('method', ENT[x], m, st0.method(x, m), stL.method(x, m)))
        if x != PE and stL.share_bp(x, m) != st0.share_bp(x, m):
            share_diffs.append((ENT[x], m, st0.share_bp(x, m), stL.share_bp(x, m)))
for a in range(len(NODE_NAMES)):
    if stL.ancestors(a) != st0.ancestors(a):
        diffs.append(('ancestors', NODE_NAMES[a]))
    for b in range(len(NODE_NAMES)):
        if stL.lcp(a, b) != st0.lcp(a, b):
            diffs.append(('lcp', NODE_NAMES[a], NODE_NAMES[b]))
if sorted(stL.closure()) != sorted(st0.closure()):
    diffs.append(('closure',))
out['structure_differences'] = [list(map(str, d_)) for d_ in diffs]
# Any month where the consolidation share differs from round 3's hard-coded one (expected: none).
out['share_differences'] = [list(map(str, d_)) for d_ in share_diffs]
out['structure_identical'] = not diffs

# v3: the platform's own ul.ownership_at() gives the same consolidation share as round 3, month by month
sql_diffs = []
for m in range(1, 13):
    rows = sess.q("select entity_id, control_share, method from ul.ownership_at(%s)", (mstart(m),))
    got = {EID[code_of[en]]: (int(round(float(cs_) * 10000)), {'full': 'full', 'equity': 'assoc'}.get(me, 'none')) for en, cs_, me in rows}
    for x in range(len(ENT)):
        if x == PE:
            continue
        want = (st0.share_bp(x, m), st0.method(x, m))
        if got.get(x) != want:
            sql_diffs.append((ENT[x], m, want, got.get(x)))
out['ownership_at_differences'] = [list(map(str, d_)) for d_ in sql_diffs]
out['ownership_at_matches_round3'] = not sql_diffs

# day-level: the store answers inside a month, which round 3 could not express
mid = date(YEAR, st0.k, 1).toordinal() - 1
mid_day = date.fromordinal(mid).isoformat()
r = [w for f, t, w, p in links('ownership', mid_day) if f == 'A']
out['as_at_day_before_partial_sale'] = {'date': mid_day, 'share_A': float(r[0])}
out['day_level_ok'] = float(r[0]) == 0.75 and float([w for f, t, w, p in links('ownership', mstart(st0.k)) if f == 'A'][0]) == 0.60


# ---------------------------------------------------------------- 4. figures: the same run on both structs
def run(st):
    base, meta = gen(st, N, 7)
    REC_TX = {x: 1 + st.acq_period(x) for x in (A, B)}
    parts, basis = [base], {}
    for x in (B, A):
        tbx = tb_from_claims(base, max_tx=REC_TX[x])
        lines, bs = acquisition_record(st, tbx, x)
        basis[x] = bs
        parts.append(record_claims(lines, st, x, st.acq_period(x), REC_TX[x]))
        imp = bs['goodwill_local'] * {A: 30, B: 25}[x] // 100
        parts.append(record_claims(impairment_record(st, x, imp), st, x, st.imp, 1 + st.imp))
    claims = np.concatenate(parts)
    con = duck(claims)
    eng, _ = read(con, st, RPS)
    tb = tb_from_claims(claims)
    ref = reference3.run_reference(st, tb, RPS)
    n, ex, cb = compare(eng, ref)
    brk = {x: acquisition_breaks(st, tb, x, REC_TX[x], claims) for x in (A, B)}
    div = engine3.dividend_breaks(st, tb)
    from collections import Counter
    sample = Counter((NODE_NAMES[k[0]], model3.acc_name(k[1]), k[2]) for k in ex).most_common(12)
    return dict(sample=sample, claims=claims, eng=eng, ref_cells=n, ref_exact_bad=len(ex), ref_cent_bad=len(cb), basis=basis, breaks=brk, div=div)


t0 = time.time()
R0 = run(st0)
R1 = run(stL)
out['run_s'] = round(time.time() - t0, 1)
out['claims'] = int(len(R0['claims']))
out['claims_identical'] = bool(np.array_equal(R0['claims'], R1['claims']))
out['original'] = {k: R0[k] for k in ('ref_cells', 'ref_exact_bad', 'ref_cent_bad')}
out['from_links'] = {k: R1[k] for k in ('ref_cells', 'ref_exact_bad', 'ref_cent_bad', 'sample')}
keys = set(R0['eng']) | set(R1['eng'])
out['cells_compared_original_vs_links'] = len(keys)
out['cells_different'] = sum(1 for k in keys if R0['eng'].get(k, 0) != R1['eng'].get(k, 0))
out['acquisition_records_identical'] = all(R0['basis'][x] == R1['basis'][x] for x in (A, B))
out['break_checks_identical'] = json.dumps(R0['breaks'], sort_keys=True, default=str) == json.dumps(R1['breaks'], sort_keys=True, default=str) \
    and json.dumps(R0['div'], sort_keys=True, default=str) == json.dumps(R1['div'], sort_keys=True, default=str)
# ---------------------------------------------------------------- 5. the platform engine on the same data (one engine)
# Round 3's claims are loaded into the store as ordinary claims and rates. Its events are frozen consolidation
# records, drafted by the platform engine from the claims and approved through ul.record_create: an acquisition
# (A), a step acquisition (B), two impairments, two equity transactions (A's partial sale, B's purchase from
# the NCI) and a loss of control (D). Engine.group reads all of it back and the one operator runs on it.
# Every node, account and month is compared exactly (Fractions, not cents) with round 3's independent reference.
from fractions import Fraction as F
from collections import defaultdict
from tests.gen import Gen
from tests.common import node as member_node
from ulp.consolidation import evaluate
from ulp.engine import Engine, rnd
t0 = time.time()
e = Engine(sess)
claims = R0['claims']
st = st0
PLAIN = {'avg': 'Revenue', 'close': 'Receivables'}
NAME = {2: 'IC_Revenue', 4: 'IC_Cost', 13: 'Dividend_Income', 14: 'Disposal_Proceeds', 15: 'Gain_on_Disposal',
        101: 'IC_Receivable', 102: 'IC_Payable', 200: 'Share_Capital', 201: 'Retained_Earnings', 202: 'Investment',
        203: 'Dividends_Declared', 213: 'Investment_Sold', 215: 'Investment_Bought_From_NCI',
        106: 'Goodwill', 107: 'FV_Uplift', 108: 'Deferred_Tax_Liability', 8: 'Goodwill_Impairment', 7: 'Share_of_Associates',
        9: 'NCI_Income', 11: 'Uplift_Depreciation', 12: 'Deferred_Tax_Credit', 16: 'Disposal_Net_Assets', 17: 'CTA_Recycled',
        18: 'Retained_Interest_FV_Gain', 19: 'NCI_Derecognised', 131: 'FV_Uplift_Acc_Dep', 132: 'DTL_Unwind',
        204: 'PreAcq_Earnings', 300: 'CTA', 301: 'IC_Diff_PL', 302: 'IC_Diff_BS', 303: 'NCI_Equity', 304: 'CTA',
        305: 'Consol_Equity_Adj', 306: 'Assoc_OCI', 308: 'Disposed_Ops_Transfer', 310: 'Acq_Investment_Diff',
        311: 'Ownership_Change_Equity', 314: 'IC_Diff_Dividend', 321: 'PrevHeld_Carrying', 322: 'Assoc_OCI_Recycled',
        323: 'PrevHeld_FV'}


def pname(a):
    if a in NAME:
        return NAME[a]
    return PLAIN[model3.acc_class(a)]


per = {m: e.pid['FY%d P%02d' % (YEAR, m)] for m in range(1, 13)}
per[0] = e.pprev[per[1]]
# rates: round 3's six-decimal rates, exactly; historical (equity at the opening) at the prior year end
rs = sess.one("select scenario_id from ul.scenario where tenant_id = ul.t() and purpose = 'rate_set'")
actor = sess.one("select principal_id from ul.principal where tenant_id = ul.t() order by display_name limit 1")
tx = sess.begin(actor, 'load', 'rates')
ucode = {v: k for k, v in e.unit_code.items()}
from decimal import Decimal
for c in range(1, len(CURS)):
    u = ucode[CURS[c]]
    h0 = [st.hist0[x] for x in st.hist0 if ENT_CUR[x] == c][0]
    vals = [(per[0], 'closing', st.closing[(c, 0)]), (per[0], 'historical', h0)]
    vals += [(per[m], typ, src[(c, m)]) for m in range(1, 13) for typ, src in (('closing', st.closing), ('average', st.avg))]
    for pid, typ, v in vals:
        sess.q("insert into ul.rate (tenant_id, rate_scenario_id, from_unit_id, to_unit_id, period_id, rate_type, value, tx_from) values (ul.t(), %s, %s, %s, %s, %s, %s, %s)",
               (rs, u, e.rep_unit, pid, typ, Decimal(v) / Decimal(10**6), tx))
sess.commit()
e = Engine(sess)
g = Gen(sess, e)
fv_retained = 0
for tx_, sc_, p_, x, a, q, *_r, v in claims.tolist():
    if a == 900:
        fv_retained += v
        continue
    if a in model3.REC:          # round 3's record lines: here the records are drafted and frozen below
        continue
    g.post(ENT[x], pname(a), v, per[1] if p_ == 0 else per[p_], flow='F_OPEN' if p_ == 0 else 'F_MVT',
           cp=('IC_' + ENT[q]) if q >= 0 else None)
n_posted = len(g.rows)
g.flush(); sess.commit()
e = Engine(sess)
SCN = e.scenario['Actual']
mem = {n: member_node(e, n) for n in ENT}
ADM, APR = [sess.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (n,)) for n in ('Admin', 'Approver')]


def record(kind, x, m, **kw):
    b, ln = e.draft_record(kind, SCN, mem[x], mem['P'], date(YEAR, m, 1), **kw)
    rid = sess.one("select ul.record_create(%s, 1, %s, %s, %s, %s, %s, %s, %s, %s)",
                   (kind, SCN, mem[x], mem['P'], date(YEAR, m, 1), json.dumps(b), json.dumps(ln), ADM, APR))
    sess.commit()
    return rid, b, ln


recs = {}
recs['B_step_acquisition'] = record('step_acquisition', 'B', st.d2, nci_measurement='full', nci_fv=st.nci_fv_B, prev_fv=st.fv_prev_B)
recs['A_acquisition'] = record('acquisition', 'A', st.d, uplift=st.uplift, tax_bp=st.tax_bp, uplift_life_months=st.life)
e = Engine(sess)
for x, pct in (('A', 30), ('B', 25)):
    gw = recs['A_acquisition' if x == 'A' else 'B_step_acquisition'][1]['goodwill_local']
    recs[x + '_impairment'] = record('impairment', x, st.imp, impairment=gw * pct // 100)
recs['A_equity_transaction'] = record('equity_transaction', 'A', st.k)
recs['B_equity_transaction'] = record('equity_transaction', 'B', st.e2)
recs['D_loss_of_control'] = record('loss_of_control', 'D', st.L, retained_fv=fv_retained)
e = Engine(sess)
p5 = dict(load_s=round(time.time() - t0, 1), claims_posted=n_posted)
# the records the platform drafted are round 3's records, line for line
tb_all = tb_from_claims(claims)
same = {}
for x, key in (('A', 'A_acquisition'), ('B', 'B_step_acquisition')):
    lines3, b3 = acquisition_record(st, tb_all, EID[x])
    want = defaultdict(int)
    for a, v in lines3.items():
        want[{205: 'PreAcq_Earnings', 206: 'Share_Capital', 207: 'Retained_Earnings', 209: 'Investment', 210: 'NCI_Equity',
              212: 'PrevHeld_FV', 106: 'Goodwill', 107: 'FV_Uplift', 108: 'Deferred_Tax_Liability'}[a]] += v
    got = defaultdict(int)
    for l_ in recs[key][2]:
        got[e.code[l_['account_id']]] += l_['amount']
    same[key] = dict(want) == dict(got)
p5['records_drafted_equal_round3'] = same
p5['records'] = {k: dict(kind=k.split('_', 1)[1], lines=len(v[2])) for k, v in recs.items()}
p5['breaks_after_records'] = {k: [c for c, b, x_, y_, d_ in sess.q("select * from ul.record_breaks(%s)", (v[0],)) if b] for k, v in recs.items()}
sess.commit()
# every node, account and month, exactly
ref = reference3.run_reference(st, tb_all, RPS)
refm = defaultdict(F)
for (n, a, P), v in ref.items():
    refm[(n, pname(a), P)] += v
NID_OF = {member_node(e, c): NID[NODE_OF[c]] for c in NODE_OF}
t1 = time.time()
got = defaultdict(F)
fl = lambda tag: e.flow[tag]
for P in RPS:
    G, cells, ctx = e.group(SCN, per[P])
    fx_open, facq = e.flow['F_OPEN'], e.flow['F_ACQ']

    def flow_rate(x, cp, f):
        if f == fx_open or cp == 0:
            return G.rc(x, 0)
        return G.rc(x, cp - 1) if f == facq else G.ra(x, cp)
    X, _ = evaluate(G, cells, P, fl, flow_rate)
    for (n, a, f, k), v in X.items():
        for anc in G.ancestors(n):
            if anc in NID_OF:
                c = e.code[a]
                got[(NID_OF[anc], 'CTA' if c == 'CTA_NCI_Reclass' else c, P)] += v   # round 3 compares them merged
p5['read_all_months_s'] = round(time.time() - t1, 1)
keys = set(k for k, v in got.items() if v) | set(k for k, v in refm.items() if v)
bad = [k for k in keys if got.get(k, F(0)) != refm.get(k, F(0))]
cent_bad = [k for k in keys if rnd(got.get(k, F(0))) != rnd(refm.get(k, F(0)))]
p5['cells_compared'] = len(keys)
p5['exact_mismatches'] = len(bad)
p5['cent_mismatches'] = len(cent_bad)
from collections import Counter
p5['mismatch_sample'] = Counter((NODE_NAMES[k[0]], k[1]) for k in bad).most_common(10)
p5['mismatch_months'] = sorted(Counter(k[2] for k in bad).items())
# the rounded read the platform serves, with its invariants
from tests.common import verify
t1 = time.time()
con_ = e.consolidate(SCN, per[12], member_node(e, 'TOTAL'))
p5['december_read_s'] = round(time.time() - t1, 2)
p5['december_tb_zero'] = sum(con_['tb'].values()) == 0
p5['cta_check'] = all(v[2] for v in con_['cta_check'].values())
out['platform_engine'] = p5
p5['pass'] = (p5['exact_mismatches'] == 0 and all(same.values()) and p5['december_tb_zero']
              and not any(p5['breaks_after_records'].values()))

out['pass'] = (out['structure_identical'] and out['ownership_at_matches_round3'] and out['day_level_ok'] and out['claims_identical'] and out['cells_different'] == 0
               and out['from_links']['ref_exact_bad'] == 0 and out['acquisition_records_identical'] and out['break_checks_identical']
               and out['core_unchanged'] and out['platform_engine']['pass'])
os.makedirs(os.path.join(os.path.dirname(HERE), 'results'), exist_ok=True)
json.dump(out, open(os.path.join(os.path.dirname(HERE), 'results', 't06_regression.json'), 'w'), indent=1, default=str)
print(json.dumps(out, indent=1, default=str))
sys.exit(0 if out['pass'] else 1)
