"""Decisions 124 to 127, 129 and 130: the rule language widened in place (phase G0.1 to G0.4 of the grid, design mode and formula plan,
Pentatope's "Start G0", 2026-12-24 23:59).

  124  logic and maths: if then else, and, or, not, comparisons, is missing, ifmissing, divide, abs, sign, floor,
       ceiling, roundup, rounddown, mod, power, sqrt, exp, ln
  125  time: period = next(n), opening, qtd, htd, ttm, first, last, year(n), range(a, b); cumulate, decumulate,
       movingsum, movingavg, days(), days_in_year(), period_index(), is_actual()
  126  lookups and aggregation: Dim = via link_type (a member-typed attribute is a link here, so attr() is refused); sum, avg, wavg, count, min, max over a dimension,
       or over it to the parent a hierarchy names; a balance is never added over periods
  127  allocate(total, driver, over Dim) with the one rounding rule; pmt, ipmt, ppmt, fv, pv, npv, irr
  129  a change recalculates only the steps that read it, and the result equals a full calculation (recalc_checks)
  130  a linear rule is worked a column at a time, with exactly the cells of the cell-by-cell path (set_based_checks)

Nine rules over two entities (USD and EUR), their four cost centres each and 24 months, written as a planner would,
compiled by the platform, activated in the database and calculated on read. Every expected cell is worked out here
from the inputs, with this file's own rounding and split, never read back from the engine. Synthetic data only."""
import sys, json, random, time
from fractions import Fraction as Fr
from collections import defaultdict
sys.path.insert(0, __import__('os').environ.get('UL_ROOT', '.'))
from tests.common import *
from tests.t01_dayone import OUT
from tests.t18_capability_gaps import Writer
from ulp.pack import Loader
from ulp.rules import Calc, Catalog, compile_source, CompileError, expr_text
from ulp.engine import split_exact

RESULTS = 'results'

RULES = {
    'g_adj': 'if G_Flag > 0 then G_Spend * 110% else ifmissing(G_Base2, G_Spend)',
    'g_ttm': 'G_Spend[period = ttm]',
    'g_ma': 'movingavg(G_Spend, 3)',
    'g_yoy': 'divide(G_Spend - G_Spend[period = year(-1)], G_Spend[period = year(-1)])',
    'g_group': 'sum(G_Spend, over CostCentre to cc_rollup)',
    'g_sharegrp': 'divide(G_Spend, G_Group[CostCentre = via cc_rollup])',
    'g_buddy': 'if G_Spend is missing then missing else G_Spend[CostCentre = via buddy_of]',
    'g_alloc': 'allocate(G_Pool, G_Drv, over CostCentre)',
    'g_pmt': 'pmt(G_Rate, 12, G_Spend)',
}
TARGET = {'g_adj': 'G_Adj', 'g_ttm': 'G_TTM', 'g_ma': 'G_MA', 'g_yoy': 'G_YoY', 'g_group': 'G_Group', 'g_sharegrp': 'G_ShareGrp',
          'g_buddy': 'G_Buddy', 'g_alloc': 'G_Alloc', 'g_pmt': 'G_Pmt'}


def src(code):
    return f'rule {code} "decisions 124 to 127 test"\n  model Opex\n  {TARGET[code]} = {RULES[code]}\nend'


def half_even(x):
    return round(Fr(x))


def setup():
    s, e, g, same, L = build('g0lang', OUT, clearance='restricted', data=False)
    P = s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = 'Admin'")
    Lx = Loader(s, actor=P); Lx.app = 1
    money_in = ['G_Spend', 'G_Base2', 'G_Pool']
    money_calc = ['G_Adj', 'G_TTM', 'G_MA', 'G_Group', 'G_Buddy', 'G_Alloc', 'G_Pmt']
    ratio_in, ratio_calc = ['G_Flag', 'G_Rate'], ['G_YoY', 'G_ShareGrp']
    Lx.apply({'link_types': [{'code': 'buddy_of', 'semantic': 'mapping', 'from': 'CostCentre', 'to': 'CostCentre', 'purpose': 'management'}],
              'members': {'Account': [{'code': c, 'class': 'expense'} for c in money_in + money_calc] +
                          [{'code': c, 'class': 'statistical', 'measure': 'ratio', 'unit': 'PCT', 'agg': 'none'} for c in ratio_in + ratio_calc] +
                          [{'code': 'G_Drv', 'class': 'statistical', 'measure': 'quantity', 'unit': 'EA', 'time': 'flow'},
                           {'code': 'G_Stock', 'class': 'asset'}]},
              'links': [{'type': 'account_rollup', 'from': c, 'to': 'STAT'} for c in ratio_in + ratio_calc + ['G_Drv']] +
                       [{'type': 'account_rollup', 'from': c, 'to': 'Below_Line'} for c in money_in + money_calc] +
                       [{'type': 'account_rollup', 'from': 'G_Stock', 'to': 'Assets'}] +
                       [{'type': 'buddy_of', 'from': f'CC_{en}_{a}', 'to': f'CC_{en}_{b}'} for en, a, b in BUDDY],
              'model_accounts': {'Opex': {'input': money_in + ratio_in + ['G_Drv', 'G_Stock'], 'calc': money_calc + ratio_calc}}}, 'g0 accounts')
    s.commit()
    return s, P


