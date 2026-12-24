"""Decisions 117 to 120, from the comparison with the v0.13 architecture review (2026-12-24, Pentatope's "Build the five";
the fifth item, members of the right dimensions, is decision 109 and tested in t20).

  117  a grid never adds two units: the row key carries Unit, on the trial-balance, claims and calculated paths
  118  a structure change that widens its requester's (or approver's) own access is refused at approval, and the
       requester's preview runs with the access they have before the change (the re-org leak)
  119  rules that read each other in the same month are declared as one loop and solved to the cent (interest on
       average debt with a minimum cash draw), checked against the algebra worked out here
  120  an account mapping is proved against reported statement lines on months it did not learn from; accounts history
       cannot place are listed for a person (synthetic runs, then the ERP onboarding builder)

Every expected figure is worked out here, not read back from what is tested. Synthetic data only."""
import sys, json, random, time
from datetime import date
from fractions import Fraction as Fr
from collections import defaultdict
sys.path.insert(0, __import__('os').environ.get('UL_ROOT', '.'))
from tests.common import *
from tests.t01_dayone import OUT
from tests.t14_ledger_api import su, login
from tests.t18_capability_gaps import Writer, add_projects, plan_data
from ulp.pack import Loader
from ulp.rules import Calc

RESULTS = 'results'


def refused(fn, needle=''):
    try:
        fn()
        return dict(refused=False, expected=needle)
    except Exception as x:
        m = str(x).split('\n')[0]
        return dict(refused=needle.lower() in m.lower(), message=m)


def logins(s, names):
    a0 = su()
    P = {n: s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (n,)) for n in names}
    C = {}
    for n_ in names:
        ln = f'v13_{n_.lower()}_{str(s.tenant)[:6]}'
        a0.execute(f'drop role if exists {ln}'); a0.execute(f'create role {ln} login in role ledger_login')
        a0.execute("insert into ul.login_binding (login_name, tenant_id, principal_id, may_approve) values (%s, %s, %s, %s)", (ln, s.tenant, P[n_], True))
        C[n_] = login(ln)
    return P, C


# ======================================================================================= 117: units never add in a grid
def units():
    R = {}
    s, e, g, same, L = build('v13units', OUT, clearance='restricted')
    R['core_unchanged'] = same
    P = {n: s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (n,)) for n in ('Admin', 'Approver')}
    La = Loader(s, actor=P['Admin']); La.app = 1
    La.apply({'links': [{'type': 'entity_controller', 'from': 'TOTAL', 'to': 'Approver'}]}, 'controllers'); s.commit()
    s.q("select ul.derive_security(1, %s)", (e.pend[e.pid['FY2026 P06']],)); s.commit()
    La.apply({'definitions': [
        dict(kind='grid', code='te_by_account', source='ledger', scenarios=['Actual'], **{'from': 'FY2026 P06'},
             rows=['Account'], columns='Period', filters={'Account': ['Travel_Expense']}),
        dict(kind='grid', code='te_unit_cols', source='ledger', scenarios=['Actual'], **{'from': 'FY2026 P06'},
             rows=['Account'], columns=['Unit'], filters={'Account': ['Travel_Expense']}),
        dict(kind='grid', code='te_with_cc', source='ledger', scenarios=['Actual'], **{'from': 'FY2026 P06'},
             rows=['Account', 'CostCentre'], columns='Period', filters={'Account': ['Travel_Expense']})]}, 'unit grids'); s.commit()
    _, C = logins(s, ['Approver'])
    ap = C['Approver']
    piv = lambda grid, params='{}': ap.execute("select row_key, cells, read_from from ledger.pivot(%s, %s, '[]', 1, 1000)", (grid, params)).fetchall()
    # independent: Travel_Expense by entity currency, from the claims
    want = defaultdict(int)
    for u, v in s.q("""select u.code, sum(c.amount) from ul.claim c join ul.unit u on u.tenant_id = c.tenant_id and u.unit_id = c.unit_id
                       where c.tenant_id = ul.t() and c.account_id = %s and c.period_id = %s and c.scenario_id = %s and c.workspace_id is null
                       group by 1""", (e.acc['Travel_Expense'], e.pid['FY2026 P06'], e.scenario['Actual'])):
        want[u] += int(v)
    R['units_in_data'] = sorted(want)
    R['three_currencies_present'] = len(want) >= 3
    tb = piv('te_by_account'); cl = piv('te_by_account', json.dumps({'read': 'claims'})); ap.commit()
    got_tb = {r[0]['Unit']: int(r[1]['FY2026 P06']) for r in tb}
    got_cl = {r[0]['Unit']: int(r[1]['FY2026 P06']) for r in cl}
    R['d117_tb_one_row_per_unit'] = got_tb == dict(want) and tb[0][2] == 'tb_total'
    R['d117_claims_one_row_per_unit'] = got_cl == dict(want) and cl[0][2] == 'claims'
    R['d117_no_row_without_unit'] = all('Unit' in r[0] for r in tb + cl)
    uc = piv('te_unit_cols'); ap.commit()
    R['d117_unit_as_column'] = len(uc) == 1 and {k: int(v) for k, v in uc[0][1].items()} == dict(want) and 'Unit' not in uc[0][0]
    one = sorted(want)[0]
    fl = piv('te_by_account', json.dumps({'filters': {'Unit': [one]}})); ap.commit()
    R['d117_filter_by_unit'] = [(r[0]['Unit'], int(r[1]['FY2026 P06'])) for r in fl] == [(one, want[one])]
    cc = piv('te_with_cc'); ap.commit()
    per_unit = defaultdict(int)
    for r in cc:
        per_unit[r[0]['Unit']] += int(r[1]['FY2026 P06'])
    R['d117_claims_path_with_custom_dim'] = dict(per_unit) == dict(want)
    R['figures'] = dict(by_unit=dict(want), rows_tb=len(tb), rows_cc=len(cc))
    ap.close()
    return R


