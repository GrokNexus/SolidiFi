"""Decisions 87 to 98: the schema gaps the interface instruction named (platform-v3.md section 19.12), each tested.
  pivot      87 columns as several dimensions; 88 grids at the trial-balance grain read the TB totals, not the claims:
             the same cells and hidden flags both ways, exact between merges, row security kept
  feed       89 a commit wakes listeners (only when it commits); ledger.changes says what changed, within the caller's scope
  spread     90 ledger.spread_to_children: a quarter to its months, a cost-centre parent to its leaves, profiles,
             members the links refuse left out, kind spread, one rounding rule, retry by request id
  cells      91 ledger.submit_cells and ledger.cell_values: text, date and list values with history, scope, locks
  defects    92 to 94, the UX review's schema defects: a missing side gives a blank variance and claims netting to zero
             read 0 in a TB grid; no default direction (a grid may state one for accounts without their own, never
             reverse one); work items carry a due date set at creation or by an event, kept in the history, sortable
  grid       95 to 98, from the DaTaKaku R4 review: a read pinned to one commit, its pages continued by cursor while others
             save, an explicit cut, late lower commits and a changed grid refused; a form saved with the commit it was read
             at refuses a cell changed since; a state for every cell; rounding ties by a stable key, not by position
  concurrency 107 two spreads of one parent at once end at the value one of them typed; two saves of one text cell
             queue instead of failing; 108 a conflict and a reused request id carry their SQLSTATE (UL409, UL422) and JSON
Every expected figure is worked out here from what is read before the call, not read back from what is tested.

Run: PGDATABASE=lm python3 tests/t19_interface_gaps.py"""
import sys, os, json, uuid, time, select, threading
import psycopg
from fractions import Fraction as Fr
from collections import defaultdict
sys.path.insert(0, __import__('os').environ.get('UL_ROOT', '.'))
from tests.common import *
from tests.t01_dayone import OUT
from tests.t14_ledger_api import su, login
from tests.t18_capability_gaps import plan_data, add_projects, refused, ok, lr_split, opex_actuals
from ulp.pack import Loader

RESULTS = 'results'