# CC_x_00 -> CC_x_01 -> CC_x_02 (02 points nowhere), CC_x_03 -> CC_x_00: a mapping link inside CostCentre
BUDDY = [(en, a, b) for en in ('OpsUS', 'OpsEU') for a, b in (('00', '01'), ('01', '02'), ('03', '00'))]


def language():
    R = {}
    s, P = setup()
    buddy = {f'CC_{en}_{a}': f'CC_{en}_{b}' for en, a, b in BUDDY}
    # ---- compile: what the checker refuses, with the line, column and code a planner sees
    cat = Catalog(s, 1)

    def refused(body, needle, target='G_Adj'):
        try:
            compile_source(f'rule x "t"\n  model Opex\n  {target} = {body}\nend', cat)
            return False
        except CompileError as x:
            return any(needle in er['message'] for er in x.errors)
    R['compile'] = dict(
        g0_branch_types=refused('if G_Flag > 0 then G_Spend else G_Drv', 'branches'),
        g0_condition_needed=refused('if G_Spend then G_Spend else 0', 'condition'),
        g0_bool_target=refused('G_Spend > 0', 'true or false'),
        g0_sqrt_of_money=refused('sqrt(G_Spend)', 'ratio'),
        g0_own_next=refused('G_Adj[period = next(1)] + G_Spend', 'own later'),
        g0_balance_ytd=refused('G_Stock[period = ytd] + G_Spend', 'is a balance'),
        g0_sum_needs_over=refused('sum(G_Spend)', 'needs over'),
        g0_link_direction=refused('G_Spend[Entity = via cc_rollup]', 'points into'),
        g0_attr_is_a_link=refused('G_Spend[CostCentre = attr(buddy)]', 'via link_type'),
        g0_rate_plain=refused('pmt(G_Spend, 12, G_Spend)', 'plain numbers'),
    )
    # ---- activate the nine rules (the database checks what they read against what Opex holds, and orders them)
    Ld = Loader(s, actor=P); Ld.app = 1
    Ld.apply({'definitions': [{'kind': 'rule', 'code': k, 'lang': 'ulr', 'source': src(k)} for k in RULES]}, 'g0 rules')
    s.commit()
    R['activated'] = True
    R['go_live_rule_graph_clean'] = [list(x) for x in s.q("select * from ul.go_live_checks(1)") if x[0] in ('rule_graph', 'rule_loop')] == []
    # ---- inputs
    e = Engine(s)
    W = Writer(s, e)
    months = [m for m in [f'FY2026 P{i:02d}' for i in range(1, 13)] + [f'FY2027 P{i:02d}' for i in range(1, 13)] if m in e.pid]
    cur = {e.code[m]: e.unit_code[u] for m, u in e.entity_currency().items()}
    scale = dict(s.q("select code, scale from ul.unit where tenant_id = ul.t()"))
    rnd_ = random.Random(122)
    ents = ['OpsUS', 'OpsEU']
    ccs = {en: [f'CC_{en}_{i:02d}' for i in range(4)] for en in ents}
    I = defaultdict(dict)          # account -> (entity, cc or None, month) -> amount in minor units
    for en in ents:
        for per in months:
            I['G_Pool'][(en, None, per)] = rnd_.randint(10_000, 90_000) * 100 + rnd_.randint(0, 99)
            W.add('Opex', 'Plan', per, en, 'G_Pool', I['G_Pool'][(en, None, per)], cur[en])
            for cc in ccs[en]:
                if rnd_.random() < 0.85:
                    v = rnd_.randint(1_000, 9_000) * 100 + rnd_.randint(0, 99)
                    I['G_Spend'][(en, cc, per)] = v
                    W.add('Opex', 'Plan', per, en, 'G_Spend', v, cur[en], {'CostCentre': cc})
                if rnd_.random() < 0.9:
                    f_ = rnd_.choice([0, 10000])                    # 0% or 1% (PCT at scale 4)
                    I['G_Flag'][(en, cc, per)] = f_
                    W.add('Opex', 'Plan', per, en, 'G_Flag', f_, 'PCT', {'CostCentre': cc})
                if rnd_.random() < 0.4:
                    v = rnd_.randint(500, 900) * 100
                    I['G_Base2'][(en, cc, per)] = v
                    W.add('Opex', 'Plan', per, en, 'G_Base2', v, cur[en], {'CostCentre': cc})
                d_ = rnd_.randint(0, 9) * 10 ** scale['EA']
                I['G_Drv'][(en, cc, per)] = d_
                W.add('Opex', 'Plan', per, en, 'G_Drv', d_, 'EA', {'CostCentre': cc})
                I['G_Rate'][(en, cc, per)] = 10000                      # 1% a period
                W.add('Opex', 'Plan', per, en, 'G_Rate', 10000, 'PCT', {'CostCentre': cc})
    W.flush('g0 inputs')
    e = Engine(s)
    t0 = time.time()
    c = Calc(e, 'Plan')
    secs = round(time.time() - t0, 2)
    got = defaultdict(dict)
    for m, a, k, pid, amt, how in c.rows('Opex'):
        if a in TARGET.values():
            got[a][(e.code[k[0]], e.code.get(k[2]) if k[2] else None, e.periods[c.pidx[pid]][1])] = amt
    # ---- independent expectations
    plist = [p[1] for p in e.periods]
    pi = {p: i for i, p in enumerate(plist)}
    fy = {p[1]: p[2] for p in e.periods}
    pos_in_year = {}
    for p in e.periods:
        pos_in_year[p[1]] = sum(1 for q in e.periods if q[2] == p[2] and q[4] < p[4])
    by_year = defaultdict(list)
    for p in e.periods:
        by_year[p[2]].append(p[1])
    money = lambda en, amt: Fr(amt, 10 ** scale[cur[en]])
    ratio = lambda amt: Fr(amt, 100 * 10 ** scale['PCT'])
    to_money = lambda en, v: half_even(v * 10 ** scale[cur[en]])
    to_pct = lambda v: half_even(v * 100 * 10 ** scale['PCT'])
    sp = lambda en, cc, p: money(en, I['G_Spend'][(en, cc, p)]) if (en, cc, p) in I['G_Spend'] else None
    X = defaultdict(dict)
    for en in ents:
        for cc in ccs[en]:
            for p in plist:
                i = pi[p]
                # 121: if G_Flag > 0 then G_Spend * 110% else ifmissing(G_Base2, G_Spend)
                fl = I['G_Flag'].get((en, cc, p))
                if fl is not None:
                    if fl > 0:
                        v = sp(en, cc, p) * Fr(110, 100) if sp(en, cc, p) is not None else None
                    else:
                        v = money(en, I['G_Base2'][(en, cc, p)]) if (en, cc, p) in I['G_Base2'] else sp(en, cc, p)
                    if v is not None:
                        X['G_Adj'][(en, cc, p)] = to_money(en, v)
                # 122: ttm (12 periods back, missing before the calendar), movingavg 3
                n = len(by_year[fy[p]])
                if i - n + 1 >= 0:
                    vs = [sp(en, cc, q) for q in plist[i - n + 1:i + 1]]
                    vs = [v for v in vs if v is not None]
                    if vs:
                        X['G_TTM'][(en, cc, p)] = to_money(en, sum(vs))
                if i - 2 >= 0:
                    vs = [v for v in (sp(en, cc, q) for q in plist[i - 2:i + 1]) if v is not None]
                    if vs:
                        X['G_MA'][(en, cc, p)] = to_money(en, sum(vs) / len(vs))
                # 122: year-on-year, missing when last year's period is missing or 0
                ly = by_year.get(fy[p] - 1)
                prev = sp(en, cc, ly[pos_in_year[p]]) if ly and pos_in_year[p] < len(ly) else None
                now = sp(en, cc, p)
                if prev is not None and prev != 0:
                    X['G_YoY'][(en, cc, p)] = to_pct(((now or 0) - prev) / prev)
                # 123: buddy through the attribute
                if now is not None and cc in buddy:
                    bv = sp(en, buddy[cc], p)
                    if bv is not None:
                        X['G_Buddy'][(en, cc, p)] = to_money(en, bv)
                # 124: pmt(1%, 12, spend), the spreadsheet's sign
                if now is not None:
                    r_ = Fr(1, 100)
                    gg = (1 + r_) ** 12
                    X['G_Pmt'][(en, cc, p)] = to_money(en, -(r_ * now * gg) / (gg - 1))
        for p in plist:
            # 123: the group total at CCG_<entity>, then each cost centre's share of it
            vs = [sp(en, cc, p) for cc in ccs[en] if sp(en, cc, p) is not None]
            if vs:
                X['G_Group'][(en, f'CCG_{en}', p)] = to_money(en, sum(vs))
                tot = money(en, X['G_Group'][(en, f'CCG_{en}', p)])
                for cc in ccs[en]:
                    if sp(en, cc, p) is not None and tot != 0:
                        X['G_ShareGrp'][(en, cc, p)] = to_pct(sp(en, cc, p) / tot)
            # 124: the pool split over the cost centres by driver, largest remainder, ties by code
            if p in months:
                drv = [(cc, I['G_Drv'][(en, cc, p)]) for cc in sorted(ccs[en]) if I['G_Drv'].get((en, cc, p))]
                if drv:
                    sw = sum(d for _, d in drv)
                    parts = split_exact([Fr(I['G_Pool'][(en, None, p)]) * d / sw for _, d in drv], [cc for cc, _ in drv])
                    for (cc, _), pt in zip(drv, parts):
                        X['G_Alloc'][(en, cc, p)] = pt
    # ---- compare every cell, both ways
    per_rule = {}
    for code, acc in TARGET.items():
        want, have = X[acc], got[acc]
        wrong = [(k, want.get(k), have.get(k)) for k in set(want) | set(have) if want.get(k) != have.get(k)]
        per_rule[code] = dict(cells=len(want), wrong=len(wrong), example=[str(w) for w in wrong[:3]])
    R['cells'] = {k: v for k, v in per_rule.items()}
    for code, v in per_rule.items():
        R[f'{code}_every_cell_equal'] = v['wrong'] == 0 and v['cells'] > 0
    # the allocation adds up to the pool in every entity and month that has a driver
    adds = True
    for en in ents:
        for p in months:
            parts = [got['G_Alloc'].get((en, cc, p)) for cc in ccs[en] if got['G_Alloc'].get((en, cc, p)) is not None]
            if parts and sum(parts) != I['G_Pool'][(en, None, p)]:
                adds = False
    R['g0_allocation_adds_to_the_pool'] = adds
    # ---- trace and text of a new rule: Explain reads the same rule back
    k0 = next(k for k in X['G_Adj'])
    tr = c.trace('Opex', 'G_Adj', {'Entity': k0[0], 'CostCentre': k0[1]}, k0[2])
    R['trace_reads_back'] = tr.get('how') == 'rule' and 'if' in tr.get('expression', '') and tr.get('definition') == 'g_adj'
    R['figures'] = dict(seconds=secs, months=len(months), inputs=sum(len(v) for v in I.values()),
                        expected_cells=sum(len(v) for v in X.values()), findings=len(c.findings))
    R['set_based'] = set_based_checks(e)
    R['recalc'] = recalc_checks(e, c, I, cur, scale, ents, ccs, months)
    return R


