"""Decisions 117 to 120, from the comparison with the v0.13 architecture review (2026-12-24, Pentatope's "Build the five";
the fifth item, members of the right dimensions, is decision 109 and tested in t20).

  117  a grid never adds two units: the row key carries Unit, on the trial-balance, claims and calculated paths
  118  a structure change that widens its requester's (or approver's) own access is refused at approval, and the
       requester's preview runs with the access they have before the change (the re-org leak)
  119  rules that read each other in the same month are declared as one loop and solved to the cent (interest on
       average debt with a minimum cash draw), checked against the algebra worked out here
  120  an account mapping is proved against reported statement lines on months it did not learn from; accounts history
       cannot place are listed for a person (synthetic runs, then the ERP onboarding builder)
  121  (Pentatope's "Snapshots only", 2026-12-24 23:58) a reader not cleared for some detail gets the totals over it only
       as at the newest approved snapshot: the two-reads-one-commit-apart subtraction gives 0, on every read route
  122  (Pentatope's "Approved only", 2026-12-25 10:46) the same for calculated grids, a calculation run as a reader and the
       consolidated reads: one person's pay moves none of them for that reader until an approval
  123  (Pentatope's "Close the workforce leak", 2026-12-25 13:25) the workforce view's group pay too: neither one person's
       pay nor a position moved between groups after an approval moves what an uncleared reader sees

Every expected figure is worked out here, not read back from what is tested. Synthetic data only."""
import sys, json, random, time
from datetime import date
from fractions import Fraction as Fr
from collections import defaultdict
sys.path.insert(0, __import__('os').environ.get('UL_ROOT', '.'))
from tests.common import *
from tests.t01_dayone import OUT
from tests.t14_ledger_api import su, login
from tests.t18_capability_gaps import Writer, add_projects, plan_data, rule_set, certify_build, publish
from ulp.pack import Loader
from ulp.rules import Calc, cache_views
from ulp.db import connect
from tests.t03_scenarios import mid as _mid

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
    # decision 121 reads detail above a reader's clearance only as approved; the unit checks want every claim, so the
    # reader here is cleared for everything (Travel_Expense is booked by employee, personal data)
    s.q("update ul.principal set clearance = 'restricted' where tenant_id = ul.t() and principal_id = %s", (P['Approver'],)); s.commit()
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


# ======================================================================================= 121: the subtraction leak
def seal_long(s):
    """Seal history (a snapshot reads sealed history only). The sealer waits for every transaction in the cluster open at
    its mark, other tests' too, so give it up to two minutes."""
    s.commit()
    pg = connect('postgres', autocommit=True); c = pg.cursor()
    c.execute("select * from ul.seal_mark()"); h, x = c.fetchone()
    done = False
    for _ in range(600):
        c.execute("select ul.seal_advance(%s, %s)", (h, x))
        if c.fetchone()[0] != -1:
            done = True
            break
        time.sleep(0.2)
    pg.close()
    return done


