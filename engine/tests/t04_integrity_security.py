"""Integrity (the schema refuses structures that cannot be right), member lifecycle (readiness from declarations),
and security (sensitivity hides grain, never money; access derived from responsibility links)."""
import sys, json
from datetime import date
sys.path.insert(0, __import__('os').environ.get('UL_ROOT', '.'))
from tests.common import *
from tests.t01_dayone import OUT, PLANTS
from tests.t03_scenarios import who, mid, refused


def try_apply(s, L, pack, expect, commit=True):
    try:
        L.apply(pack, 'test')
        if commit:
            s.commit()
        else:
            s.rollback()
        return dict(refused=False, expected=expect)
    except Exception as x:
        s.rollback()
        msg = str(x).split('\n')[0]
        return dict(refused=expect.lower() in msg.lower(), message=msg)


def integrity(s, e, L):
    r = {}
    r['cycle'] = try_apply(s, L, {'links': [{'type': 'entity_rollup', 'from': 'TOTAL', 'to': 'OpsUS'}]}, 'cycle')
    r['second_parent'] = try_apply(s, L, {'links': [{'type': 'entity_rollup', 'from': 'OpsUS', 'to': 'S_Europe'}]}, 'exclusion constraint')
    r['weights_not_one'] = try_apply(s, L, {'links': [{'type': 'cc_allocation', 'from': 'CC_OpsUS_01', 'to': 'CC_OpsUS_02', 'weight': 0.6},
                                                      {'type': 'cc_allocation', 'from': 'CC_OpsUS_01', 'to': 'CC_OpsUS_03', 'weight': 0.3}]}, 'sum to')
    r['weights_one_ok'] = try_apply(s, L, {'links': [{'type': 'cc_allocation', 'from': 'CC_OpsUS_01', 'to': 'CC_OpsUS_02', 'weight': 0.6},
                                                     {'type': 'cc_allocation', 'from': 'CC_OpsUS_01', 'to': 'CC_OpsUS_03', 'weight': 0.4}]}, '')
    r['weights_one_ok'] = dict(refused='message' in r['weights_one_ok'], note='a valid split is accepted (refused should be False)', **{k: v for k, v in r['weights_one_ok'].items() if k == 'message'})
    r['two_people_one_position'] = try_apply(s, L, {'links': [{'type': 'person_position', 'from': 'PER_000002', 'to': 'POS_000001'}]}, 'exclusion constraint')
    r['ownership_over_100'] = try_apply(s, L, {'links': [{'type': 'ownership', 'from': 'OpsUS', 'to': 'OpsEU', 'weight': 1.5, 'props': {'method': 'full', 'voting': 1}}]}, 'weight')
    r['bad_method'] = try_apply(s, L, {'links': [{'type': 'ownership', 'from': 'HoldCo', 'to': 'OpsUS', 'weight': 0.5, 'props': {'method': 'mostly', 'voting': 0.5}}]}, 'method')
    r['self_link'] = try_apply(s, L, {'links': [{'type': 'cc_allocation', 'from': 'CC_OpsUS_02', 'to': 'CC_OpsUS_02', 'weight': 1}]}, 'itself')
    r['wrong_dim'] = refused(s, "insert into ul.link (tenant_id, link_type_id, from_member_id, to_member_id, valid, tx_from) values (ul.t(), ul.lt(1, 'cc_entity'), %s, %s, '(,)', (select max(tx) from ul.commit_log where tenant_id = ul.t()))",
                             (mid(e, 'Product', 'P1'), node(e, 'OpsUS')), 'start in dim')
    r['unknown_semantic'] = try_apply(s, L, {'link_types': [{'code': 'vibes', 'semantic': 'affinity', 'from': 'CostCentre', 'to': 'CostCentre'}]}, 'platform semantics')
    r['ownership_wrong_dims'] = try_apply(s, L, {'link_types': [{'code': 'cc_owns', 'semantic': 'ownership', 'from': 'CostCentre', 'to': 'CostCentre'}]}, 'ownership')
    r['link_delete'] = refused(s, "delete from ul.link where tenant_id = ul.t() and link_id = (select min(link_id) from ul.link where tenant_id = ul.t())", None, 'never deleted')
    r['link_edit'] = refused(s, "update ul.link set weight = 0.5 where tenant_id = ul.t() and link_id = (select min(link_id) from ul.link where tenant_id = ul.t())", None, 'closed')
    r['semantic_registry_edit'] = refused(s, "update ul.link_semantic set code = code", None, 'is append-only')
    r['sensitivity_lowered'] = refused(s, "update ul.dim set sensitivity = 'none' where tenant_id = ul.t() and code = 'Position'", None, 'never lowered')
    r['slot_moved'] = refused(s, "update ul.dim set slot = 6 where tenant_id = ul.t() and code = 'CostCentre'", None, 'never moves')
    return r