def main():
    t0 = time.time()
    R = {}
    s, e, g, same, L = build('ifgaps', OUT, clearance='restricted')
    add_projects(s, e)
    e = Engine(s)
    X, n = plan_data(s, e)
    opex_actuals(s, e, g)
    e = Engine(s)
    # logins: the approver controls the whole group, the planner OpsUS only (entity scope from responsibility links)
    P = {n: s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (n,)) for n in ('Admin', 'Planner', 'Approver')}
    La = Loader(s, actor=P['Admin']); La.app = 1
    La.apply({'links': [{'type': 'entity_controller', 'from': 'TOTAL', 'to': 'Approver'}, {'type': 'entity_controller', 'from': 'OpsUS', 'to': 'Planner'}]}, 'controllers')
    s.commit()
    s.q("select ul.derive_security(1, %s)", (e.pend[e.pid['FY2026 P06']],)); s.commit()
    # the approver is cleared for everything (pay and travel are booked by person, personal data): since decision 121 a
    # reader who is not sees that detail only as approved, and nothing is approved here
    s.q("update ul.principal set clearance = 'restricted' where tenant_id = ul.t() and principal_id = %s", (P['Approver'],)); s.commit()
    a0 = su(); C = {}
    for n_ in ('Planner', 'Approver'):
        ln = f'ig_{n_.lower()}_{str(s.tenant)[:6]}'
        a0.execute(f'drop role if exists {ln}'); a0.execute(f'create role {ln} login in role ledger_login')
        a0.execute("insert into ul.login_binding (login_name, tenant_id, principal_id, may_approve) values (%s, %s, %s, %s)", (ln, s.tenant, P[n_], n_ == 'Approver'))
        C[n_] = login(ln)
    pl, ap = C['Planner'], C['Approver']
    piv = lambda c_, grid, params='{}': c_.execute("select row_no, row_key, cells, total_rows, hidden_detail, as_of_tx, read_from from ledger.pivot(%s, %s, '[]', 1, 1000)",
                                                   (grid, params)).fetchall()

    # ============================================================== 87, 88: pivot
    pv = R['pivot'] = {}
    La.apply({'definitions': [
        dict(kind='grid', code='tb_by_period', source='ledger', scenarios=['Actual', 'Plan'], **{'from': 'FY2026 P01', 'to': 'FY2026 P06'},
             rows=['Entity', 'Account'], columns='Period'),
        dict(kind='grid', code='scen_x_period', source='ledger', scenarios=['Actual', 'Plan'], **{'from': 'FY2026 P01', 'to': 'FY2026 P03'},
             rows=['Account'], columns=['Scenario', 'Period'], filters={'Account': ['Rent', 'Travel_Expense', 'Salaries']}),
        dict(kind='grid', code='entity_x_cc', source='ledger', scenarios=['Plan'], **{'from': 'FY2026 P01', 'to': 'FY2026 P03'},
             rows=['Account'], columns=['Entity', 'CostCentre'], filters={'Account': ['Rent']}),
        dict(kind='grid', code='bad_both', source='ledger', scenarios=['Plan'], **{'from': 'FY2026 P01'}, rows=['Account'], columns=['Account', 'Period']),
        dict(kind='grid', code='bad_variance', source='ledger', scenarios=['Actual', 'Plan'], **{'from': 'FY2026 P01'}, rows=['Account'],
             columns=['Scenario', 'Period'], variance={'observed': 'Actual', 'baseline': 'Plan'})]}, 'interface grids')
    s.commit()
    # 88: the same grid both ways, for a reader cleared for everything and for one who is not
    for who, c_ in (('approver', ap), ('planner', pl)):
        t1 = time.time(); tb = piv(c_, 'tb_by_period'); t_tb = time.time() - t1
        t1 = time.time(); cl = piv(c_, 'tb_by_period', json.dumps({'read': 'claims'})); t_cl = time.time() - t1
        c_.commit()
        norm = lambda rows: {json.dumps(r[1], sort_keys=True): ({k: float(v) for k, v in r[2].items()}, r[4]) for r in rows}
        pv[f'tb_equals_claims_{who}'] = dict(rows=len(tb), equal=norm(tb) == norm(cl), routes=[tb[0][6], cl[0][6]],
                                             tb_ms=round(t_tb * 1000, 1), claims_ms=round(t_cl * 1000, 1),
                                             ok=norm(tb) == norm(cl) and len(tb) > 20 and tb[0][6] == 'tb_total' and cl[0][6] == 'claims')
    tbp = piv(pl, 'tb_by_period'); pl.commit()
    pv['planner_scope_kept'] = {r[1]['Entity'] for r in tbp} == {'OpsUS'}
    # exact between merges: an input lands in the write log; the TB route shows it before any merge
    before = {json.dumps(r[1], sort_keys=True): r[2] for r in piv(pl, 'tb_by_period')}; pl.commit()
    key = json.dumps({'Entity': 'OpsUS', 'Account': 'Travel_Expense', 'Unit': 'USD'}, sort_keys=True)     # decision 117: rows carry their unit
    unmerged = s.one("select count(*) from ul.tb_write_log where tenant_id = ul.t()")
    pl.execute("select ledger.submit(%s, 'input', %s)", (str(uuid.uuid4()), json.dumps([dict(scenario='Plan', period='FY2026 P04', entity='OpsUS',
               account='Travel_Expense', dims={'CostCentre': 'CC_OpsUS_00'}, model='Opex', amount=777_00)]))); pl.commit()
    after = {json.dumps(r[1], sort_keys=True): r[2] for r in piv(pl, 'tb_by_period')}; pl.commit()
    pv['exact_between_merges'] = dict(log_rows_before=unmerged,
                                      ok=float(after[key].get('FY2026 P04', 0)) - float((before.get(key) or {}).get('FY2026 P04', 0)) == 777_00)
    s.q("select ul.tb_merge()"); s.commit()
    merged = {json.dumps(r[1], sort_keys=True): r[2] for r in piv(pl, 'tb_by_period')}; pl.commit()
    pv['same_after_merge'] = merged == after
    # 87: Scenario x Period columns, against a sum of the claims worked out here
    exp = defaultdict(int)
    # decision 117: the whole group's rows are one per account and unit; until 2026-12-24 this check expected every
    # entity's currency added into one row (EUR + GBP + USD), which is the defect decision 117 fixes
    for acc, un, sc, per, amt in s.q("""select a.code, u.code, sc.code, p.label, c.amount from ul.claim c join ul.member a on a.tenant_id = c.tenant_id and a.member_id = c.account_id
            join ul.unit u on u.tenant_id = c.tenant_id and u.unit_id = c.unit_id
            join ul.scenario sc on sc.tenant_id = c.tenant_id and sc.scenario_id = c.scenario_id join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id
            where c.tenant_id = ul.t() and c.workspace_id is null and a.code in ('Rent', 'Travel_Expense', 'Salaries') and sc.code in ('Actual', 'Plan')
              and p.label in ('FY2026 P01', 'FY2026 P02', 'FY2026 P03') and p.grain = 'period'
              and not exists (select 1 from ul.claim_retraction r where r.tenant_id = c.tenant_id and r.scenario_class = c.scenario_class
                              and r.fiscal_year = c.fiscal_year and r.claim_id = c.claim_id)"""):
        exp[(acc, un, f'{sc} | {per}')] += amt
    sx = piv(ap, 'scen_x_period'); ap.commit()
    got = {(r[1]['Account'], r[1]['Unit'], k): int(v) for r in sx for k, v in r[2].items()}
    pv['scenario_x_period'] = dict(cells=len(got), routes=sorted({r[6] for r in sx}),
                                   ok=got == {k: v for k, v in exp.items() if v != 0} and {k.split(' | ')[0] for a_, u_, k in got} == {'Actual', 'Plan'} and sx[0][6] == 'tb_total')
    # 87 with a custom dimension in the columns: read from the claims, keys "Entity | CostCentre"
    ec = piv(ap, 'entity_x_cc'); ap.commit()
    exp2 = defaultdict(int)
    cc_slot = s.one("select slot from ul.dim where tenant_id = ul.t() and code = 'CostCentre'")
    for ent, cc, amt in s.q(f"""select en.code, cc.code, c.amount from ul.claim c join ul.member en on en.tenant_id = c.tenant_id and en.member_id = c.entity_id
            join ul.member a on a.tenant_id = c.tenant_id and a.member_id = c.account_id join ul.member cc on cc.tenant_id = c.tenant_id and cc.member_id = c.d{cc_slot}
            join ul.scenario sc on sc.tenant_id = c.tenant_id and sc.scenario_id = c.scenario_id join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id
            where c.tenant_id = ul.t() and c.workspace_id is null and a.code = 'Rent' and sc.code = 'Plan' and p.grain = 'period'
              and p.label in ('FY2026 P01', 'FY2026 P02', 'FY2026 P03')
              and not exists (select 1 from ul.claim_retraction r where r.tenant_id = c.tenant_id and r.scenario_class = c.scenario_class
                              and r.fiscal_year = c.fiscal_year and r.claim_id = c.claim_id)"""):
        exp2[f'{ent} | {cc}'] += amt
    got2 = {k: int(v) for r in ec for k, v in r[2].items()}
    pv['entity_x_costcentre'] = dict(columns=len(got2), route=ec[0][6] if ec else None, ok=got2 == dict(exp2) and len(got2) > 8 and ec[0][6] == 'claims')
    pv['row_and_column_refused'] = refused(ap, lambda: piv(ap, 'bad_both'), 'either a row or a column')
    pv['variance_needs_scenario_columns'] = refused(ap, lambda: piv(ap, 'bad_variance'), 'Scenario as its only column')
    pv['ok'] = ok(pv)

    # ============================================================== 89: change feed
    fd = R['feed'] = {}
    lis = su(); lis.execute('listen ul_commit')
    def heard(wait=2.0):
        got_, t_ = 0, time.time() + wait
        while time.time() < t_:
            if select.select([lis.pgconn.socket], [], [], max(0, t_ - time.time())) == ([], [], []):
                break
            lis.pgconn.consume_input()
            while lis.pgconn.notifies() is not None:
                got_ += 1
        return got_
    heard(0.3)
    last = pl.execute("select max(tx) from ledger.changes(0, 1000)").fetchone()[0]; pl.commit()
    line = lambda ent='OpsUS', cc='CC_OpsUS_00', amt=100_00, per='FY2026 P05': dict(scenario='Plan', period=per, entity=ent, account='Travel_Expense',
                                                                                 dims={'CostCentre': cc}, model='Opex', amount=amt)
    pl.execute("select ledger.submit(%s, 'input', %s)", (str(uuid.uuid4()), json.dumps([line()])))
    fd['nothing_before_commit'] = heard(0.5) == 0
    pl.commit()
    fd['woken_on_commit'] = heard() >= 1
    pl.execute("select ledger.submit(%s, 'input', %s)", (str(uuid.uuid4()), json.dumps([line(amt=5)]))); pl.rollback()
    fd['rollback_wakes_no_one'] = heard(0.8) == 0
    t_eu = ap.execute("select ledger.submit(%s, 'input', %s)", (str(uuid.uuid4()), json.dumps([line('OpsEU', 'CC_OpsEU_00')]))).fetchone()[0]; ap.commit()
    heard(0.5)
    mine = pl.execute("select tx, kind, scenarios, periods, entities, claims from ledger.changes(%s)", (last,)).fetchall(); pl.commit()
    theirs = ap.execute("select tx, entities from ledger.changes(%s)", (last,)).fetchall(); ap.commit()
    fd['planner_sees_own_change'] = dict(rows=[list(r) for r in mine],
                                         ok=len(mine) == 1 and mine[0][2] == ['Plan'] and mine[0][3] == ['FY2026 P05'] and mine[0][4] == ['OpsUS'] and mine[0][5] == 1)
    fd['other_entity_hidden_from_planner'] = all(r[0] != t_eu for r in mine)
    fd['approver_sees_both'] = len(theirs) == 2 and theirs[-1] == (t_eu, ['OpsEU'])
    La.apply({'definitions': [dict(kind='grid', code='feed_probe', source='ledger', scenarios=['Plan'], **{'from': 'FY2026 P01'}, rows=['Account'], columns='Period')]}, 'probe')
    s.commit()
    fd['config_change_told_to_everyone'] = any(r[1] == 'config' for r in pl.execute("select * from ledger.changes(%s)", (t_eu,)).fetchall()); pl.commit()
    fd['limit_refused'] = refused(pl, lambda: pl.execute("select * from ledger.changes(0, 5000)"), '1 to 1000')
    fd['ok'] = ok(fd)

    # ============================================================== 90: spread to children
    sp = R['spread'] = {}
    cur = lambda c_, per, ent='OpsUS', acc='Rent', cc='CC_OpsUS_01', sc='Plan': int(sum(r[0] for r in c_.execute(
        "select amount from ledger.grid(%s, %s, %s, %s)", (sc, per, per, json.dumps({'Entity': [ent], 'Account': [acc], 'CostCentre': [cc]}))).fetchall()))
    q3 = ['FY2026 P07', 'FY2026 P08', 'FY2026 P09']
    b0 = [cur(pl, m) for m in q3]; pl.commit()
    total = 123_456_79
    w = [Fr(x) for x in b0]
    exp_q = lr_split(total, [x / sum(w) for x in w]) if sum(w) else lr_split(total, [Fr(1, 3)] * 3)
    cell = dict(scenario='Plan', period='FY2026 Q3', entity='OpsUS', account='Rent', dims={'CostCentre': 'CC_OpsUS_01'}, model='Opex', over='Period')
    rq = str(uuid.uuid4())
    tq = pl.execute("select ledger.spread_to_children(%s, %s, %s)", (rq, json.dumps(cell), total)).fetchone()[0]; pl.commit()
    a0 = [cur(pl, m) for m in q3]; pl.commit()
    sp['quarter_to_months_existing'] = dict(before=b0, after=a0, expected=exp_q, ok=a0 == exp_q and sum(a0) == total and sum(b0) != 0)
    sp['retry_same_commit'] = pl.execute("select ledger.spread_to_children(%s, %s, %s)", (rq, json.dumps(cell), total)).fetchone()[0] == tq; pl.commit()
    sp['lines_are_kind_spread'] = s.q("select distinct kind from ul.claim where tenant_id = ul.t() and tx = %s", (tq,)) == [('spread',)]
    # even, on a cell with nothing in it: thirds by largest remainder
    cell_e = dict(cell, dims={'CostCentre': 'CC_OpsUS_01', 'Project': 'PRJ_OpsUS_2'}, period='FY2026 Q4')
    pl.execute("select ledger.spread_to_children(%s, %s, %s, 'even')", (str(uuid.uuid4()), json.dumps(cell_e), 100_01)); pl.commit()
    q4 = ['FY2026 P10', 'FY2026 P11', 'FY2026 P12']
    ev = [int(sum(r[0] for r in pl.execute("select amount from ledger.grid('Plan', %s, %s, %s)", (m, m, json.dumps(
        {'Entity': ['OpsUS'], 'Account': ['Rent'], 'CostCentre': ['CC_OpsUS_01'], 'Project': ['PRJ_OpsUS_2']}))).fetchall())) for m in q4]; pl.commit()
    sp['even_thirds'] = dict(got=ev, ok=ev == lr_split(100_01, [Fr(1, 3)] * 3))
    # a cost-centre parent to its leaves, in one month. ALL_CC holds every entity's cost centres: only OpsUS's are allowed
    # with entity OpsUS (cc_entity), so the rest are left out and keep what they hold (nothing)
    m1 = 'FY2026 P08'
    leaves_us = sorted(r[0] for r in s.q("""select m.code from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                                          where m.tenant_id = ul.t() and d.code = 'CostCentre' and m.code like 'CC_OpsUS_%'"""))
    bl = {cc: cur(pl, m1, cc=cc) for cc in leaves_us}; pl.commit()
    tot_cc = 50_000_00
    wl = [Fr(bl[c]) for c in leaves_us]
    exp_l = dict(zip(leaves_us, lr_split(tot_cc, [x / sum(wl) for x in wl])))
    cell_cc = dict(scenario='Plan', period=m1, entity='OpsUS', account='Rent', dims={'CostCentre': 'ALL_CC'}, model='Opex', over='CostCentre')
    pl.execute("select ledger.spread_to_children(%s, %s, %s)", (str(uuid.uuid4()), json.dumps(cell_cc), tot_cc)); pl.commit()
    al = {cc: cur(pl, m1, cc=cc) for cc in leaves_us}; pl.commit()
    parent_total = int(sum(r[0] for r in pl.execute("select amount from ledger.grid('Plan', %s, %s, %s)", (m1, m1, json.dumps({'Entity': ['OpsUS'], 'Account': ['Rent']}))).fetchall())); pl.commit()
    sp['parent_to_leaves'] = dict(leaves=len(leaves_us), ok=al == exp_l and sum(al.values()) == tot_cc and parent_total == tot_cc)
    # a profile of fixed weights, and a reference profile (the Actual months as weights)
    La.apply({'definitions': [dict(kind='spread_profile', code='front_loaded', basis='weights', weights={'FY2026 P01': 5, 'FY2026 P02': 3, 'FY2026 P03': 2}),
                              dict(kind='spread_profile', code='like_actual', basis='reference', scenario='Actual')]}, 'profiles'); s.commit()
    q1 = ['FY2026 P01', 'FY2026 P02', 'FY2026 P03']
    cell_q1 = dict(cell, period='FY2026 Q1')
    pl.execute("select ledger.spread_to_children(%s, %s, %s, 'front_loaded')", (str(uuid.uuid4()), json.dumps(cell_q1), 90_001)); pl.commit()
    fl = [cur(pl, m) for m in q1]; pl.commit()
    sp['weights_profile'] = dict(got=fl, ok=fl == lr_split(90_001, [Fr(5, 10), Fr(3, 10), Fr(2, 10)]))
    # the Actual travel of a cost centre that booked travel in each month of Q1 weights the plan's quarter
    cc_t = s.one(f"""select cc.code from ul.claim c join ul.member a on a.tenant_id = c.tenant_id and a.member_id = c.account_id
            join ul.member en on en.tenant_id = c.tenant_id and en.member_id = c.entity_id
            join ul.member cc on cc.tenant_id = c.tenant_id and cc.member_id = c.d{cc_slot}
            join ul.scenario sc on sc.tenant_id = c.tenant_id and sc.scenario_id = c.scenario_id join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id
            where c.tenant_id = ul.t() and a.code = 'Travel_Expense' and en.code = 'OpsUS' and sc.code = 'Actual' and p.label in ('FY2026 P01', 'FY2026 P02', 'FY2026 P03')
            group by cc.code having count(distinct p.label) = 3 order by cc.code limit 1""")
    ra = [cur(ap, m, sc='Actual', acc='Travel_Expense', cc=cc_t) for m in q1]; ap.commit()
    if sum(ra):
        cell_tr = dict(cell_q1, account='Travel_Expense', dims={'CostCentre': cc_t})
        # spread by the approver, who is cleared for the actual travel (booked by person): since decision 121 a planner who
        # is not weighs by the part they may read, the rest only as approved, so their written lines cannot reveal it
        ap.execute("select ledger.spread_to_children(%s, %s, %s, 'like_actual')", (str(uuid.uuid4()), json.dumps(cell_tr), 60_000_00)); ap.commit()
        la = [cur(ap, m, acc='Travel_Expense', cc=cc_t) for m in q1]; ap.commit()
        wa = [Fr(abs(x)) for x in ra]
        sp['reference_profile'] = dict(actual=ra, got=la, ok=la == lr_split(60_000_00, [x / sum(wa) for x in wa]))
    else:
        sp['reference_profile'] = dict(actual=ra, ok=False, note='no cost centre of OpsUS booked actual travel in every month of Q1')
    now_q1 = sum(cur(pl, m) for m in q1); pl.commit()
    sp['nothing_to_write_refused'] = refused(pl, lambda: pl.execute("select ledger.spread_to_children(%s, %s, %s)",
                                                                     (str(uuid.uuid4()), json.dumps(cell_q1), now_q1)), 'nothing to write')
    sp['month_has_no_months_refused'] = refused(pl, lambda: pl.execute("select ledger.spread_to_children(%s, %s, 1000)",
                                                (str(uuid.uuid4()), json.dumps(dict(cell, period='FY2026 P07')))), 'no months under it')
    sp['quarter_over_member_refused'] = refused(pl, lambda: pl.execute("select ledger.spread_to_children(%s, %s, 1000)",
                                                (str(uuid.uuid4()), json.dumps(dict(cell_cc, period='FY2026 Q3')))), 'one month at a time')
    sp['leaf_has_no_children_refused'] = refused(pl, lambda: pl.execute("select ledger.spread_to_children(%s, %s, 1000)",
                                                 (str(uuid.uuid4()), json.dumps(dict(cell_cc, dims={'CostCentre': 'CC_OpsUS_01'})))), 'no members under it')
    sp['outside_scope_refused'] = refused(pl, lambda: pl.execute("select ledger.spread_to_children(%s, %s, 1000)",
                                          (str(uuid.uuid4()), json.dumps(dict(cell, entity='OpsEU', dims={'CostCentre': 'CC_OpsEU_01'})))), 'outside')
    sp['actual_refused'] = refused(pl, lambda: pl.execute("select ledger.spread_to_children(%s, %s, 1000, 'even')",
                                   (str(uuid.uuid4()), json.dumps(dict(cell, scenario='Actual', period='FY2026 Q4')))), 'never as an input')
    sp['ok'] = ok(sp)

    # ============================================================== 91: text, date and list cells
    ce = R['cells'] = {}
    La.apply({'definitions': [dict(kind='smart_list', code='risk_level', values=['low', 'medium', 'high'])]}, 'list'); s.commit()
    a = su()
    a.execute("select set_config('ul.tenant', %s, false)", (s.tenant,))
    lid = a.execute("select definition_id from ul.definition where tenant_id = %s and kind = 'smart_list' and code = 'risk_level' and tx_to is null", (s.tenant,)).fetchone()[0]
    acc_dim, tx0 = a.execute("select dim_id, (select max(tx) from ul.commit_log where tenant_id = %s) from ul.dim where tenant_id = %s and role = 'account'", (s.tenant, s.tenant)).fetchone()
    nid = a.execute("select max(member_id) from ul.member where tenant_id = %s", (s.tenant,)).fetchone()[0]
    for i, (code, meas, ld) in enumerate((('Plan_Comment', 'text', None), ('Go_Live_Date', 'date', None), ('Risk_Level', 'list', lid))):
        a.execute("insert into ul.member (tenant_id, member_id, dim_id, code, measure_type, list_definition_id, created_tx) values (%s, %s, %s, %s, %s, %s, %s)",
                  (s.tenant, nid + 1 + i, acc_dim, code, meas, ld, tx0))
    base = dict(scenario='Plan', period='FY2026 P07', entity='OpsUS', dims={'CostCentre': 'CC_OpsUS_01'})
    cells = [dict(base, account='Plan_Comment', text='Rent rises in July: new lease'), dict(base, account='Go_Live_Date', date='2026-07-15'),
             dict(base, account='Risk_Level', list='medium')]
    rq = str(uuid.uuid4())
    t1 = pl.execute("select ledger.submit_cells(%s, %s)", (rq, json.dumps(cells))).fetchone()[0]; pl.commit()
    rd = lambda c_, cut=None: {r[2]: (r[4], str(r[5]) if r[5] else None, r[6]) for r in c_.execute(
        "select * from ledger.cell_values('Plan', 'FY2026 P07', null, %s, %s)", (json.dumps({'CostCentre': ['CC_OpsUS_01']}), cut)).fetchall()}
    v1 = rd(pl); pl.commit()
    ce['written_and_read'] = v1 == {'Plan_Comment': ('Rent rises in July: new lease', None, None), 'Go_Live_Date': (None, '2026-07-15', None),
                                    'Risk_Level': (None, None, 'medium')}
    ce['retry_same_commit'] = pl.execute("select ledger.submit_cells(%s, %s)", (rq, json.dumps(cells))).fetchone()[0] == t1; pl.commit()
    ce['retry_other_body_refused'] = refused(pl, lambda: pl.execute("select ledger.submit_cells(%s, %s)", (rq, json.dumps(cells[:1]))), 'already used')
    t2 = pl.execute("select ledger.submit_cells(%s, %s)", (str(uuid.uuid4()), json.dumps([dict(base, account='Risk_Level', list='high'),
                                                                                           dict(base, account='Plan_Comment', clear=True)]))).fetchone()[0]; pl.commit()
    v2 = rd(pl); v_then = rd(pl, t1); pl.commit()
    ce['replaced_and_cleared'] = v2 == {'Go_Live_Date': (None, '2026-07-15', None), 'Risk_Level': (None, None, 'high')}
    ce['history_as_of_commit'] = v_then == v1
    ce['one_live_value_per_cell'] = s.one("""select count(*) from ul.cell_value where tenant_id = ul.t() and tx_to is null""") == 2
    ce['ledger_view_unchanged'] = s.one("select count(*) from ul.claim where tenant_id = ul.t() and tx in (%s, %s)", (t1, t2)) == 0
    one = lambda **k: (str(uuid.uuid4()), json.dumps([dict(base, **k)]))
    ce['not_in_list_refused'] = refused(pl, lambda: pl.execute("select ledger.submit_cells(%s, %s)", one(account='Risk_Level', list='extreme')), 'not a value of the account')
    ce['wrong_type_refused'] = refused(pl, lambda: pl.execute("select ledger.submit_cells(%s, %s)", one(account='Go_Live_Date', text='soon')), 'takes one date value')
    ce['bad_date_refused'] = refused(pl, lambda: pl.execute("select ledger.submit_cells(%s, %s)", one(account='Go_Live_Date', date='2026-13-40')), 'is not a date')
    ce['amount_account_refused'] = refused(pl, lambda: pl.execute("select ledger.submit_cells(%s, %s)", one(account='Rent', text='x')), 'holds amounts')
    ce['number_refused'] = refused(pl, lambda: pl.execute("select ledger.submit_cells(%s, %s)", one(account='Plan_Comment', text='x', amount=5)), 'booked through ledger.submit')
    ce['outside_scope_refused'] = refused(pl, lambda: pl.execute("select ledger.submit_cells(%s, %s)", one(account='Plan_Comment', text='x', entity='OpsEU',
                                                                                                             dims={'CostCentre': 'CC_OpsEU_01'})), 'outside')
    ce['combination_refused'] = refused(ap, lambda: ap.execute("select ledger.submit_cells(%s, %s)", one(account='Plan_Comment', text='x', entity='OpsEU')),
                                        'not a combination the links allow')
    ce['actual_refused'] = refused(pl, lambda: pl.execute("select ledger.submit_cells(%s, %s)", one(account='Plan_Comment', text='x', scenario='Actual')), 'never typed')
    ce['other_reader_scope'] = len(ap.execute("select * from ledger.cell_values('Plan', 'FY2026 P07')").fetchall()) == 2; ap.commit()
    ce['ok'] = ok(ce)

    # ============================================================== 92, 93, 94: the three schema defects of the UX review
    dx = R['defects'] = {}
    num = lambda x: None if x is None else float(x)
    def var(o, b_, d):
        # through a ledger login, as every reader but the platform service calls the ledger API (decision 53);
        # the platform's own app role has no use of schema ledger
        r = pl.execute("select * from ledger.variance(%s::numeric, %s::numeric, %s::int)", (o, b_, d)).fetchall(); pl.commit()
        return [num(x) for x in r[0]] if r else []
    # 92: a missing side gives a blank variance, never one worked out against zero
    dx['observed_missing_is_blank'] = var(None, 100, -1) == [None] * 4
    dx['baseline_missing_is_blank'] = var(100, None, 1) == [None] * 4
    dx['zero_is_a_value'] = var(0, 100, -1) == [-100.0, -100.0, 100.0, 100.0]
    # 93: no direction still gives the difference and its percentage, not whether it is good news
    dx['no_direction_keeps_delta'] = var(110, 100, None) == [10.0, 10.0, None, None]
    dx['bad_direction_no_row'] = var(110, 100, 0) == []
    gd = lambda acc, better: s.one("select ul.grid_direction(1, %s, %s)", (acc, json.dumps(better)))
    dx['own_direction'] = dict(revenue=gd('Revenue', {}) == 1, expense=gd('Rent', {}) == -1, cash_none=gd('Cash', {}) is None,
                               cash_higher=gd('Cash', {'Cash': 'higher'}) == 1, cash_lower=gd('Cash', {'Cash': 'lower'}) == -1,
                               no_account_row=gd(None, {}) is None)
    s.commit()
    dx['grid_may_not_reverse'] = refused(s, lambda: s.q("select ul.grid_direction(1, 'Rent', '{\"Rent\": \"higher\"}')"), 'a grid may not reverse it')
    La.apply({'definitions': [
        dict(kind='grid', code='var_ap', source='ledger', scenarios=['Actual', 'Plan'], **{'from': 'FY2026 P01', 'to': 'FY2026 P06'},
             rows=['Entity', 'Account'], columns='Scenario', filters={'Account': ['Rent', 'Travel_Expense', 'Other_Opex', 'Cash', 'Receivables', 'Payables']},
             variance={'observed': 'Actual', 'baseline': 'Plan'}),
        dict(kind='grid', code='var_ap_higher', source='ledger', scenarios=['Actual', 'Plan'], **{'from': 'FY2026 P01', 'to': 'FY2026 P06'},
             rows=['Entity', 'Account'], columns='Scenario', filters={'Account': ['Rent', 'Cash', 'Receivables', 'Payables']},
             variance={'observed': 'Actual', 'baseline': 'Plan', 'better': {'Cash': 'higher', 'Receivables': 'higher', 'Payables': 'lower'}}),
        dict(kind='grid', code='var_plan_fc', source='ledger', scenarios=['Plan', 'Forecast'], **{'from': 'FY2026 P01', 'to': 'FY2026 P03'},
             rows=['Entity', 'Account'], columns='Scenario', filters={'Account': ['Rent', 'Travel_Expense']},
             variance={'observed': 'Plan', 'baseline': 'Forecast'}),
        dict(kind='grid', code='var_no_account', source='ledger', scenarios=['Actual', 'Plan'], **{'from': 'FY2026 P01', 'to': 'FY2026 P06'},
             rows=['Entity'], columns='Scenario', filters={'Account': ['Rent']}, variance={'observed': 'Actual', 'baseline': 'Plan'}),
        dict(kind='grid', code='var_reverse', source='ledger', scenarios=['Actual', 'Plan'], **{'from': 'FY2026 P01', 'to': 'FY2026 P06'},
             rows=['Entity', 'Account'], columns='Scenario', filters={'Account': ['Rent']}, variance={'observed': 'Actual', 'baseline': 'Plan', 'better': {'Rent': 'higher'}}),
        dict(kind='grid', code='var_bad_better', source='ledger', scenarios=['Actual', 'Plan'], **{'from': 'FY2026 P01', 'to': 'FY2026 P06'},
             rows=['Entity', 'Account'], columns='Scenario', filters={'Account': ['Cash']}, variance={'observed': 'Actual', 'baseline': 'Plan', 'better': {'Cash': 'up'}}),
        dict(kind='grid', code='tb_zero', source='ledger', scenarios=['Plan'], **{'from': 'FY2026 P08', 'to': 'FY2026 P08'},
             rows=['Entity', 'Account'], columns='Period', filters={'Entity': ['OpsUS'], 'Account': ['Travel_Expense']})]}, 'defect grids')
    s.commit()
    own = {'Rent': -1, 'Travel_Expense': -1, 'Other_Opex': -1}
    said = {'Cash': 1, 'Receivables': 1, 'Payables': -1}

    def judge(rows, direction, obs='Actual', base='Plan'):
        """Every row's variance worked out here from its two cells: blank when a side is missing."""
        n = dict(rows=len(rows), both=0, one_side=0, wrong=[])
        for rn, rk, cells, tot_, hid, tx, rf in rows:
            a_, b_ = cells.get(obs), cells.get(base)
            v = {k: num(x) for k, x in cells['variance'].items()}
            if a_ is None or b_ is None:
                n['one_side'] += 1; exp = dict(delta=None, pct=None, favourable=None, favourable_pct=None)
            else:
                n['both'] += 1; a_, b_ = float(a_), float(b_); d = direction(rk)
                pct = None if b_ == 0 else round(100 * (a_ - b_) / abs(b_), 4)
                exp = dict(delta=a_ - b_, pct=pct, favourable=None if d is None else (a_ - b_) * d,
                           favourable_pct=None if d is None or pct is None else round(100 * (a_ - b_) * d / abs(b_), 4))
            if any(exp[k] != v[k] and not (exp[k] is not None and v[k] is not None and abs(exp[k] - v[k]) < 1e-9) for k in exp):
                n['wrong'].append(dict(row=rk, cells=cells, expected=exp))
        n['wrong'] = n['wrong'][:3]
        return n
    # read by the approver (the whole group): the planner sees OpsUS only, three opex rows at most with both sides,
    # and this check wants more than three worked-out rows (changed 2026-12-22, when decision 92 made missing blank)
    ap_rows = piv(ap, 'var_ap'); ap.commit()
    dx['actual_vs_plan'] = j = judge(ap_rows, lambda rk: own.get(rk['Account']))
    j['ok'] = not j['wrong'] and j['both'] > 3
    bs = [r for r in ap_rows if r[1]['Account'] in said and r[2]['variance']['delta'] is not None]
    dx['balance_sheet_no_direction'] = dict(rows=len(bs), ok=all(r[2]['variance']['favourable'] is None for r in bs))
    hi = piv(pl, 'var_ap_higher'); pl.commit()
    dx['balance_sheet_direction_from_grid'] = j = judge(hi, lambda rk: own.get(rk['Account'], said.get(rk['Account'])))
    j['ok'] = not j['wrong'] and j['both'] > 0
    fc = piv(pl, 'var_plan_fc'); pl.commit()
    dx['baseline_missing_in_grid'] = j = judge(fc, lambda rk: own.get(rk['Account']), 'Plan', 'Forecast')
    j['ok'] = not j['wrong'] and j['one_side'] > 0 and j['one_side'] == j['rows']
    na = piv(pl, 'var_no_account'); pl.commit()
    dx['row_without_account_no_direction'] = j = judge(na, lambda rk: None)
    j['ok'] = not j['wrong'] and j['both'] > 0
    dx['grid_reversing_expense_refused'] = refused(pl, lambda: piv(pl, 'var_reverse'), 'a grid may not reverse it')
    dx['bad_better_refused'] = refused(pl, lambda: piv(pl, 'var_bad_better'), 'variance better is')
    # 92: claims that net to zero are a zero in a trial-balance grid, the same as the claims read; none at all is missing
    filt = {'Entity': ['OpsUS'], 'Account': ['Travel_Expense']}
    tot = sum(float(r[0]) for r in pl.execute("select amount from ledger.grid('Plan', 'FY2026 P08', 'FY2026 P08', %s)", (json.dumps(filt),)).fetchall()); pl.commit()
    zline = lambda amt: dict(scenario='Plan', period='FY2026 P08', entity='OpsUS', account='Travel_Expense', dims={'CostCentre': 'CC_OpsUS_00'}, model='Opex', amount=amt)
    for amt in ([-int(tot)] if tot else [500_00, -500_00]):
        pl.execute("select ledger.submit(%s, 'input', %s)", (str(uuid.uuid4()), json.dumps([zline(amt)]))); pl.commit()
    zkey = {'Entity': 'OpsUS', 'Account': 'Travel_Expense', 'Unit': 'USD'}     # decision 117: rows carry their unit
    cell = lambda rows: [r[2].get('FY2026 P08') for r in rows if r[1] == zkey]
    tz, cz = piv(pl, 'tb_zero'), piv(pl, 'tb_zero', json.dumps({'read': 'claims'})); pl.commit()
    s.q("select ul.tb_merge()"); s.commit()
    tzm = piv(pl, 'tb_zero'); pl.commit()
    dx['net_zero_is_zero'] = dict(total_before=tot, tb=cell(tz), claims=cell(cz), tb_after_merge=cell(tzm), read_from=[tz[0][6] if tz else None, cz[0][6] if cz else None],
                                  ok=[num(x) for x in cell(tz)] == [0.0] and [num(x) for x in cell(cz)] == [0.0] and [num(x) for x in cell(tzm)] == [0.0]
                                     and tz[0][6] == 'tb_total' and cz[0][6] == 'claims')
    dx['nothing_booked_is_missing'] = piv(pl, 'tb_zero', json.dumps({'from': 'FY2027 P01', 'to': 'FY2027 P01'})) == [] if s.one(
        "select count(*) from ul.period where tenant_id = ul.t() and label = 'FY2027 P01'") else True
    pl.commit()
    # 94: a work item's due date, set at creation or by an event, kept in its history, sortable
    adm = P['Admin']
    tx = s.begin(adm, 'config', 'close tasks with due dates')
    W = {}
    for name, due in (('Bank reconciliation', '2026-04-03 17:00+00'), ('Accruals review', '2026-04-02 09:00+00'), ('Fixed asset roll', None)):
        W[name] = str(uuid.uuid4())
        s.q("""insert into ul.work_item (tenant_id, work_item_id, kind, natural_key, application_id, title, status, preparer_id, owner_id,
                                         created_tx, last_tx, due_at) values (ul.t(), %s, 'close_task', %s, 1, %s, 'todo', %s, %s, %s, %s, %s)""",
            (W[name], name.encode(), name, adm, adm, tx, tx, due))
        s.q("insert into ul.event (tenant_id, work_item_id, seq, tx, event, to_status, actor_id, due_at) values (ul.t(), %s, 0, %s, 'opened', 'todo', %s, %s)",
            (W[name], tx, adm, due))
    s.commit()
    due = lambda w: s.one("select due_at::text from ul.work_item where tenant_id = ul.t() and work_item_id = %s", (W[w],))
    order = lambda: [r[0] for r in s.q("""select title from ul.work_item where tenant_id = ul.t() and work_item_id = any (%s::uuid[])
                                          order by due_at nulls last, title""", (list(W.values()),))]
    dx['set_at_creation'] = due('Bank reconciliation') == '2026-04-03 17:00:00+00' and due('Fixed asset roll') is None
    dx['nearest_due_first'] = order() == ['Accruals review', 'Bank reconciliation', 'Fixed asset roll']

    def ev(w, e_, due_at=None, to=None):
        t_ = s.begin(adm, 'config', f'{w} {e_}')
        s.q("insert into ul.event (tenant_id, work_item_id, seq, tx, event, to_status, actor_id, due_at) values (ul.t(), %s, 0, %s, %s, %s, %s, %s)",
            (W[w], t_, e_, to, adm, due_at))
        s.commit()
    ev('Accruals review', 'rescheduled', '2026-04-06 12:00+00')
    dx['rescheduled'] = due('Accruals review') == '2026-04-06 12:00:00+00' and order() == ['Bank reconciliation', 'Accruals review', 'Fixed asset roll']
    ev('Fixed asset roll', 'assigned', '2026-04-01 10:00+00')
    dx['set_on_assign'] = due('Fixed asset roll') == '2026-04-01 10:00:00+00'
    ev('Fixed asset roll', 'started', None, 'doing')
    dx['other_events_keep_it'] = due('Fixed asset roll') == '2026-04-01 10:00:00+00' and s.one(
        "select status from ul.work_item where tenant_id = ul.t() and work_item_id = %s", (W['Fixed asset roll'],)) == 'doing'
    ev('Fixed asset roll', 'rescheduled', None)
    dx['cleared'] = due('Fixed asset roll') is None
    dx['history_kept'] = [r[0] for r in s.q("""select coalesce(due_at::text, '-') from ul.event where tenant_id = ul.t() and work_item_id = %s
                                               order by seq""", (W['Fixed asset roll'],))] == ['-', '2026-04-01 10:00:00+00', '-', '-']
    dx['only_through_an_event'] = refused(s, lambda: s.q("update ul.work_item set due_at = now() where tenant_id = ul.t() and work_item_id = %s",
                                                         (W['Bank reconciliation'],)), 'only through an event')
    dx['date_on_other_event_refused'] = refused(s, lambda: ev('Bank reconciliation', 'commented', '2026-05-01 00:00+00'), 'event_due_at_check')
    dx['indexed'] = s.one("select count(*) from pg_indexes where schemaname = 'ul' and indexname in ('work_item_due', 'work_item_owner_due')") == 2
    s.commit()
    dx['ok'] = ok(dx)

    # ============================================================== 95 to 98: the grid contract (from the DaTaKaku R4 review)
    gc = R['grid_contract'] = {}
    piv2 = lambda c_, grid, params='{}', sort='[]', page=1, size=1000: c_.execute(
        "select row_no, row_key, cells, total_rows, hidden_detail, as_of_tx, read_from, cell_states, next_cursor from ledger.pivot(%s, %s, %s, %s, %s)",
        (grid, params if isinstance(params, str) else json.dumps(params), sort, page, size)).fetchall()
    rows_of = lambda rows: [(json.dumps(r[1], sort_keys=True), {k: str(v) for k, v in r[2].items()}) for r in rows]
    def follow(c_, grid, params, size):
        """Every page of one read: the first fresh, the rest by cursor. Returns the rows, the as_of_tx of each page and a
        function that writes between the first page and the second (set before calling)."""
        first = piv2(c_, grid, params, '[]', 1, size); c_.commit()
        out, txs, cur = list(first), [first[0][5]], first[-1][8]
        if follow.between: follow.between(); follow.between = None
        while cur:
            pg = piv2(c_, grid, {'cursor': cur}); c_.commit()
            out += pg; txs.append(pg[0][5]); cur = pg[-1][8]
        return out, txs
    follow.between = None
    ccs = [r[0] for r in s.q(f"""select distinct cc.code from ul.claim c join ul.member cc on cc.tenant_id = c.tenant_id and cc.member_id = c.d{cc_slot}
              join ul.member en on en.tenant_id = c.tenant_id and en.member_id = c.entity_id
              where c.tenant_id = ul.t() and en.code = 'OpsUS' and c.workspace_id is null order by 1""")]
    plan_line = lambda acc, per, cc, amt, ent='OpsUS': dict(scenario='Plan', period=per, entity=ent, account=acc, dims={'CostCentre': cc}, model='Opex', amount=amt)
    # 95: a read pinned to one commit. Read every page of the TB grid while someone saves between the first page and the second:
    # the pages put together are exactly the grid as it stood, and all carry the first page's commit
    for route, params in (('tb_total', {}), ('claims', {'read': 'claims'})):
        whole = piv2(ap, 'tb_by_period', params); ap.commit()
        key_new = json.dumps({'Entity': 'OpsUS', 'Account': 'Other_Opex', 'Unit': 'USD'}, sort_keys=True)
        def write():
            pl.execute("select ledger.submit(%s, 'input', %s)", (str(uuid.uuid4()), json.dumps([
                plan_line('Travel_Expense', 'FY2026 P02', ccs[0], 1_111_00), plan_line('Other_Opex', 'FY2026 P03', ccs[0], 222_00)]))); pl.commit()
        follow.between = write
        paged, txs = follow(ap, 'tb_by_period', params, 7)
        fresh = piv2(ap, 'tb_by_period', params); ap.commit()
        gc[f'pinned_pages_{route}'] = dict(pages=len(txs), rows=len(paged),
            ok=rows_of(paged) == rows_of(whole) and len(set(txs)) == 1 and txs[0] == whole[0][5] and len(txs) > 3
               and fresh[0][5] > txs[0] and rows_of(fresh) != rows_of(whole)
               and all(r[6] == route for r in paged) and [r[0] for r in paged] == list(range(1, len(paged) + 1)))
    # an explicit cut reads the grid as it was at that commit, from the TB totals too (today's totals less what came after)
    t_before = whole[0][5]
    at_cut = piv2(ap, 'tb_by_period', {'cut': t_before}); ap.commit()
    gc['explicit_cut_equals_earlier_read'] = rows_of(at_cut) == rows_of(whole) and at_cut[0][5] == t_before and at_cut[0][6] == 'tb_total'
    # ... and a retraction after the cut is put back: retract the planner's Travel line, read at the commit before the retraction
    cid = s.one("""select c.claim_id from ul.claim c join ul.member a on a.tenant_id = c.tenant_id and a.member_id = c.account_id
                   where c.tenant_id = ul.t() and a.code = 'Travel_Expense' and c.amount = 111100 order by c.tx desc limit 1""")
    pre = piv2(ap, 'tb_by_period'); ap.commit(); t_pre = pre[0][5]
    pl.execute("select ledger.submit(%s, 'retract', %s)", (str(uuid.uuid4()), json.dumps([dict(claim_id=cid, reason='entered twice')]))); pl.commit()
    back_at = piv2(ap, 'tb_by_period', {'cut': t_pre}); now_ = piv2(ap, 'tb_by_period'); ap.commit()
    gc['retraction_after_cut_put_back'] = rows_of(back_at) == rows_of(pre) and rows_of(now_) != rows_of(pre)
    s.q("select ul.tb_merge()"); s.commit()
    gc['cut_exact_after_merge'] = rows_of(piv2(ap, 'tb_by_period', {'cut': t_pre})) == rows_of(pre); ap.commit()
    gc['cut_in_the_future_refused'] = refused(ap, lambda: piv2(ap, 'tb_by_period', {'cut': 10**12}), 'not in the ledger yet')
    # a commit numbered below the read's commit that becomes visible after the first page: the cursor is refused
    pl.execute("select ledger.submit(%s, 'input', %s)", (str(uuid.uuid4()), json.dumps([plan_line('Travel_Expense', 'FY2026 P05', ccs[0], 5_00)])))  # open, not committed
    ap.execute("select ledger.submit(%s, 'input', %s)", (str(uuid.uuid4()), json.dumps([plan_line('Travel_Expense', 'FY2026 P05', 'CC_OpsEU_00', 6_00, 'OpsEU')]))); ap.commit()
    p1 = piv2(ap, 'tb_by_period', '{}', '[]', 1, 7); ap.commit()
    pl.commit()                                                      # the lower-numbered commit lands now
    gc['late_lower_commit_refuses_cursor'] = refused(ap, lambda: piv2(ap, 'tb_by_period', {'cursor': p1[-1][8]}), 'changed at or below commit')
    # the grid's definition changed since the first page: the cursor is refused
    p1 = piv2(ap, 'tb_by_period', '{}', '[]', 1, 7); ap.commit()
    La.apply({'_replace': True, 'definitions': [dict(kind='grid', code='tb_by_period', source='ledger', scenarios=['Actual', 'Plan'], **{'from': 'FY2026 P01', 'to': 'FY2026 P06'},
                                   rows=['Entity', 'Account'], columns='Period', page_size=40)]}, 'grid page size'); s.commit()
    gc['changed_grid_refuses_cursor'] = refused(ap, lambda: piv2(ap, 'tb_by_period', {'cursor': p1[-1][8]}), 'changed since this page was read')
    gc['cursor_for_another_grid_refused'] = refused(ap, lambda: piv2(ap, 'scen_x_period', {'cursor': p1[-1][8]}), 'this cursor is for grid')
    gc['last_page_has_no_cursor'] = piv2(ap, 'tb_by_period', '{}', '[]', 1, 1000)[-1][8] is None; ap.commit()

    # 97: cell states. Every cell of the page has one, present or missing, and they agree with the cells and hidden flags
    for who, c_ in (('approver', ap), ('planner', pl)):
        g_ = piv2(c_, 'tb_by_period'); c_.commit()
        cols_ = {k for r in g_ for k in r[2]}
        agree = all(set(r[7]) == cols_ and all((r[7][k]['state'] == 'value') == (k in r[2]) for k in cols_)
                    and any(v['hidden'] for v in r[7].values()) == bool(r[4]) for r in g_)
        gc[f'states_agree_{who}'] = dict(rows=len(g_), missing=sum(v['state'] == 'missing' for r in g_ for v in r[7].values()),
                                         hidden=sum(v['hidden'] for r in g_ for v in r[7].values()),
                                         ok=agree and any(v['state'] == 'missing' for r in g_ for v in r[7].values()))
    La.apply({'definitions': [dict(kind='grid', code='opex_form', source='ledger', scenarios=['Plan'], **{'from': 'FY2026 P07', 'to': 'FY2026 P07'},
                                   rows=['Entity', 'CostCentre', 'Account'], columns='Period', filters={'Entity': ['OpsUS']},
                                   writable={'model': 'Opex', 'accounts': ['Rent', 'Other_Opex']})]}, 'form for 96 and 97'); s.commit()
    pl.execute("select ledger.submit(%s, 'input', %s)", (str(uuid.uuid4()), json.dumps([plan_line('Rent', 'FY2026 P07', c, 100_00) for c in ccs[:2]]
               + [plan_line('Travel_Expense', 'FY2026 P07', ccs[0], 50_00)]))); pl.commit()
    fm = piv2(pl, 'opex_form'); pl.commit()
    st = {(r[1]['CostCentre'], r[1]['Account']): r[7]['FY2026 P07'] for r in fm}
    gc['form_cell_editable'] = st.get((ccs[0], 'Rent'), {}).get('editable') is True and st[(ccs[0], 'Rent')]['state'] == 'value' and st[(ccs[0], 'Rent')].get('via') == 'input'
    gc['form_cell_not_writable'] = st.get((ccs[0], 'Travel_Expense'), {}).get('editable') is False and st[(ccs[0], 'Travel_Expense')]['why'] == 'account_not_writable'
    s.q("insert into ul.data_lock (tenant_id, scenario_id, period_id, entity_id, level, reason, tx_from) values (ul.t(), %s, %s, %s, 'input', 'P07 plan closed', ul.begin_commit(%s, 'config', '\\x07'))",
        (e.scenario['Plan'], e.pid['FY2026 P07'], s.one("select m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id where m.tenant_id = ul.t() and d.role = 'entity' and m.code = 'OpsUS'"), P['Admin'])); s.commit()
    st_l = {(r[1]['CostCentre'], r[1]['Account']): r[7]['FY2026 P07'] for r in piv2(pl, 'opex_form')}; pl.commit()
    gc['form_cell_locked'] = st_l[(ccs[0], 'Rent')].get('editable') is False and st_l[(ccs[0], 'Rent')]['why'] == 'locked'
    s.q("update ul.data_lock set tx_to = ul.begin_commit(%s, 'config', '\\x08') where tenant_id = ul.t() and reason = 'P07 plan closed'", (P['Admin'],)); s.commit()

    # 96: what the screen saw. A form saved with the commit it was read at is refused when that cell changed since
    fm = piv2(pl, 'opex_form'); pl.commit(); t_read = fm[0][5]
    n_claims = lambda: s.one("select count(*) from ul.claim where tenant_id = ul.t()")
    ap.execute("select ledger.submit(%s, 'input', %s)", (str(uuid.uuid4()), json.dumps([plan_line('Rent', 'FY2026 P07', ccs[0], 7_00)]))); ap.commit()
    n0 = n_claims()
    stale = refused(pl, lambda: pl.execute("select ledger.submit_form(%s, 'opex_form', %s, %s)", (str(uuid.uuid4()), json.dumps(
        [{k: v for k, v in plan_line('Other_Opex', 'FY2026 P07', ccs[0], 1_00).items() if k != 'model'},
         {k: v for k, v in plan_line('Rent', 'FY2026 P07', ccs[0], 9_00).items() if k != 'model'}]), t_read)), 'conflict: cell 2')
    gc['changed_cell_refused'] = dict(stale, nothing_saved=n_claims() == n0, ok=stale['refused'] and n_claims() == n0 and 'cell 1 ' not in stale.get('message', ''))
    rq = str(uuid.uuid4())
    other_cc = {k: v for k, v in plan_line('Rent', 'FY2026 P07', ccs[1], 3_00).items() if k != 'model'}
    t_ok = pl.execute("select ledger.submit_form(%s, 'opex_form', %s, %s)", (rq, json.dumps([other_cc]), t_read)).fetchone()[0]; pl.commit()
    gc['other_cost_centre_saves'] = t_ok > t_read
    ap.execute("select ledger.submit(%s, 'input', %s)", (str(uuid.uuid4()), json.dumps([plan_line('Rent', 'FY2026 P07', ccs[1], 4_00)]))); ap.commit()
    gc['retry_returns_its_commit'] = pl.execute("select ledger.submit_form(%s, 'opex_form', %s, %s)", (rq, json.dumps([other_cc]), t_read)).fetchone()[0] == t_ok; pl.commit()
    fm2 = piv2(pl, 'opex_form'); pl.commit()
    t_ok2 = pl.execute("select ledger.submit_form(%s, 'opex_form', %s, %s)", (str(uuid.uuid4()), json.dumps([other_cc]), fm2[0][5])).fetchone()[0]; pl.commit()
    gc['reread_then_saves'] = t_ok2 > fm2[0][5]
    gc['without_read_at_as_before'] = pl.execute("select ledger.submit_form(%s, 'opex_form', %s)", (str(uuid.uuid4()), json.dumps([other_cc]))).fetchone()[0] > t_ok2; pl.commit()

    # 98: ties go by the stable key, not the position: the same split asked in two orders gives each part the same amount
    sp_ = lambda tot, w, keys: [r[1] for r in pl.execute("select * from ledger.spread(%s, %s::numeric[], %s::text[])", (tot, w, keys)).fetchall()]
    a1 = dict(zip(['b', 'a', 'c'], sp_(100, [1, 1, 1], ['b', 'a', 'c']))); a2 = dict(zip(['a', 'c', 'b'], sp_(100, [1, 1, 1], ['a', 'c', 'b'])))
    a3 = dict(zip(['c', 'b', 'a'], sp_(-1001, [1, 1, 1], ['c', 'b', 'a']))); a4 = dict(zip(['a', 'b', 'c'], sp_(-1001, [1, 1, 1], ['a', 'b', 'c'])))
    pl.commit()
    gc['spread_ties_by_key'] = a1 == a2 == {'a': 34, 'b': 33, 'c': 33} and a3 == a4 == {'a': -334, 'b': -334, 'c': -333}
    gc['spread_without_keys_as_before'] = [r[1] for r in pl.execute("select * from ledger.spread(100, array[1, 1, 1]::numeric[])").fetchall()] == [34, 33, 33]; pl.commit()
    gc['spread_key_count_refused'] = refused(pl, lambda: pl.execute("select * from ledger.spread(100, array[1, 1]::numeric[], array['a'])"), 'one key for each weight')
    tg = [{k: v for k, v in plan_line('Rent', 'FY2026 P08', c, 0).items() if k != 'amount'} for c in ccs[:3]]
    by_cc = lambda tx: {r[0]: r[1] for r in s.q(f"""select cc.code, c.amount from ul.claim c join ul.member cc on cc.tenant_id = c.tenant_id and cc.member_id = c.d{cc_slot}
                                                    where c.tenant_id = ul.t() and c.tx = %s""", (tx,))}
    tx1 = pl.execute("select ledger.allocate(%s, 1001, %s, array[1, 1, 1]::numeric[])", (str(uuid.uuid4()), json.dumps(tg))).fetchone()[0]; pl.commit()
    tx2 = pl.execute("select ledger.allocate(%s, 1001, %s, array[1, 1, 1]::numeric[])", (str(uuid.uuid4()), json.dumps(tg[::-1]))).fetchone()[0]; pl.commit()
    gc['allocate_same_in_any_order'] = dict(first=by_cc(tx1), reversed=by_cc(tx2), ok=by_cc(tx1) == by_cc(tx2) and sum(by_cc(tx1).values()) == 1001 and len(by_cc(tx1)) == 3)
    gc['ok'] = ok(gc)

    # ============================================================== 107, 108: concurrent edits, coded refusals
    cc_ = R['concurrency'] = {}
    pl2 = login(f'ig_planner_{str(s.tenant)[:6]}')
    # two planners spread the same quarter at once: the second waits for the first, then reads what it wrote, so the
    # quarter ends at the value the second typed (before: both deltas added)
    q2 = ['FY2026 P04', 'FY2026 P05', 'FY2026 P06']
    cell_r = dict(scenario='Plan', period='FY2026 Q2', entity='OpsUS', account='Rent', dims={'CostCentre': 'CC_OpsUS_02'}, model='Opex', over='Period')
    qsum = lambda: sum(cur(pl, m, cc='CC_OpsUS_02') for m in q2)
    b_q = qsum(); pl.commit()
    pl.execute("select ledger.spread_to_children(%s, %s, %s, 'even')", (str(uuid.uuid4()), json.dumps(cell_r), 150_00))
    out = {}

    def second():
        try:
            out['tx'] = pl2.execute("select ledger.spread_to_children(%s, %s, %s, 'even')", (str(uuid.uuid4()), json.dumps(cell_r), 200_00)).fetchone()[0]
            pl2.commit()
        except Exception as x:
            pl2.rollback(); out['err'] = str(x).split('\n')[0]
    th = threading.Thread(target=second); th.start(); time.sleep(1.5)
    cc_['second_spread_waits'] = th.is_alive()
    pl.commit(); th.join(30)
    a_q = qsum(); pl.commit()
    cc_['parent_ends_at_a_typed_value'] = dict(before=b_q, after=a_q, second=out, ok=a_q == 200_00 and 'tx' in out)
    # two saves of the same text cell at once: the second waits and closes the first's value (before: an exclusion error)
    pc = dict(base, account='Plan_Comment')
    pl.execute("select ledger.submit_cells(%s, %s)", (str(uuid.uuid4()), json.dumps([dict(pc, text='first')])))
    out2 = {}

    def second_cell():
        try:
            out2['tx'] = pl2.execute("select ledger.submit_cells(%s, %s)", (str(uuid.uuid4()), json.dumps([dict(pc, text='second')]))).fetchone()[0]
            pl2.commit()
        except Exception as x:
            pl2.rollback(); out2['err'] = str(x).split('\n')[0]
    th = threading.Thread(target=second_cell); th.start(); time.sleep(1.0)
    pl.commit(); th.join(30)
    live = s.q("""select v.value_text from ul.cell_value v join ul.member m on m.tenant_id = v.tenant_id and m.member_id = v.account_id
                  where v.tenant_id = ul.t() and m.code = 'Plan_Comment' and v.period_id = %s and v.tx_to is null""", (e.pid['FY2026 P07'],)); s.commit()
    cc_['cell_saves_queue'] = dict(second=out2, live=live, ok='tx' in out2 and live == [('second',)])
    # a conflict and a reused request id carry their own SQLSTATE and a JSON detail, so a caller never parses the message
    fm3 = piv2(pl, 'opex_form'); pl.commit(); t3 = fm3[0][5]
    ap.execute("select ledger.submit(%s, 'input', %s)", (str(uuid.uuid4()), json.dumps([plan_line('Rent', 'FY2026 P07', ccs[0], 5_00)]))); ap.commit()
    code = det = None
    try:
        pl.execute("select ledger.submit_form(%s, 'opex_form', %s, %s)", (str(uuid.uuid4()), json.dumps(
            [{k: v for k, v in plan_line('Rent', 'FY2026 P07', ccs[0], 9_00).items() if k != 'model'}]), t3))
    except psycopg.Error as x:
        code, det = x.sqlstate, json.loads(x.diag.message_detail or '{}')
    pl.rollback()
    cc_['conflict_code'] = dict(code=code, detail=det, ok=code == 'UL409' and det.get('newest_tx', 0) > t3 and det.get('cells') == ['cell 1 (commit %s)' % det.get('newest_tx')])
    try:
        pl.execute("select ledger.submit_form(%s, 'opex_form', %s, %s)", (rq, json.dumps([dict(other_cc, amount=1)]), t_read)); code = None
    except psycopg.Error as x:
        code = x.sqlstate
    pl.rollback()
    cc_['reused_request_code'] = code == 'UL422'
    pl2.close()
    cc_['ok'] = ok(cc_)

    R['core_unchanged'] = same
    R['ok'] = same and all(R[k]['ok'] for k in ('pivot', 'feed', 'spread', 'cells', 'defects', 'grid_contract', 'concurrency'))
    R['seconds'] = round(time.time() - t0, 1)
    print(json.dumps(R, indent=1, default=str))
    json.dump(R, open(f'{RESULTS}/t19_interface_gaps.json', 'w'), indent=1, default=str)
    print('ALL OK' if R['ok'] else 'FAILED')
    sys.exit(0 if R['ok'] else 1)


if __name__ == '__main__':
    main()
