"""Consolidation records dated in an earlier fiscal year: opening balances, retained earnings, restatement.

Round 3's group (benchmark-gaps-3: an acquisition, a step acquisition from an associate, two impairments, a
partial sale, a purchase from the NCI and a loss of control, all in one year) is loaded with its year cut in two.
Round-3 month m is booked in calendar month m of a 12-month window that starts S months before FY2026, so its
first S months are FY2025 and the rest are FY2026. Every record is drafted by the platform from the claims at its
own date and frozen through ul.record_create, exactly as in t06 section 5. The engine then reads FY2026.

  S = 0   the whole year in FY2026 (t06's run; the baseline)
  S = 3   history in FY2025, the acquisition and the step acquisition in FY2026
  S = 6   acquisition and step acquisition in FY2025; impairments, partial sale, NCI purchase, loss of control in FY2026
  S = 11  every record in FY2025; FY2026 is one month

Independent check: round 3's reference (reference3.py, a month-by-month procedural close sharing no code with
the operator) is run once on the one-year data. A year cut changes only where P&L sits, so the expected FY2026
figures follow from it by a rule an accountant can state:
  P&L line                          reference(P) - reference(S)        (this year's P&L only)
  Retained_Earnings                 reference(P) + all P&L lines at S   (last year's P&L, NCI income included,
                                                                         closed into retained earnings)
  PreAcq_Earnings / RE, S < d only  an acquiree's earnings of a year before the acquisition year are retained
                                    earnings, on the acquiree's own nodes (the record eliminates them as such)
  everything else                   reference(P)
Every node, account and FY2026 month is compared exactly (Fractions), for each S.

Also checked, for S = 6:
  continuity    FY2026's opening (its F_OPEN flow) equals FY2025's December close, line by line, exactly
  restatement   a correction posted to FY2025 after the fact moves FY2026's opening retained earnings by exactly
                its translated amount and leaves FY2026 P&L alone (calc on read: a correction is a restatement)
  lock          with FY2025 locked (ul.data_lock), the same correction is refused
  cash flow     the cash flow identity holds for FY2026 with the records in FY2025

Runs on its own database (PGDATABASE, default lm9).
"""
import os, sys, json, time
os.environ.setdefault('PGDATABASE', 'lm9')
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, 'regression_ref'))
sys.path.insert(0, os.path.dirname(HERE))
from datetime import date
from decimal import Decimal
from fractions import Fraction as F
from collections import defaultdict, Counter
import numpy as np
import model3, reference3
from model3 import make_struct, EID, ENT, NID, NODE_NAMES, ENT_CUR, CURS, PE
from gen3 import gen, tb_from_claims
from engine3 import acquisition_record, impairment_record, record_claims
from tests.common import build, node as member_node, verify
from tests.gen import Gen
from ulp.consolidation import evaluate
from ulp.engine import Engine, rnd

N = int(os.environ.get('N_ROWS', 30))
st = make_struct()
A, B, D = EID['A'], EID['B'], EID['D']
SEG = {'P': 'Corporate', 'O1': 'Seg_Americas', 'O2': 'Seg_Americas', 'D': 'Seg_Americas', 'O3': 'Seg_Europe',
       'H': 'Seg_Europe', 'S': 'Seg_Europe', 'A': 'Seg_Canada', 'B': 'Seg_Europe'}
NODE_OF = {'TOTAL': 'Total_Group', **{'S_' + x: x for x in model3.SEGS[:-1]}, **{n: n for n in ENT}}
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
    return NAME[a] if a in NAME else PLAIN[model3.acc_class(a)]


# ---------------------------------------------------------------- round 3's claims and reference (no database)
t0 = time.time()
base, _ = gen(st, N, 7)
REC_TX = {x: 1 + st.acq_period(x) for x in (A, B)}
parts = [base]
for x in (B, A):
    lines, bs = acquisition_record(st, tb_from_claims(base, max_tx=REC_TX[x]), x)
    parts.append(record_claims(lines, st, x, st.acq_period(x), REC_TX[x]))
    imp = bs['goodwill_local'] * {A: 30, B: 25}[x] // 100
    parts.append(record_claims(impairment_record(st, x, imp), st, x, st.imp, 1 + st.imp))
