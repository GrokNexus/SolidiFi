"""Decisions 53 to 61, taken from the review of schema v6: identity from the database login, the ledger API (retry-safe
writes, proposals and approvals, reads with the claims behind each number), live commits, keys, sensitivity, one
rounding rule with exact allocation lines, variance direction, and actuals only from loads or approved journals.
Every expected figure is written here, not read back from what is tested."""
import sys, json, uuid, time
sys.path.insert(0, __import__('os').environ.get('UL_ROOT', '.'))
from tests.common import *
from tests.t01_dayone import OUT
from tests.t03_scenarios import mid as _mid
import psycopg

def su():
    from ulp.db import PG as _PG
    return psycopg.connect(user='postgres', autocommit=True, **_PG)


def login(name):
    from ulp.db import PG as _PG
    c = psycopg.connect(user=name, autocommit=False, **_PG)
    return c


def refused(c, sql, args=(), needle=''):
    assert needle and needle.strip(), 'a refusal check names the message it expects (P0.9: an empty one passes on any error)'
    try:
        c.execute(sql, args)
        c.rollback()
        return dict(refused=False, expected=needle)
    except Exception as x:
        c.rollback()
        m = str(x).split('\n')[0]
        return dict(refused=needle.lower() in m.lower(), message=m)


def main():
    t0 = time.time()
    R = {}
    s, e, g, core_same, L = build('api', OUT)
    R['core_unchanged'] = core_same
    P = {n: s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (n,)) for n in ('Admin', 'Approver', 'Planner')}
    s.q("insert into ul.principal (tenant_id, principal_id, kind, display_name) values (ul.t(), gen_random_uuid(), 'agent', 'Assistant')")
    s.commit()
    P['Assistant'] = s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = 'Assistant'")
    # the planner controls OpsUS only: their entity scope comes from that responsibility link, as everywhere else
    L2 = Loader(s, actor=P['Admin']); L2.app = 1
    L2.apply({'links': [{'type': 'entity_controller', 'from': 'OpsUS', 'to': 'Planner'},
                        {'type': 'entity_controller', 'from': 'TOTAL', 'to': 'Approver'},
                        {'type': 'entity_controller', 'from': 'TOTAL', 'to': 'Assistant', 'props': {'capabilities': ['propose_journal', 'explain']}}]}, 'scope'); s.commit()
    s.q("select ul.derive_security(1, %s)", (e.pend[e.pid['FY2026 P06']],)); s.commit()
    # a second tenant, to try to read across
    s2 = Session(uuid.uuid4())
    Loader(s2).apply(dict(PACK, tenant='other-' + str(s2.tenant)[:8], principals=[{'name': 'Other'}]), 'default'); s2.commit()
    # logins: one per principal, bound, in ledger_login; created by the installer
    a = su()
    names = {}
    for who in ('Planner', 'Approver', 'Assistant'):
        n = f'api_{who.lower()}_{str(s.tenant)[:6]}'
        names[who] = n
        a.execute(f'drop role if exists {n}')
        a.execute(f'create role {n} login in role ledger_login')
        a.execute("insert into ul.login_binding (login_name, tenant_id, principal_id, may_approve) values (%s, %s, %s, %s)",
                  (n, s.tenant, P[who], who == 'Approver'))
    planner, approver, agent = (login(names[w]) for w in ('Planner', 'Approver', 'Assistant'))

    # ---- 53: no table access; client settings are overwritten by the login's own identity
    sec = R['identity'] = {}
    sec['table_read_refused'] = refused(planner, "select count(*) from ul.claim", needle='permission denied')
    sec['function_outside_api_refused'] = refused(planner, "select ul.begin_commit(%s, 'input', '\\x00')", (P['Planner'],), needle='permission denied')
    planner.execute("select set_config('ul.tenant', %s, false), set_config('ul.entity_scope', 'all', false), set_config('ul.clearance', 'restricted', false)", (s2.tenant,))
    rows = planner.execute("select distinct entity from ledger.grid('Actual', 'FY2026 P01', 'FY2026 P06')").fetchall()
    sec['spoofed_settings_ignored'] = sorted(r[0] for r in rows) == ['OpsUS']
    rows = approver.execute("select distinct entity from ledger.grid('Actual', 'FY2026 P06')").fetchall()
    sec['approver_scope_from_links'] = sorted(r[0] for r in rows) == ['HoldCo', 'OpsEU', 'OpsUK', 'OpsUS']
    planner.rollback(); approver.rollback()
    # pay is booked by position (personal); the planner's principal is internal, so personal grain stays hidden
    pos_rows = planner.execute("select count(*) from ledger.grid('Actual', 'FY2026 P06') where dims ? 'Position'").fetchone()[0]
    sec['personal_grain_hidden'] = pos_rows == 0
    planner.rollback()
    sec['ok'] = all(v['refused'] if isinstance(v, dict) else v for v in sec.values())

    # ---- 86: signed identity through the front end's gateway login (supersedes 53's identity source; 53's isolation kept)
    import hmac as _hmac, hashlib as _hl, base64 as _b64, os as _os
    gi = R['gateway'] = {}
    gw, gw2 = f'gw_{str(s.tenant)[:6]}', f'gw2_{str(s.tenant)[:6]}'
    for n in (gw, gw2):
        a.execute(f'drop role if exists {n}'); a.execute(f'create role {n} login in role ledger_gateway')
    key, key_t, key_other = _os.urandom(32), _os.urandom(32), _os.urandom(32)
    a.execute("insert into ul.gateway_key (key_id, gateway_login, secret) values (%s, %s, %s)", ('k_' + gw, gw, key))
    a.execute("insert into ul.gateway_key (key_id, gateway_login, only_tenant, secret) values (%s, %s, %s, %s)", ('kt_' + gw, gw, s2.tenant, key_t))
    a.execute("insert into ul.gateway_key (key_id, gateway_login, secret) values (%s, %s, %s)", ('k_' + gw2, gw2, key_other))
    # a login of the other tenant, reached only through the gateway (no database role of its own)
    other_p = s2.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = 'Other'")
    a.execute("insert into ul.login_binding (login_name, tenant_id, principal_id) values (%s, %s, %s)", ('web_other_' + str(s2.tenant)[:6], s2.tenant, other_p))

    def token(who, key_id='k_' + gw, secret=None, iat=None, life=60, nonce=None, sig_over=None, xid=None):
        # decision 110: a token names the gateway transaction it is for (the gateway asks pg_current_xact_id() first)
        iat = time.time() if iat is None else iat
        xid = xid or g.execute("select pg_current_xact_id()::text").fetchone()[0]
        pl = _b64.b64encode(json.dumps(dict(key=key_id, login=who, iat=iat, exp=iat + life, nonce=nonce or str(uuid.uuid4()), xid=xid)).encode()).decode()
        sig = _hmac.new(secret if secret is not None else key, (sig_over or pl).encode(), _hl.sha256).hexdigest()
        return pl + '.' + sig
    g = login(gw)
    grid = "select distinct entity from ledger.grid('Actual', 'FY2026 P01', 'FY2026 P06')"
    gi['no_identity_refused'] = refused(g, grid, needle='no verified identity')
    tk = token(names['Planner'])
    g.execute("select set_config('ul.tenant', %s, false), set_config('ul.entity_scope', 'all', false), set_config('ul.clearance', 'restricted', false)", (s2.tenant,))
    as_who = g.execute("select ledger.assume(%s)", (tk,)).fetchone()[0]
    rows = g.execute(grid).fetchall()
    gi['acts_as_planner_scope_from_links'] = as_who == names['Planner'] and sorted(r[0] for r in rows) == ['OpsUS']
    gi['second_assume_same_tx_refused'] = None
    try:
        g.execute("select ledger.assume(%s)", (token(names['Approver']),)); gi['second_assume_same_tx_refused'] = dict(refused=False)
    except Exception as x:
        gi['second_assume_same_tx_refused'] = dict(refused='already acts' in str(x), message=str(x).split('\n')[0])
    g.rollback()
    # a write through the gateway is the planner's, with the planner's write scope
    tk = token(names['Planner'])
    g.execute("select ledger.assume(%s)", (tk,))
    t_gw = g.execute("select ledger.submit(%s, 'input', %s)", (str(uuid.uuid4()), json.dumps([dict(scenario='Plan', period='FY2026 P10', entity='OpsUS', account='Travel_Expense', dims={'CostCentre': 'CC_OpsUS_00'}, amount=4100)]))).fetchone()[0]
    g.commit()
    gi['write_is_the_planners'] = s.one("select actor_id from ul.commit_log where tenant_id = ul.t() and tx = %s", (t_gw,)) == P['Planner']
    gi['identity_ends_with_transaction'] = refused(g, grid, needle='no verified identity')
    gi['replayed_token_refused'] = refused(g, "select ledger.assume(%s)", (tk,), 'already been used')
    # decision 110: a token from a transaction that rolled back (its nonce never written) is refused in the next one
    tk_rb = token(names['Planner']); g.execute("select ledger.assume(%s)", (tk_rb,)); g.rollback()
    gi['token_of_rolled_back_transaction_refused'] = refused(g, "select ledger.assume(%s)", (tk_rb,), 'another transaction')
    tk_x = token(names['Planner']); g.rollback()
    gi['token_for_another_transaction_refused'] = refused(g, "select ledger.assume(%s)", (tk_x,), 'another transaction')
    # forged: the planner's payload with the approver's login and the planner's signature; or signed with a guessed key
    good = token(names['Planner'])
    pl = json.loads(_b64.b64decode(good.split('.')[0])); pl['login'] = names['Approver']
    forged = _b64.b64encode(json.dumps(pl).encode()).decode() + '.' + good.split('.')[1]
    gi['forged_payload_refused'] = refused(g, "select ledger.assume(%s)", (forged,), 'does not verify')
    gi['wrong_secret_refused'] = refused(g, "select ledger.assume(%s)", (token(names['Approver'], secret=_os.urandom(32)),), 'does not verify')
    gi['malformed_refused'] = refused(g, "select ledger.assume(%s)", ('not-a-token',), 'malformed')
    gi['expired_refused'] = refused(g, "select ledger.assume(%s)", (token(names['Planner'], iat=time.time() - 200, life=60),), 'expired')
    gi['long_lifetime_refused'] = refused(g, "select ledger.assume(%s)", (token(names['Planner'], life=3600),), 'at most two minutes')
    gi['future_issue_refused'] = refused(g, "select ledger.assume(%s)", (token(names['Planner'], iat=time.time() + 600),), 'in the future')
    gi['unbound_login_refused'] = refused(g, "select ledger.assume(%s)", (token('nobody_' + gw),), 'not bound')
    # tenant isolation: a key issued for the other tenant cannot speak for this tenant's planner
    gi['tenant_key_other_tenant_refused'] = refused(g, "select ledger.assume(%s)", (token(names['Planner'], key_id='kt_' + gw, secret=key_t),), 'not for that tenant')
    # and a login of the other tenant, through the same gateway, sees only the other tenant
    g.execute("select ledger.assume(%s)", (token('web_other_' + str(s2.tenant)[:6], key_id='kt_' + gw, secret=key_t),))
    mine = g.execute("select count(*) from ledger.grid('Actual', 'FY2026 P01', 'FY2026 P06') where entity in ('OpsUS','OpsEU','OpsUK','HoldCo')").fetchone()[0]
    g.rollback()
    gi['other_tenant_login_sees_none_of_ours'] = mine == 0
    # one gateway cannot use another gateway's key; a gateway cannot be assumed; a direct login cannot assume
    gi['other_gateways_key_refused'] = refused(g, "select ledger.assume(%s)", (token(names['Planner'], key_id='k_' + gw2, secret=key_other),), 'another gateway')
    a.execute("insert into ul.login_binding (login_name, tenant_id, principal_id) select %s, tenant_id, principal_id from ul.principal where tenant_id = %s and display_name = 'Admin'", (gw2, s.tenant))
    gi['gateway_as_identity_refused'] = refused(g, "select ledger.assume(%s)", (token(gw2),), 'cannot assume a gateway')
    a.execute("delete from ul.login_binding where login_name = %s", (gw2,))
    gi['direct_login_cannot_assume'] = refused(planner, "select ledger.assume(%s)", (token(names['Approver']),), 'permission denied')
    gi['gateway_table_read_refused'] = refused(g, "select count(*) from ul.claim", needle='permission denied')
    gi['gateway_key_read_refused'] = refused(g, "select count(*) from ul.gateway_key", needle='permission denied')
    gi['service_cannot_read_keys'] = refused(s.conn, "select count(*) from ul.gateway_key", needle='permission denied')
    gi['ok'] = all(v['refused'] if isinstance(v, dict) else v for v in gi.values())

    # ---- 54 and 61: inputs, retries, actuals, proposals, approvals
    w = R['writes'] = {}
    line = lambda **k: dict(dict(scenario='Plan', period='FY2026 P11', entity='OpsUS', account='Travel_Expense', dims={'CostCentre': 'CC_OpsUS_00'}), **k)
    rq = str(uuid.uuid4())
    t_in = planner.execute("select ledger.submit(%s, 'input', %s)", (rq, json.dumps([line(amount=12500)]))).fetchone()[0]; planner.commit()
    t_retry = planner.execute("select ledger.submit(%s, 'input', %s)", (rq, json.dumps([line(amount=12500)]))).fetchone()[0]; planner.commit()
    w['retry_same_commit'] = t_in == t_retry
    w['retry_other_body_refused'] = refused(planner, "select ledger.submit(%s, 'input', %s)", (rq, json.dumps([line(amount=99)])), 'already used')
    w['other_caller_same_request_refused'] = refused(approver, "select ledger.submit(%s, 'input', %s)", (rq, json.dumps([line(amount=12500)])), 'already used')
    w['actual_input_refused'] = refused(planner, "select ledger.submit(%s, 'input', %s)", (str(uuid.uuid4()), json.dumps([line(scenario='Actual', amount=100)])), 'never as an input')
    w['outside_scope_refused'] = refused(planner, "select ledger.submit(%s, 'input', %s)", (str(uuid.uuid4()), json.dumps([line(entity='OpsEU', dims={'CostCentre': 'CC_OpsEU_00'}, amount=100)])), 'outside')
    w['unknown_code_refused'] = refused(planner, "select ledger.submit(%s, 'input', %s)", (str(uuid.uuid4()), json.dumps([line(account='No_Such', amount=100)])), 'no member')
    w['wrong_unit_refused'] = refused(planner, "select ledger.submit(%s, 'input', %s)", (str(uuid.uuid4()), json.dumps([line(unit='EUR', amount=100)])), 'is not the account')
    w['agent_input_refused'] = refused(agent, "select ledger.submit(%s, 'input', %s)", (str(uuid.uuid4()), json.dumps([line(amount=100)])), 'may only propose')
    # an agent proposes a balanced reclass on the actuals: +500 travel, -500 rent, OpsUS, June
    jl = [dict(scenario='Actual', period='FY2026 P06', entity='OpsUS', account='Travel_Expense', dims={'CostCentre': 'CC_OpsUS_00'}, amount=500),
          dict(scenario='Actual', period='FY2026 P06', entity='OpsUS', account='Rent', dims={'CostCentre': 'CC_OpsUS_00'}, amount=-500)]
    import hashlib
    EV = json.dumps(dict(model_version='test-model-1', prompt_sha256=hashlib.sha256(b'prompt').hexdigest(), context_sha256=hashlib.sha256(b'context').hexdigest()))
    w['unbalanced_refused'] = refused(agent, "select ledger.submit(%s, 'propose', %s, %s)", (str(uuid.uuid4()), json.dumps([jl[0]]), EV), 'must balance')
    prop = str(uuid.uuid4())
    agent.execute("select ledger.submit(%s, 'propose', %s, %s)", (prop, json.dumps(jl), EV)); agent.commit()
    before = s.q("select count(*) from ul.claim where tenant_id = ul.t() and tx > %s", (t_in,))[0][0]
    w['proposal_books_nothing'] = before == 0
    w['planner_cannot_review'] = refused(planner, "select ledger.review(%s)", (prop,), 'allowed to approve')
    rv = approver.execute("select ledger.review(%s)", (prop,)).fetchone()[0]; approver.rollback()
    w['review_shows_exact_lines'] = rv['lines'] == jl and rv['author'] == 'Assistant' and rv['decided'] is False
    w['agent_cannot_approve'] = refused(agent, "select ledger.submit(%s, 'approve', %s)", (str(uuid.uuid4()), json.dumps([prop])), 'may only propose')
    w['planner_cannot_approve'] = refused(planner, "select ledger.submit(%s, 'approve', %s)", (str(uuid.uuid4()), json.dumps([prop])), 'allowed to approve')
    apr = str(uuid.uuid4())
    t_apr = approver.execute("select ledger.submit(%s, 'approve', %s)", (apr, json.dumps([prop]))).fetchone()[0]; approver.commit()
    w['approval_retry_same_commit'] = approver.execute("select ledger.submit(%s, 'approve', %s)", (apr, json.dumps([prop]))).fetchone()[0] == t_apr
    approver.commit()
    w['second_approval_refused'] = refused(approver, "select ledger.submit(%s, 'approve', %s)", (str(uuid.uuid4()), json.dumps([prop])), 'already approved')
    booked = s.q("""select a.code, c.amount, c.kind, c.journal_id::text from ul.claim c join ul.member a on a.tenant_id = c.tenant_id and a.member_id = c.account_id
                    where c.tenant_id = ul.t() and c.tx = %s order by c.amount""", (t_apr,))
    w['booked_as_topside_journal'] = [(r[0], r[1], r[2]) for r in booked] == [('Rent', -500, 'topside'), ('Travel_Expense', 500, 'topside')] and booked[0][3] == prop
    w['journal_balanced'] = s.one("select ul.journal_balanced(%s)", (prop,))
    w['empty_journal_not_balanced'] = s.one("select ul.journal_balanced(%s)", (str(uuid.uuid4()),)) is False
    # an approver whose author lost the rights in between: the approval re-checks the author now
    prop2 = str(uuid.uuid4())
    planner.execute("select ledger.submit(%s, 'propose', %s)", (prop2, json.dumps(jl))); planner.commit()
    tx = s.begin(P['Admin'], 'config', 'planner deactivated')
    s.q("update ul.principal set active = false where tenant_id = ul.t() and principal_id = %s", (P['Planner'],)); s.commit()
    w['author_rechecked_at_approval'] = refused(approver, "select ledger.submit(%s, 'approve', %s)", (str(uuid.uuid4()), json.dumps([prop2])), 'no longer')
    tx = s.begin(P['Admin'], 'config', 'planner back')
    s.q("update ul.principal set active = true where tenant_id = ul.t() and principal_id = %s", (P['Planner'],)); s.commit()
    s._ensure()   # the raw connection gets the session's tenant for this transaction (decision 102)
    w['actual_input_refused_for_the_service_too'] = refused(s.conn, """insert into ul.claim (tenant_id, scenario_class, fiscal_year, tx, application_id, model_id, scenario_id, period_id, entity_id,
          account_id, flow_id, origin_id, unit_id, amount, kind) select tenant_id, 'actual', 2026, ul.begin_commit(%s, 'input', '\\x00'), 1, 1, %s, %s, %s, %s, %s, %s, 1, 100, 'input'
          from ul.tenant where tenant_id = ul.t()""", (P['Admin'], e.scenario['Actual'], e.pid['FY2026 P06'], _mid(e, 'Entity', 'OpsUS'), e.acc['Travel_Expense'], e.flow['F_MVT'], e.origin['O_LEDGER']), 'never as a manual')
    w['ok'] = all(v['refused'] if isinstance(v, dict) else v for v in w.values())

    # ---- 59: reads carry their claims; history at a commit; missing stays missing
    r_ = R['reads'] = {}
    g1 = planner.execute("""select amount, source_claims from ledger.grid('Plan', 'FY2026 P11', null, '{"Account": ["Travel_Expense"], "CostCentre": ["CC_OpsUS_00"]}')""").fetchall()
    planner.rollback()
    cid = s.q("select claim_id from ul.claim where tenant_id = ul.t() and tx = %s", (t_in,))[0][0]
    r_['grid_value_and_lineage'] = [(int(a_), list(b_)) for a_, b_ in g1] == [(12500, [cid])]
    t_ret = planner.execute("select ledger.submit(%s, 'retract', %s)", (str(uuid.uuid4()), json.dumps([dict(claim_id=cid, reason='entered twice')]))).fetchone()[0]; planner.commit()
    r_['retraction_needs_reason'] = refused(planner, "select ledger.submit(%s, 'retract', %s)", (str(uuid.uuid4()), json.dumps([dict(claim_id=cid, reason=' ')])), 'needs a reason')
    r_['second_retraction_refused'] = refused(planner, "select ledger.submit(%s, 'retract', %s)", (str(uuid.uuid4()), json.dumps([dict(claim_id=cid, reason='again')])), 'claim_retraction_pkey')
    g2 = planner.execute("""select amount from ledger.grid('Plan', 'FY2026 P11', null, '{"Account": ["Travel_Expense"], "CostCentre": ["CC_OpsUS_00"]}')""").fetchall()
    g3 = planner.execute("""select amount, source_claims from ledger.grid('Plan', 'FY2026 P11', null, '{"Account": ["Travel_Expense"], "CostCentre": ["CC_OpsUS_00"]}', %s)""", (t_ret - 1,)).fetchall()
    planner.rollback()
    r_['after_retraction_gone'] = g2 == []
    r_['as_at_before_retraction'] = [(int(a_), list(b_)) for a_, b_ in g3] == [(12500, [cid])]
    rq2 = str(uuid.uuid4())
    t_in2 = planner.execute("select ledger.submit(%s, 'input', %s)", (rq2, json.dumps([line(amount=7000)]))).fetchone()[0]; planner.commit()
    roll = planner.execute("""select period, amount from ledger.rolling('Plan', 'FY2026 P11', 4, '{"Account": ["Travel_Expense"], "CostCentre": ["CC_OpsUS_00"]}')""").fetchall()
    planner.rollback()
    r_['rolling_crosses_year_missing_is_null'] = [(p_, None if a_ is None else int(a_)) for p_, a_ in roll] == [
        ('FY2026 P11', 7000), ('FY2026 P12', None), ('FY2027 P01', None), ('FY2027 P02', None)]
    r_['ok'] = all(v['refused'] if isinstance(v, dict) else v for v in r_.values())

    # ---- 58 and 60: exact spread, variance direction, allocation lines
    m = R['numbers'] = {}
    sp = [r[1] for r in planner.execute("select * from ledger.spread(-1001, array[1, 1, 1]::numeric[])").fetchall()]
    sp2 = [r[1] for r in planner.execute("select * from ledger.spread(100, array[1, 2, 3, 4]::numeric[])").fetchall()]
    m['spread_signed_exact'] = sp == [-334, -334, -333] and sum(sp) == -1001
    m['spread_weights_exact'] = sp2 == [10, 20, 30, 40]
    m['revenue_up_favourable'] = [float(x) for x in planner.execute("select * from ledger.account_variance('Revenue', 110, 100)").fetchone()] == [10.0, 10.0, 10.0, 10.0]
    m['expense_up_unfavourable'] = float(planner.execute("select favourable from ledger.account_variance('Salaries', 110, 100)").fetchone()[0]) == -10.0
    m['balance_sheet_has_no_direction'] = refused(planner, "select * from ledger.account_variance('Cash', 110, 100)", needle='no better direction')
    planner.rollback()
    from ulp.engine import rnd, split_exact
    m['half_even'] = [rnd(F(5, 2)), rnd(F(7, 2)), rnd(F(-5, 2)), rnd(F(-7, 2))] == [2, 4, -2, -4]
    m['split_exact'] = split_exact([F(100, 3)] * 3) == [34, 33, 33] and split_exact([F(-10, 3)] * 3) == [-4, -3, -3]   # negatives split by absolute value, as ul.spread (decision 98, P0.4)
    # allocations on a company that has them (Meta-like: shared services, infrastructure to apps, reciprocal):
    # every sender's lines now add up to what it gives; per-line rounding (the old rule) did not always
    from tests.t03_scenarios import build_company
    s3, e3, g3, same3, L3 = build_company('meta_like')
    old = lambda x: int(x + F(1, 2)) if x >= 0 else -int(-x + F(1, 2))
    al = {}
    for d in [x[0] for x in s3.q("select code from ul.definition where tenant_id = ul.t() and kind = 'allocation' and status = 'active' and tx_to is null order by code")]:
        a3 = e3.allocate(e3.scenario['Actual'], e3.pid['FY2026 P06'], d)
        by = defaultdict(list)
        for f_, t_, x_ in a3['_exact']:
            by[f_].append(x_)
        old_off = sum(1 for f_, xs in by.items() if sum(old(x_) for x_ in xs) != rnd(sum(xs)))
        al[d] = dict(lines=len(a3['lines']), senders=len(by), lines_add_up=a3['lines_add_up'], conserved=a3['conserved'],
                     senders_off_under_old_rounding=old_off)
    s3.close()
    m['allocations'] = al
    m['allocation_lines_add_up'] = all(v['lines_add_up'] and v['conserved'] for v in al.values()) and sum(v['lines'] for v in al.values()) > 0
    sc = e.scenario['Actual']
    xp = e.explain(dict(scenario=sc, period=e.pid['FY2026 P05']), dict(scenario=sc, period=e.pid['FY2026 P06']), node(e, 'TOTAL'),
                   accounts=[e.acc['Revenue'], e.acc['Salaries'], e.acc['Cash']])
    tb = xp['tables']
    fav = {e.code[a]: (t['total'], t['better_direction'], t['favourable']) for a, t in tb.items()}
    m['explain_direction'] = fav
    m['explain_direction_right'] = (fav['Revenue'][1] == 1 and fav['Salaries'][1] == -1 and fav['Cash'][1] is None and fav['Cash'][2] is None
                                    and fav['Revenue'][2] == (fav['Revenue'][0] > 0) and fav['Salaries'][2] == (fav['Salaries'][0] < 0))
    m['ok'] = all(v['refused'] if isinstance(v, dict) else v for k, v in m.items() if k not in ('allocations', 'explain_direction'))

    # ---- 55, 56, 57: live commits, keys, sensitivity
    k = R['integrity'] = {}
    tx_old = s.begin(P['Admin'], 'load', 'a commit that ends'); s.commit()
    ins = """insert into ul.claim (tenant_id, scenario_class, fiscal_year, tx, application_id, model_id, scenario_id, period_id, entity_id,
             account_id, flow_id, origin_id, unit_id, amount, kind, journal_id, sensitivity, d1)
             values (ul.t(), 'plan', 2026, %s, 1, %s, %s, %s, %s, %s, %s, %s, %s, 100, 'input', %s, %s, %s)"""
    mdl = s.one("select model_id from ul.model where tenant_id = ul.t() and kind = 'plan' order by model_id limit 1")
    usd = [u for u, c_ in e.unit_code.items() if c_ == 'USD'][0]
    args = lambda tx_, j=None, sens='none', d1=None: (tx_, mdl, e.scenario['Plan'], e.pid['FY2026 P11'], _mid(e, 'Entity', 'OpsUS'), e.acc['Travel_Expense'],
                                                     e.flow['F_MVT'], e.origin['O_LEDGER'], usd, j, sens, d1)
    s._ensure()   # the raw connection gets the session's tenant for this transaction (decision 102)
    k['claim_under_another_transactions_commit_refused'] = refused(s.conn, ins, args(tx_old), 'not open in this transaction')
    def fresh(j=None, sens='none', d1=None):
        tx_ = s.begin(P['Admin'], 'input', 'x')
        return args(tx_, j, sens, d1)
    s._ensure()   # the raw connection gets the session's tenant for this transaction (decision 102)
    k['unknown_journal_refused'] = refused(s.conn, ins, fresh(j=str(uuid.uuid4())), 'claim_journal_fk')
    s.q(ins, fresh(sens='restricted', d1=_mid(e, 'CostCentre', 'CC_OpsUS_00'))); s.commit()
    a_ = su(); a_.execute("select set_config('ul.tenant', %s, false)", (s.tenant,))
    k['raised_sensitivity_kept'] = a_.execute("select sensitivity from ul.claim where tenant_id = %s order by claim_id desc limit 1", (s.tenant,)).fetchone()[0] == 'restricted'
    k['audit_ok'] = a_.execute("select ul.audit_ok()").fetchone()[0]
    cc = "insert into ul_cache.calc_cache (tenant_id, model_id, scenario_id, as_of_tx, rule_set_hash, workspace_id, cell_hash, period_id, entity_id, account_id, unit_id, amount) values (%s, 1, 1, 1, '\\x01', null, '\\x02', 1, 1, 1, 1, 1)"
    a_.execute(cc, (s.tenant,))
    try:
        a_.execute(cc, (s.tenant,)); k['cache_one_row_per_cell'] = False
    except Exception as x:
        k['cache_one_row_per_cell'] = 'calc_cache_identity' in str(x)
    k['ok'] = all(v['refused'] if isinstance(v, dict) else v for v in k.values())

    R['ok'] = core_same and all(R[x]['ok'] for x in ('identity', 'gateway', 'writes', 'reads', 'numbers', 'integrity'))
    R['seconds'] = round(time.time() - t0, 1)
    for c_ in (planner, approver, agent):
        c_.close()
    print(json.dumps(R, indent=1, default=str))
    json.dump(R, open('results/t14_ledger_api.json', 'w'), indent=1, default=str)
    print('ALL OK' if R['ok'] else 'FAILED')
    sys.exit(0 if R['ok'] else 1)


if __name__ == '__main__':
    main()