# ======================================================================================= 118: the re-org leak
def reorg():
    R = {}
    s, e, g, same, L = build('v13reorg', OUT, clearance='restricted')
    P = {n: s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (n,)) for n in ('Admin', 'Approver', 'Planner')}
    La = Loader(s, actor=P['Admin']); La.app = 1
    La.apply({'links': [{'type': 'entity_controller', 'from': 'TOTAL', 'to': 'Approver'}, {'type': 'entity_controller', 'from': 'OpsUS', 'to': 'Planner'}]}, 'controllers')
    s.commit()
    d6 = e.pend[e.pid['FY2026 P06']]
    s.q("select ul.derive_security(1, %s)", (d6,)); s.commit()
    _, C = logins(s, ['Planner'])
    pl = C['Planner']
    ents = lambda: sorted({r[0] for r in pl.execute("select entity from ledger.grid('Actual', 'FY2026 P06')").fetchall()})
    R['planner_entities_before'] = ents(); pl.commit()
    R['planner_reads_only_opsus'] = R['planner_entities_before'] == ['OpsUS']
    # the planner asks to move OpsUK (which they cannot read) under OpsUS (which they control)
    cs = s.one("select ul.cs_open(1, 'structure', 'Move OpsUK under OpsUS', %s, %s)", (date(2026, 6, 1), P['Planner']))
    s.q("select ul.cs_move(%s, 'entity_rollup', %s, %s)", (cs, node(e, 'OpsUK'), node(e, 'OpsUS'))); s.commit()
    gain = s.q("select p.display_name, m.code from ul.cs_access_gain(%s) g join ul.principal p on p.tenant_id = ul.t() and p.principal_id = g.principal_id "
               "join ul.member m on m.tenant_id = ul.t() and m.member_id = g.member_id", (cs,))
    R['d118_gain_found'] = ('Planner', 'OpsUK') in {tuple(x) for x in gain}
    e = Engine(s)
    full = e.preview(cs, e.scenario['Actual'], e.pid['FY2026 P06'], node(e, 'TOTAL'))
    s.commit()
    R['service_preview_has_balances'] = 'balances' in full and 'withheld' not in full
    mine = e.preview(cs, e.scenario['Actual'], e.pid['FY2026 P06'], node(e, 'OpsUS'), reader=P['Planner'])
    s.commit()
    R['d118_requester_preview_withholds'] = 'withheld' in mine and 'balances' not in mine and 'consolidation' in mine['withheld']['parts'] \
        and mine['withheld']['entities'] >= 1
    R['d118_requester_preview_names_no_hidden_figures'] = 'OpsUK' not in json.dumps({k: v for k, v in mine.items() if k not in ('access', 'reader')}, default=str)
    R['d118_requester_preview_still_shows_access_change'] = ['Planner', 'OpsUK'] in mine.get('access', {}).get('granted', [])
    R['session_scope_restored'] = s.one("select current_setting('ul.entity_scope', true)") in ('all', '', None)
    s.q("select ul.cs_submit(%s)", (cs,)); s.commit()

    def approve(who):
        s.q("select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs, who, cs)); s.commit()
    r = refused(lambda: approve(P['Approver']), 'would give Planner access')
    s.rollback()
    R['d118_approval_refused_for_requesters_gain'] = r
    R['planner_entities_after_refusal'] = ents(); pl.commit()
    R['planner_still_reads_only_opsus'] = R['planner_entities_after_refusal'] == ['OpsUS']
    # the same move asked for by the admin, whose access it does not change, is approved; the planner's access then
    # widens by a decision someone else took and someone else approved (that is a grant, not a leak)
    cs2 = s.one("select ul.cs_open(1, 'structure', 'Move OpsUK under OpsUS (admin)', %s, %s)", (date(2026, 6, 1), P['Admin']))
    s.q("select ul.cs_move(%s, 'entity_rollup', %s, %s)", (cs2, node(e, 'OpsUK'), node(e, 'OpsUS'))); s.commit()
    s.q("select ul.cs_submit(%s)", (cs2,)); s.commit()
    ok = refused(lambda: (s.q("select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs2, P['Approver'], cs2)), s.commit()), '')
    R['d118_other_requester_approved'] = ok['refused'] is False
    # the approver may not approve a change that widens their own access either
    La.apply({'links': [{'type': 'entity_controller', 'from': 'OpsEU', 'to': 'Admin'}]}, 'admin controls OpsEU'); s.commit()
    s.q("select ul.derive_security(1, %s)", (d6,)); s.commit()
    cs3 = s.one("select ul.cs_open(1, 'structure', 'Move OpsUS under OpsEU', %s, %s)", (date(2026, 6, 1), P['Planner']))
    s.q("select ul.cs_move(%s, 'entity_rollup', %s, %s)", (cs3, node(e, 'OpsUS'), node(e, 'OpsEU'))); s.commit()
    s.q("select ul.cs_submit(%s)", (cs3,)); s.commit()
    r3 = refused(lambda: (s.q("select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs3, P['Admin'], cs3)), s.commit()), 'would give Admin access')
    s.rollback()
    R['d118_approval_refused_for_approvers_gain'] = r3
    pl.close()
    return R


# ======================================================================================= 119: a declared loop, solved
LOOP_SRC = {
    'cf_interest': 'rule cf_interest "Interest on the average of opening and closing debt"\n  model CashFlow\n  loop debt solved\n'
                   '  Plan_Interest = (Plan_Debt[period = prior(1)] + Plan_Debt_Open + Plan_Debt) / 2 * Plan_Rate\nend',
    'cf_draw': 'rule cf_draw "Draw what keeps cash at its minimum"\n  model CashFlow\n  loop debt\n'
               '  Plan_Draw = max(0, Plan_Min_Cash - (Plan_Cash[period = prior(1)] + Plan_Cash_Open + Plan_Ops_Cash - Plan_Interest))\nend',
    'cf_debt': 'rule cf_debt "Debt grows by the draw"\n  model CashFlow\n  loop debt\n'
               '  Plan_Debt = Plan_Debt[period = prior(1)] + Plan_Debt_Open + Plan_Draw\nend',
    'cf_cash': 'rule cf_cash "Cash after operations, interest and the draw"\n  model CashFlow\n  loop debt\n'
               '  Plan_Cash = Plan_Cash[period = prior(1)] + Plan_Cash_Open + Plan_Ops_Cash - Plan_Interest + Plan_Draw\nend'}


def half_even_cents(x):
    n = x * 100
    q, r = divmod(n.numerator, n.denominator)
    r = Fr(r, n.denominator)
    if r > Fr(1, 2) or (r == Fr(1, 2) and q % 2):
        q += 1
    return Fr(q, 100)


def loops():
    R = {}
    s, e, g, same, L = build('v13loops', OUT, clearance='restricted', data=False)
    P = s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = 'Admin'")
    Lx = Loader(s, actor=P); Lx.app = 1
    money = [('Plan_Interest', 'expense', 'Below_Line'), ('Plan_Draw', 'liability', 'Liabilities'), ('Plan_Debt', 'liability', 'Liabilities'),
             ('Plan_Cash', 'asset', 'Assets'), ('Plan_Ops_Cash', 'asset', 'Assets'), ('Plan_Min_Cash', 'asset', 'Assets'),
             ('Plan_Debt_Open', 'liability', 'Liabilities'), ('Plan_Cash_Open', 'asset', 'Assets')]
    Lx.apply({'members': {'Account': [{'code': c, 'class': k} for c, k, _ in money] +
                          [{'code': 'Plan_Rate', 'class': 'statistical', 'measure': 'ratio', 'unit': 'PCT', 'agg': 'none'}]},
              'links': [{'type': 'account_rollup', 'from': c, 'to': p} for c, _, p in money] + [{'type': 'account_rollup', 'from': 'Plan_Rate', 'to': 'STAT'}],
              'model_accounts': {'CashFlow': {'input': ['Plan_Ops_Cash', 'Plan_Min_Cash', 'Plan_Debt_Open', 'Plan_Cash_Open', 'Plan_Rate'],
                                              'calc': ['Plan_Interest', 'Plan_Draw', 'Plan_Debt', 'Plan_Cash']}}}, 'loop accounts')
    s.commit()
    # an undeclared loop is still refused by the database's rule graph
    plain = {k: v.replace('  loop debt solved\n', '').replace('  loop debt\n', '') for k, v in LOOP_SRC.items()}
    Lp = Loader(s, actor=P); Lp.app = 1
    R['d119_undeclared_loop_refused'] = refused(lambda: Lp.apply({'definitions': [{'kind': 'rule', 'code': k, 'lang': 'ulr', 'source': plain[k]}
                                                                                  for k in ('cf_interest', 'cf_draw', 'cf_debt')]}, 'plain'), 'cycle')
    s.rollback()
    Ld = Loader(s, actor=P); Ld.app = 1
    Ld.apply({'definitions': [{'kind': 'rule', 'code': k, 'lang': 'ulr', 'source': v} for k, v in LOOP_SRC.items()]}, 'declared loop')
    s.commit()
    R['d119_declared_loop_accepted'] = True
    R['d119_go_live_clean'] = [list(x) for x in s.q("select * from ul.go_live_checks(1)") if x[0] in ('rule_graph', 'rule_loop')] == []
    e = Engine(s)
    W = Writer(s, e)
    months = [f'FY2026 P{m:02d}' for m in range(1, 13)] + [f'FY2027 P{m:02d}' for m in range(1, 13)] + [f'FY2028 P{m:02d}' for m in range(1, 13)]
    months = [m for m in months if m in e.pid]
    rnd_ = random.Random(11)
    cur = {e.code[m]: e.unit_code[u] for m, u in e.entity_currency().items()}
    ents = [x for x in ('OpsUS', 'OpsEU') if x in cur]
    inp = {}
    for en in ents:
        u = cur[en]
        for i, per in enumerate(months):
            ops = rnd_.randint(-900_000, 400_000) * 100
            inp[(en, per)] = dict(ops=ops, minc=5_000_000_00, rate=6042)          # 0.6042% a month, PCT at scale 4
            W.add('CashFlow', 'Plan', per, en, 'Plan_Ops_Cash', ops, u)
            W.add('CashFlow', 'Plan', per, en, 'Plan_Min_Cash', 5_000_000_00, u)
            W.add('CashFlow', 'Plan', per, en, 'Plan_Rate', 6042, 'PCT')
        W.add('CashFlow', 'Plan', months[0], en, 'Plan_Debt_Open', 20_000_000_00, u)
        W.add('CashFlow', 'Plan', months[0], en, 'Plan_Cash_Open', 6_000_000_00, u)
    W.flush('loop inputs')
    e = Engine(s)
    t0 = time.time()
    c = Calc(e, 'Plan')
    secs = round(time.time() - t0, 2)
    got = defaultdict(dict)
    for m, a, k, pid, amt, how in c.rows('CashFlow'):
        if a in ('Plan_Interest', 'Plan_Draw', 'Plan_Debt', 'Plan_Cash'):
            got[(e.code[k[0]], e.periods[c.pidx[pid]][1])][a] = Fr(amt, 100)
    # independent: the algebra. With no draw, interest = (D0 + D0) / 2 * r. With a draw d: cash after = C0 + ops - i + d = M,
    # debt = D0 + d, i = (2 D0 + d) / 2 * r, so d = (M - C0 - ops + D0 r) / (1 - r / 2)
    gap, draws, n = Fr(0), 0, 0
    for en in ents:
        D, Cs = Fr(20_000_000), Fr(6_000_000)
        for per in months:
            x = inp[(en, per)]
            r_, ops, M = Fr(x['rate'], 10 ** 6), Fr(x['ops'], 100), Fr(x['minc'], 100)
            i0 = D * r_
            if M - (Cs + ops - i0) <= 0:
                i, d = half_even_cents(i0), Fr(0)
            else:
                d = (M - Cs - ops + D * r_) / (1 - r_ / 2)
                i = half_even_cents((2 * D + d) / 2 * r_)
                d = half_even_cents(M - (Cs + ops - i))
            D, Cs = D + d, Cs + ops - i + d
            row = got[(en, per)]
            want = dict(Plan_Interest=i, Plan_Draw=d, Plan_Debt=D, Plan_Cash=Cs)
            for a, v in want.items():
                gap = max(gap, abs(row.get(a, Fr(0)) - v))
            draws += d > 0
            n += 1
    R['d119_matches_algebra_to_the_cent'] = gap <= Fr(1, 100)
    R['d119_cash_never_below_minimum'] = all(v.get('Plan_Cash', 0) >= 5_000_000 for v in got.values())
    R['d119_debt_adds_up'] = all(got[(en, months[i])]['Plan_Debt'] == (got[(en, months[i - 1])]['Plan_Debt'] if i else 20_000_000) + got[(en, months[i])]['Plan_Draw']
                                 for en in ents for i in range(len(months)))
    R['figures'] = dict(cells=n, months_with_a_draw=draws, largest_gap=str(gap), seconds=secs, entities=ents)
    # a loop that never settles is refused, not left half done
    Lb = Loader(s, actor=P); Lb.app = 1
    Lb.apply({'_replace': True, 'definitions': [{'kind': 'rule', 'code': 'cf_interest', 'lang': 'ulr',
                                                 'source': LOOP_SRC['cf_interest'].replace('/ 2 * Plan_Rate', '* 3')}]}, 'runaway'); s.commit()
    e = Engine(s)
    R['d119_runaway_loop_refused'] = refused(lambda: Calc(e, 'Plan'), 'loop debt')
    s.rollback()
    return R


# ======================================================================================= 120: mapping proved on history
def proof_runs(runs=200, n_acc=80, n_lines=14, wrong=6, learn=6, hold=3, seed=5):
    from ulp.ai import prove_mapping
    rng = random.Random(seed)
    repaired = false_pass = open_ = not_provable_wrong = 0
    for run in range(runs):
        months = [f'M{i:02d}' for i in range(learn + hold)]
        lines = [f'L{i:02d}' for i in range(n_lines)]
        truth = {f'A{i:03d}': lines[i % n_lines] for i in range(n_acc)}
        accounts = {}
        for a in truth:
            kind = rng.random()
            if kind < 0.05:
                accounts[a] = {m: 0 for m in months}                       # no activity
            else:
                accounts[a] = {m: rng.randint(-50_000, 500_000) for m in months}
        twins = rng.sample(sorted(truth), 2)                                # two accounts that always move together
        accounts[twins[1]] = dict(accounts[twins[0]])
        rep = defaultdict(lambda: defaultdict(int))
        for a, ln in truth.items():
            for m, v in accounts[a].items():
                rep[ln][m] += v
        bad = dict(truth)
        for a in rng.sample(sorted(truth), wrong):
            bad[a] = rng.choice([x for x in lines if x != truth[a]])
        res = prove_mapping(accounts, rep, bad, months[:learn], months[learn:])
        provable = {a for a in truth if a not in res['not_provable']}
        still_wrong = {a for a in provable if res['mapping'][a] != truth[a]}
        all_proved = len(res['proved']) == n_lines
        if all_proved and not still_wrong:
            repaired += 1
        elif all_proved and still_wrong:
            false_pass += 1
        else:
            open_ += 1
        not_provable_wrong += sum(1 for a in res['not_provable'] if res['mapping'][a] != truth[a])
    return dict(runs=runs, repaired_and_proved=repaired, passed_while_wrong=false_pass, left_open=open_, not_provable_left_wrong=not_provable_wrong)


def erp_proof():
    from ulp import ai
    from tests import erp_hr_fixture as FX
    R = {}
    src = ai.read_erp_hr(FX.write())
    base = ai.build_erp_hr_pack(src, PACK)
    amap = base['account_map']
    pers = sorted({t['period'] for t in src['tb'] if t['period'] != 'OPEN'})
    learn, hold = pers[:6], pers[6:9]
    # the reported lines are what the right placement gives, per company and month; then two placements are spoiled,
    # as a wrong guess by the builder would be
    rep = defaultdict(lambda: defaultdict(int))
    from decimal import Decimal as D
    for t in src['tb']:
        if t['period'] in learn + hold and t['account'] in amap:
            rep[amap[t['account']]['default']][f"{t['company']}|{t['period']}"] += int((D(t['debit'] or 0) - D(t['credit'] or 0)) * 100)
    active = sorted(a for a, m in amap.items() if any(t['account'] == a and t['period'] in learn and (D(t['debit'] or 0) - D(t['credit'] or 0)) != 0
                                                       for t in src['tb']))
    spoil = [a for a in active if amap[a]['statement_class'] in ('expense', 'revenue')][:2]
    lines_used = sorted(rep)
    wrong_to = {a: next(ln for ln in lines_used if ln != amap[a]['default'] and spec_class(ln) == amap[a]['statement_class']) for a in spoil}
    orig = {a: amap[a]['default'] for a in spoil}
    # rebuild with the spoiled placement, by placing through history
    for a in spoil:
        amap[a]['default'] = wrong_to[a]
    proof = ai.prove_mapping(_tb_series(src, amap), rep, {a: m['default'] for a, m in amap.items()},
                             [f'{c}|{p}' for p in learn for c in _cos(src)], [f'{c}|{p}' for p in hold for c in _cos(src)])
    R['d120_spoiled_accounts_moved_back'] = all(proof['mapping'][a] == orig[a] for a in spoil if a not in proof['not_provable'])
    R['d120_every_line_proved_after_repair'] = proof['not_proved'] == {} or set(proof['not_proved']) <= {orig[a] for a in spoil if a in proof['not_provable']}
    # and through the builder itself: given the reported lines, a correct placement moves nothing and every line ties
    built = ai.build_erp_hr_pack(src, PACK, history=dict(lines=rep, learn=learn, hold=hold))
    R['d120_builder_correct_mapping_moves_nothing'] = built['proof']['moved'] == []
    R['d120_builder_lines_all_proved'] = built['proof']['not_proved'] == {}
    R['d120_builder_flags_unprovable'] = all(any(f.get('flag') == 'not_provable_from_history' and f.get('account') == a for f in built['flags'])
                                             for a in built['proof']['not_provable'] if a in built['account_map'])
    R['figures'] = dict(spoiled=spoil, moved=proof['moved'], not_provable=len(proof['not_provable']), lines=len(rep))
    return R


def spec_class(line):
    for m in PACK['members']['Account']:
        if isinstance(m, dict) and m['code'] == line:
            return m.get('class')
    return None


def _cos(src):
    return sorted({t['company'] for t in src['tb']})


def _tb_series(src, amap):
    from decimal import Decimal as D
    bal = defaultdict(lambda: defaultdict(int))
    for t in src['tb']:
        if t['period'] != 'OPEN' and t['account'] in amap:
            bal[t['account']][f"{t['company']}|{t['period']}"] += int((D(t['debit'] or 0) - D(t['credit'] or 0)) * 100)
    return bal


if __name__ == '__main__':
    t0 = time.time()
    R = {}
    R['units'] = units(); print('units', json.dumps(R['units'], default=str)[:600], flush=True)
    R['reorg'] = reorg(); print('reorg', json.dumps(R['reorg'], default=str)[:900], flush=True)
    R['loops'] = loops(); print('loops', json.dumps(R['loops'], default=str)[:900], flush=True)
    runs = proof_runs()
    R['proof'] = dict(runs=runs, d120_never_passes_while_wrong=runs['passed_while_wrong'] == 0,
                      d120_most_runs_repaired=runs['repaired_and_proved'] >= runs['runs'] // 2)
    print('proof', json.dumps(R['proof'], default=str), flush=True)
    R['erp'] = erp_proof(); print('erp', json.dumps(R['erp'], default=str)[:900], flush=True)
    R['seconds'] = round(time.time() - t0, 1)
    sys.exit(finish(R, f'{RESULTS}/t21_v013_review.json', info=('figures', 'runs', 'units_in_data', 'planner_entities_before',
                                                                 'planner_entities_after_refusal', 'seconds', 'message', 'expected')))