def snapshot(c):
    return {(m, a, k, pid): v for (m, a), ps in c.cells.items() for pid, ks in ps.items() for k, v in ks.items()}, \
           {k: v for k, v in c.src.items()}, sorted(map(repr, c.findings))


def recalc_checks(e, c, I, cur, scale, ents, ccs, months):
    """Decision 129: a change recalculates only the rules downstream of it, and the result is the full calculation's."""
    R = {}
    kid = lambda en, cc: c.cell_key({'Entity': en, 'CostCentre': cc} if cc else {'Entity': en})
    pid = lambda per: e.pid[per]
    base = snapshot(c)
    rnd_ = random.Random(129)
    # which rules each input reaches
    reach = {}
    for acc, cc in (('G_Rate', 'CC_OpsUS_01'), ('G_Drv', 'CC_OpsUS_01'), ('G_Flag', 'CC_OpsUS_01'), ('G_Spend', 'CC_OpsUS_01')):
        k = kid('OpsUS', cc)
        old = c.cells[('Opex', acc)][pid(months[5])].get(k)
        out = c.recalc({('Opex', acc, k, pid(months[5])): (old or 0) + Fr(1, 100)})
        reach[acc] = out['rerun']
        c.recalc({('Opex', acc, k, pid(months[5])): old})
    R['reach'] = reach
    R['rate_reruns_only_pmt'] = reach['G_Rate'] == ['g_pmt']
    R['driver_reruns_only_alloc'] = reach['G_Drv'] == ['g_alloc']
    R['flag_reruns_only_adj'] = reach['G_Flag'] == ['g_adj']
    R['spend_reruns_its_seven'] = sorted(reach['G_Spend']) == sorted(['g_adj', 'g_ttm', 'g_ma', 'g_yoy', 'g_group', 'g_sharegrp', 'g_buddy', 'g_pmt'])
    after = snapshot(c)        # values and findings come back; a changed cell's source now says it was changed
    R['round_trip_restores_every_cell'] = after[0] == base[0] and after[2] == base[2]
    # forty changes at once against a full calculation with the same changes
    ch = {}
    for _ in range(40):
        en = rnd_.choice(ents); cc = rnd_.choice(ccs[en]); per = rnd_.choice(months[1:])
        acc = rnd_.choice(['G_Spend', 'G_Drv', 'G_Base2', 'G_Flag'])
        unit = 'EA' if acc == 'G_Drv' else 'PCT' if acc == 'G_Flag' else cur[en]
        amt = rnd_.choice([0, 10000]) if acc == 'G_Flag' else rnd_.randint(1, 9) * 10 ** scale['EA'] if acc == 'G_Drv' else rnd_.randint(100, 9000) * 100
        v = Fr(amt, 100 * 10 ** scale['PCT']) if unit == 'PCT' else Fr(amt, 10 ** scale[unit])
        ch[('Opex', acc, kid(en, cc), pid(per))] = v
    en0 = ents[0]
    ch[('Opex', 'G_Pool', kid(en0, None), pid(months[3]))] = Fr(123_456_78, 100)
    t0 = time.time()
    out = c.recalc(ch)
    t_inc = time.time() - t0
    t0 = time.time()
    full = Calc(e, 'Plan', overlay=ch)
    t_full = time.time() - t0
    a, b = snapshot(c), snapshot(full)
    vals_a, vals_b = a[0], b[0]
    diff = [k for k in set(vals_a) | set(vals_b) if vals_a.get(k) != vals_b.get(k)]
    R['forty_changes_equal_a_full_run'] = diff == [] and a[2] == b[2]
    R['forty_changes_example'] = [str(x) for x in diff[:3]]
    # removing a cell, then putting it back, leaves the run as it was
    snap = snapshot(c)
    k0, v0 = next(((m, acc, k, p), v) for (m, acc, k, p), v in vals_a.items() if acc == 'G_Spend' and v)
    c.recalc({k0: None})
    gone = k0 not in snapshot(c)[0]
    c.recalc({k0: v0})
    R['remove_then_restore'] = gone and snapshot(c)[0] == snap[0]
    R['refuses_a_calculated_account'] = refused_value(lambda: c.recalc({('Opex', 'G_Adj', kid(en0, 'CC_OpsUS_00'), pid(months[2])): Fr(1)}))
    R['figures'] = dict(full_seconds=round(t_full, 3), recalc_seconds=round(t_inc, 3), rerun=out['rerun'], kept=out['kept'])
    return R


