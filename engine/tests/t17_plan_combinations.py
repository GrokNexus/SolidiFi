"""Decision 74: valid combinations for plan input, derived from the links (the open item of the schema v6 review).
A cost centre is planned in its entity, a position in its cost centres, an asset in its operator, a store's cost
centre in its store's channel: the rules come from the link types the application already declares, as at the
plan's period, never from a list of cells. Exceptions are dated links approved in a change set. Every writer of
plan, forecast and what-if claims passes the check; the ledger API names the line; an agent's proposed input is
refused when it is proposed; a journal of actuals is only flagged. Default model and the four companies.
Every expected outcome is written here, not read back from what is tested.

Run: PGDATABASE=lm python3 tests/t17_plan_combinations.py          (default model and four companies)
     PGDATABASE=lm python3 tests/t17_plan_combinations.py scale    (50k cost centres, 100k positions, 1.2M plan claims)"""
import sys, os, json, uuid, time, hashlib
from datetime import date
sys.path.insert(0, __import__('os').environ.get('UL_ROOT', '.'))
from tests.common import *
from tests.t01_dayone import OUT
from tests.t03_scenarios import mid as _mid, build_company, refused as s_refused
from tests.t14_ledger_api import su, login, refused
from tests.companies import COMPANIES

RESULTS = 'results'
H = lambda t: hashlib.sha256(t.encode()).hexdigest()


def ok(d):
    """Every bool is True and every refusal was refused for the expected reason, at any depth."""
    if isinstance(d, dict):
        if 'refused' in d and isinstance(d['refused'], bool):
            return d['refused']
        return all(ok(v) for k, v in d.items() if not str(k).startswith('_') and k not in ('got', 'message', 'rules', 'exception_types'))
    if isinstance(d, str):
        return not d.startswith('refused: ')            # an acceptance that was refused carries its message
    return d is not False


def accepted(c, sql, args=()):
    try:
        c.execute(sql, args)
        c.commit()
        return True
    except Exception as x:
        c.rollback()
        return 'refused: ' + str(x).split('\n')[0]


def ev(**k):
    return json.dumps(dict(dict(model_version='model-a', prompt_sha256=H('prompt'), context_sha256=H('context')), **k))


def rules(s):
    return {r[0]: [r[1], r[2], r[3]] for r in s.q("select rule, from_col, to_col, middle_cols from ul.input_rules(1)")}


class Svc:
    """The platform service writing claims directly (the loader, the engine, a bulk load): the trigger is its check."""

    def __init__(self, s, e, actor):
        self.s, self.e, self.actor = s, e, actor
        self.cls = dict(s.q("select scenario_id, scenario_class from ul.scenario where tenant_id = ul.t()"))
        self.fy = dict(s.q("select period_id, fiscal_year from ul.period where tenant_id = ul.t()"))
        # the first model of each kind, as ul.api_line picks it: since decision 75 the plan kind has the component models too
        self.model = {}
        for k, v in s.q("select kind, model_id from ul.model where tenant_id = ul.t() order by model_id"):
            self.model.setdefault(k, v)
        self.slot = dict(s.q("select code, 'd' || slot from ul.dim where tenant_id = ul.t() and slot is not null"))
        self.mid = {}

    def m(self, dim, code):
        if (dim, code) not in self.mid:
            self.mid[dim, code] = self.s.one("select m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id "
                                             "where m.tenant_id = ul.t() and d.code = %s and m.code = %s", (dim, code))
        return self.mid[dim, code]

    def row(self, scen, per, ent, acc, dims, amt=100_00):
        sc = self.e.scenario[scen]
        pid = self.e.pid[per]
        cls = self.cls[sc]
        d = {f'd{i}': None for i in range(1, 11)}
        for k, v in dims.items():
            d[self.slot[k]] = self.m(k, v)
        return (cls, self.fy[pid], self.model['close' if cls == 'actual' else 'plan'], sc, pid, self.m('Entity', ent), self.m('Account', acc),
                self.e.flow['F_MVT'], self.e.origin['O_LEDGER'], *[d[f'd{i}'] for i in range(1, 11)], self.e.rep_unit, amt,
                'fact' if cls == 'actual' else 'input')

    def insert(self, rows):
        """One statement, as a load writes it. Returns True, or the refusal."""
        try:
            tx = self.s.begin(self.actor, 'load', str(uuid.uuid4()))
            self.s._ensure()
            self.s.cur.executemany("""insert into ul.claim (tenant_id, scenario_class, fiscal_year, tx, application_id, model_id, scenario_id,
                period_id, entity_id, account_id, flow_id, origin_id, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10, unit_id, amount, kind)
                select ul.t(), r.c, r.fy, %s, 1, r.mo, r.sc, r.p, r.e, r.a, r.f, r.o, r.d1, r.d2, r.d3, r.d4, r.d5, r.d6, r.d7, r.d8, r.d9, r.d10, r.u, r.amt, r.k
                from jsonb_to_recordset(%s) r(c text, fy smallint, mo int, sc int, p int, e int, a int, f int, o int, d1 int, d2 int, d3 int, d4 int,
                     d5 int, d6 int, d7 int, d8 int, d9 int, d10 int, u int, amt bigint, k text)""",
                [(tx, json.dumps([dict(zip(('c', 'fy', 'mo', 'sc', 'p', 'e', 'a', 'f', 'o', 'd1', 'd2', 'd3', 'd4', 'd5', 'd6', 'd7', 'd8', 'd9', 'd10',
                                             'u', 'amt', 'k'), r)) for r in rows]))])
            self.s.commit()
            return True
        except Exception as x:
            self.s.rollback()
            return 'refused: ' + str(x).split('\n')[0]


