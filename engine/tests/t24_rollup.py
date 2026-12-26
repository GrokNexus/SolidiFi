"""Decision 133: rollups (phase G0.6 of the grid, design mode and formula plan, Pentatope's "Roll up first and then
finish the grid", 2026-12-26 09:52).

A grid cell often stands for many cells of the ledger. Each account says how they fold into one: sum, avg, min, max,
none (missing unless one cell is under it), or recalculate (the account's rule worked again from the folded values of
what it reads, so a margin percent is total margin over total revenue at every level, never a sum of percents). One
dimension can fold another way first (agg_override, a pack's agg_by). Checked on every route ledger.pivot has: the
trial-balance totals, the claims and the calculation cache, at cost centre, entity, entity group and all-entity level,
with Account in rows and in columns. Every expected value is worked out here from the inputs with this file's own
rounding, never read back from the engine. Synthetic data only."""
import sys, json, random
from fractions import Fraction as Fr
from collections import defaultdict
sys.path.insert(0, __import__('os').environ.get('UL_ROOT', '.'))
from tests.common import *
from tests.t01_dayone import OUT
from tests.t18_capability_gaps import Writer, logins
from ulp.pack import Loader
from ulp.rules import Calc, Catalog, compile_source, CompileError, cache_views

RESULTS = 'results'
ENTS = ['OpsUS', 'OpsEU', 'OpsUK']
PAIR = ['OpsEU', 'OpsUK']               # two entities in two currencies: counts add up across them, amounts do not
MONTHS = ['FY2026 P01', 'FY2026 P02']
ALLM = [f'FY2026 P{i:02d}' for i in range(1, 7)]   # decision 134: two quarters
TIMED = [('R_Cash', 'last'), ('R_Open', 'first'), ('R_AvgHead', 'average'), ('R_DayBal', 'average_days')]
RULES = {
    'r_gm': ('R_GM', 'R_Rev - R_Cost', None),
    'r_gmpct': ('R_GMPct', 'divide(R_GM, R_Rev)', 'recalculate'),
    'r_cap': ('R_Cap', 'min(divide(R_GM, R_Rev), 30%)', 'recalculate'),
    'r_gap': ('R_Gap', 'R_Cap - R_GMPct', 'recalculate'),
}


def src(code):
    tgt, body, ro = RULES[code]
    return f'rule {code} "decision 133 test"\n  model Opex\n  {tgt} = {body}\n' + (f'  rollup {ro}\n' if ro else '') + 'end'


def he(x):
    """Half-even to a whole number (Python's round on a Fraction)."""
    return round(Fr(x))


def pct(v):
    """A ratio as a PCT amount (scale 4, percent): 0.355 is 355000."""
    return None if v is None else he(v * 100 * 10 ** 4)


def setup():
    s, e, g, same, L = build('g0rollup', OUT, clearance='restricted', data=False)
    P = s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = 'Admin'")
    Lx = Loader(s, actor=P); Lx.app = 1
    money_in, money_calc = ['R_Rev', 'R_Cost'], ['R_GM']
    ratio_calc = ['R_GMPct', 'R_Cap', 'R_Gap']
    stats = [('R_Head', 'avg', None), ('R_Peak', 'max', None), ('R_Low', 'min', None), ('R_HeadBy', 'sum', {'CostCentre': 'avg'})]
    Lx.apply({'members': {'Account': [{'code': c, 'class': 'expense'} for c in money_in + money_calc] +
                          # R_GMPct says none as a member: its rule's rollup clause wins
                          [{'code': c, 'class': 'statistical', 'measure': 'ratio', 'unit': 'PCT', 'agg': 'none'} for c in ratio_calc] +
                          [{'code': 'R_Rate', 'class': 'statistical', 'measure': 'ratio', 'unit': 'PCT', 'agg': 'none'}] +
                          [dict({'code': c, 'class': 'statistical', 'measure': 'count', 'unit': 'EA', 'time': 'last', 'agg': a},
                                **({'agg_by': by} if by else {})) for c, a, by in stats] +
                          [{'code': 'R_Cash', 'class': 'asset'}] +
                          [{'code': t, 'class': 'statistical', 'measure': 'count', 'unit': 'EA', 'time': tb} for t, tb in TIMED[1:]]},
              'links': [{'type': 'account_rollup', 'from': c, 'to': 'STAT'} for c in ratio_calc + ['R_Rate'] + [x[0] for x in stats] + [t for t, _ in TIMED[1:]]] +
                       [{'type': 'account_rollup', 'from': 'R_Cash', 'to': 'Assets'}] +
                       [{'type': 'account_rollup', 'from': c, 'to': 'Below_Line'} for c in money_in + money_calc],
              'model_accounts': {'Opex': {'input': money_in + ['R_Rate'] + [x[0] for x in stats] + [t for t, _ in TIMED], 'calc': money_calc + ratio_calc}}},
             'rollup accounts')
    s.commit()
    return s, P