def lifecycle(s, e, L):
    r = {}
    adm = who(s, 'Admin')
    L.apply({'members': {'CostCentre': [{'code': 'CC_OpsUS_NEW', 'state': 'proposed'}]}}, 'new cc'); s.commit()
    e = Engine(s)
    cc = mid(e, 'CostCentre', 'CC_OpsUS_NEW')
    p6 = e.pid['FY2026 P06']
    g = Gen(s, e)
    def book(scen):
        try:
            g.post('OpsUS', 'Rent', 10_00, p6, dims={'CostCentre': 'CC_OpsUS_NEW'}, scen=scen); g.post('OpsUS', 'Payables', -10_00, p6, scen=scen)
            g.flush(); s.commit(); return 'booked'
        except Exception as x:
            s.rollback(); g.rows = []; return 'refused: ' + str(x).split('\n')[0]
    r['actual_to_proposed'] = book('Actual')
    r['plan_to_proposed'] = book('Plan')
    r['ready_without_links'] = refused(s, "select ul.set_state(%s, 'ready', %s, %s)", (cc, date(2026, 6, 1), adm), 'not ready')
    cs = s.one("select ul.cs_open(1, 'structure', 'Open CC_OpsUS_NEW', %s, %s)", (date(2026, 6, 1), adm))
    for t, to in (('cc_entity', node(e, 'OpsUS')), ('cc_function', mid(e, 'Function', 'Operations')), ('cc_location', mid(e, 'Location', 'NYC')),
                  ('cc_rollup', mid(e, 'CostCentre', 'CCG_OpsUS')), ('cc_profit_centre', mid(e, 'ProfitCentre', 'PC_Americas'))):
        s.q("select ul.cs_add(%s, %s, %s, %s)", (cs, t, cc, to))
    s.commit()
    r['missing_with_change_set'] = [list(x) for x in s.q("select * from ul.missing_links(%s, %s, %s)", (cc, date(2026, 6, 1), cs))]
    s.q("select ul.cs_submit(%s)", (cs,)); s.q("select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs, who(s, 'Approver'), cs))
    s.q("select ul.cs_apply(%s, %s)", (cs, adm)); s.commit()
    s.q("select ul.set_state(%s, 'ready', %s, %s)", (cc, date(2026, 6, 1), adm)); s.q("select ul.set_state(%s, 'active', %s, %s)", (cc, date(2026, 6, 1), adm)); s.commit()
    r['actual_after_active'] = book('Actual')
    r['retire_with_open_links'] = refused(s, "select ul.set_state(%s, 'retired', %s, %s)", (cc, date(2026, 7, 1), adm), 'open links')
    cs2 = s.one("select ul.cs_open(1, 'structure', 'Close CC_OpsUS_NEW', %s, %s)", (date(2026, 7, 1), adm))
    for lid, in s.q("""select l.link_id from ul.link l where l.tenant_id = ul.t() and l.change_set_id is null and l.tx_to is null
                       and %s in (l.from_member_id, l.to_member_id) and l.valid @> date '2026-07-01'""", (cc,)):
        s.q("select ul.cs_end(%s, %s)", (cs2, lid))
    s.q("select ul.cs_submit(%s)", (cs2,)); s.q("select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs2, who(s, 'Approver'), cs2))
    s.q("select ul.cs_apply(%s, %s)", (cs2, adm)); s.commit()
    s.q("select ul.set_state(%s, 'retired', %s, %s)", (cc, date(2026, 7, 1), adm)); s.commit()
    r['state_jun_jul'] = [s.one("select ul.state_at(%s, %s)", (cc, date(2026, 6, 15))), s.one("select ul.state_at(%s, %s)", (cc, date(2026, 7, 15)))]
    p7 = [p[0] for p in e.periods if p[2] == 2026 and p[3] == 7]
    if p7:
        try:
            g.post('OpsUS', 'Rent', 10_00, p7[0], dims={'CostCentre': 'CC_OpsUS_NEW'}); g.post('OpsUS', 'Payables', -10_00, p7[0]); g.flush(); s.commit()
            r['actual_after_retired'] = 'booked'
        except Exception as x:
            s.rollback(); g.rows = []; r['actual_after_retired'] = 'refused: ' + str(x).split('\n')[0]
    return r


def security(s, e):
    """A planner (internal clearance) against an admin (restricted) on the same tenant."""
    r = {}
    sc, p = e.scenario['Actual'], e.pid['FY2026 P06']
    pl = Session(s.tenant, clearance='internal'); ep = Engine(pl)
    ad = Session(s.tenant, clearance='restricted')      # an HR or payroll admin, cleared for personal data
    sal = e.acc['Salaries']
    cnt = lambda S: S.one("select count(*) from ul.claim where tenant_id = ul.t() and account_id = %s and scenario_id = %s", (sal, sc))
    r['salary_claims_visible'] = dict(admin=cnt(ad), planner=cnt(pl))
    pay = lambda S: S.one("""select count(*) from ul.member_attr ma join ul.attr_definition ad on ad.tenant_id = ma.tenant_id and ad.attr_id = ma.attr_id
                             where ma.tenant_id = ul.t() and ad.code = 'annual_pay'""")
    r['person_pay_attrs_visible'] = dict(admin=pay(ad), planner=pay(pl))
    links = lambda S: S.one("select count(*) from ul.link l where l.tenant_id = ul.t() and l.link_type_id = ul.lt(1, 'person_position')")
    r['person_links_visible'] = dict(admin=links(ad), planner=links(pl))
    pos_links = lambda S: S.one("select count(*) from ul.link l where l.tenant_id = ul.t() and l.link_type_id = ul.lt(1, 'position_cc')")
    r['position_cc_links_visible'] = dict(admin=pos_links(ad), planner=pos_links(pl))
    ca, cp = e.consolidate(sc, p, node(e, 'TOTAL')), ep.consolidate(sc, p, node(ep, 'TOTAL'))
    # decision 122 (Pentatope's "Approved only"): a person's consolidated figures take detail above their clearance only as
    # approved; nothing is approved here, so the planner's consolidation leaves out pay (booked by position, personal),
    # while an account with no personal claims is the same for both
    r['salaries_in_planner_tb'] = cp['tb'].get(sal, 0)
    pers = {a for (a,) in s.q("select distinct account_id from ul.claim where tenant_id = ul.t() and scenario_id = %s and sensitivity in ('personal', 'restricted')", (sc,))}
    rent = e.acc['Rent']
    r['d122_planner_consolidation_without_unapproved_pay'] = (rent not in pers and ca['tb'].get(rent) == cp['tb'].get(rent) is not None
                                                              and r['salaries_in_planner_tb'] == 0 != ca['tb'].get(sal, 0))
    r['by_position_refused'] = refused(pl, "select * from ul.claim_by_slot(%s, %s, 'd4')", (sc, p), 'only in aggregate')
    r['by_cc_allowed_total'] = sum(int(v) for k, a, x, u, v in pl.q("select * from ul.claim_by_slot(%s, %s, 'd1', %s)", (sc, p, [sal])))
    r['by_cc_admin_total'] = sum(int(v) for k, a, x, u, v in s.q("select * from ul.claim_by_slot(%s, %s, 'd1', %s)", (sc, p, [sal])))
    # the k rule, on the figures as they stand (the service's read); decision 123: a person who may not see a position's
    # pay gets group pay only as approved, and nothing is approved here, so the planner gets no groups yet
    r['workforce_by_function_k3'] = e.workforce(sc, p, ['position_cc', 'cc_function'], k=3)
    r['workforce_by_location_k10'] = e.workforce(sc, p, ['position_location'], k=10)
    r['d123_planner_workforce_before_approval'] = ep.workforce(sc, p, ['position_cc', 'cc_function'], k=3)
    r['clearance_restored_after_aggregate'] = pl.one("select current_setting('ul.clearance')")
    # plans at position grain: same rule
    plan = e.scenario['Plan']
    r['plan_salaries'] = dict(admin=sum(int(v) for *_, v in s.q("select * from ul.claim_by_slot(%s, %s, 'd1', %s)", (plan, p, [sal]))),
                              planner=sum(int(v) for *_, v in pl.q("select * from ul.claim_by_slot(%s, %s, 'd1', %s)", (plan, p, [sal]))))
    # responsibility-derived access: the planner owns OpsEU; the derived scope then limits what they read
    L = Loader(s); L.actor = who(s, 'Admin')
    L.apply({'links': [{'type': 'entity_controller', 'from': 'OpsEU', 'to': 'Planner'}, {'type': 'cc_owner', 'from': 'CC_OpsUS_00', 'to': 'Planner'}]}, 'owners')
    s.commit()
    n = s.one("select ul.derive_security(1, %s)", (date(2026, 6, 30),)); s.commit()
    scope = s.one("select ul.entity_scope_for(%s, 1)", (who(s, 'Planner'),))
    r['derived_rows'] = n
    r['planner_entity_scope'] = [e.code[int(x)] for x in scope.strip('{}').split(',') if x]
    pl.set_reader(pl.clearance, scope)
    r['planner_scoped_entities_in_claims'] = sorted(e.code[x] for (x,) in pl.q("select distinct entity_id from ul.claim where tenant_id = ul.t()"))
    r['planner_scoped_tb_entities'] = sorted({e.code[x[0]] for x in ep.local_tb(sc, p)})
    pl.close(); ad.close()
    # decision 186: access through a hierarchy reads the tree as it is: after an entity moves to another segment, its
    # new segment's controller reads its history and the old one's does not
    segs = sorted(x[0] for x in s.q("""select distinct pm.code from ul.link l join ul.member pm on pm.tenant_id = l.tenant_id and pm.member_id = l.to_member_id
        where l.tenant_id = ul.t() and l.link_type_id = ul.lt(1, 'entity_rollup') and l.tx_to is null and left(pm.code, 2) = 'S_'"""))
    sa, sb = segs[0], segs[1]
    mover = s.one("""select f.code from ul.link l join ul.member f on f.tenant_id = l.tenant_id and f.member_id = l.from_member_id
        join ul.member t on t.tenant_id = l.tenant_id and t.member_id = l.to_member_id
        where l.tenant_id = ul.t() and l.link_type_id = ul.lt(1, 'entity_rollup') and l.tx_to is null and t.code = %s order by f.code limit 1""", (sa,))
    owners = {}
    for nm in ('Owner A', 'Owner B'):
        owners[nm] = s.one("insert into ul.principal (tenant_id, principal_id, kind, display_name) values (ul.t(), gen_random_uuid(), 'person', %s) returning principal_id", (nm,))
    s.commit()
    L.apply({'links': [{'type': 'entity_controller', 'from': sa, 'to': 'Owner A'}, {'type': 'entity_controller', 'from': sb, 'to': 'Owner B'}]}, 'segment owners')
    s.commit()
    adm = who(s, 'Admin')
    cs = s.one("select ul.cs_open(1, 'structure', 'Move an entity to another segment', %s, %s)", (date(2026, 4, 1), adm))
    s.q("select ul.cs_move(%s, 'entity_rollup', %s, %s)", (cs, node(e, mover), node(e, sb)))
    s.q("select ul.cs_submit(%s)", (cs,)); s.q("select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs, who(s, 'Approver'), cs))
    s.q("select ul.cs_apply(%s, %s)", (cs, adm)); s.commit()
    s.one("select ul.derive_security(1)"); s.commit()      # no date: the tree as it is today
    sc_of = lambda nm: [e.code[int(x)] for x in s.one("select ul.entity_scope_for(%s, 1)", (owners[nm],)).strip('{}').split(',') if x]
    a_scope, b_scope = sc_of('Owner A'), sc_of('Owner B')
    jan = s.one("""select count(*) from ul.claim c where c.tenant_id = ul.t() and c.entity_id = %s
                     and c.period_id = (select period_id from ul.period where tenant_id = ul.t() and label = 'FY2026 P01')""", (node(e, mover),))
    r['d186_new_owner_reads_the_moved_history'] = dict(mover=mover, new_segment=sb, january_claims=jan,
                                                       ok=mover in b_scope and mover not in a_scope and jan > 0)
    s.commit()
    return r


if __name__ == '__main__':
    s, e, g, same, L = build('integrity', OUT, plants=PLANTS)
    res = dict(core_unchanged=same)
    res['integrity'] = integrity(s, e, L)
    res['lifecycle'] = lifecycle(s, e, L)
    res['security'] = security(s, Engine(s))
    print(json.dumps(res, indent=1, default=str)[:6000])
    lc, sec = res['lifecycle'], res['security']
    wf10 = sec['workforce_by_location_k10']
    sys.exit(finish(res, 'results/t04_integrity_security.json',
                    expect_false=('/integrity/weights_one_ok/refused',), info=('suppressed',),
                    extra={
                        # lifecycle: actuals never on a proposed or retired member; the member-state rule lets a plan
                        # target a proposed member (only decision 74's missing entity link may refuse it)
                        'actual_to_proposed_refused': lc['actual_to_proposed'].startswith('refused') and 'proposed' in lc['actual_to_proposed'],
                        'plan_to_proposed_not_refused_for_its_state': 'is proposed' not in lc['plan_to_proposed'],
                        'links_complete_in_change_set': lc['missing_with_change_set'] == [],
                        'actual_after_active_booked': lc['actual_after_active'] == 'booked',
                        'states_jun_jul': lc['state_jun_jul'] == ['active', 'retired'],
                        'actual_after_retired_refused': str(lc.get('actual_after_retired', '')).startswith('refused') and 'retired' in lc['actual_after_retired'],
                        # security: personal data hidden from the planner, totals the same for both
                        'salary_claims_hidden': sec['salary_claims_visible']['planner'] == 0 < sec['salary_claims_visible']['admin'],
                        'pay_attrs_hidden': sec['person_pay_attrs_visible']['planner'] == 0 < sec['person_pay_attrs_visible']['admin'],
                        'person_links_hidden': sec['person_links_visible']['planner'] == 0 < sec['person_links_visible']['admin'],
                        'position_links_visible': sec['position_cc_links_visible']['planner'] == sec['position_cc_links_visible']['admin'] > 0,
                        # decision 122: the planner's totals by cost centre take personal pay only as approved (none is)
                        'cc_totals_without_unapproved_pay': sec['by_cc_allowed_total'] == 0 != sec['by_cc_admin_total'],
                        'plan_totals_without_unapproved_pay': sec['plan_salaries']['planner'] == 0 != sec['plan_salaries']['admin'],
                        'clearance_restored': sec['clearance_restored_after_aggregate'] == 'internal',
                        'k3_none_suppressed': len(sec['workforce_by_function_k3']) > 0 and not any(v['suppressed'] for v in sec['workforce_by_function_k3'].values()),
                        'd123_planner_no_groups_before_approval': sec['d123_planner_workforce_before_approval'] == {},
                        'k10_suppressed_below_10': all(v['suppressed'] == (v['positions'] < 10) and (v['pay'] is None) == v['suppressed'] for v in wf10.values()),
                        'planner_scope_derived': sec['planner_entity_scope'] == sec['planner_scoped_entities_in_claims'] == sec['planner_scoped_tb_entities'] == ['OpsEU'],
                    }))