def leak():
    R = {}
    s, e, g, same, L = build('v13leak', OUT, clearance='restricted')
    P = {n: s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (n,)) for n in ('Admin', 'Approver', 'Planner')}
    La = Loader(s, actor=P['Admin']); La.app = 1
    La.apply({'links': [{'type': 'entity_controller', 'from': 'TOTAL', 'to': 'Approver'}, {'type': 'entity_controller', 'from': 'OpsUS', 'to': 'Planner'}],
              'definitions': [
                  dict(kind='grid', code='sal_opsus', source='ledger', scenarios=['Actual'], **{'from': 'FY2026 P06'},
                       rows=['Entity', 'Account'], columns='Period', filters={'Entity': ['OpsUS'], 'Account': ['Salaries']}),
                  dict(kind='grid', code='te_opsus', source='ledger', scenarios=['Actual'], **{'from': 'FY2026 P06'},
                       rows=['Entity', 'Account'], columns='Period', filters={'Entity': ['OpsUS'], 'Account': ['Travel_Expense']})]}, 'leak grids')
    s.commit()
    s.q("select ul.derive_security(1, %s)", (e.pend[e.pid['FY2026 P06']],)); s.commit()
    _, C = logins(s, ['Planner'])
    pl = C['Planner']
    act, per, opsus, sal = e.scenario['Actual'], e.pid['FY2026 P06'], _mid(e, 'Entity', 'OpsUS'), e.acc['Salaries']
    R['planner_clearance'] = s.one("select clearance from ul.principal where tenant_id = ul.t() and principal_id = %s", (P['Planner'],))

    def every(cut, cleared_only=False):
        """Independent: the cell from the claims as at a commit (all of them, or only those an internal reader is cleared for)."""
        return int(s.one("""select coalesce(sum(c.amount), 0) from ul.claim c where c.tenant_id = ul.t() and c.scenario_id = %s and c.period_id = %s
                            and c.entity_id = %s and c.account_id = %s and c.workspace_id is null and c.tx <= %s
                            and (not %s or ul.sensitivity_rank(c.sensitivity) <= ul.sensitivity_rank('internal'))
                            and not exists (select 1 from ul.claim_retraction r where r.tenant_id = c.tenant_id and r.scenario_class = c.scenario_class
                                            and r.fiscal_year = c.fiscal_year and r.claim_id = c.claim_id and r.tx <= %s)""",
                         (act, per, opsus, sal, cut, cleared_only, cut)))

    def reads(cut=None):
        """What the planner reads for OpsUS June salaries on every route, as at a commit (None: now)."""
        prm = {} if cut is None else {'cut': cut}
        tb = pl.execute("select cells, hidden_detail, as_of_tx, read_from, hidden_as_of from ledger.pivot('sal_opsus', %s, '[]', 1, 100)", (json.dumps(prm),)).fetchall()
        cl = pl.execute("select cells, hidden_detail, as_of_tx, read_from, hidden_as_of from ledger.pivot('sal_opsus', %s, '[]', 1, 100)",
                        (json.dumps(dict(prm, read='claims')),)).fetchall()
        gr = pl.execute("select sum(amount), bool_or(hidden_detail), max(hidden_as_of) from ledger.grid('Actual', 'FY2026 P06', null, %s, %s)",
                        (json.dumps({'Entity': ['OpsUS'], 'Account': ['Salaries']}), cut)).fetchone()
        ro = pl.execute("select amount from ledger.rolling('Actual', 'FY2026 P06', 1, %s, %s)", (json.dumps({'Entity': ['OpsUS'], 'Account': ['Salaries']}), cut)).fetchone()
        ex = pl.execute("select sum(amount) from ledger.explain_cell('Actual', 'FY2026 P06', %s, %s)", (json.dumps({'Entity': 'OpsUS', 'Account': 'Salaries'}), cut)).fetchone() \
            if cut is None else (None,)
        ha = pl.execute("select ledger.hidden_as_of('Actual', %s)", (cut,)).fetchone()[0]
        pl.commit()
        tot = lambda rows: sum(int(float(v)) for r in rows for v in r[0].values())
        return dict(tb=tot(tb), claims=tot(cl), grid=int(gr[0] or 0), rolling=int(ro[0] or 0) if ro else 0,
                    explain=None if ex[0] is None else int(ex[0]), as_of=tb[0][2] if tb else None, read_from=[tb[0][3] if tb else None, cl[0][3] if cl else None],
                    hidden_as_of=ha, pivot_hidden_as_of=tb[0][4] if tb else None, hidden_rows=bool(gr[1]))

    def agree(r):
        vals = [r['tb'], r['claims'], r['grid'], r['rolling']] + ([r['explain']] if r['explain'] is not None else [])
        return len(set(vals)) == 1

    # a hidden claim: one more position's pay, copied from a pay claim at a position (personal) at OpsUS in June
    src = s.one("""select claim_id from ul.claim where tenant_id = ul.t() and scenario_id = %s and period_id = %s and entity_id = %s and account_id = %s
                   and sensitivity = 'personal' and workspace_id is null order by claim_id limit 1""", (act, per, opsus, sal))
    R['pay_by_position_is_personal'] = src is not None

    def post(amount, sens_from=src):
        tx = s.begin(P['Admin'], 'load', 'one position %s' % amount)
        s.q("""insert into ul.claim (tenant_id, scenario_class, fiscal_year, tx, application_id, model_id, scenario_id, period_id, entity_id, account_id,
                 flow_id, origin_id, counterparty_id, book_id, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10, unit_id, amount, kind)
               select tenant_id, scenario_class, fiscal_year, %s, application_id, model_id, scenario_id, period_id, entity_id, account_id,
                      flow_id, origin_id, counterparty_id, book_id, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10, unit_id, %s, kind
               from ul.claim where tenant_id = ul.t() and claim_id = %s""", (tx, amount, sens_from))
        s.commit()
        return tx

    # a part the planner is cleared for: pay booked without a position (internal), so the cell has a visible part
    tx = s.begin(P['Admin'], 'load', 'pay without a position')
    usd = [u for u, c_ in e.unit_code.items() if c_ == 'USD'][0]
    s.q("""insert into ul.claim (tenant_id, scenario_class, fiscal_year, tx, application_id, model_id, scenario_id, period_id, entity_id,
             account_id, flow_id, origin_id, unit_id, amount, kind)
           values (ul.t(), 'actual', 2026, %s, 1, (select model_id from ul.model where tenant_id = ul.t() and kind = 'close' limit 1), %s, %s, %s, %s, %s, %s, %s, 250000, 'fact')""",
        (tx, act, per, opsus, sal, e.flow['F_MVT'], e.origin['O_LEDGER'], usd))
    s.commit()
    # ---- before anything is approved: the hidden part is not included at all, and says so
    a = reads()
    tx_a = a['as_of']
    R['before_approval_hidden_not_included'] = a['hidden_as_of'] is None and a['pivot_hidden_as_of'] == {'Actual': None} and not a['hidden_rows']
    R['before_approval_planner_reads_cleared_part'] = agree(a) and a['tb'] == every(tx_a, cleared_only=True) < every(tx_a)
    # ---- the attack (v3 before decision 121: 150,039.00 then 157,384.67): read, one hidden claim posted, read again
    tx_b = post(734567)
    b_cut_a, b_cut_b, b_now = reads(tx_a), reads(tx_b), reads()
    R['cleared_reader_sees_the_claim'] = every(tx_b) - every(tx_a) == 734567
    R['d121_attack_before_approval_gives_0'] = (b_cut_b['tb'] - b_cut_a['tb'] == 0 and b_now['tb'] - a['tb'] == 0
                                                and agree(b_cut_a) and agree(b_cut_b) and agree(b_now))
    # ---- approval: a snapshot of Actual at a sealed commit after the claim, published (prepared by Admin, approved by Approver)
    R['history_sealed'] = seal_long(s)
    sealed = s.one("select sealed_tx from ul.tenant where tenant_id = ul.t()")
    R['snapshot_covers_the_claim'] = sealed >= tx_b
    rs, _ = rule_set(s, P['Admin'], 'leak_rules')
    tx = s.begin(P['Admin'], 'config', 'actual snapshot')
    sid = s.one("""insert into ul.snapshot (tenant_id, snapshot_id, application_id, model_id, scenario_id, purpose, period_from_id, period_to_id, scope,
                     as_of_tx, rule_set_id, rule_set_hash, engine_version, engine_hash, kernel_version, encoding_version, structure_basis, requested_by, created_tx)
                   values (ul.t(), gen_random_uuid(), 1, (select model_id from ul.model where tenant_id = ul.t() and kind = 'close' limit 1), %s, 'plan_version',
                           %s, %s, '{}', %s, %s, ul.rule_set_hash(%s), 'ulp', '\\x00', 'k1', 1, 'as_was', %s, %s) returning snapshot_id""",
                (act, per, per, sealed, rs, rs, P['Admin'], tx))
    s.commit()
    certify_build(s, e, sid)
    pub = publish(s, e, sid, rs, P)
    tx_pub = s.one("select tx from ul.publication where tenant_id = ul.t() and publication_id = %s", (pub,))
    c = reads()
    R['after_approval_hidden_as_of_is_the_snapshot'] = c['hidden_as_of'] == sealed and c['pivot_hidden_as_of'] == {'Actual': sealed} and c['hidden_rows']
    R['after_approval_total_is_the_approved_figure'] = agree(c) and c['tb'] == every(tx_pub, True) + (every(sealed) - every(sealed, True))
    R['read_before_the_approval_unchanged'] = reads(tx_b)['tb'] == b_cut_b['tb']
    # decision 64 still holds for the approved part: hidden rows carry no grain and no claim ids; the explanation shows
    # them as one line; the rolling month is flagged
    hr = pl.execute("select dims, source_claims, origin from ledger.grid('Actual', 'FY2026 P06', null, %s) where hidden_detail",
                    (json.dumps({'Entity': ['OpsUS'], 'Account': ['Salaries']}),)).fetchall()
    exh = pl.execute("select kind from ledger.explain_cell('Actual', 'FY2026 P06', %s) where hidden_detail", (json.dumps({'Entity': 'OpsUS', 'Account': 'Salaries'}),)).fetchall()
    rf = pl.execute("select hidden_detail from ledger.rolling('Actual', 'FY2026 P06', 1, %s)", (json.dumps({'Entity': ['OpsUS'], 'Account': ['Salaries']}),)).fetchone()[0]
    pl.commit()
    R['approved_hidden_rows_have_no_grain'] = len(hr) > 0 and all(r[0] == {} and r[1] is None and r[2] is None for r in hr)
    R['approved_hidden_part_one_explain_line'] = [r[0] for r in exh] == ['hidden detail'] and rf is True
    # ---- the attack again, after the approval: still 0 for the planner, while the cleared total moves by the claim
    tx_d = post(512301)
    d_pub, d_d, d_now = reads(tx_pub), reads(tx_d), reads()
    R['cleared_reader_sees_the_second_claim'] = every(tx_d) - every(tx_pub) == 512301
    R['d121_attack_after_approval_gives_0'] = d_d['tb'] - d_pub['tb'] == 0 and d_now['tb'] - c['tb'] == 0 and agree(d_d) and agree(d_now)
    # ---- what the planner may see stays live: a travel claim (internal) shows at once
    te = lambda cut=None: sum(int(float(v)) for r in pl.execute("select cells from ledger.pivot('te_opsus', %s, '[]', 1, 100)",
                                                             (json.dumps({} if cut is None else {'cut': cut}),)).fetchall() for v in r[0].values())
    te0 = te(); pl.commit()
    tx = s.begin(P['Admin'], 'load', 'travel')
    s.q("""insert into ul.claim (tenant_id, scenario_class, fiscal_year, tx, application_id, model_id, scenario_id, period_id, entity_id,
             account_id, flow_id, origin_id, unit_id, amount, kind)
           values (ul.t(), 'actual', 2026, %s, 1, (select model_id from ul.model where tenant_id = ul.t() and kind = 'close' limit 1), %s, %s, %s, %s, %s, %s, %s, 4321, 'fact')""",
        (tx, act, per, opsus, e.acc['Travel_Expense'], e.flow['F_MVT'], e.origin['O_LEDGER'], usd))
    s.commit()
    te1 = te(); pl.commit()
    R['d121_visible_part_stays_live'] = te1 - te0 == 4321
    R['figures'] = dict(before=a, attack_before=dict(cut_a=b_cut_a['tb'], cut_b=b_cut_b['tb']), approved=dict(sealed=sealed, pub=tx_pub, read=c),
                        attack_after=dict(cut_pub=d_pub['tb'], cut_d=d_d['tb']), cleared=dict(a=every(tx_a), b=every(tx_b), d=every(tx_d)))
    pl.close()
    return R