def main():
    R = {}
    s, P = setup()
    cat = Catalog(s, 1)

    def refused(body, needle, ro='recalculate', tgt='R_GMPct'):
        try:
            compile_source(f'rule x "t"\n  model Opex\n  {tgt} = {body}\n  rollup {ro}\nend', cat)
            return False
        except CompileError as x:
            return any(needle in er['message'] for er in x.errors)
    ok_avg = compile_source('rule x "t"\n  model Opex\n  R_GMPct = divide(R_GM, R_Rev)\n  rollup avg\nend', cat)[0]['compiled']
    plain = compile_source('rule x "t"\n  model Opex\n  R_GMPct = divide(R_GM, R_Rev)\nend', cat)[0]['compiled']
    R['compile'] = dict(
        recalc_needs_own_cell=refused('divide(R_GM, R_Rev[period = prior(1)])', 'another cell or period'),
        recalc_no_time_functions=refused('divide(movingsum(R_GM, 3), R_Rev)', 'movingsum()'),
        first_waits_for_hierarchy=refused('divide(R_GM, R_Rev)', 'hierarchy rows', ro='first'),
        unknown_rollup=refused('divide(R_GM, R_Rev)', 'rollup is one of', ro='median'),
        rollup_kept=ok_avg.get('rollup') == 'avg',
        no_clause_no_key='rollup' not in plain,
    )
    try:
        Lp = Loader(s, actor=P); Lp.app = 1
        Lp.apply({'members': {'Account': [{'code': 'R_Bad', 'class': 'statistical', 'agg': 'first'}]}}, 'bad agg')
        R['compile']['pack_refuses_first'] = False
    except ValueError as x:
        R['compile']['pack_refuses_first'] = 'not supported yet' in str(x)
        s.rollback()
    Ld = Loader(s, actor=P); Ld.app = 1
    Ld.apply({'definitions': [{'kind': 'rule', 'code': k, 'lang': 'ulr', 'source': src(k)} for k in RULES]}, 'rollup rules')
    s.commit()
    # ---- inputs: three entities (USD, EUR, GBP), their four cost centres, two months
    e = Engine(s)
    W = Writer(s, e)
    cur = {e.code[m]: e.unit_code[u] for m, u in e.entity_currency().items()}
    ccs = {en: sorted(r[0] for r in s.q("""select m.code from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                                          where m.tenant_id = ul.t() and d.code = 'CostCentre' and m.code like %s""", (f'CC_{en}_%',)))[:4]
           for en in ENTS}
    rnd_ = random.Random(133)
    I = defaultdict(dict)          # account -> (entity, cc, month) -> amount in minor units
    gaps = {('R_Cash', 0, 'FY2026 P03'), ('R_Open', 1, 'FY2026 P01'), ('R_AvgHead', 2, 'FY2026 P02'), ('R_DayBal', 3, 'FY2026 P05')}
    for en in ENTS:
        for per in ALLM:
            for j, cc in enumerate(ccs[en]):
                for a, _ in TIMED:                                     # decision 134: a gap in each, at a month that matters
                    if (a, j, per) in gaps:
                        continue
                    v = (rnd_.randint(1_000, 90_000) * 100 + rnd_.randint(0, 99)) if a == 'R_Cash' else rnd_.randint(1, 60) * 10 ** e_scale(s, 'EA')
                    I[a][(en, cc, per)] = v
                    W.add('Opex', 'Plan', per, en, a, v, cur[en] if a == 'R_Cash' else 'EA', {'CostCentre': cc})
                rev = rnd_.randint(20_000, 90_000) * 100 + rnd_.randint(0, 99)
                I['R_Rev'][(en, cc, per)] = rev
                W.add('Opex', 'Plan', per, en, 'R_Rev', rev, cur[en], {'CostCentre': cc})
                if j != 3 or per != 'FY2026 P02':                   # one cost centre with no cost: margin is the revenue
                    cost = rnd_.randint(5_000, 80_000) * 100 + rnd_.randint(0, 99)
                    I['R_Cost'][(en, cc, per)] = cost
                    W.add('Opex', 'Plan', per, en, 'R_Cost', cost, cur[en], {'CostCentre': cc})
                for a in ('R_Head', 'R_Peak', 'R_Low', 'R_HeadBy'):
                    if a == 'R_Head' and j == 2:                      # a missing cell is left out of an average, not read as 0
                        continue
                    v = rnd_.randint(1, 40) * 10 ** e_scale(s, 'EA')
                    I[a][(en, cc, per)] = v
                    W.add('Opex', 'Plan', per, en, a, v, 'EA', {'CostCentre': cc})
                if en != 'OpsEU' or j == 0:                          # OpsEU has one rate cell, the others four
                    v = rnd_.randint(1_000, 99_000)
                    I['R_Rate'][(en, cc, per)] = v
                    W.add('Opex', 'Plan', per, en, 'R_Rate', v, 'PCT', {'CostCentre': cc})
    W.flush('rollup inputs')
    s.commit()
    e = Engine(s)
    Pz, C = logins(s, e, ('Admin', 'Approver'))
    s.q("update ul.principal set clearance = 'restricted' where tenant_id = ul.t() and display_name = 'Approver'"); s.commit()
    ap = C['Approver']
    CCG = ccs['OpsUS'][:2]                 # a cost centre group below the entity
    TACC = [t for t, _ in TIMED] + ['R_Cost', 'R_Rate']
    stat_accts = ['R_Head', 'R_Peak', 'R_Low', 'R_HeadBy', 'R_Rate', 'R_Cost']
    span = {'from': MONTHS[0], 'to': MONTHS[1]}
    grids = [
        dict(kind='grid', code='st_tb', source='ledger', scenarios=['Plan'], **span, rows=['Entity', 'Account'], columns='Period',
             filters={'Account': stat_accts, 'Entity': ENTS}),
        dict(kind='grid', code='st_claims', source='ledger', read='claims', scenarios=['Plan'], **span, rows=['Entity', 'Account'], columns='Period',
             filters={'Account': stat_accts, 'Entity': ENTS}),
        dict(kind='grid', code='st_cc', source='ledger', scenarios=['Plan'], **span, rows=['Entity', 'CostCentre', 'Account'], columns='Period',
             filters={'Account': stat_accts, 'Entity': ENTS}),
        dict(kind='grid', code='st_pair', source='ledger', scenarios=['Plan'], **span, rows=['Account'], columns='Period',
             filters={'Account': ['R_Head', 'R_HeadBy', 'R_Peak'], 'Entity': PAIR}),
        dict(kind='grid', code='gm_cc', source='calculated', model='Opex', scenarios=['Plan'], **span, rows=['Entity', 'CostCentre', 'Account'],
             columns='Period', filters={'Account': ['R_GMPct', 'R_Cap', 'R_Gap'], 'Entity': ENTS}, page_size=1000),
        dict(kind='grid', code='gm_ent', source='calculated', model='Opex', scenarios=['Plan'], **span, rows=['Entity', 'Account'],
             columns='Period', filters={'Account': ['R_GMPct', 'R_GM', 'R_Cap', 'R_Gap'], 'Entity': ENTS}),
        dict(kind='grid', code='gm_ccg', source='calculated', model='Opex', scenarios=['Plan'], **span, rows=['Account'],
             columns='Period', filters={'Account': ['R_GMPct', 'R_Gap'], 'Entity': ['OpsUS'], 'CostCentre': CCG}),
        dict(kind='grid', code='gm_all', source='calculated', model='Opex', scenarios=['Plan'], **span, rows=['Account'],
             columns='Period', filters={'Account': ['R_GMPct']}),
        dict(kind='grid', code='gm_cols', source='calculated', model='Opex', scenarios=['Plan'], **{'from': MONTHS[0], 'to': MONTHS[0]},
             rows=['Entity'], columns=['Account'], filters={'Account': ['R_GMPct', 'R_GM'], 'Entity': ENTS}),
        # decision 134: months folded by each account's time balance, into quarter columns or the whole range
        dict(kind='grid', code='tq', source='ledger', scenarios=['Plan'], **{'from': ALLM[0], 'to': ALLM[-1]}, period_grain='quarter',
             rows=['Entity', 'Account'], columns='Period', filters={'Account': TACC, 'Entity': ENTS}),
        dict(kind='grid', code='tq_claims', source='ledger', read='claims', scenarios=['Plan'], **{'from': ALLM[0], 'to': ALLM[-1]},
             period_grain='quarter', rows=['Entity', 'Account'], columns='Period', filters={'Account': TACC, 'Entity': ENTS}),
        dict(kind='grid', code='trange', source='ledger', scenarios=['Plan'], **{'from': ALLM[0], 'to': ALLM[-1]},
             rows=['Entity', 'Account'], columns='Scenario', filters={'Account': TACC, 'Entity': ENTS}),
        dict(kind='grid', code='gq', source='calculated', model='Opex', scenarios=['Plan'], **{'from': ALLM[0], 'to': ALLM[-1]},
             period_grain='quarter', rows=['Entity', 'Account'], columns='Period', filters={'Account': ['R_GMPct', 'R_GM'], 'Entity': ENTS}),
        dict(kind='grid', code='tq_form', source='ledger', scenarios=['Plan'], **{'from': ALLM[0], 'to': ALLM[-1]}, period_grain='quarter',
             rows=['Entity', 'CostCentre', 'Account'], columns='Period', writable={'model': 'Opex', 'accounts': ['R_Cost']}),
    ]
    Lg = Loader(s, actor=P); Lg.app = 1
    Lg.apply({'definitions': grids}, 'rollup grids')
    s.commit()
    e = Engine(s)
    c = Calc(e, 'Plan')
    cache_views(e, 'Plan')
    s.commit()

    def piv(code):
        rows = ap.execute("select row_key, cells, cell_states, read_from from ledger.pivot(%s, '{}', '[]', 1, 1000)", (code,)).fetchall()
        ap.commit()
        return rows

    def cells(rows, keys):
        out = {}
        for rk, cl, st, rf in rows:
            for ck in st:                      # rows of one key in several units: a value is never covered by another row's gap
                key = tuple(rk.get(k) for k in keys) + (ck,)
                if out.get(key, (None, 'missing'))[1] == 'missing':
                    out[key] = (None if cl.get(ck) is None else int(cl[ck]), st[ck]['state'])
        return out

    # ---- expected values, worked here
    def fold(a, vals):
        vals = [v for v in vals if v is not None]
        if not vals:
            return None
        if a in ('R_Cost', 'R_GM'):
            return sum(vals)
        if a == 'R_Head':
            return he(Fr(sum(vals), len(vals)))
        if a == 'R_Peak':
            return max(vals)
        if a == 'R_Low':
            return min(vals)
        if a == 'R_Rate':
            return vals[0] if len(vals) == 1 else None
        raise KeyError(a)

    def by_cc_then_sum(cells_):     # R_HeadBy: average over cost centres first (rounded), then sum over entities
        per_ent = defaultdict(list)
        for (en, cc), v in cells_:
            per_ent[en].append(v)
        return sum(he(Fr(sum(v), len(v))) for v in per_ent.values())

    def leaves(a, ents, per, cc=None):
        return [((en, k[1]), v) for k, v in I[a].items() for en in [k[0]] if en in ents and k[2] == per and (cc is None or k[1] == cc)]

    def exp_stat(a, ents, per, cc=None):
        lv = leaves(a, ents, per, cc)
        if not lv:
            return None
        if a == 'R_HeadBy':
            return by_cc_then_sum(lv)
        return fold(a, [v for _, v in lv])

    def gm(en, cc, per):
        rev = I['R_Rev'].get((en, cc, per))
        cost = I['R_Cost'].get((en, cc, per))
        return None if rev is None and cost is None else (rev or 0) - (cost or 0)

    def ratios(ents, per, cc=None):
        units = {cur[en] for en in ents}
        if len(units) > 1:
            return None, None, None
        cs = None if cc is None else ([cc] if isinstance(cc, str) else cc)
        g_ = sum(gm(en, c_, per) for en in ents for c_ in ccs[en] if cs is None or c_ in cs)
        r_ = sum(I['R_Rev'][(en, c_, per)] for en in ents for c_ in ccs[en] if cs is None or c_ in cs)
        p = Fr(g_, r_)
        cap = min(p, Fr(30, 100))
        return pct(p), pct(cap), pct(cap - p)

    # ---- trial-balance route, claims route, cost centre level, USD group
    tb, cl_ = piv('st_tb'), piv('st_claims')
    gtb = cells(tb, ('Entity', 'Account'))
    bad = []
    for en in ENTS:
        for a in stat_accts:
            for per in MONTHS:
                want = exp_stat(a, [en], per)
                got = gtb.get((en, a, per))
                if (got[0] if got else None) != want:
                    bad.append((en, a, per, want, got))
    R['entity_level'] = dict(read_from=tb[0][3] if tb else None, cells=len(gtb), wrong=bad[:6],
                             ok=not bad and bool(tb) and tb[0][3] == 'tb_total' and len(gtb) == len(ENTS) * len(stat_accts) * len(MONTHS))
    R['none_missing_when_several'] = dict(OpsUS=gtb.get(('OpsUS', 'R_Rate', MONTHS[0])), OpsEU=gtb.get(('OpsEU', 'R_Rate', MONTHS[0])),
                                         ok=gtb.get(('OpsUS', 'R_Rate', MONTHS[0])) == (None, 'missing')
                                         and gtb.get(('OpsEU', 'R_Rate', MONTHS[0]), (None,))[0] == I['R_Rate'][('OpsEU', ccs['OpsEU'][0], MONTHS[0])])
    R['claims_route_same'] = cells(cl_, ('Entity', 'Account')) == gtb and cl_[0][3] == 'claims'
    gcc = cells(piv('st_cc'), ('Entity', 'CostCentre', 'Account'))
    bad = [(k, v, I[k[2]].get((k[0], k[1], k[3]))) for k, v in gcc.items() if v[0] != I[k[2]].get((k[0], k[1], k[3]))]
    R['cost_centre_level_is_the_input'] = dict(cells=len(gcc), wrong=bad[:4], ok=not bad and len(gcc) > 50)
    gusd = cells(piv('st_pair'), ('Account',))
    bad = [(a, per, exp_stat(a, PAIR, per), gusd.get((a, per))) for a in ('R_Head', 'R_HeadBy', 'R_Peak') for per in MONTHS
           if (gusd.get((a, per)) or (None,))[0] != exp_stat(a, PAIR, per)]
    plain = {p: sum(v for _, v in leaves('R_HeadBy', PAIR, p)) for p in MONTHS}
    R['group_level'] = dict(cells=len(gusd), wrong=bad, ok=not bad and len(gusd) == 6
                            and all(gusd[('R_HeadBy', p)][0] != plain[p] for p in MONTHS))
    # ---- calculated: margin percent recalculated at every level
    gc = piv('gm_cc')
    lc = cells(gc, ('Entity', 'CostCentre', 'Account'))
    eng = {}
    for m, a, k, pid, amt, how in c.rows('Opex'):
        if a in ('R_GMPct', 'R_Cap', 'R_Gap'):
            eng[(e.code[k[0]], e.code.get(k[2]), a, e.periods[c.pidx[pid]][1])] = amt
    bad = []
    for en in ENTS:
        for cc in ccs[en]:
            for per in MONTHS:
                for a, want in zip(('R_GMPct', 'R_Cap', 'R_Gap'), ratios([en], per, cc)):
                    got = (lc.get((en, cc, a, per)) or (None,))[0]
                    if got != want or eng.get((en, cc, a, per)) != want:
                        bad.append((en, cc, a, per, want, got, eng.get((en, cc, a, per))))
    R['cost_centre_margin_equals_engine'] = dict(cells=len(lc), wrong=bad[:4], ok=not bad and len(lc) == len(ENTS) * 4 * 3 * len(MONTHS),
                                                 only_asked_accounts=all(rk['Account'] in ('R_GMPct', 'R_Cap', 'R_Gap') for rk, *_ in gc))
    ge = cells(piv('gm_ent'), ('Entity', 'Account'))
    bad = []
    for en in ENTS:
        for per in MONTHS:
            p_, cap_, gap_ = ratios([en], per)
            want = {'R_GMPct': p_, 'R_Cap': cap_, 'R_Gap': gap_, 'R_GM': sum(gm(en, c_, per) for c_ in ccs[en])}
            for a, w in want.items():
                if (ge.get((en, a, per)) or (None,))[0] != w:
                    bad.append((en, a, per, w, ge.get((en, a, per))))
    summed = sum(lc.get((ENTS[1], cc, 'R_GMPct', MONTHS[0]), (0,))[0] or 0 for cc in ccs[ENTS[1]])
    R['entity_margin_recalculated'] = dict(cells=len(ge), wrong=bad[:4], ok=not bad and len(ge) == len(ENTS) * 4 * len(MONTHS),
                                           not_a_sum_of_percents=ge[(ENTS[1], 'R_GMPct', MONTHS[0])][0] != summed)
    gu = cells(piv('gm_ccg'), ('Account',))
    bad = [(a, per, w, gu.get((a, per))) for per in MONTHS for a, w in (('R_GMPct', ratios(['OpsUS'], per, CCG)[0]), ('R_Gap', ratios(['OpsUS'], per, CCG)[2]))
           if (gu.get((a, per)) or (None,))[0] != w]
    R['cost_centre_group_margin_recalculated'] = dict(wrong=bad, ok=not bad and len(gu) == 4)
    ga = piv('gm_all')
    gal = cells(ga, ('Account',))
    R['two_currencies_make_no_ratio'] = dict(cells={str(k): v for k, v in gal.items()}, ok=bool(gal) and all(v == (None, 'missing') for v in gal.values())
                                             and all('R_GMPct' not in json.dumps(cl) or cl == {} for _, cl, _, _ in ga))
    gk = cells(piv('gm_cols'), ('Entity',))
    bad = [(en, gk.get((en, 'R_GMPct')), ratios([en], MONTHS[0])[0]) for en in ENTS if (gk.get((en, 'R_GMPct')) or (None,))[0] != ratios([en], MONTHS[0])[0]]
    R['account_in_columns'] = dict(wrong=bad, ok=not bad and len(gk) == 2 * len(ENTS))
    # ---- decision 134: months, each ledger cell by its time balance first, then the cells add (or fold their own way)
    days = {lbl: d for lbl, d in s.q("select label, ends - starts + 1 from ul.period where tenant_id = ul.t() and grain = 'period'")}
    tbal = dict(TIMED + [('R_Cost', 'flow'), ('R_Rate', 'last'), ('R_Rev', 'flow')])

    def tfold(a, en, cc, months):
        vals = [(m, I[a].get((en, cc, m))) for m in months]
        tb = tbal[a]
        if tb == 'flow':
            xs = [v for _, v in vals if v is not None]
            return sum(xs) if xs else None
        if tb == 'last':
            return vals[-1][1]
        if tb == 'first':
            return vals[0][1]
        xs = [(m, v) for m, v in vals if v is not None]
        if not xs:
            return None
        if tb == 'average':
            return he(Fr(sum(v for _, v in xs), len(xs)))
        return he(Fr(sum(v * days[m] for m, v in xs), sum(days[m] for m, _ in xs)))

    def texp(a, en, months):
        per_cc = [tfold(a, en, cc, months) for cc in ccs[en]]
        if a == 'R_Rate':
            present = [v for v in per_cc if v is not None]
            return present[0] if len([cc for cc in ccs[en] if any((en, cc, m) in I[a] for m in months)]) == 1 and present else None
        xs = [v for v in per_cc if v is not None]
        return sum(xs) if xs else None
    Q = {'FY2026 Q1': ALLM[:3], 'FY2026 Q2': ALLM[3:]}
    gq_ = cells(piv('tq'), ('Entity', 'Account'))
    bad = [(en, a, q, texp(a, en, ms), gq_.get((en, a, q))) for en in ENTS for a in TACC for q, ms in Q.items()
           if (gq_.get((en, a, q)) or (None,))[0] != texp(a, en, ms)]
    naive = sum(I['R_Cash'].get((ENTS[0], cc, m), 0) for cc in ccs[ENTS[0]] for m in Q['FY2026 Q1'])
    R['quarter_columns'] = dict(cells=len(gq_), wrong=bad[:6], ok=not bad and len(gq_) == len(ENTS) * len(TACC) * 2,
                                balance_not_added_over_months=gq_[(ENTS[0], 'R_Cash', 'FY2026 Q1')][0] != naive)
    R['quarter_claims_route_same'] = cells(piv('tq_claims'), ('Entity', 'Account')) == gq_
    gr_ = cells(piv('trange'), ('Entity', 'Account'))
    bad = [(en, a, texp(a, en, ALLM), gr_.get((en, a, 'Plan'))) for en in ENTS for a in TACC if (gr_.get((en, a, 'Plan')) or (None,))[0] != texp(a, en, ALLM)]
    R['range_without_period'] = dict(cells=len(gr_), wrong=bad[:6], ok=not bad and len(gr_) == len(ENTS) * len(TACC))

    def qratio(en, ms):
        g_ = sum(gm(en, c_, m) for c_ in ccs[en] for m in ms)
        r_ = sum(I['R_Rev'][(en, c_, m)] for c_ in ccs[en] for m in ms)
        return pct(Fr(g_, r_)), g_
    gg = cells(piv('gq'), ('Entity', 'Account'))
    bad = [(en, q, qratio(en, ms), gg.get((en, 'R_GMPct', q)), gg.get((en, 'R_GM', q))) for en in ENTS for q, ms in Q.items()
           if (gg.get((en, 'R_GMPct', q)) or (None,))[0] != qratio(en, ms)[0] or (gg.get((en, 'R_GM', q)) or (None,))[0] != qratio(en, ms)[1]]
    R['quarter_margin_total_over_total'] = dict(wrong=bad[:4], ok=not bad and len(gg) == len(ENTS) * 2 * 2)
    try:
        piv('tq_form')
        R['form_refuses_quarters'] = False
    except Exception as x:
        ap.rollback()
        R['form_refuses_quarters'] = 'period_grain is for reading grids' in str(x)
    tf = lambda *a: s.one("select ul.time_fold(%s, %s, %s::numeric[], %s::int[], %s, %s, %s::int[])", a)
    R['time_skip'] = dict(
        last_missing_is_missing=tf('last', 'none', [5, 6], [1, 2], 1, 3, [31, 28, 31]) is None,
        last_skips_missing=tf('last', 'missing', [5, 6], [1, 2], 1, 3, [31, 28, 31]) == 6,
        first_skips_zero=tf('first', 'zeros', [0, 7], [1, 2], 1, 3, [31, 28, 31]) == 7,
        last_skips_both=tf('last', 'missing_and_zeros', [4, 0], [1, 2], 1, 3, [31, 28, 31]) == 4,
        average_leaves_out_missing=tf('average', 'none', [1, 2], [1, 3], 1, 3, [31, 28, 31]) == 2,
        none_one_month_only=tf('none', 'none', [4], [2], 1, 3, [31, 28, 31]) is None and tf('none', 'none', [4], [2], 2, 2, [31, 28, 31]) == 4)
    R['no_float_leaves'] = floats([tb, cl_, gc, ga]) == 0
    return R


def e_scale(s, code, _c={}):
    if code not in _c:
        _c[code] = s.one("select scale from ul.unit where tenant_id = ul.t() and code = %s", (code,))
    return _c[code]


def floats(x):
    if isinstance(x, float):
        return 1
    if isinstance(x, (list, tuple)):
        return sum(floats(v) for v in x)
    if isinstance(x, dict):
        return sum(floats(v) for v in x.values())
    return 0


if __name__ == '__main__':
    R = main()
    print('rollup', json.dumps(R, default=str)[:3000], flush=True)
    sys.exit(finish(R, f'{RESULTS}/t24_rollup.json', info=('cells',)))
