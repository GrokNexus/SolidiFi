"""Decisions 70 to 73: what an AI agent's proposal carries and what happens to it. Evidence (model version, prompt
and context hashes, cited sources checked against the ledger), outcomes (accepted, modified, rejected, with reasons,
measured per agent and model), capabilities scoped to entity subtrees on responsibility links, and the platform's
own checks run when a proposal is made and again when it is approved.
Every expected figure is written here, not read back from what is tested."""
import sys, json, uuid, time, hashlib
sys.path.insert(0, __import__('os').environ.get('UL_ROOT', '.'))
from tests.common import *
from tests.t01_dayone import OUT
from tests.t03_scenarios import mid as _mid
from tests.t14_ledger_api import su, login, refused


def ok(d):
    return all(v['refused'] if isinstance(v, dict) else v for k, v in d.items() if isinstance(v, (bool, dict)) and not k.startswith('_'))


H = lambda t: hashlib.sha256(t.encode()).hexdigest()


def ev(**k):
    return json.dumps(dict(dict(model_version='model-a', prompt_sha256=H('prompt'), context_sha256=H('context')), **k))


def main():
    t0 = time.time()
    R = {}
    s, e, g, core_same, L = build('aiprop', OUT)
    R['core_unchanged'] = core_same
    P = {n: s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (n,)) for n in ('Admin', 'Approver', 'Planner')}
    for who in ('Assistant', 'Narrow', 'Mute', 'Wide'):
        s.q("insert into ul.principal (tenant_id, principal_id, kind, display_name) values (ul.t(), gen_random_uuid(), 'agent', %s)", (who,)); s.commit()
        P[who] = s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (who,))
    L2 = Loader(s, actor=P['Admin']); L2.app = 1
    ALL = ['explain', 'propose_journal', 'propose_input', 'propose_structure', 'allocate']
    L2.apply({'links': [{'type': 'entity_controller', 'from': 'OpsUS', 'to': 'Planner'},
                        {'type': 'entity_controller', 'from': 'TOTAL', 'to': 'Approver'},
                        # decision 72: what each agent may do, and where, on its responsibility links
                        {'type': 'entity_controller', 'from': 'OpsUS', 'to': 'Assistant', 'props': {'access': 'read', 'capabilities': ALL}},
                        {'type': 'entity_controller', 'from': 'OpsEU', 'to': 'Narrow', 'props': {'access': 'read', 'capabilities': ['explain']}},
                        {'type': 'entity_controller', 'from': 'OpsUS', 'to': 'Mute', 'props': {'access': 'read', 'capabilities': ['propose_input']}},
                        {'type': 'entity_controller', 'from': 'TOTAL', 'to': 'Wide', 'props': {'access': 'read', 'capabilities': ['explain']}},
                        {'type': 'entity_controller', 'from': 'OpsUK', 'to': 'Wide', 'props': {'access': 'deny'}}],
              'definitions': [{'kind': 'materiality', 'code': 'group_materiality', 'amount': 10000}],
              'members': {'CostCentre': ['CC_NEW']}}, 'ai proposals'); s.commit()
    L2.apply({'links': [{'type': 'cc_entity', 'from': 'CC_NEW', 'to': 'OpsUS'}]}, 'cc_new'); s.commit()
    s.q("select ul.derive_security(1, %s)", (e.pend[e.pid['FY2026 P06']],)); s.commit()
    a = su()
    C = {}
    for who in ('Planner', 'Approver', 'Assistant', 'Narrow', 'Mute', 'Wide'):
        n = f'ai_{who.lower()}_{str(s.tenant)[:6]}'
        a.execute(f'drop role if exists {n}'); a.execute(f'create role {n} login in role ledger_login')
        a.execute("insert into ul.login_binding (login_name, tenant_id, principal_id, may_approve) values (%s, %s, %s, %s)", (n, s.tenant, P[who], who == 'Approver'))
        C[who] = login(n)
    ag, ap, pl = C['Assistant'], C['Approver'], C['Planner']
    a.execute("select set_config('ul.tenant', %s, false)", (s.tenant,))
    J = lambda amt=500, ent='OpsUS', cc='CC_OpsUS_00', per='FY2026 P06': [
        dict(scenario='Actual', period=per, entity=ent, account='Travel_Expense', dims={'CostCentre': cc}, amount=amt),
        dict(scenario='Actual', period=per, entity=ent, account='Rent', dims={'CostCentre': cc}, amount=-amt)]
    sub = lambda c, op, lines, evid=None, rq=None: c.execute("select ledger.submit(%s, %s, %s, %s)", (rq or str(uuid.uuid4()), op, json.dumps(lines), evid)).fetchone()[0]

    # what the agent reads first: a cell and the claims behind it (it may explain OpsUS)
    cell = {'Entity': 'OpsUS', 'Account': 'Revenue'}
    ex = ag.execute("select claim_id, tx, amount, hidden_detail from ledger.explain_cell('Actual', 'FY2026 P06', %s)", (json.dumps(cell),)).fetchall(); ag.rollback()
    total = sum(int(r[2]) for r in ex)
    one = next(r for r in ex if not r[3])
    good_sources = {'claims': [{'claim_id': one[0], 'tx': one[1]}], 'cells': [{'scenario': 'Actual', 'period': 'FY2026 P06', 'cell': cell, 'amount': total}]}

    # ---- 70: evidence
    v = R['evidence'] = {}
    v['no_evidence_refused'] = refused(ag, "select ledger.submit(%s, 'propose', %s)", (str(uuid.uuid4()), json.dumps(J())), 'carries its evidence')
    v['bad_hash_refused'] = refused(ag, "select ledger.submit(%s, 'propose', %s, %s)", (str(uuid.uuid4()), json.dumps(J()), ev(prompt_sha256='abc')), 'carries its evidence')
    v['made_up_claim_refused'] = refused(ag, "select ledger.submit(%s, 'propose', %s, %s)",
                                         (str(uuid.uuid4()), json.dumps(J()), ev(sources={'claims': [{'claim_id': 987654321, 'tx': one[1]}]})), 'does not exist')
    v['wrong_figure_refused'] = refused(ag, "select ledger.submit(%s, 'propose', %s, %s)",
                                        (str(uuid.uuid4()), json.dumps(J()), ev(sources={'cells': [dict(good_sources['cells'][0], amount=total + 100)]})), 'but the ledger shows')
    eu = a.execute("select claim_id, tx from ul.claim where tenant_id = %s and entity_id = %s and workspace_id is null and sensitivity = 'none' limit 1",
                   (s.tenant, _mid(e, 'Entity', 'OpsEU'))).fetchone()
    v['claim_outside_its_scope_refused'] = refused(ag, "select ledger.submit(%s, 'propose', %s, %s)",
                                                   (str(uuid.uuid4()), json.dumps(J()), ev(sources={'claims': [{'claim_id': eu[0], 'tx': eu[1]}]})), 'may not read')
    p1 = str(uuid.uuid4())
    sub(ag, 'propose', J(500), ev(sources=good_sources), p1); ag.commit()
    row = a.execute("select author_kind, model_version, prompt_sha256, sources from ul.proposal_evidence where tenant_id = %s and proposal_request = %s", (s.tenant, p1)).fetchone()
    v['evidence_stored'] = row[0] == 'agent' and row[1] == 'model-a' and row[2] == H('prompt') and row[3] == good_sources
    v['evidence_in_the_hash_chain'] = a.execute("select r.body->'evidence'->>'model_version' = 'model-a' and sha256(jsonb_send(r.body)) = c.payload_hash from ul.receipt r join ul.commit_log c on c.tenant_id = r.tenant_id and c.tx = r.tx where r.tenant_id = %s and r.request_id = %s", (s.tenant, p1)).fetchone()[0]
    v['_cited_total'] = total
    v['ok'] = ok(v)

    # ---- 71: outcomes
    o = R['outcomes'] = {}
    t_acc = sub(ap, 'approve', [p1]); ap.commit()
    o['accepted'] = a.execute("select outcome, reason_code from ul.proposal_decision where tenant_id = %s and proposal_request = %s", (s.tenant, p1)).fetchone() == ('accepted', None)
    p2 = str(uuid.uuid4()); sub(ag, 'propose', J(800), ev(sources=good_sources, model_version='model-b'), p2); ag.commit()
    o['modified_needs_reason'] = refused(ap, "select ledger.submit(%s, 'approve', %s, %s)", (str(uuid.uuid4()), json.dumps([p2]), json.dumps({'lines': J(750)})), 'needs a reason_code')
    t_mod = sub(ap, 'approve', [p2], json.dumps({'lines': J(750), 'reason_code': 'wrong_amount', 'note': '50 was a duplicate'})); ap.commit()
    d = a.execute("select outcome, reason_code, diff from ul.proposal_decision where tenant_id = %s and proposal_request = %s", (s.tenant, p2)).fetchone()
    o['modified'] = d[0] == 'modified' and d[1] == 'wrong_amount' and sorted((int(x['proposed']), int(x['approved'])) for x in d[2]) == [(-800, -750), (800, 750)]
    o['modified_lines_booked'] = sorted(r[0] for r in a.execute("select amount from ul.claim where tenant_id = %s and tx = %s", (s.tenant, t_mod)).fetchall()) == [-750, 750]
    p3 = str(uuid.uuid4()); sub(ag, 'propose', J(900), ev(sources=good_sources, model_version='model-b'), p3); ag.commit()
    o['rejection_needs_reason'] = refused(ap, "select ledger.submit(%s, 'reject', %s)", (str(uuid.uuid4()), json.dumps([p3])), 'needs a reason_code')
    sub(ap, 'reject', [p3], json.dumps({'reason_code': 'not_needed', 'note': 'already accrued'})); ap.commit()
    o['rejected'] = a.execute("select outcome from ul.proposal_decision where tenant_id = %s and proposal_request = %s", (s.tenant, p3)).fetchone()[0] == 'rejected'
    o['no_second_decision'] = refused(ap, "select ledger.submit(%s, 'approve', %s)", (str(uuid.uuid4()), json.dumps([p3])), 'already approved or rejected')
    o['rejection_books_nothing'] = a.execute("select count(*) from ul.claim where tenant_id = %s and amount in (900, -900)", (s.tenant,)).fetchone()[0] == 0
    acc = a.execute("""select model_version, proposals, decided, accepted, modified, rejected, acceptance_rate from ul.v_agent_accuracy
                       where tenant_id = %s and author = 'Assistant' and kind = 'propose' order by 1""", (s.tenant,)).fetchall()
    o['accuracy'] = [list(map(str, r)) for r in acc]
    o['accuracy_measured'] = [(r[0], r[1], r[2], r[3], r[4], r[5], float(r[6])) for r in acc] == [('model-a', 1, 1, 1, 0, 0, 1.0), ('model-b', 2, 2, 0, 1, 1, 0.0)]
    rej = a.execute("select model_version, outcome, reason_code, n from ul.v_agent_rejections where tenant_id = %s order by 2", (s.tenant,)).fetchall()
    o['reasons_by_model'] = rej == [('model-b', 'modified', 'wrong_amount', 1), ('model-b', 'rejected', 'not_needed', 1)]
    o['ok'] = ok(o)

    # ---- 72: capabilities on responsibility links
    c = R['capabilities'] = {}
    c['assistant_outside_subtree_refused'] = refused(ag, "select ledger.submit(%s, 'propose', %s, %s)", (str(uuid.uuid4()), json.dumps(J(ent='OpsEU', cc='CC_OpsEU_00')), ev()), 'may not propose journal')
    c['narrow_cannot_propose'] = refused(C['Narrow'], "select ledger.submit(%s, 'propose', %s, %s)", (str(uuid.uuid4()), json.dumps(J(ent='OpsEU', cc='CC_OpsEU_00')), ev()), 'may not propose journal')
    rd = lambda cn: sorted(r[0] for r in cn.execute("select distinct entity from ledger.grid('Actual', 'FY2026 P06') where not hidden_detail").fetchall())
    c['assistant_reads_its_subtree'] = rd(ag) == ['OpsUS']; ag.rollback()
    c['narrow_reads_its_subtree'] = rd(C['Narrow']) == ['OpsEU']; C['Narrow'].rollback()
    c['deny_removes_a_subtree'] = rd(C['Wide']) == ['HoldCo', 'OpsEU', 'OpsUS']; C['Wide'].rollback()
    c['no_explain_no_reads'] = refused(C['Mute'], "select * from ledger.grid('Actual', 'FY2026 P06')", (), 'capability explain')
    tg = [dict(scenario='Plan', period='FY2026 P12', entity='OpsUS', account='Travel_Expense', dims={'CostCentre': f'CC_OpsUS_0{i}'}) for i in range(2)]
    pa = str(uuid.uuid4())
    ag.execute("select ledger.allocate(%s, 1001, %s, array[1, 1]::numeric[], %s)", (pa, json.dumps(tg), ev())); ag.commit()
    c['agent_allocation_is_a_proposal'] = a.execute("select body->>'op' from ul.receipt where tenant_id = %s and request_id = %s", (s.tenant, pa)).fetchone()[0] == 'propose_input' \
        and a.execute("select count(*) from ul.claim where tenant_id = %s and amount in (501, 500) and scenario_id = %s", (s.tenant, e.scenario['Plan'])).fetchone()[0] == 0
    t_al = sub(ap, 'approve', [pa]); ap.commit()
    c['approved_allocation_booked_as_input'] = sorted((r[0], r[1]) for r in a.execute("select amount, kind from ul.claim where tenant_id = %s and tx = %s", (s.tenant, t_al)).fetchall()) == [(500, 'input'), (501, 'input')]
    c['allocate_needs_capability'] = refused(C['Mute'], "select ledger.allocate(%s, 10, %s, array[1, 1]::numeric[], %s)", (str(uuid.uuid4()), json.dumps(tg), ev()), 'capability allocate')
    c['mute_may_propose_input'] = isinstance(sub(C['Mute'], 'propose_input', [dict(tg[0], amount=7)], ev()), int); C['Mute'].commit()
    # staging structure: the agent's commit, a change set, one link from an entity
    seg = s.one("""select l.to_member_id from ul.link l join ul.link_type t on t.tenant_id = l.tenant_id and t.link_type_id = l.link_type_id
                   where l.tenant_id = ul.t() and t.code = 'entity_segment' and l.from_member_id = %s and l.tx_to is null limit 1""", (_mid(e, 'Entity', 'OpsUS'),))
    def stage(entity):
        try:
            cs = s.one("select ul.cs_open(1, 'structure', 'agent proposal', '2026-07-01', %s)", (P['Assistant'],))
            s.q("select ul.cs_add(%s, 'entity_segment', %s, %s)", (cs, _mid(e, 'Entity', entity), seg)); s.commit(); return True
        except Exception as x:
            s.rollback(); return str(x).split('\n')[0]
    c['stage_structure_in_subtree'] = stage('OpsUS') is True
    c['stage_structure_outside_refused'] = 'propose_structure' in str(stage('OpsEU'))
    c['ok'] = ok(c)

    # ---- 73: the platform's checks when proposed and when approved
    k = R['checks'] = {}
    # a cost centre of OpsUS booked in a journal line of... OpsUS with an OpsEU cost centre: its mapping says OpsEU
    pm = str(uuid.uuid4()); sub(pl, 'propose', J(5000, cc='CC_OpsEU_00'), None, pm); pl.commit()
    chk = a.execute("select checks, checks_passed, author_kind from ul.proposal_evidence where tenant_id = %s and proposal_request = %s", (s.tenant, pm)).fetchone()
    k['mapping_found'] = chk[1] is False and chk[2] == 'person' and [m['member'] for m in chk[0]['mapping']] == ['CC_OpsEU_00', 'CC_OpsEU_00']
    k['material_flagged'] = [m['entity'] for m in chk[0]['material']] == ['OpsUS'] and int(chk[0]['material'][0]['gross']) == 10000
    k['approve_failing_refused'] = refused(ap, "select ledger.submit(%s, 'approve', %s)", (str(uuid.uuid4()), json.dumps([pm])), 'the checks fail now')
    t_ov = sub(ap, 'approve', [pm], json.dumps({'reason_code': 'checks_overridden', 'note': 'shared cost, booked on purpose'})); ap.commit()
    k['override_recorded'] = a.execute("select reason_code, (checks->>'passed')::bool from ul.proposal_decision where tenant_id = %s and proposal_request = %s", (s.tenant, pm)).fetchone() == ('checks_overridden', False)
    # a period closed after the proposal: the review shows it now, the approval refuses without an override
    pl_ = str(uuid.uuid4()); sub(ag, 'propose', J(300, per='FY2026 P05'), ev(), pl_); ag.commit()
    tx = s.begin(P['Admin'], 'config', 'close May')
    s.q("insert into ul.data_lock (tenant_id, scenario_id, period_id, level, reason, tx_from) values (ul.t(), %s, %s, 'all', 'May closed', %s)", (e.scenario['Actual'], e.pid['FY2026 P05'], tx)); s.commit()
    rv = ap.execute("select ledger.review(%s)", (pl_,)).fetchone()[0]; ap.rollback()
    k['review_shows_then_and_now'] = rv['checks_when_proposed']['passed'] is True and rv['checks_now']['passed'] is False \
        and rv['checks_now']['locked'][0]['period'] == 'FY2026 P05' and rv['evidence']['model_version'] == 'model-a'
    k['closed_period_approval_refused'] = refused(ap, "select ledger.submit(%s, 'approve', %s)", (str(uuid.uuid4()), json.dumps([pl_])), 'the checks fail now')
    # a cost centre not yet active cannot carry an actual
    s.q("select ul.set_state(%s, 'proposed', '2026-01-01', %s)", (s.one("select m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id where m.tenant_id = ul.t() and d.code = 'CostCentre' and m.code = 'CC_NEW'"), P['Admin']))
    s.commit()
    pn = str(uuid.uuid4()); sub(ag, 'propose', J(200, cc='CC_NEW'), ev(), pn); ag.commit()
    cn = a.execute("select checks from ul.proposal_evidence where tenant_id = %s and proposal_request = %s", (s.tenant, pn)).fetchone()[0]
    k['member_state_found'] = cn['passed'] is False and {m['member'] for m in cn['member_state']} == {'CC_NEW'}
    k['clean_proposal_passes'] = a.execute("select checks_passed from ul.proposal_evidence where tenant_id = %s and proposal_request = %s", (s.tenant, p1)).fetchone()[0] is True
    k['audit_ok'] = a.execute("select ul.audit_ok()").fetchone()[0]
    k['ok'] = ok(k)

    R['ok'] = core_same and all(R[x]['ok'] for x in ('evidence', 'outcomes', 'capabilities', 'checks'))
    R['seconds'] = round(time.time() - t0, 1)
    for c_ in C.values():
        c_.close()
    print(json.dumps(R, indent=1, default=str))
    json.dump(R, open('results/t16_ai_proposals.json', 'w'), indent=1, default=str)
    print('ALL OK' if R['ok'] else 'FAILED')
    sys.exit(0 if R['ok'] else 1)


if __name__ == '__main__':
    main()