claims = np.concatenate(parts)
tb_all = tb_from_claims(claims)
RPS = list(range(1, 13))
ref = reference3.run_reference(st, tb_all, RPS)
refm = defaultdict(F)
for (n, a, P), v in ref.items():
    refm[(n, pname(a), P)] += v
out = {'claims': int(len(claims)), 'reference_s': round(time.time() - t0, 1), 'runs': {}}


def load(S):
    """Load round 3 with its first S months in FY2025 and draft and freeze its records through the platform.
    Returns everything a test reads it with (t09 below; t11 reads it for the AI layer)."""
    R = {'S': S}

    def ym(m):                       # round-3 month -> (calendar year, month)
        k = m - S
        return (2026, k) if k >= 1 else (2025, 12 + k)

    def mdate(m):
        y, mm = ym(m)
        return date(y, mm, 1).isoformat()
    # structure as links, dates mapped (constant holdings from the outline, dated ones as links: as t06)
    entities = []
    for n in ENT:
        e = EID[n]
        cur = CURS[ENT_CUR[e]]
        if n in ('A', 'B', 'D', 'P'):
            entities.append((n, cur, None, None, None, SEG[n]))
        else:
            entities.append((n, cur, ENT[st.owner[e]], st.share0[e] / 10000, 'full', SEG[n]))
    outline = dict(entities=entities, locations={'R1': ['L1']}, ccs_per_entity=1, positions_per_cc=0, holding={n: True for n in ENT})
    s_ = lambda b: b / 10000
    dated = [('A', 'P', s_(7500), 'full', mdate(st.d), mdate(st.k), 'proportionate'),
             ('A', 'P', s_(6000), 'full', mdate(st.k), None, 'proportionate'),
             ('B', 'P', s_(3000), 'equity', None, mdate(st.d2), None),
             ('B', 'P', s_(6000), 'full', mdate(st.d2), mdate(st.e2), 'full'),
             ('B', 'P', s_(8000), 'full', mdate(st.e2), None, 'full'),
             ('D', 'P', s_(st.share0[D]), 'full', None, mdate(st.L), None),
             ('D', 'P', s_(st.retained_bp), 'equity', mdate(st.L), None, None)]
    ext_master = {'links': [{'type': 'ownership', 'from': f, 'to': t, 'weight': w,
                             'props': dict({'method': meth, 'voting': w}, **({'nci_measurement': nm} if nm else {})),
                             'from_date': fd, 'to_date': td} for f, t, w, meth, fd, td, nm in dated]}
    sess, e, _, core_same, L = build(f'prior-year-S{S}', outline, data=False, ext_master=ext_master)
    R['core_unchanged'] = core_same
    per = {m: e.pid['FY%d P%02d' % ym(m)] for m in range(1, 13)}
    per[0] = e.pprev[per[1]]
    rs = sess.one("select scenario_id from ul.scenario where tenant_id = ul.t() and purpose = 'rate_set'")
    actor = sess.one("select principal_id from ul.principal where tenant_id = ul.t() order by display_name limit 1")
    tx = sess.begin(actor, 'load', 'rates')
    ucode = {v: k for k, v in e.unit_code.items()}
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
        if a in model3.REC:
            continue
        g.post(ENT[x], pname(a), v, per[1] if p_ == 0 else per[p_], flow='F_OPEN' if p_ == 0 else 'F_MVT',
               cp=('IC_' + ENT[q]) if q >= 0 else None)
    g.flush(); sess.commit()
    e = Engine(sess)
    SCN = e.scenario['Actual']
    mem = {n: member_node(e, n) for n in ENT}
    ADM, APR = [sess.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (n,)) for n in ('Admin', 'Approver')]

    def record(kind, x, m, **kw):
        b, ln = e.draft_record(kind, SCN, mem[x], mem['P'], date(*ym(m), 1), **kw)
        rid = sess.one("select ul.record_create(%s, 1, %s, %s, %s, %s, %s, %s, %s, %s)",
                       (kind, SCN, mem[x], mem['P'], date(*ym(m), 1), json.dumps(b), json.dumps(ln), ADM, APR))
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
    R['records_in_fy2025'] = sorted(k for k, (rid, b, ln) in recs.items() if ym({'A': st.d, 'B': st.d2}.get(k[0]) if 'acq' in k else
                                    {'A_impairment': st.imp, 'B_impairment': st.imp, 'A_equity_transaction': st.k,
                                     'B_equity_transaction': st.e2, 'D_loss_of_control': st.L}[k])[0] == 2025)
    # the platform's records against round 3's: equity eliminated in total (an acquiree's earnings of an earlier
    # year are drafted as retained earnings, not pre-acquisition earnings), every other line equal
    same = {}
    for x, key in (('A', 'A_acquisition'), ('B', 'B_step_acquisition')):
        lines3, b3 = acquisition_record(st, tb_from_claims(claims, max_tx=REC_TX[EID[x]]), EID[x])
        merge = lambda c: 'Equity_eliminated' if c in ('PreAcq_Earnings', 'Retained_Earnings') else c
        want = defaultdict(int)
        for a, v in lines3.items():
            want[merge({205: 'PreAcq_Earnings', 206: 'Share_Capital', 207: 'Retained_Earnings', 209: 'Investment', 210: 'NCI_Equity',
                        212: 'PrevHeld_FV', 106: 'Goodwill', 107: 'FV_Uplift', 108: 'Deferred_Tax_Liability'}[a])] += v
        got = defaultdict(int)
        for l_ in recs[key][2]:
            got[merge(e.code[l_['account_id']])] += l_['amount']
        same[key] = {k: v for k, v in want.items() if v} == {k: v for k, v in got.items() if v}
    R['records_equal_round3'] = same
    R['breaks'] = {k: [c for c, b, x_, y_, d_ in sess.q("select * from ul.record_breaks(%s)", (v[0],)) if b] for k, v in recs.items()}
    sess.commit()
    return dict(R=R, sess=sess, e=e, per=per, ym=ym, recs=recs, same=same, core_same=core_same, SCN=SCN, mem=mem,
                ADM=ADM, APR=APR)