# ================================================================================================ default model
def default_model():
    R = {}
    s, e, g, same, L = build('combos', OUT)
    R['core_unchanged'] = same
    R['no_conflicting_rules'] = not s.q("select * from ul.input_rule_conflicts(1, %s)", (date(2026, 7, 1),))
    # what the derivation finds in the default: two rules and the path through the cost centre, nothing to maintain
    R['rules'] = rules(s)
    R['rules_expected'] = R['rules'] == {'cc_entity': ['d1', 'entity_id', []], 'position_cc': ['d4', 'd1', []],
                                         'position_cc > cc_entity': ['d4', 'entity_id', ['d1']]}
    R['exception_types'] = sorted(r[0] for r in s.q("select code from ul.link_type where tenant_id = ul.t() and input_check = 'allow'"))
    R['exception_types_expected'] = R['exception_types'] == ['cc_entity_exception', 'position_cc_exception']
    P = {n: s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (n,)) for n in ('Admin', 'Approver', 'Planner')}
    s.q("insert into ul.principal (tenant_id, principal_id, kind, display_name) values (ul.t(), gen_random_uuid(), 'agent', 'Assistant')"); s.commit()
    P['Assistant'] = s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = 'Assistant'")
    s.q("update ul.principal set clearance = 'personal' where tenant_id = ul.t() and display_name = 'Planner'"); s.commit()
    L2 = Loader(s, actor=P['Admin']); L2.app = 1
    L2.apply({'links': [{'type': 'entity_controller', 'from': 'TOTAL', 'to': 'Planner'},
                        {'type': 'entity_controller', 'from': 'TOTAL', 'to': 'Approver'},
                        {'type': 'entity_controller', 'from': 'TOTAL', 'to': 'Assistant',
                         'props': {'access': 'read', 'capabilities': ['explain', 'propose_input', 'propose_journal']}}],
              'members': {'CostCentre': [{'code': 'CC_LATE', 'state': 'proposed'}]},
              # decisions 180 and 194: salaries are planned at a cost-centre group and rent at a segment, so they say so
              'measure_qualifiers': [{'measure': 'Salaries', 'dim': 'CostCentre', 'input_level': 3},
                                     {'measure': 'Rent', 'dim': 'Entity', 'input_level': 3}]}, 'combinations'); s.commit()
    s.q("select ul.derive_security(1, %s)", (e.pend[e.pid['FY2026 P06']],)); s.commit()
    a = su()
    C = {}
    for who_ in ('Planner', 'Approver', 'Assistant'):
        n = f'co_{who_.lower()}_{str(s.tenant)[:6]}'
        a.execute(f'drop role if exists {n}'); a.execute(f'create role {n} login in role ledger_login')
        a.execute("insert into ul.login_binding (login_name, tenant_id, principal_id, may_approve) values (%s, %s, %s, %s)", (n, s.tenant, P[who_], who_ == 'Approver'))
        C[who_] = login(n)
    pl, ap, ag = C['Planner'], C['Approver'], C['Assistant']

    def line(ent, cc=None, pos=None, per='FY2026 P07', amt=1000_00, acc='Salaries', scen='Plan'):
        dims = {}
        if cc: dims['CostCentre'] = cc
        if pos: dims['Position'] = pos
        return dict(scenario=scen, period=per, entity=ent, account=acc, dims=dims, amount=amt)
    SUB = "select ledger.submit(%s, %s, %s, %s)"
    sub = lambda c, op, lines, evid=None: accepted(c, SUB, (str(uuid.uuid4()), op, json.dumps(lines), evid))
    no = lambda c, op, lines, needle, evid=None: refused(c, SUB, (str(uuid.uuid4()), op, json.dumps(lines), evid), needle)
    n_plan = lambda: s.one("select count(*) from ul.claim where tenant_id = ul.t() and scenario_class <> 'actual'")
    # the org (tests/org.py): CC_OpsUS_00..03 book to OpsUS under CCG_OpsUS; positions 1-3 sit on CC_OpsUS_00, 4-6 on CC_OpsUS_01;
    # entity tree TOTAL > S_Americas > OpsUS, TOTAL > S_Europe > OpsEU and OpsUK

    v = R['api'] = {}
    v['valid_line_booked'] = sub(pl, 'input', [line('OpsUS', 'CC_OpsUS_00')])
    before = n_plan()
    v['wrong_entity_refused_by_line'] = no(pl, 'input', [line('OpsUS', 'CC_OpsUS_00'), line('OpsEU', 'CC_OpsUS_00')],
                                           'line 2: CostCentre CC_OpsUS_00 with Entity OpsEU in FY2026 P07 is not a combination the links allow (cc_entity: CC_OpsUS_00 goes to OpsUS)')
    v['refusal_names_the_exception_type'] = 'cc_entity_exception link with an end date, approved in a change set' in v['wrong_entity_refused_by_line'].get('message', '')
    v['nothing_booked_on_refusal'] = n_plan() == before
    v['position_on_other_cc_refused'] = no(pl, 'input', [line('OpsUS', 'CC_OpsUS_01', 'POS_000001')], 'position_cc: POS_000001 goes to CC_OpsUS_00')
    v['position_on_its_cc_booked'] = sub(pl, 'input', [line('OpsUS', 'CC_OpsUS_00', 'POS_000001')])
    # cost centre left blank: the path position > cost centre > entity decides
    v['position_in_other_entity_refused'] = no(pl, 'input', [line('OpsEU', None, 'POS_000004')], 'position_cc > cc_entity: POS_000004 goes to OpsUS')
    v['position_in_its_entity_booked'] = sub(pl, 'input', [line('OpsUS', None, 'POS_000004')])
    # plan grain: a cost centre group plans where its cost centres book
    v['cc_group_in_its_entity_booked'] = sub(pl, 'input', [line('OpsUS', 'CCG_OpsUS')])
    v['cc_group_elsewhere_refused'] = no(pl, 'input', [line('OpsUK', 'CCG_OpsUS')], 'CCG_OpsUS goes to OpsUS')
    v['forecast_checked_too'] = no(pl, 'input', [line('OpsEU', 'CC_OpsUS_03', scen='Forecast')], 'cc_entity: CC_OpsUS_03 goes to OpsUS')
    v['actual_input_still_refused_first'] = no(pl, 'input', [line('OpsEU', 'CC_OpsUS_03', scen='Actual')], 'never as an input')
    # allocate goes through the same write path
    v['allocate_onto_a_wrong_pair_refused'] = refused(pl, "select ledger.allocate(%s, 100001, %s, %s)",
                                                      (str(uuid.uuid4()), json.dumps([dict(scenario='Plan', period='FY2026 P08', entity='OpsUS', account='Rent', dims={'CostCentre': c})
                                                                                      for c in ('CC_OpsUS_00', 'CC_OpsUS_01', 'CC_OpsEU_00')]), [1, 1, 1]),
                                                      'line 3: CostCentre CC_OpsEU_00 with Entity OpsUS')

    # a member with no link of a required type cannot be planned until it has one (it can still be proposed)
    v = R['required_link'] = {}
    v['no_entity_link_refused'] = no(pl, 'input', [line('OpsUS', 'CC_LATE')], 'CostCentre CC_LATE has no cc_entity link in FY2026 P07')
    L2.apply({'links': [{'type': 'cc_entity', 'from': 'CC_LATE', 'to': 'OpsUS'}]}, 'cc_late'); s.commit()
    v['booked_once_linked'] = sub(pl, 'input', [line('OpsUS', 'CC_LATE')])

    # entities above or below the allowed member (service writer: a segment node has no currency for the API's unit rule)
    svc = Svc(s, e, P['Admin'])
    v = R['tree_ends'] = {}
    v['segment_above_its_entity_booked'] = svc.insert([svc.row('Plan', 'FY2026 P07', 'S_Americas', 'Rent', {'CostCentre': 'CC_OpsUS_00'})])
    v['other_segment_refused'] = {'refused': 'cc_entity: CC_OpsUS_00 goes to OpsUS' in str(svc.insert([svc.row('Plan', 'FY2026 P07', 'S_Europe', 'Rent', {'CostCentre': 'CC_OpsUS_00'})]))}

    # a dated move: the links as at the plan's period decide; a move inside a month allows both entities that month
    v = R['dated_move'] = {}
    cc2, opseu, opsus = _mid(e, 'CostCentre', 'CC_OpsUS_02'), _mid(e, 'Entity', 'OpsEU'), _mid(e, 'Entity', 'OpsUS')
    cs = s.one("select ul.cs_open(1, 'reorg', 'CC_OpsUS_02 to OpsEU from 15 September', %s, %s)", (date(2026, 9, 15), P['Admin']))
    s.q("select ul.cs_move(%s, 'cc_entity', %s, %s)", (cs, cc2, opseu)); s.q("select ul.cs_submit(%s)", (cs,))
    s.q("select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs, P['Approver'], cs)); s.q("select ul.cs_apply(%s, %s)", (cs, P['Admin'])); s.commit()
    v['august_old_entity_booked'] = sub(pl, 'input', [line('OpsUS', 'CC_OpsUS_02', per='FY2026 P08')])
    v['august_new_entity_refused'] = no(pl, 'input', [line('OpsEU', 'CC_OpsUS_02', per='FY2026 P08')], 'goes to OpsUS')
    v['september_both_booked'] = sub(pl, 'input', [line('OpsUS', 'CC_OpsUS_02', per='FY2026 P09'), line('OpsEU', 'CC_OpsUS_02', per='FY2026 P09')])
    v['october_new_entity_booked'] = sub(pl, 'input', [line('OpsEU', 'CC_OpsUS_02', per='FY2026 P10')])
    v['october_old_entity_refused'] = no(pl, 'input', [line('OpsUS', 'CC_OpsUS_02', per='FY2026 P10')], 'goes to OpsEU')

    # exceptions: a dated link, only through an approved change set, with a reason, never open-ended
    v = R['exception'] = {}
    s.q("select ul.go_live(%s)", (P['Admin'],)); s.commit()
    # once live, a pack's exception link is not written: the loader refuses it and points to the change-set route (decision 201)
    staged = _try_loader(L2, s, {'links': [{'type': 'cc_entity_exception', 'from': 'CC_OpsUS_00', 'to': 'OpsEU',
                                            'props': {'reason': 'shared team'}, 'from_date': '2026-07-01', 'to_date': '2026-10-01'}]})
    v['direct_link_refused_once_live'] = {'refused': 'ul.cs_add' in staged and no(pl, 'input', [line('OpsEU', 'CC_OpsUS_00', per='FY2026 P08')], 'goes to OpsUS'),
                                          'message': staged}
    cc0, opsuk = _mid(e, 'CostCentre', 'CC_OpsUS_00'), _mid(e, 'Entity', 'OpsUK')
    cs = s.one("select ul.cs_open(1, 'plan_exception', 'CC_OpsUS_00 also plans in OpsEU, Q3', %s, %s)", (date(2026, 7, 1), P['Admin'])); s.commit()
    add = "select ul.cs_add(%s, 'cc_entity_exception', %s, %s, 1, %s, null, null, %s, %s)"
    v['open_ended_refused'] = s_refused(s, add, (cs, cc0, opseu, json.dumps({'reason': 'shared team'}), date(2026, 7, 1), None), 'need an end date')
    v['no_reason_refused'] = s_refused(s, add, (cs, cc0, opseu, json.dumps({}), date(2026, 7, 1), date(2026, 10, 1)), 'need property reason')
    s.q(add, (cs, cc0, opseu, json.dumps({'reason': 'shared team for the EU launch'}), date(2026, 7, 1), date(2026, 10, 1))); s.q("select ul.cs_submit(%s)", (cs,)); s.commit()
    v['author_cannot_approve'] = s_refused(s, "select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs, P['Admin'], cs), 'cannot approve')
    v['agent_cannot_approve'] = s_refused(s, "select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs, P['Assistant'], cs), 'agent')
    v['not_effective_before_approval'] = no(pl, 'input', [line('OpsEU', 'CC_OpsUS_00', per='FY2026 P08')], 'goes to OpsUS')
    s.q("select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs, P['Approver'], cs)); s.q("select ul.cs_apply(%s, %s)", (cs, P['Admin'])); s.commit()
    v['inside_its_dates_booked'] = sub(pl, 'input', [line('OpsEU', 'CC_OpsUS_00', per='FY2026 P08')])
    v['after_its_end_refused'] = no(pl, 'input', [line('OpsEU', 'CC_OpsUS_00', per='FY2026 P11')], 'goes to OpsUS')
    v['other_entity_still_refused'] = no(pl, 'input', [line('OpsUK', 'CC_OpsUS_00', per='FY2026 P08')], 'goes to OpsUS, OpsEU')
    v['exception_type_stays_one'] = s_refused(s, "update ul.link_type set input_check = 'auto' where tenant_id = ul.t() and code = 'cc_entity_exception'", (), 'cannot become or stop')
    v['exception_type_stays_change_set'] = s_refused(s, "update ul.link_type set change_control = 'free' where tenant_id = ul.t() and code = 'cc_entity_exception'", (), 'cannot be loosened')
    v['hierarchy_cannot_constrain'] = s_refused(s, "update ul.link_type set input_check = 'on' where tenant_id = ul.t() and code = 'entity_rollup'", (), 'says nothing about where')

    # decisions 201 and 203 (C4): a catalogue change set through the ledger API on a live tenant. An agent without
    # propose_structure cannot draft; nobody but a login allowed to approve, and never an agent, approves; the approver
    # signs the preview's fingerprint and applies through the write guard
    v = R['catalogue_api'] = {}
    v['agent_without_capability_refused'] = refused(ag, "select ledger.cs_open('catalogue', 'x')", (), 'propose_structure')
    cs = pl.execute("select ledger.cs_open('catalogue', 'Salaries meaning')").fetchone()[0]
    pl.execute("select ledger.cs_stage(%s, 'meaning', 'set', %s, %s)", (cs, json.dumps({'dim': 'Account', 'code': 'Salaries'}),
               json.dumps({'description': 'Pay for the people on the payroll before benefits', 'synonyms': ['wages', 'payroll'],
                           'owner': 'Controller', 'example': 'Monthly salaries for the operations team'})))
    pl.execute("select ledger.cs_submit(%s)", (cs,)); pl.commit()
    v['agent_cannot_approve'] = refused(ag, "select ledger.cs_approve(%s, %s)", (cs, '0' * 64), 'AI agent cannot approve')
    fp = ap.execute("select ledger.cs_preview(%s)->>'fingerprint'", (cs,)).fetchone()[0]; ap.rollback()
    v['author_without_approval_right_refused'] = refused(pl, "select ledger.cs_approve(%s, %s)", (cs, fp), 'allowed to approve')
    ap.execute("select ledger.cs_approve(%s, %s)", (cs, fp)); ap.execute("select ledger.cs_apply(%s)", (cs,)); ap.commit()
    st = ap.execute("select ledger.cs_preview(%s)->>'status'", (cs,)).fetchone()[0]; ap.rollback()
    v['applied_on_live_tenant'] = st == 'applied'
    v['direct_write_still_refused'] = refused(pl, "insert into ul.meaning (tenant_id) values (ul.t())", (), 'permission denied')
    # decision 63 widened: the API role writes the catalogue, but once live only inside an approved change set
    a.execute("select set_config('ul.tenant', %s, false)", (s.tenant,)); a.execute("set role ledger_owner")
    try:
        a.execute("insert into ul.member (tenant_id, member_id, dim_id, code, created_tx) select tenant_id, -5, (select min(dim_id) from ul.dim), 'X_DIRECT', 1 from ul.tenant")
        v['api_role_direct_write_guarded'] = dict(refused=False)
    except Exception as x:
        v['api_role_direct_write_guarded'] = dict(refused='approved change set' in str(x), message=str(x).split('\n')[0])
    a.execute("reset role")

    # a pack narrows a rule (input_check off) and can put it back
    v = R['narrow'] = {}
    s.q("update ul.link_type set input_check = 'off' where tenant_id = ul.t() and code = 'position_cc'"); s.commit()
    v['rules_without_position_cc'] = sorted(rules(s)) == ['cc_entity']
    v['position_anywhere_booked'] = sub(pl, 'input', [line('OpsUS', 'CC_OpsUS_01', 'POS_000001', per='FY2026 P12')])
    s.q("update ul.link_type set input_check = 'auto' where tenant_id = ul.t() and code = 'position_cc'"); s.commit()
    v['back_on_refused_again'] = no(pl, 'input', [line('OpsUS', 'CC_OpsUS_01', 'POS_000001', per='FY2026 P12')], 'position_cc: POS_000001 goes to CC_OpsUS_00')

    # actuals record what happened: never refused, a journal proposal is flagged and needs an override to approve
    v = R['actuals'] = {}
    J = [dict(scenario='Actual', period='FY2026 P06', entity='OpsEU', account='Travel_Expense', dims={'CostCentre': 'CC_OpsUS_01'}, amount=500_00),
         dict(scenario='Actual', period='FY2026 P06', entity='OpsEU', account='Rent', dims={'CostCentre': 'CC_OpsUS_01'}, amount=-500_00)]
    rq = str(uuid.uuid4())
    v['journal_proposed'] = accepted(pl, SUB, (rq, 'propose', json.dumps(J), None))
    chk = s.one("select checks from ul.proposal_evidence where tenant_id = ul.t() and proposal_request = %s", (rq,))
    v['flagged_on_both_lines'] = [(m['line'], m['member'], m['line_entity'], m['declared']) for m in chk['mapping']] == \
        [(1, 'CC_OpsUS_01', 'OpsEU', ['OpsUS']), (2, 'CC_OpsUS_01', 'OpsEU', ['OpsUS'])] and chk['passed'] is False
    v['approve_without_override_refused'] = refused(ap, SUB, (str(uuid.uuid4()), 'approve', json.dumps([rq]), None), 'the checks fail now')
    v['approved_with_override'] = accepted(ap, SUB, (str(uuid.uuid4()), 'approve', json.dumps([rq]), json.dumps({'reason_code': 'checks_overridden'})))
    v['service_load_of_actuals_not_refused'] = svc.insert([svc.row('Actual', 'FY2026 P06', 'OpsEU', 'Rent', {'CostCentre': 'CC_OpsUS_01'}, 7_00)])

    # an agent: refused when it proposes; a valid proposal the links later disallow cannot be approved, only rejected
    v = R['agent'] = {}
    v['invalid_proposal_refused_when_proposed'] = no(ag, 'propose_input', [line('OpsEU', 'CC_OpsUS_01', per='FY2026 P11')],
                                                     'line 1: CostCentre CC_OpsUS_01 with Entity OpsEU in FY2026 P11', ev())
    rq = str(uuid.uuid4())
    v['valid_proposal_stored'] = accepted(ag, SUB, (rq, 'propose_input', json.dumps([line('OpsUS', 'CC_OpsUS_03', per='FY2026 P11')]), ev()))
    cs = s.one("select ul.cs_open(1, 'reorg', 'CC_OpsUS_03 to OpsUK from October', %s, %s)", (date(2026, 10, 1), P['Admin']))
    s.q("select ul.cs_move(%s, 'cc_entity', %s, %s)", (cs, _mid(e, 'CostCentre', 'CC_OpsUS_03'), opsuk)); s.q("select ul.cs_submit(%s)", (cs,))
    s.q("select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs, P['Approver'], cs)); s.q("select ul.cs_apply(%s, %s)", (cs, P['Admin'])); s.commit()
    r = ap.execute("select ledger.review(%s)", (rq,)).fetchone()[0]; ap.rollback()
    v['review_shows_passed_then_failing_now'] = r['checks_when_proposed']['passed'] is True and r['checks_now']['passed'] is False and \
        [(m['member'], m['line_entity'], m['declared']) for m in r['checks_now']['mapping']] == [('CC_OpsUS_03', 'OpsUS', ['OpsUK'])]
    v['approval_refused_now'] = refused(ap, SUB, (str(uuid.uuid4()), 'approve', json.dumps([rq]), json.dumps({'reason_code': 'checks_overridden'})), 'no longer allow')
    v['rejected_instead'] = accepted(ap, SUB, (str(uuid.uuid4()), 'reject', json.dumps([rq]), json.dumps({'reason_code': 'wrong_entity', 'note': 'CC_OpsUS_03 moved to OpsUK'})))

    # the read side: what the links allow with the rest of the cell
    v = R['valid_members'] = {}
    vm = lambda c, per, cell, dim: [r[0] for r in c.execute("select member from ledger.valid_members(%s, %s, %s)", (per, json.dumps(cell), dim)).fetchall()]
    got = vm(pl, 'FY2026 P08', {'CostCentre': 'CC_OpsUS_00'}, 'Entity'); pl.rollback()
    v['cc_in_q3_with_its_exception'] = dict(ok=got == ['OpsEU', 'OpsUS', 'S_Americas', 'S_Europe', 'TOTAL'], got=got)
    got = vm(pl, 'FY2026 P11', {'CostCentre': 'CC_OpsUS_00'}, 'Entity'); pl.rollback()
    v['cc_after_its_exception'] = dict(ok=got == ['OpsUS', 'S_Americas', 'TOTAL'], got=got)
    got = vm(pl, 'FY2026 P07', {'Position': 'POS_000001'}, 'CostCentre'); pl.rollback()
    v['position_cost_centres'] = dict(ok=got == ['ALL_CC', 'CCG_OpsUS', 'CC_OpsUS_00'], got=got)
    got = vm(pl, 'FY2026 P07', {'Entity': 'OpsUK'}, 'CostCentre'); pl.rollback()
    v['entity_cost_centres'] = dict(ok=got == ['ALL_CC', 'CCG_OpsUK', 'CC_OpsUK_00', 'CC_OpsUK_01', 'CC_OpsUK_02', 'CC_OpsUK_03'], got=got)
    v['each_offered_member_is_accepted'] = all(sub(pl, 'input', [line('OpsUK', c, per='FY2026 P07', amt=1)])
                                               for c in ['CCG_OpsUK', 'CC_OpsUK_00', 'CC_OpsUK_03'])
    v['uncleared_dimension_refused'] = refused(ap, "select * from ledger.valid_members(%s, %s, %s)", ('FY2026 P07', json.dumps({'CostCentre': 'CC_OpsUS_00'}), 'Position'), 'not cleared')

    # every writer: the trigger checks a whole statement and names the first bad line
    v = R['service'] = {}
    good = [svc.row('Plan', 'FY2026 P12', 'OpsUS', 'Salaries', {'CostCentre': f'CC_OpsUS_0{i % 2}', 'Position': f'POS_00000{1 + 3 * (i % 2)}'}, 10_00 + i) for i in range(1000)]
    v['thousand_good_rows_booked'] = svc.insert(good)
    before = n_plan()
    bad = good[:997] + [svc.row('Plan', 'FY2026 P12', 'OpsEU', 'Salaries', {'CostCentre': 'CC_OpsUS_01'}) for _ in range(3)]
    msg = svc.insert(bad)
    v['three_bad_rows_refuse_the_statement'] = {'refused': 'CostCentre CC_OpsUS_01 with Entity OpsEU in FY2026 P12' in str(msg) and '(and 2 more)' in str(msg), 'message': msg}
    v['nothing_booked'] = n_plan() == before
    v['what_if_checked'] = {'refused': 'goes to OpsUS' in str(svc.insert([svc.row('Plan', 'FY2026 P12', 'OpsUK', 'Rent', {'CostCentre': 'CC_OpsUS_01'})]))}
    # the audit chain still holds
    v['audit_ok'] = s.one("select ul.audit_ok()") is True
    R['ok'] = ok(R)
    return R


def _try_loader(L2, s, pack):
    try:
        L2.apply(pack, 'direct exception'); s.commit()
        return 'accepted'
    except Exception as x:
        s.rollback()
        return str(x).split('\n')[0]


# ================================================================================================ four companies
EXPECTED = {
    'oil_gas': {'afe_asset': ['d6', 'd5', []], 'afe_asset > asset_operator': ['d6', 'entity_id', ['d5']], 'asset_operator': ['d5', 'entity_id', []]},
    'meta_like': {},
    'apple_like': {'cc_location': ['d1', 'd6', []], 'position_cc > cc_location': ['d4', 'd6', ['d1']], 'position_location': ['d4', 'd6', []],
                   'position_cc > store_cc > store_channel': ['d4', 'd5', ['d1']], 'position_cc > store_cc > store_location': ['d4', 'd6', ['d1']],
                   'store_cc > store_channel': ['d1', 'd5', []], 'store_cc > store_location': ['d1', 'd6', []]},
    'anthropic_like': {'model_product': ['d5', 'd2', []], 'project_model': ['d3', 'd5', []], 'project_model > model_product': ['d3', 'd2', ['d5']],
                       'researcher_run': ['d4', 'd3', []], 'researcher_run > project_model': ['d4', 'd5', ['d3']],
                       'researcher_run > project_model > model_product': ['d4', 'd2', ['d3', 'd5']]},
}
DEFAULT_RULES = {'cc_entity': ['d1', 'entity_id', []], 'position_cc': ['d4', 'd1', []], 'position_cc > cc_entity': ['d4', 'entity_id', ['d1']]}


def linked(s, typ, frm=None, to=None):
    """(from code, to code) of one live link of a type, optionally from or to a given member code"""
    return s.q("""select f.code, t.code from ul.link l join ul.member f on f.tenant_id = l.tenant_id and f.member_id = l.from_member_id
                  join ul.member t on t.tenant_id = l.tenant_id and t.member_id = l.to_member_id
                  where l.tenant_id = ul.t() and l.link_type_id = ul.lt(1, %s) and l.change_set_id is null and l.tx_to is null
                    and (%s::text is null or f.code = %s) and (%s::text is null or t.code = %s) order by l.link_id limit 1""", (typ, frm, frm, to, to))[0]


def other(s, dim, not_code):
    """another leaf member of a dimension (nothing under it in any tree)"""
    return s.one("select m.code from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id where m.tenant_id = ul.t() and d.code = %s "
                 "and m.code <> %s and not exists (select 1 from ul.link l where l.tenant_id = m.tenant_id and l.to_member_id = m.member_id and l.change_set_id is null "
                 "and l.link_type_id in (select link_type_id from ul.link_type where tenant_id = ul.t() and semantic = 'hierarchy')) "
                 "order by m.member_id limit 1", (dim, not_code))


def company(name):
    s, e, g, same, L = build_company(name)
    R = dict(core_unchanged=same)
    got = rules(s)
    R['rules'] = got
    R['rules_expected'] = got == dict(DEFAULT_RULES, **EXPECTED[name])
    R['company_data_all_valid'] = True       # build_company loaded the company's plan and forecast data through the trigger
    admin = s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = 'Admin'")
    svc = Svc(s, e, admin)
    ent0 = linked(s, 'cc_entity')
    cases = {}
    P = 'FY2026 P07'
    if name == 'oil_gas':
        asset, op = linked(s, 'asset_operator')
        cases['asset_in_its_operator'] = svc.insert([svc.row('Plan', P, op, 'Lease_Operating_Expense', {'Asset': asset})])
        wrong = s.one("select code from ul.member m where tenant_id = ul.t() and code <> %s and member_id in (select to_member_id from ul.link where tenant_id = ul.t() "
                      "and link_type_id = ul.lt(1, 'asset_operator')) order by member_id limit 1", (op,))
        cases['asset_in_another_operator_refused'] = {'refused': f'asset_operator: {asset} goes to {op}' in str(svc.insert([svc.row('Plan', P, wrong, 'Lease_Operating_Expense', {'Asset': asset})]))}
        afe, well = linked(s, 'afe_asset')
        cases['afe_on_its_asset'] = svc.insert([svc.row('Plan', P, linked(s, 'asset_operator', well)[1], 'Oil_Gas_Properties', {'AFE': afe, 'Asset': well})])
        other_well = s.one("select code from ul.member where tenant_id = ul.t() and code like 'WELL_%%' and code <> %s order by member_id limit 1", (well,))
        cases['afe_on_another_asset_refused'] = {'refused': f'afe_asset: {afe} goes to {well}' in str(svc.insert([svc.row('Plan', P, linked(s, 'asset_operator', other_well)[1], 'Oil_Gas_Properties', {'AFE': afe, 'Asset': other_well})]))}
        bad_ent = s.one("select code from ul.member where tenant_id = ul.t() and member_id in (select to_member_id from ul.link where tenant_id = ul.t() "
                        "and link_type_id = ul.lt(1, 'asset_operator')) and code <> %s order by member_id limit 1", (linked(s, 'asset_operator', well)[1],))
        cases['afe_without_asset_in_wrong_entity_refused'] = {'refused': 'afe_asset > asset_operator' in str(svc.insert([svc.row('Plan', P, bad_ent, 'Oil_Gas_Properties', {'AFE': afe})]))}
    elif name == 'apple_like':
        store, cc = linked(s, 'store_cc')
        ch = linked(s, 'store_channel', store)[1]
        loc = linked(s, 'cc_location', cc)[1]
        ent = linked(s, 'cc_entity', cc)[1]
        cases['store_cc_in_its_channel'] = svc.insert([svc.row('Plan', P, ent, 'Rent', {'CostCentre': cc, 'Channel': ch})])
        # the fixture gives each store a location and its cost centre another one at random: where they differ, no location
        # satisfies both rules. The line is refused, and the conflict check lists those stores before anyone plans
        from tests.companies import APPLE_STORES
        cc_loc = {c: linked(s, 'cc_location', c)[1] for _, (_, c) in APPLE_STORES.items()}
        expect = sorted(c for st, (l, c) in APPLE_STORES.items() if cc_loc[c] != l)
        conf = s.q("select member, rules from ul.input_rule_conflicts(1, %s) where from_dim = 'CostCentre' and to_dim = 'Location' order by member", (date(2026, 7, 1),))
        cases['conflicting_store_locations_found'] = dict(ok=[c[0] for c in conf] == expect and all(c[1] == ['cc_location', 'store_cc > store_location'] for c in conf),
                                                         got=conf, expected=expect)
        if cc in expect:
            cases['store_cc_with_its_location_refused_as_conflict'] = {'refused': f'store_cc > store_location: {cc} goes to {linked(s, "store_location", store)[1]}' in
                                                                        str(svc.insert([svc.row('Plan', P, ent, 'Rent', {'CostCentre': cc, 'Channel': ch, 'Location': loc})]))}
        wrong_ch = 'DIRECT_ONLINE' if ch != 'DIRECT_ONLINE' else 'CARRIER'
        cases['store_cc_in_another_channel_refused'] = {'refused': f'store_cc > store_channel: {cc} goes to {ch}' in str(svc.insert([svc.row('Plan', P, ent, 'Rent', {'CostCentre': cc, 'Channel': wrong_ch, 'Location': loc})]))}
        office = s.one("select m.code from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id where m.tenant_id = ul.t() and d.code = 'CostCentre' "
                       "and m.code like 'CC_%%' and not exists (select 1 from ul.link l where l.tenant_id = m.tenant_id and l.to_member_id = m.member_id "
                       "and l.link_type_id = ul.lt(1, 'store_cc')) order by m.member_id limit 1")
        oent, oloc = linked(s, 'cc_entity', office)[1], linked(s, 'cc_location', office)[1]
        cases['office_cc_in_any_channel'] = svc.insert([svc.row('Plan', P, oent, 'Rent', {'CostCentre': office, 'Channel': wrong_ch, 'Location': oloc})])
        other_loc = s.one("select m.code from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id where m.tenant_id = ul.t() and d.code = 'Location' "
                          "and m.code <> %s and exists (select 1 from ul.link l where l.tenant_id = m.tenant_id and l.to_member_id = m.member_id and l.link_type_id = ul.lt(1, 'cc_location')) "
                          "order by m.member_id limit 1", (oloc,))
        cases['cc_at_another_location_refused'] = {'refused': f'cc_location: {office} goes to {oloc}' in str(svc.insert([svc.row('Plan', P, oent, 'Rent', {'CostCentre': office, 'Location': other_loc})]))}
    elif name == 'anthropic_like':
        model, prod = linked(s, 'model_product')
        cases['model_in_its_product'] = svc.insert([svc.row('Plan', P, ent0[1], 'Revenue', {'Model': model, 'Product': prod})])
        other_prod = s.one("select code from ul.member where tenant_id = ul.t() and code <> %s and member_id in (select to_member_id from ul.link where tenant_id = ul.t() "
                           "and link_type_id = ul.lt(1, 'model_product')) order by member_id limit 1", (prod,))
        cases['model_in_another_product_refused'] = {'refused': f'model_product: {model} goes to {prod}' in str(svc.insert([svc.row('Plan', P, ent0[1], 'Revenue', {'Model': model, 'Product': other_prod})]))}
        proj, pm = linked(s, 'project_model')
        other_model = s.one("select code from ul.member where tenant_id = ul.t() and code <> %s and member_id in (select from_member_id from ul.link where tenant_id = ul.t() "
                            "and link_type_id = ul.lt(1, 'model_product')) order by member_id limit 1", (pm,))
        cases['project_on_another_model_refused'] = {'refused': f'project_model: {proj} goes to {pm}' in str(svc.insert([svc.row('Plan', P, ent0[1], 'Revenue', {'Project': proj, 'Model': other_model})]))}
        # project_model is optional: a project with no model is not constrained by it
        L.apply({'members': {'Project': ['PRJ_NO_MODEL']}}, 'free project'); s.commit()
        cases['project_without_model_unconstrained'] = svc.insert([svc.row('Plan', P, ent0[1], 'Revenue', {'Project': 'PRJ_NO_MODEL', 'Model': model})])
    if name != 'apple_like':
        cases['no_conflicting_rules'] = dict(ok=not s.q("select * from ul.input_rule_conflicts(1, %s)", (date(2026, 7, 1),)))
    cc, ent = ent0
    cases['default_rule_holds'] = {'refused': f'cc_entity: {cc} goes to {ent}' in str(svc.insert([svc.row('Plan', P, other(s, 'Entity', ent), 'Rent', {'CostCentre': cc})]))}
    R['cases'] = cases
    R['ok'] = ok(R)
    return R


# ================================================================================================ scale
def scale():
    """50k cost centres, 100k positions (t05's master data), then a year of plan salaries by position: 1.2M claims in one
    statement through the trigger, timed against the same load with the trigger off. Then the API and the read side."""
    from tests import t05_scale as t5
    out = dict(entities=[(f'E{i:02d}', 'USD', 'E00' if i else None, 1, 'full', 'Corporate') for i in range(t5.N_ENT)],
               locations={'NA': ['NYC', 'SFO', 'CHI', 'TOR'], 'EMEA': ['LON', 'BER', 'PAR'], 'APAC': ['TOK', 'SIN', 'SYD']},
               ccs_per_entity=0, positions_per_cc=0)
    s, e, g, same, L = build('scale17', out, data=False, clearance='restricted')
    actor = s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = 'Admin'")
    t0 = time.time()
    cc0, pos0, per0, ent = t5.bulk(s, e, actor)
    s.q("analyze ul.link"); s.q("analyze ul.member"); s.commit()
    R = dict(core_unchanged=same, sizes=dict(cost_centres=t5.N_CC, positions=t5.N_POS, links=s.one("select count(*) from ul.link where tenant_id = ul.t()")),
             master_load_s=round(time.time() - t0, 1))
    e = Engine(s)
    sc = e.scenario['Plan']
    model = s.one("select model_id from ul.model where tenant_id = ul.t() and kind = 'plan' order by model_id limit 1")
    pids = [e.pid[f'FY2027 P{m:02d}'] for m in range(1, 13)]
    sal, rent = e.acc['Salaries'], e.acc['Rent']
    slot = e.slot
    pos_c, cc_c = 'd%d' % slot['Position'], 'd%d' % slot['CostCentre']
    N_ENT = t5.N_ENT

    def load(acc, bad_every=0):
        tx = s.begin(actor, 'load', str(uuid.uuid4()))
        # position i sits on cost centre i mod N_CC, which books to entity ent[1 + (i mod N_CC mod 200) / 10] (t05's layout)
        ent_expr = f"(%s::int[])[1 + (((i %% {t5.N_CC}) %% {N_ENT * 10}) / 10 + case when {bad_every} > 0 and i %% {max(bad_every, 1)} = 7 then 1 else 0 end) %% {N_ENT}]"
        t = time.time()
        try:
            s.q(f"""insert into ul.claim (tenant_id, scenario_class, fiscal_year, tx, application_id, model_id, scenario_id, period_id, entity_id, account_id,
                     flow_id, origin_id, {cc_c}, {pos_c}, unit_id, amount, kind)
                   select ul.t(), 'plan', 2027, %s, 1, %s, %s, p, {ent_expr}, %s, %s, %s, %s + (i %% %s), %s + i, %s, (5000 + (i * 37) %% 15000) * 100, 'input'
                   from generate_series(0, %s - 1) i, unnest(%s::int[]) p""",
                (tx, model, sc, ent, acc, e.flow['F_MVT'], e.origin['O_LEDGER'], cc0, t5.N_CC, pos0, e.rep_unit, t5.N_POS, pids))
            s.commit()
            return True, round(time.time() - t, 1)
        except Exception as x:
            s.rollback()
            return str(x).split('\n')[0], round(time.time() - t, 1)
    a = su()
    a.execute("alter table ul.claim disable trigger claim_input_combinations")
    r0 = load(rent)
    a.execute("alter table ul.claim enable trigger claim_input_combinations")
    r1 = load(sal)
    r2 = load(sal, bad_every=200)
    R['plan_load_1_2m'] = dict(rows=t5.N_POS * 12, without_check_s=r0[1], with_check_s=r1[1], booked=r1[0] is True,
                               added_s=round(r1[1] - r0[1], 1), added_pct=round(100 * (r1[1] - r0[1]) / r0[1]))
    R['plan_load_with_planted'] = dict(refused=isinstance(r2[0], str) and 'not a combination the links allow' in r2[0] and 'more)' in r2[0],
                                       message=r2[0][:300], seconds=r2[1])
    R['plan_claims'] = s.one("select count(*) from ul.claim where tenant_id = ul.t() and scenario_class = 'plan'")
    R['plan_claims_expected'] = R['plan_claims'] == 2 * t5.N_POS * 12
    # the API at this size: a planner's submission of 1,000 and 5,000 lines (cost centre and position)
    pr = s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = 'Planner'")
    L2 = Loader(s, actor=actor); L2.app = 1
    L2.apply({'links': [{'type': 'entity_controller', 'from': 'TOTAL', 'to': 'Planner'}]}, 'planner'); s.commit()
    s.q("update ul.principal set clearance = 'personal' where tenant_id = ul.t() and principal_id = %s", (pr,)); s.commit()
    s.q("select ul.derive_security(1, %s)", (e.pend[pids[0]],)); s.commit()
    n = f'sc17_{str(s.tenant)[:6]}'
    a.execute(f'drop role if exists {n}'); a.execute(f'create role {n} login in role ledger_login')
    a.execute("insert into ul.login_binding (login_name, tenant_id, principal_id, may_approve) values (%s, %s, %s, false)", (n, s.tenant, pr))
    pl = login(n)
    code = dict(s.q("select member_id, code from ul.member where tenant_id = ul.t() and (member_id between %s and %s or member_id = any (%s))",
                    (cc0, pos0 + t5.N_POS, ent)))

    def lines(k, bad=False):
        out = []
        for i in range(k):
            ccm = cc0 + (i * 9) % t5.N_CC
            em = ent[((i * 9) % t5.N_CC % (N_ENT * 10)) // 10]
            if bad and i == k - 1:
                em = ent[(ent.index(em) + 1) % N_ENT]
            out.append(dict(scenario='Plan', period='FY2027 P03', entity=code[em], account='Travel_Expense',
                            dims={'CostCentre': code[ccm], 'Position': code[pos0 + (i * 9) % t5.N_CC]}, amount=100 + i))
        return out
    for k in (1000, 5000):
        t = time.time()
        r = accepted(pl, "select ledger.submit(%s, 'input', %s)", (str(uuid.uuid4()), json.dumps(lines(k))))
        R[f'api_{k}_lines'] = dict(booked=r is True, seconds=round(time.time() - t, 2), note=None if r is True else r)
    t = time.time()
    r = refused(pl, "select ledger.submit(%s, 'input', %s)", (str(uuid.uuid4()), json.dumps(lines(5000, bad=True))), 'line 5000:')
    R['api_5000_lines_last_bad'] = dict(r, seconds=round(time.time() - t, 2))
    t = time.time()
    got = pl.execute("select count(*) from ledger.valid_members('FY2027 P03', %s, 'CostCentre')", (json.dumps({'Entity': code[ent[3]]}),)).fetchone()[0]; pl.rollback()
    # entity 3 books cost centres i with (i mod 200) / 10 = 3: 50,000 / 20 = 2,500, plus its 10 groups and ALL_CC
    R['valid_members_cost_centres_of_one_entity'] = dict(count=got, expected=t5.N_CC // N_ENT + 10 + 1, ok=got == t5.N_CC // N_ENT + 10 + 1,
                                                         seconds=round(time.time() - t, 2))
    R['ok'] = R['plan_load_1_2m']['booked'] and R['plan_load_with_planted']['refused'] and R['plan_claims_expected'] and \
        R['api_1000_lines']['booked'] and R['api_5000_lines']['booked'] and R['api_5000_lines_last_bad']['refused'] and \
        R['valid_members_cost_centres_of_one_entity']['ok']
    return R


def main():
    t0 = time.time()
    if len(sys.argv) > 1 and sys.argv[1] == 'scale':
        res = scale()
        open(f'{RESULTS}/t17_plan_combinations_scale.json', 'w').write(json.dumps(res, indent=1, default=str))
    else:
        res = dict(default=default_model())
        res['companies'] = {n: company(n) for n in COMPANIES}
        res['ok'] = res['default']['ok'] and all(c['ok'] for c in res['companies'].values())
        res['seconds'] = round(time.time() - t0, 1)
        open(f'{RESULTS}/t17_plan_combinations.json', 'w').write(json.dumps(res, indent=1, default=str))
    print(json.dumps(res, indent=1, default=str))
    print('ALL OK' if res['ok'] else 'FAILED')
    sys.exit(0 if res['ok'] else 1)


if __name__ == '__main__':
    main()