def set_based_checks(e):
    """Decision 130: the rules the set-based path works give exactly the cells the cell-by-cell path gives."""
    R = {}
    Calc.SET_BASED = False
    try:
        slow = Calc(e, 'Plan')
    finally:
        Calc.SET_BASED = True
    fast = Calc(e, 'Plan')
    a, b = snapshot(fast), snapshot(slow)
    R['columns_used'] = sorted(fast.set_based)
    R['some_rules_worked_by_column'] = len(fast.set_based) >= 3
    # decision 157 (R0, first part): every other rule is worked by the one kernel, with the oracle's cells and findings
    R['kernel_used'] = sorted(fast.kernel_rules)
    R['every_rule_worked_by_columns_or_the_kernel'] = dict(columns=len(fast.set_based), kernel=len(fast.kernel_rules), rules=len(RULES),
        ok=set(RULES) <= set(fast.set_based) | set(fast.kernel_rules) and len(fast.kernel_rules) >= len(RULES) and slow.kernel_rules == []
           and not set(fast.set_based) & set(fast.kernel_rules))
    R['same_cells_both_ways'] = a[0] == b[0]
    R['same_sources_and_findings'] = a[1] == b[1] and a[2] == b[2]
    R['cells'] = len(a[0])
    return R


def refused_value(fn):
    try:
        fn()
        return False
    except ValueError:
        return True


if __name__ == '__main__':
    t0 = time.time()
    R = {'language': language()}
    print('language', json.dumps(R['language'], default=str)[:1500], flush=True)
    R['seconds'] = round(time.time() - t0, 1)
    sys.exit(finish(R, f'{RESULTS}/t22_rule_language.json', info=('figures', 'cells', 'seconds')))