def run_split(S, extra=False):
    """Load round 3 with its first S months in FY2025, draft and freeze the records, read FY2026, compare."""
    L_ = load(S)
    R, sess, e, per, ym, recs, same, core_same, SCN = (L_[k] for k in ('R', 'sess', 'e', 'per', 'ym', 'recs', 'same', 'core_same', 'SCN'))
    ADM = L_['ADM']
    # expected FY2026 figures from the one-year reference
    acc_id = {c: a for a, c in e.code.items() if a in e.acls}
    is_pl = lambda c: e.acls[acc_id[c]]['cls'] in ('revenue', 'expense')
    rec_node = {x: st.lcp(NID['P'], NID[ENT[x]]) for x in (A, B)}

    def expected(P):
        exp = defaultdict(F)
        for (n, c, PP), v in refm.items():
            if PP != P:
                continue
            exp[(n, c)] += v
        if S:
            for (n, c, PP), v in refm.items():
                if PP == S and is_pl(c):
                    exp[(n, c)] -= v
                    exp[(n, 'Retained_Earnings')] += v
        for x in (A, B):
            d = st.acq_period(x)
            if S < d <= P:            # the acquiree's earnings of the earlier year are retained earnings
                X = sum((v * st.racq(x) for (ee, a, q, cp), v in tb_all.items()
                         if ee == x and 1 <= cp <= S and a in model3.ACC and (model3.acc_class(a) == 'avg' or a == 203)), F(0))
                for n in set(st.ancestors(NID[ENT[x]])) - set(st.ancestors(rec_node[x])):
                    exp[(n, 'PreAcq_Earnings')] -= X
                    exp[(n, 'Retained_Earnings')] += X
        return exp
    NID_OF = {member_node(e, c): NID[NODE_OF[c]] for c in NODE_OF}
    fl = lambda tag: e.flow[tag]

    def read(P_round3, by_flow=False):
        G, cells, ctx = e.group(SCN, per[P_round3])
        fopen, facq = e.flow['F_OPEN'], e.flow['F_ACQ']

        def flow_rate(x, cp, f):
            if f == fopen or cp < G.y0:
                return G.rc(x, G.y0 - 1)
            return G.rc(x, cp - 1) if f == facq else G.ra(x, cp)
        X, _ = evaluate(G, cells, ctx['P'], fl, flow_rate)
        got = defaultdict(F)
        for (n, a, f, k), v in X.items():
            for anc in G.ancestors(n):
                if anc in NID_OF:
                    c = e.code[a]
                    key = (NID_OF[anc], 'CTA' if c == 'CTA_NCI_Reclass' else c)
                    got[key + ((e.flow_code[f],) if by_flow else ())] += v
        return got, G, ctx
    t1 = time.time()
    bad, cells_n, mon = [], 0, Counter()
    for P in range(S + 1, 13):
        got, G, ctx = read(P)
        exp = expected(P)
        keys = {k for k, v in got.items() if v} | {k for k, v in exp.items() if v}
        cells_n += len(keys)
        for k in keys:
            if got.get(k, F(0)) != exp.get(k, F(0)):
                bad.append((P, NODE_NAMES[k[0]], k[1], float(got.get(k, F(0)) - exp.get(k, F(0)))))
                mon[P] += 1
    R['window_months'] = len(ctx['months'])
    R['first_month_of_fy2026'] = ctx['y0']
    R['read_s'] = round(time.time() - t1, 1)
    R['cells_compared'] = cells_n
    R['exact_mismatches'] = len(bad)
    R['mismatch_sample'] = bad[:12]
    TOTAL = member_node(e, 'TOTAL')
    con = e.consolidate(SCN, per[12], TOTAL)
    cf = e.cash_flow(con)
    R['december_invariants'] = verify(e, con, cf)
    R['december_cash_flow'] = {k: cf[k] for k in ('identity_ok', 'translation_rounding', 'operating', 'acquisitions_net_of_cash', 'disposals_net_of_cash', 'fx_on_cash')}
    R['december_cash_flow']['rounding_bound'] = len(con.get('ents', ())) * 2
    # where the CTA movement and the FX flows sit, by account and flow, to explain any gap between them
    brk = Counter()
    cta_set = set(e.by_role['cta'])
    for (en, a_, f_), v in con['lines'].items():
        fc_ = e.flow_code.get(f_)
        if a_ in cta_set or fc_ == 'F_FX':
            brk[(e.code.get(a_, a_) if hasattr(e, 'code') else a_, fc_)] += v
    R['december_cash_flow']['cta_and_fx_by_flow'] = sorted(((str(k[0]), k[1], v) for k, v in brk.items() if v), key=lambda t: (t[1] or '', t[0]))
    R['prior_year_records_skipped'] = con['prior_year_records']
    R['pass'] = (not bad and all(same.values()) and not any(R['breaks'].values()) and all(R['december_invariants'].values())
                 and not con['prior_year_records'] and core_same)
    if not extra:
        return R
    # ---- continuity: FY2026's opening (F_OPEN flow) is FY2025's December close, line by line
    tot = NID['Total_Group']
    close25, _, _ = read(S)
    open26, _, _ = read(S + 1, by_flow=True)
    want = defaultdict(F)
    for (n, c), v in close25.items():
        if n == tot:
            want['Retained_Earnings' if is_pl(c) else c] += v
    have = defaultdict(F)
    for (n, c, f), v in open26.items():
        if n == tot and f == 'F_OPEN':
            have[c] += v
    diffs = {c: float(have.get(c, F(0)) - want.get(c, F(0))) for c in set(want) | set(have) if have.get(c, F(0)) != want.get(c, F(0))}
    R['continuity'] = {'lines': len(set(want) | set(have)), 'exact_differences': diffs}
    if diffs:
        R['continuity']['first_month_by_flow'] = {c: {f: float(v) for (n, c2, f), v in open26.items() if n == tot and c2 == c and v}
                                                  for c in diffs}
        R['continuity']['close'] = {c: float(want.get(c, 0)) for c in diffs}
        G26, cells26, ctx26 = e.group(SCN, per[S + 1])
        R['continuity']['acquisition_month'] = {e.code[x]: d for x, d in G26.acq.items()}
        R['continuity']['y0'] = G26.y0
    # ---- restatement: a FY2025 correction after the fact (H is 80% held, EUR)
    before, _, _ = read(12)
    m_corr = S - 1
    amt = 1_234_567
    g = Gen(sess, e)
    g.post('H', 'Revenue', -amt, per[m_corr], flow='F_MVT')
    g.post('H', 'Receivables', amt, per[m_corr], flow='F_MVT')
    g.flush(); sess.commit()
    e = Engine(sess)
    after, G, _ = read(12)
    dlt = {c: after.get((tot, c), F(0)) - before.get((tot, c), F(0)) for (n, c) in set(after) | set(before) if n == tot}
    dlt = {c: v for c, v in dlt.items() if v}
    Hx = EID['H']
    r_avg, r_close = st.ra(Hx, m_corr), st.rc(Hx, 12)
    nci = 1 - F(st.share0[Hx], 10000)
    want = {'Retained_Earnings': -amt * r_avg * (1 - nci),     # the group's share of last year's profit
            'Receivables': amt * r_close}
    # NCI equity is the NCI's share of net assets at the closing rate; CTA takes the translation difference
    want['NCI_Equity'] = -nci * amt * r_close
    R['restatement'] = {'posted_to': 'FY%d P%02d' % ym(m_corr), 'entity': 'H (80%)', 'amount_local': amt,
                        'changed_lines_at_total': {c: float(v) for c, v in sorted(dlt.items())},
                        'fy2026_pl_unchanged': not any(is_pl(c) for c in dlt)}
    ok = all(dlt.get(c, F(0)) == v for c, v in want.items())
    rest = sum(v for c, v in dlt.items() if c not in want)
    R['restatement']['exact'] = ok and rest == -sum(want.values())        # the remainder is CTA, and the TB balances
    R['restatement']['other_lines'] = sorted(c for c in dlt if c not in want)
    # ---- lock: FY2025 locked, the same correction is refused
    lock_tx = sess.begin(ADM, 'config', 'FY2025 closed')
    for m in range(1, S + 1):
        sess.q("insert into ul.data_lock (tenant_id, scenario_id, period_id, entity_id, level, reason, tx_from) values (ul.t(), %s, %s, null, 'all', 'FY2025 closed', %s)",
               (SCN, per[m], lock_tx))
    sess.commit()
    g = Gen(sess, e)
    g.post('H', 'Revenue', -amt, per[m_corr], flow='F_MVT')
    g.post('H', 'Receivables', amt, per[m_corr], flow='F_MVT')
    try:
        g.flush(); sess.commit()
        R['lock_refuses_correction'] = False
    except Exception as ex:
        sess.rollback()
        R['lock_refuses_correction'] = 'locked' in str(ex)
    R['cash_flow_fy2026'] = {k: cf[k] for k in ('identity_ok', 'rounding_small', 'acquisitions_net_of_cash', 'disposals_net_of_cash', 'translation_rounding')}
    R['pass'] = R['pass'] and not diffs and R['restatement']['exact'] and R['restatement']['fy2026_pl_unchanged'] and R['lock_refuses_correction']
    return R


if __name__ == '__main__':
  for S in [int(x) for x in os.environ.get('SPLITS', '0,3,4,5,6,11').split(',')]:
      t0 = time.time()
      out['runs'][S] = run_split(S, extra=(S == 6))
      out['runs'][S]['run_s'] = round(time.time() - t0, 1)
      print(S, json.dumps(out['runs'][S], default=str)[:600], flush=True)
  out['pass'] = all(r['pass'] for r in out['runs'].values())
  os.makedirs(os.path.join(os.path.dirname(HERE), 'results'), exist_ok=True)
  json.dump(out, open(os.path.join(os.path.dirname(HERE), 'results', 't09_prior_year.json'), 'w'), indent=1, default=str)
  print(json.dumps({'pass': out['pass']}))
  sys.exit(0 if out['pass'] else 1)
