"""Decisions 62 to 69, taken from the review of schema v7: the period fence between closing and posting, least
privilege for the ledger role, complete totals when detail is hidden, drill-through, allocate-and-post, read-only and
deny exceptions on link-derived access, one insert per submission, and custom slots d7 to d10.
Every expected figure is written here, not read back from what is tested."""
import sys, json, uuid, time, threading
sys.path.insert(0, __import__('os').environ.get('UL_ROOT', '.'))
from tests.common import *
from tests.t01_dayone import OUT
from tests.t03_scenarios import mid as _mid
from tests.t14_ledger_api import su, login, refused
import psycopg


def ok(d):
    return all(v['refused'] if isinstance(v, dict) else v for k, v in d.items() if isinstance(v, (bool, dict)) and not k.startswith('_'))


def main():
    t0 = time.time()
    R = {}
    s, e, g, core_same, L = build('v7rev', OUT)
    R['core_unchanged'] = core_same
    P = {n: s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (n,)) for n in ('Admin', 'Approver', 'Planner')}
    for who in ('Auditor', 'Controller'):
        s.q("insert into ul.principal (tenant_id, principal_id, kind, display_name) values (ul.t(), gen_random_uuid(), 'person', %s)", (who,))
        s.commit()
        P[who] = s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (who,))
    L2 = Loader(s, actor=P['Admin']); L2.app = 1
    L2.apply({'links': [{'type': 'entity_controller', 'from': 'OpsUS', 'to': 'Planner'},
                        {'type': 'entity_controller', 'from': 'TOTAL', 'to': 'Approver'},
                        # decision 67: an auditor reads everything and writes nothing; a controller writes the group
                        # except two exceptions: OpsEU removed altogether, OpsUK readable but not writable
                        {'type': 'entity_controller', 'from': 'TOTAL', 'to': 'Auditor', 'props': {'access': 'read'}},
                        {'type': 'entity_controller', 'from': 'TOTAL', 'to': 'Controller'},
                        {'type': 'entity_controller', 'from': 'OpsEU', 'to': 'Controller', 'props': {'access': 'deny'}},
                        {'type': 'entity_controller', 'from': 'OpsUK', 'to': 'Controller', 'props': {'access': 'deny_write'}}],
              # decision 69: two more custom dimensions in slots 7 and 10
              'dims': [{'code': 'Channel', 'role': 'custom', 'slot': 7}, {'code': 'Programme', 'role': 'custom', 'slot': 10}],
              'members': {'Channel': ['CH_Web', 'CH_Retail'], 'Programme': ['PG_A']}}, 'v7 review'); s.commit()
    s.q("select ul.derive_security(1, %s)", (e.pend[e.pid['FY2026 P06']],)); s.commit()
    a = su()
    names = {}
    for who in ('Planner', 'Approver', 'Auditor', 'Controller'):
        n = f'v7_{who.lower()}_{str(s.tenant)[:6]}'
        names[who] = n
        a.execute(f'drop role if exists {n}')
        a.execute(f'create role {n} login in role ledger_login')
        a.execute("insert into ul.login_binding (login_name, tenant_id, principal_id, may_approve) values (%s, %s, %s, %s)",
                  (n, s.tenant, P[who], who == 'Approver'))
    nobody = f'v7_nobody_{str(s.tenant)[:6]}'
    a.execute(f'drop role if exists {nobody}'); a.execute(f'create role {nobody} login in role ledger_login')
    C = {w: login(names[w]) for w in names}
    usd = [u for u, c_ in e.unit_code.items() if c_ == 'USD'][0]
    act, OpsUS = e.scenario['Actual'], _mid(e, 'Entity', 'OpsUS')
    model_close = s.one("select model_id from ul.model where tenant_id = ul.t() and kind = 'close'")

    def post_fact(ses, period, amount):
        tx = ses.begin(P['Admin'], 'load', 'fence test')
        ses.q("""insert into ul.claim (tenant_id, scenario_class, fiscal_year, tx, application_id, model_id, scenario_id, period_id, entity_id,
                 account_id, flow_id, origin_id, unit_id, amount, kind)
                 values (ul.t(), 'actual', 2026, %s, 1, %s, %s, %s, %s, %s, %s, %s, %s, %s, 'fact')""",
              (tx, model_close, act, e.pid[period], OpsUS, e.acc['Travel_Expense'], e.flow['F_MVT'], e.origin['O_LEDGER'], usd, amount))

    def close(ses, period, level='all', scenario=None):
        tx = ses.begin(P['Admin'], 'config', 'close ' + period)
        ses.q("insert into ul.data_lock (tenant_id, scenario_id, period_id, level, reason, tx_from) values (ul.t(), %s, %s, %s, 'closed', %s)",
              (scenario or act, e.pid[period], level, tx))

    def in_period(period, amount):
        return s.one("select count(*) from ul.claim where tenant_id = ul.t() and period_id = %s and amount = %s", (e.pid[period], amount))

    # ---- 62: the period fence
    f = R['fence'] = {}
    # a: a posting is open when the close starts: the close waits for it, the posting lands before the close
    A, B = Session(s.tenant), Session(s.tenant)
    post_fact(A, 'FY2026 P08', 808)
    B.q("set lock_timeout = '1500ms'")
    try:
        close(B, 'FY2026 P08'); f['close_waits_for_open_posting'] = False
    except Exception as x:
        f['close_waits_for_open_posting'] = 'lock timeout' in str(x)
    B.rollback(); B.q("set lock_timeout = 0"); B.commit()
    A.commit()
    close(B, 'FY2026 P08'); B.commit()
    f['posting_before_close_kept'] = in_period('FY2026 P08', 808) == 1
    try:
        post_fact(A, 'FY2026 P08', 809); A.commit(); f['posting_after_close_refused'] = False
    except Exception as x:
        A.rollback(); f['posting_after_close_refused'] = 'is locked' in str(x)
    # b: the race found in the review: a close is in progress when a posting arrives. Before decision 62 the posting
    # committed into the closed period; now it waits for the close and is refused
    close(B, 'FY2026 P09')
    out = {}
    def late():
        try:
            post_fact(A, 'FY2026 P09', 909); A.commit(); out['r'] = 'committed'
        except Exception as x:
            A.rollback(); out['r'] = str(x).split('\n')[0]
    th = threading.Thread(target=late); th.start(); time.sleep(1.5)
    f['posting_waits_for_close'] = th.is_alive()
    B.commit(); th.join(30)
    f['posting_during_close_refused'] = 'closed while this posting was open' in out.get('r', '')
    f['_message'] = out.get('r')
    f['nothing_in_closed_period'] = in_period('FY2026 P09', 909) == 0
    # c: a retraction while a close is in progress is fenced the same way
    post_fact(A, 'FY2026 P10', 1010); A.commit()
    cid = s.one("select claim_id from ul.claim where tenant_id = ul.t() and amount = 1010 and period_id = %s", (e.pid['FY2026 P10'],))
    close(B, 'FY2026 P10')
    def late_retract():
        try:
            tx = A.begin(P['Admin'], 'load', 'retract')
            A.q("insert into ul.claim_retraction (tenant_id, scenario_class, fiscal_year, claim_id, tx, reason) values (ul.t(), 'actual', 2026, %s, %s, 'wrong')", (cid, tx))
            A.commit(); out['x'] = 'committed'
        except Exception as x:
            A.rollback(); out['x'] = str(x).split('\n')[0]
    th = threading.Thread(target=late_retract); th.start(); time.sleep(1.0); B.commit(); th.join(30)
    f['retraction_during_close_refused'] = 'closed while this posting was open' in out.get('x', '')
    # d: a main-line write must run at read committed (the fence reads the locks again after waiting)
    RR = Session(s.tenant); RR.conn.isolation_level = psycopg.IsolationLevel.REPEATABLE_READ
    try:
        post_fact(RR, 'FY2026 P11', 1111); RR.commit(); f['repeatable_read_refused'] = False
    except Exception as x:
        RR.rollback(); f['repeatable_read_refused'] = 'read committed' in str(x)
    # e: two postings into the same period do not wait for each other (the fence is shared)
    A2, A3 = Session(s.tenant), Session(s.tenant)
    post_fact(A2, 'FY2026 P11', 1112)
    A3.q("set lock_timeout = '1500ms'")
    try:
        post_fact(A3, 'FY2026 P11', 1113); A3.commit(); f['postings_do_not_block_each_other'] = True
    except Exception as x:
        A3.rollback(); f['postings_do_not_block_each_other'] = False
    A2.commit()
    for x_ in (A, B, RR, A2, A3):
        x_.close()
    f['ok'] = ok(f)

    # ---- 63: least privilege
    lp = R['privilege'] = {}
    a.execute("select set_config('ul.tenant', %s, false)", (s.tenant,))
    a.execute("set role ledger_owner")
    for name, sql in (('update_claim', "update ul.claim set amount = 1 where false"), ('delete_claim', "delete from ul.claim where false"),
                      # decision 63 widened (C4): ledger_owner may write the catalogue tables, guarded once live (t17); a unit is not one of them
                      ('insert_unit', "insert into ul.unit (tenant_id, unit_id, code, kind, scale) select tenant_id, -1, 'x', 'count', 0 from ul.tenant where false"),
                      ('update_principal', "update ul.principal set clearance = 'restricted' where false"),
                      ('write_binding', "insert into ul.login_binding select * from ul.login_binding where false")):
        try:
            a.execute(sql); lp[name + '_refused'] = False
        except Exception as x:
            lp[name + '_refused'] = 'permission denied' in str(x)
    a.execute("reset role")
    # decision 116 adds the second: ul.analyze_claims runs ANALYZE on claim year tables only (it builds the names itself).
    # decision 103's one exception: the trigger that creates a fiscal year's claim partitions runs as the owner (the
    # service creates no tables). A trigger function cannot be called directly, so it gives no one a right to call
    lp['no_definer_function_in_ul'] = a.execute("""select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                                                    where n.nspname in ('ul', 'ul_cache') and p.prosecdef
                                                      and not (p.proname = 'period_claim_years' and p.prorettype = 'trigger'::regtype)
                                                      and not (p.proname = 'analyze_claims' and p.prorettype = 'int'::regtype)""").fetchone()[0] == 0
    a.execute("select set_config('ul.tenant', '', false)")
    a.execute("set role ledger_owner")
    lp['binding_hidden_before_tenant'] = a.execute("select count(*) from ul.login_binding").fetchone()[0] == 0
    a.execute("reset role")
    nb = login(nobody)
    lp['unbound_login_refused'] = refused(nb, "select * from ledger.grid('Actual', 'FY2026 P06')", (), 'not bound')
    nb.close()
    lp['ok'] = ok(lp)

    # ---- 64: complete totals. Pay is booked by position (personal); the planner's clearance is internal
    ct = R['totals'] = {}
    pl = C['Planner']
    rows = pl.execute("select account, dims, amount, source_claims, hidden_detail from ledger.grid('Actual', 'FY2026 P06', null, '{\"Account\": [\"Salaries\"]}')").fetchall()
    pl.rollback()
    a.execute("select set_config('ul.tenant', %s, false)", (s.tenant,))
    every = a.execute("""select sum(c.amount) from ul.claim c where c.tenant_id = ul.t() and c.scenario_id = %s and c.period_id = %s and c.entity_id = %s
                     and c.account_id = %s and c.workspace_id is null and not exists (select 1 from ul.claim_retraction r where r.tenant_id = c.tenant_id
                     and r.scenario_class = c.scenario_class and r.fiscal_year = c.fiscal_year and r.claim_id = c.claim_id)""",
                  (act, e.pid['FY2026 P06'], OpsUS, e.acc['Salaries'])).fetchone()[0]
    cleared = a.execute("""select coalesce(sum(c.amount), 0) from ul.claim c where c.tenant_id = ul.t() and c.scenario_id = %s and c.period_id = %s
                     and c.entity_id = %s and c.account_id = %s and c.workspace_id is null and ul.sensitivity_rank(c.sensitivity) <= ul.sensitivity_rank('internal')
                     and not exists (select 1 from ul.claim_retraction r where r.tenant_id = c.tenant_id
                     and r.scenario_class = c.scenario_class and r.fiscal_year = c.fiscal_year and r.claim_id = c.claim_id)""",
                  (act, e.pid['FY2026 P06'], OpsUS, e.acc['Salaries'])).fetchone()[0]
    hidden = [r for r in rows if r[4]]
    ct['salaries_every_claim'] = int(every)
    ct['salaries_cleared_part'] = int(cleared)
    ct['salaries_grid_total'] = int(sum(r[2] for r in rows))
    # decision 121 (Pentatope's "Snapshots only"): detail the planner is not cleared for is totalled only as at an approved
    # snapshot; nothing is approved here, so the planner reads the part they are cleared for and no hidden rows. The
    # hidden rows' grain, and the totals after an approval, are tested in t21 (leak)
    ct['d121_grid_total_is_cleared_part_before_approval'] = ct['salaries_grid_total'] == ct['salaries_cleared_part'] < ct['salaries_every_claim']
    ct['d121_no_hidden_rows_before_approval'] = len(hidden) == 0
    ct['filter_on_personal_dim_refused'] = refused(pl, "select * from ledger.grid('Actual', 'FY2026 P06', null, '{\"Position\": [\"POS_000001\"]}')", (), 'only in aggregate')
    roll = pl.execute("select period, amount, hidden_detail from ledger.rolling('Actual', 'FY2026 P06', 1, '{\"Account\": [\"Salaries\"]}')").fetchall()
    pl.rollback()
    ct['rolling_is_cleared_part_before_approval'] = len(roll) == 1 and roll[0][0] == 'FY2026 P06' and int(roll[0][1] or 0) == cleared and not roll[0][2]
    ct['ok'] = ok(ct)

    # ---- 65: drill-through
    dt = R['drill'] = {}
    rq = str(uuid.uuid4())
    line = lambda **k: dict(dict(scenario='Plan', period='FY2026 P11', entity='OpsUS', account='Travel_Expense', dims={'CostCentre': 'CC_OpsUS_00'}), **k)
    t_in = pl.execute("select ledger.submit(%s, 'input', %s)", (rq, json.dumps([line(amount=4321)]))).fetchone()[0]; pl.commit()
    ex = pl.execute("""select claim_id, tx, posted_by, request::text, kind, origin, amount, hidden_detail
                       from ledger.explain_cell('Plan', 'FY2026 P11', '{"Entity": "OpsUS", "Account": "Travel_Expense", "CostCentre": "CC_OpsUS_00"}')""").fetchall()
    pl.rollback()
    dt['input_explained'] = [(r[1], r[2], r[3], r[4], r[5], int(r[6]), r[7]) for r in ex] == [(t_in, 'Planner', rq, 'input', 'O_LEDGER', 4321, False)]
    ex2 = pl.execute("""select kind, amount, hidden_detail, load_batch from ledger.explain_cell('Actual', 'FY2026 P06', '{"Entity": "OpsUS", "Account": "Salaries"}')""").fetchall()
    pl.rollback()
    dt['salaries_lines'] = len(ex2)
    dt['lines_add_up_to_cell'] = int(sum(r[1] for r in ex2)) == ct['salaries_grid_total']
    dt['d121_no_hidden_line_before_approval'] = sum(1 for r in ex2 if r[2]) == 0
    dt['cell_needs_entity_and_account'] = refused(pl, "select * from ledger.explain_cell('Plan', 'FY2026 P11', '{\"Entity\": \"OpsUS\"}')", (), 'at least its entity and account')
    # decision 114: one save holds at most 5,000 cells, refused before anything is read or locked
    many = [line(amount=1)] * 5001
    dt['save_over_cap_refused'] = refused(pl, "select ledger.submit(%s, 'input', %s)", (str(uuid.uuid4()), json.dumps(many)), 'at most 5000 lines')
    dt['ok'] = ok(dt)

    # ---- 66: allocate and post
    al = R['allocate'] = {}
    tg = [line(period='FY2026 P12', dims={'CostCentre': f'CC_OpsUS_0{i}'}) for i in range(3)]
    rqa = str(uuid.uuid4())
    t_al = pl.execute("select ledger.allocate(%s, 100001, %s, array[1, 1, 1]::numeric[])", (rqa, json.dumps(tg))).fetchone()[0]; pl.commit()
    got = [r[0] for r in s.q("select amount from ul.claim where tenant_id = ul.t() and tx = %s order by claim_id", (t_al,))]
    al['split_exact'] = got == [33334, 33334, 33333]
    al['retry_same_commit'] = pl.execute("select ledger.allocate(%s, 100001, %s, array[1, 1, 1]::numeric[])", (rqa, json.dumps(tg))).fetchone()[0] == t_al
    pl.commit()
    al['mixed_periods_refused'] = refused(pl, "select ledger.allocate(%s, 100, %s, array[1, 1]::numeric[])",
                                          (str(uuid.uuid4()), json.dumps([tg[0], line(period='FY2026 P11')])), 'one scenario, one period')
    al['target_with_amount_refused'] = refused(pl, "select ledger.allocate(%s, 100, %s, array[1]::numeric[])",
                                               (str(uuid.uuid4()), json.dumps([dict(tg[0], amount=5)])), 'carries no amount')
    al['weights_must_match'] = refused(pl, "select ledger.allocate(%s, 100, %s, array[1]::numeric[])", (str(uuid.uuid4()), json.dumps(tg)), 'one weight for each target')
    al['ok'] = ok(al)

    # ---- 67: read-only and deny exceptions on link-derived access
    ax = R['access'] = {}
    au, co = C['Auditor'], C['Controller']
    ax['auditor_reads_all'] = sorted(r[0] for r in au.execute("select distinct entity from ledger.grid('Actual', 'FY2026 P06')").fetchall()) == ['HoldCo', 'OpsEU', 'OpsUK', 'OpsUS']
    au.rollback()
    ax['auditor_cannot_write'] = refused(au, "select ledger.submit(%s, 'input', %s)", (str(uuid.uuid4()), json.dumps([line(amount=1)])), 'read-only')
    ax['controller_reads_without_denied'] = sorted(r[0] for r in co.execute("select distinct entity from ledger.grid('Actual', 'FY2026 P06')").fetchall()) == ['HoldCo', 'OpsUK', 'OpsUS']
    co.rollback()
    ax['controller_writes_us'] = isinstance(co.execute("select ledger.submit(%s, 'input', %s)", (str(uuid.uuid4()), json.dumps([line(amount=2)]))).fetchone()[0], int)
    co.commit()
    ax['controller_cannot_write_uk'] = refused(co, "select ledger.submit(%s, 'input', %s)", (str(uuid.uuid4()), json.dumps([line(entity='OpsUK', dims={'CostCentre': 'CC_OpsUK_00'}, amount=3)])), 'read-only')
    ax['controller_cannot_write_eu'] = refused(co, "select ledger.submit(%s, 'input', %s)", (str(uuid.uuid4()), json.dumps([line(entity='OpsEU', dims={'CostCentre': 'CC_OpsEU_00'}, amount=4)])), 'outside')
    ax['auditor_cannot_allocate'] = refused(au, "select ledger.allocate(%s, 100, %s, array[1]::numeric[])", (str(uuid.uuid4()), json.dumps([tg[0]])), 'read-only')
    # the claim policy holds any insert to the write scope a session carries, not only the API's checks
    sv = Session(s.tenant)
    sv.q("select set_config('ul.entity_write_scope', %s, false)", ('{%d}' % _mid(e, 'Entity', 'OpsEU'),)); sv.commit()
    tx = sv.begin(P['Admin'], 'input', 'x')
    try:
        sv.q("""insert into ul.claim (tenant_id, scenario_class, fiscal_year, tx, application_id, model_id, scenario_id, period_id, entity_id, account_id, flow_id,
                origin_id, unit_id, amount, kind) values (ul.t(), 'plan', 2026, %s, 1, %s, %s, %s, %s, %s, %s, %s, %s, 5, 'input')""",
             (tx, s.one("select model_id from ul.model where tenant_id = ul.t() and kind = 'plan' order by model_id limit 1"), e.scenario['Plan'], e.pid['FY2026 P11'], OpsUS,
              e.acc['Travel_Expense'], e.flow['F_MVT'], e.origin['O_LEDGER'], usd))
        sv.commit(); ax['write_scope_policy_holds'] = False
    except Exception as x:
        sv.rollback(); ax['write_scope_policy_holds'] = 'row-level security' in str(x)
    sv.close()
    acc = e.access(e.pend[e.pid['FY2026 P06']])
    ctl = {e.code[m] for p_, m in acc if p_ == str(P['Controller']) and e.code.get(m) in ('HoldCo', 'OpsEU', 'OpsUK', 'OpsUS')}
    ax['engine_preview_agrees'] = ctl == {'HoldCo', 'OpsUK', 'OpsUS'}
    # decision 114: a long explanation is paged; the rest is one 'more detail' line, and the lines still add up to the cell.
    # Read by the controller, who sees the claims one by one (the planner sees them only as hidden detail)
    xq = "select claim_id, kind, amount, source_row, hidden_detail from ledger.explain_cell('Actual', 'FY2026 P06', %s, null, %s)"
    for rd, acc in [(r_, a_) for r_ in (au, co) for a_ in ('Travel_Expense', 'Rent', 'Other_Opex', 'Revenue', 'Salaries')]:
        cell = json.dumps({'Entity': 'OpsUS', 'Account': acc})
        full = rd.execute(xq, (cell, 10000)).fetchall(); paged = rd.execute(xq, (cell, 2)).fetchall(); rd.rollback()
        if sum(1 for r in full if r[1] not in ('more detail', 'hidden detail')) > 2:
            break
    shown = [r for r in full if r[1] not in ('more detail', 'hidden detail')]
    more = [r for r in paged if r[1] == 'more detail']
    ax['explain_visible_claims'] = len(shown)
    ax['explain_paged'] = (len(shown) > 2 and [r[0] for r in paged if r[0] is not None] == [r[0] for r in shown[:2]]
                               and len(more) == 1 and int(more[0][2]) == int(sum(r[2] for r in shown[2:])) and more[0][3] == len(shown) - 2
                               and int(sum(r[2] for r in paged)) == int(sum(r[2] for r in full)))
    ax['ok'] = ok(ax)

    # ---- 68: one insert per submission
    si = R['set_input'] = {}
    ccs = [f'CC_OpsUS_0{i}' for i in range(4)]
    big = [line(period=f'FY2026 P{1 + i % 12:02d}', dims={'CostCentre': ccs[i % 4]}, amount=100 + i) for i in range(1000)]
    t1 = time.time()
    t_big = pl.execute("select ledger.submit(%s, 'input', %s)", (str(uuid.uuid4()), json.dumps(big))).fetchone()[0]; pl.commit()
    si['seconds_for_1000_lines'] = round(time.time() - t1, 2)
    n, tot = s.q("select count(*), sum(amount) from ul.claim where tenant_id = ul.t() and tx = %s", (t_big,))[0]
    si['all_lines_one_commit'] = n == 1000 and int(tot) == sum(100 + i for i in range(1000))
    si['ok'] = si['all_lines_one_commit']

    # ---- 69: slots d7 to d10
    sl = R['slots'] = {}
    newm = lambda d, c: s.one("select m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id where m.tenant_id = ul.t() and d.code = %s and m.code = %s", (d, c))
    t_ch = pl.execute("select ledger.submit(%s, 'input', %s)",
                      (str(uuid.uuid4()), json.dumps([line(period='FY2026 P10', dims={'CostCentre': 'CC_OpsUS_01', 'Channel': 'CH_Web', 'Programme': 'PG_A'}, amount=710)]))).fetchone()[0]
    pl.commit()
    d7, d10 = s.q("select d7, d10 from ul.claim where tenant_id = ul.t() and tx = %s", (t_ch,))[0]
    sl['booked_in_d7_and_d10'] = (d7, d10) == (newm('Channel', 'CH_Web'), newm('Programme', 'PG_A'))
    gr = pl.execute("""select dims, amount from ledger.grid('Plan', 'FY2026 P10', null, '{"Channel": ["CH_Web"]}')""").fetchall(); pl.rollback()
    sl['grid_filters_and_shows'] = [(r[0], int(r[1])) for r in gr] == [({'CostCentre': 'CC_OpsUS_01', 'Channel': 'CH_Web', 'Programme': 'PG_A'}, 710)]
    by = s.q("select slot_member, sum(amount) from ul.claim_by_slot(%s, %s, 'd7') where slot_member is not null group by 1", (e.scenario['Plan'], e.pid['FY2026 P10']))
    sl['totals_by_d7'] = [(m, int(v)) for m, v in by] == [(newm('Channel', 'CH_Web'), 710)]
    imp = s.q("select claims from ul.claim_impact(%s, '2026-01-01')", ([newm('Programme', 'PG_A')],))
    sl['impact_reads_d10'] = sum(r[0] for r in imp) == 1
    try:
        s.q("insert into ul.dim (tenant_id, dim_id, application_id, code, role, slot) values (ul.t(), 9999, 1, 'Eleventh', 'custom', 11)"); s.commit()
        sl['slot_11_refused'] = False
    except Exception as x:
        s.rollback(); sl['slot_11_refused'] = 'dim_slot_check' in str(x)
    ex3 = pl.execute("""select amount, request::text from ledger.explain_cell('Plan', 'FY2026 P10', '{"Entity": "OpsUS", "Account": "Travel_Expense", "Programme": "PG_A"}')""").fetchall()
    pl.rollback()
    sl['drill_by_d10'] = [int(r[0]) for r in ex3] == [710]
    sl['ok'] = ok(sl)

    R['ok'] = core_same and all(R[k]['ok'] for k in ('fence', 'privilege', 'totals', 'drill', 'allocate', 'access', 'set_input', 'slots'))
    R['seconds'] = round(time.time() - t0, 1)
    for c_ in C.values():
        c_.close()
    print(json.dumps(R, indent=1, default=str))
    json.dump(R, open('results/t15_v7_review.json', 'w'), indent=1, default=str)
    print('ALL OK' if R['ok'] else 'FAILED')
    sys.exit(0 if R['ok'] else 1)


if __name__ == '__main__':
    main()