# ======================================================================================= 122: calculated and consolidated
def approve(s, e, P, scen, model_id, p_from, p_to, code):
    """An approved snapshot of a scenario: sealed history, a rule set, a built snapshot, a publication (prepared by
    Admin, approved by Approver). Returns (sealed commit, publication commit)."""
    ok_ = seal_long(s)
    sealed = s.one("select sealed_tx from ul.tenant where tenant_id = ul.t()")
    rs, _ = rule_set(s, P['Admin'], code)
    tx = s.begin(P['Admin'], 'config', 'snapshot ' + code)
    sid = s.one("""insert into ul.snapshot (tenant_id, snapshot_id, application_id, model_id, scenario_id, purpose, period_from_id, period_to_id, scope,
                     as_of_tx, rule_set_id, rule_set_hash, engine_version, engine_hash, kernel_version, encoding_version, structure_basis, requested_by, created_tx)
                   values (ul.t(), gen_random_uuid(), 1, %s, %s, 'plan_version', %s, %s, '{}', %s, %s, ul.rule_set_hash(%s), 'ulp', '\\x00', 'k1', 1, 'as_was', %s, %s)
                   returning snapshot_id""", (model_id, scen, p_from, p_to, sealed, rs, rs, P['Admin'], tx))
    s.commit()
    certify_build(s, e, sid)
    pub = publish(s, e, sid, rs, P)
    return ok_, sealed, s.one("select tx from ul.publication where tenant_id = ul.t() and publication_id = %s", (pub,))


def leak_calc():
    R = {}
    s, e, g, same, L = build('v13leak2', OUT, clearance='restricted')
    add_projects(s, e)
    e = Engine(s)
    X, n = plan_data(s, e)
    e = Engine(s)
    P = {n_: s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (n_,)) for n_ in ('Admin', 'Approver', 'Planner')}
    La = Loader(s, actor=P['Admin']); La.app = 1
    La.apply({'links': [{'type': 'entity_controller', 'from': 'TOTAL', 'to': 'Approver'}, {'type': 'entity_controller', 'from': 'TOTAL', 'to': 'Planner'}],
              'definitions': [dict(kind='grid', code='opex_pay', source='calculated', model='Opex', scenarios=['Plan'], **{'from': 'FY2026 P01'},
                                   rows=['Entity', 'Account'], columns='Period', filters={'Account': ['Salaries', 'Benefits']})]}, 'calc leak')
    s.commit()
    s.q("select ul.derive_security(1, %s)", (e.pend[e.pid['FY2026 P06']],)); s.commit()
    _, C = logins(s, ['Planner'])
    pl = C['Planner']
    plan, p01 = e.scenario['Plan'], e.pid['FY2026 P01']
    opex = s.one("select model_id from ul.model where tenant_id = ul.t() and code = 'Opex'")
    grid = lambda: (lambda rows: (sum(int(float(v)) for r in rows for v in r[0].values()), rows[0][1] if rows else None))(
        pl.execute("select cells, hidden_as_of from ledger.pivot('opex_pay')").fetchall())

    def as_planner(fn):
        with e.as_reader(P['Planner']):
            out = fn()
        s.commit()
        return out
    full_now = lambda tx=None: Calc(Engine(s), 'Plan', tx=tx).total('Opex', 'Salaries', 'FY2026 P01')
    # one position's pay in the plan: copied from a Workforce input at a position (personal), with another amount
    src = s.one("""select c.claim_id from ul.claim c join ul.model m on m.tenant_id = c.tenant_id and m.model_id = c.model_id
                   where c.tenant_id = ul.t() and c.scenario_id = %s and c.period_id = %s and m.code = 'Workforce' and c.sensitivity = 'personal'
                     and c.workspace_id is null and c.amount > 0 and ul.member_code(c.account_id) = 'Headcount' order by c.claim_id limit 1""", (plan, p01))
    R['plan_pay_input_is_personal'] = src is not None

    def post_hidden():
        tx = s.begin(P['Admin'], 'load', 'one more head')
        s.q("""insert into ul.claim (tenant_id, scenario_class, fiscal_year, tx, application_id, model_id, scenario_id, period_id, entity_id, account_id,
                 flow_id, origin_id, counterparty_id, book_id, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10, unit_id, amount, kind)
               select tenant_id, scenario_class, fiscal_year, %s, application_id, model_id, scenario_id, period_id, entity_id, account_id,
                      flow_id, origin_id, counterparty_id, book_id, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10, unit_id, amount, kind
               from ul.claim where tenant_id = ul.t() and claim_id = %s""", (tx, src))
        s.commit()
        return tx
    # ---- the calculated grid, cached for every clearance at two commits around a hidden change
    v1 = cache_views(e, 'Plan'); s.commit()
    g1 = grid(); pl.commit()
    run1 = as_planner(lambda: Calc(Engine(s), 'Plan').total('Opex', 'Salaries', 'FY2026 P01'))
    f1 = full_now()
    tx_h = post_hidden()
    v2 = cache_views(Engine(s), 'Plan'); s.commit()
    g2 = grid(); pl.commit()
    run2 = as_planner(lambda: Calc(Engine(s), 'Plan').total('Opex', 'Salaries', 'FY2026 P01'))
    f2 = full_now()
    R['cleared_total_moves'] = f2 != f1
    R['d122_calculated_grid_attack_gives_0'] = g2[0] == g1[0] and g1[1] in (None, {'Plan': None})     # no rows at all: nothing approved, pay is all of it
    R['d122_reader_run_attack_gives_0'] = run1 == run2
    R['views_cached'] = sorted(v['view'] or 'full' for v in v2)
    # ---- consolidated reads (the trial balance consolidation and drivers read) as a person: Actual, OpsUS June salaries
    act, p06, opsus, sal = e.scenario['Actual'], e.pid['FY2026 P06'], _mid(e, 'Entity', 'OpsUS'), e.acc['Salaries']
    tbq = lambda: s.one("""select coalesce(sum(t.amount), 0) from ul.tb_cells(%s, %s) t where t.entity_id = %s and t.account_id = %s and t.period_id = %s""",
                        (act, e.pend[p06], opsus, sal, p06))
    ctq = lambda: s.one("""select coalesce(sum(t.amount), 0) from ul.claim_tb(%s, %s, null) t where t.entity_id = %s and t.account_id = %s and t.period_id = %s""",
                        (act, e.pend[p06], opsus, sal, p06))
    srcA = s.one("""select claim_id from ul.claim where tenant_id = ul.t() and scenario_id = %s and period_id = %s and entity_id = %s and account_id = %s
                    and sensitivity = 'personal' and workspace_id is null order by claim_id limit 1""", (act, p06, opsus, sal))
    service1 = int(tbq()); s.commit()
    c1_ = as_planner(lambda: (int(tbq()), int(ctq())))
    tx = s.begin(P['Admin'], 'load', 'one position actual')
    s.q("""insert into ul.claim (tenant_id, scenario_class, fiscal_year, tx, application_id, model_id, scenario_id, period_id, entity_id, account_id,
             flow_id, origin_id, counterparty_id, book_id, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10, unit_id, amount, kind)
           select tenant_id, scenario_class, fiscal_year, %s, application_id, model_id, scenario_id, period_id, entity_id, account_id,
                  flow_id, origin_id, counterparty_id, book_id, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10, unit_id, 734567, kind
           from ul.claim where tenant_id = ul.t() and claim_id = %s""", (tx, srcA))
    s.commit()
    service2 = int(tbq()); s.commit()
    c2_ = as_planner(lambda: (int(tbq()), int(ctq())))
    R['service_consolidated_read_moves_by_the_claim'] = service2 - service1 == 734567
    R['d122_consolidated_attack_gives_0'] = c1_ == c2_
    # ---- after approvals of Plan and Actual: the reader's figures are the approved ones, and stay there
    ok1, sealed_p, pub_p = approve(s, e, P, plan, opex, p01, p01, 'leak2_plan')
    ok2, sealed_a, pub_a = approve(s, e, P, act, s.one("select model_id from ul.model where tenant_id = ul.t() and kind = 'close' limit 1"), p06, p06, 'leak2_act')
    R['history_sealed'] = ok1 and ok2 and sealed_p >= tx_h and sealed_a >= tx
    v3 = cache_views(Engine(s), 'Plan'); s.commit()
    g3 = grid(); pl.commit()
    iv3 = next(v for v in v3 if v['view'] == 'internal')
    R['d122_after_approval_grid_is_approved'] = g3[1] == {'Plan': iv3['hidden_tx']} and iv3['hidden_tx'] == sealed_p and g3[0] != g1[0]
    c3_ = as_planner(lambda: (int(tbq()), int(ctq())))
    R['d122_after_approval_consolidated_is_approved'] = c3_[0] == c3_[1] == service2 and c3_ != c1_
    post_hidden()
    v4 = cache_views(Engine(s), 'Plan'); s.commit()
    g4 = grid(); pl.commit()
    R['d122_attack_after_approval_gives_0'] = g4[0] == g3[0] and full_now() != f2
    R['figures'] = dict(grid=[g1[0], g2[0], g3[0], g4[0]], reader_run=[run1, run2], full=[f1, f2], consolidated=dict(service=[service1, service2],
                        reader=[c1_, c2_, c3_]), sealed=[sealed_p, sealed_a])
    pl.close()
    return R


# ======================================================================================= 123: workforce group pay
def leak_workforce():
    R = {}
    from datetime import date as _d
    s, e, g, same, L = build('v13leak3', OUT, clearance='restricted')
    P = {n_: s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (n_,)) for n_ in ('Admin', 'Approver', 'Planner')}
    La = Loader(s, actor=P['Admin']); La.app = 1
    La.apply({'links': [{'type': 'entity_controller', 'from': 'TOTAL', 'to': 'Approver'}, {'type': 'entity_controller', 'from': 'TOTAL', 'to': 'Planner'}]}, 'wf leak')
    s.commit()
    s.q("select ul.derive_security(1, %s)", (e.pend[e.pid['FY2026 P06']],)); s.commit()
    e = Engine(s)
    act, p06 = e.scenario['Actual'], e.pid['FY2026 P06']
    path = ['position_cc', 'cc_function']
    svc = lambda: {k: v['pay'] for k, v in Engine(s).workforce(act, p06, path, k=3).items()}

    def mine():
        with e.as_reader(P['Planner']):
            out = {k: v['pay'] for k, v in e.workforce(act, p06, path, k=3).items()}
        s.commit()
        return out
    slot = s.one("select slot from ul.dim where tenant_id = ul.t() and code = 'Position'")
    src, pos = (s.q(f"""select claim_id, d{slot} from ul.claim where tenant_id = ul.t() and scenario_id = %s and period_id = %s and account_id = %s
                           and d{slot} is not null and workspace_id is null order by claim_id limit 1""", (act, p06, e.acc['Salaries'])) or [(None, None)])[0]

    def post(amount):
        tx = s.begin(P['Admin'], 'load', 'pay %s' % amount)
        s.q("""insert into ul.claim (tenant_id, scenario_class, fiscal_year, tx, application_id, model_id, scenario_id, period_id, entity_id, account_id,
                 flow_id, origin_id, counterparty_id, book_id, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10, unit_id, amount, kind)
               select tenant_id, scenario_class, fiscal_year, %s, application_id, model_id, scenario_id, period_id, entity_id, account_id,
                      flow_id, origin_id, counterparty_id, book_id, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10, unit_id, %s, kind
               from ul.claim where tenant_id = ul.t() and claim_id = %s""", (tx, amount, src))
        s.commit()
        return tx
    diff = lambda a, b: {k: (b.get(k) or 0) - (a.get(k) or 0) for k in set(a) | set(b) if (a.get(k) or 0) != (b.get(k) or 0)}
    # ---- before any approval: the planner gets no groups; the service's group pay moves by one person's pay
    s1, m1 = svc(), mine()
    R['before_approval_planner_gets_no_groups'] = m1 == {} and len(s1) > 0
    tx_b = post(734567)
    s2, m2 = svc(), mine()
    R['service_group_moves_by_the_claim'] = sorted(diff(s1, s2).values()) == [734567]
    R['d123_attack_before_approval_gives_nothing'] = m2 == {}
    # ---- after an approval of Actual: the planner reads the approved group pay; another person's pay moves nothing for them
    close = s.one("select model_id from ul.model where tenant_id = ul.t() and kind = 'close' limit 1")
    ok_, sealed, tx_pub = approve(s, e, P, act, close, p06, p06, 'leak3_act')
    R['history_sealed'] = ok_ and sealed >= tx_b
    m3, s3 = mine(), svc()
    R['after_approval_planner_reads_approved_pay'] = m3 == s3 and len(m3) > 0
    post(512301)
    m4, s4 = mine(), svc()
    R['d123_attack_after_approval_gives_0'] = m4 == m3 and sorted(diff(s3, s4).values()) == [512301]
    # ---- a position moved to another group after the approval: the service's two groups move, the planner's do not
    d6 = e.pend[p06]
    lt = s.one("select ul.lt(1, 'position_cc')")
    cur = s.one("select to_member_id from ul.links_at(%s) where link_type_id = %s and from_member_id = %s", (d6, lt, pos))
    fn = lambda cc: s.one("select to_member_id from ul.links_at(%s) where link_type_id = ul.lt(1, 'cc_function') and from_member_id = %s", (d6, cc))
    other = s.one("""select distinct l.to_member_id from ul.links_at(%s) l where l.link_type_id = %s and l.to_member_id <> %s
                     and exists (select 1 from ul.links_at(%s) f where f.link_type_id = ul.lt(1, 'cc_function') and f.from_member_id = l.to_member_id
                                 and f.to_member_id <> (select x.to_member_id from ul.links_at(%s) x where x.link_type_id = ul.lt(1, 'cc_function') and x.from_member_id = %s))
                     order by 1 limit 1""", (d6, lt, cur, d6, d6, cur))
    R['found_a_cost_centre_in_another_function'] = other is not None and fn(other) != fn(cur)
    cs = s.one("select ul.cs_open(1, 'structure', 'Move one position', %s, %s)", (_d(2026, 6, 1), P['Admin']))
    s.q("select ul.cs_move(%s, 'position_cc', %s, %s, 1)", (cs, pos, other))
    s.q("select ul.cs_submit(%s)", (cs,)); s.q("select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs, P['Approver'], cs))
    s.q("select ul.cs_apply(%s, %s)", (cs, P['Admin'])); s.commit()
    m5, s5 = mine(), svc()
    R['service_two_groups_move'] = len(diff(s4, s5)) == 2 and sum(diff(s4, s5).values()) == 0
    R['d123_move_after_approval_moves_nothing_for_planner'] = m5 == m3
    R['figures'] = dict(service_groups=len(s1), service_diffs=[diff(s1, s2), diff(s3, s4), diff(s4, s5)], planner_groups=len(m3), sealed=sealed)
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
    R['leak'] = leak(); print('leak', json.dumps(R['leak'], default=str)[:1500], flush=True)
    R['leak_calc'] = leak_calc(); print('leak_calc', json.dumps(R['leak_calc'], default=str)[:1500], flush=True)
    R['leak_workforce'] = leak_workforce(); print('leak_workforce', json.dumps(R['leak_workforce'], default=str)[:1500], flush=True)
    R['seconds'] = round(time.time() - t0, 1)
    sys.exit(finish(R, f'{RESULTS}/t21_v013_review.json', info=('figures', 'runs', 'planner_clearance', 'views_cached', 'units_in_data', 'planner_entities_before',
                                                                 'planner_entities_after_refusal', 'seconds', 'message', 'expected')))
