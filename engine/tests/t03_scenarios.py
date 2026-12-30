"""Structure change sets on the four companies: reorg (consumer internet), acquisition (oil and gas), disposal
(consumer hardware), reclass (AI models). Each goes draft -> preview -> submit -> approve (against the preview's
fingerprint, by someone else) -> apply, and is checked against figures worked out independently of the engine.
Then the approval rules: separation of duties, no AI approval or apply, stale previews refused, as-at reads."""
import sys, json, copy, time
from datetime import date
sys.path.insert(0, __import__('os').environ.get('UL_ROOT', '.'))
from ulp.pack import Loader
from tests.common import *
from tests.companies import COMPANIES
from tests import companies as C

PATHS = [('segment', ['cc_entity', 'entity_segment'], 'd1'), ('function', ['cc_function', 'function_line'], 'd1'),
         ('region', ['cc_location', 'location_region'], 'd1')]
R = {}


def who(s, name):
    return s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (name,))


def mid(e, dim, code):
    return [m for m in e.members_of(dim) if e.code[m] == code][0]


def refused(s, sql, args, expect):
    assert expect and expect.strip(), 'a refusal check names the message it expects (P0.9: an empty one passes on any error)'
    try:
        s.q(sql, args)
        s.rollback()
        return dict(refused=False, expected=expect)
    except Exception as x:
        s.rollback()
        msg = str(x).split('\n')[0]
        return dict(refused=expect.lower() in msg.lower(), message=msg)


def lifecycle(s, e, cs, prev):
    """submit, approve by another person against the preview fingerprint, apply; returns the apply tx."""
    s.q("select ul.cs_submit(%s)", (cs,))
    s.q("select ul.cs_approve(%s, %s, %s)", (cs, who(s, 'Approver'), prev['fingerprint']))
    tx = s.one("select ul.cs_apply(%s, %s)", (cs, who(s, 'Admin')))
    s.commit()
    return tx


def strip(prev):
    p = dict(prev)
    p['fingerprint'] = prev['fingerprint'].hex()[:16]
    p['journals'] = dict(count=len(prev['journals']), sample=prev['journals'][:2])
    return p


def build_company(name, outline=None, hook=None):
    c = COMPANIES[name]
    return build(name, outline or c['outline'], extension=c['ext'], ext_master=c['master'](), hook=hook or c['hook'],
                 plants=c['plants'], base_rates=c.get('rates'))


def pv(e, cs, sc, p, top, paths, tree=None):
    """Preview twice: as declared (what an approver gets, timed) and with verify (every part computed). The declared
    preview must equal the verify preview on every part it computed, and nothing may move outside the declared
    effects. Returns the verify preview with both timings and the comparison."""
    t0 = time.time()
    d = e.preview(cs, sc, p, top, paths, tree)
    t1 = time.time()
    v = e.preview(cs, sc, p, top, paths, tree, verify=True)
    t2 = time.time()
    same = all(d[k] == v[k] for k in d if k not in ('computed', 'skipped', 'claims_touching', 'allocations', 'workflow'))
    v['_effects'] = dict(declared=d['effects'], computed=d['computed'], skipped=d['skipped'], moved=v['moved'], undeclared=v['undeclared'],
                         declared_equals_verify=same, declared_seconds=round(t1 - t0, 2), verify_seconds=round(t2 - t1, 2))
    return v


# ------------------------------------------------------------------------------------------------ reorg
def reorg():
    s, e, g, same, L = build_company('meta_like')
    sc, p = e.scenario['Actual'], e.pid['FY2026 P06']
    top = node(e, 'TOTAL')
    cc, old, new = mid(e, 'CostCentre', 'CC_Platforms_Inc_03'), node(e, 'Platforms_Inc'), node(e, 'Reality_Devices')
    eff = date(2026, 4, 1)
    cs = s.one("select ul.cs_open(1, 'reorg', 'Move CC_Platforms_Inc_03 to Reality_Devices', %s, %s)", (eff, who(s, 'Admin')))
    s.q("select ul.cs_move(%s, 'cc_entity', %s, %s)", (cs, cc, new))
    s.q("select ul.cs_move(%s, 'cc_rollup', %s, %s)", (cs, cc, mid(e, 'CostCentre', 'CCG_Reality_Devices')))
    s.commit()
    t0 = time.time()
    prev = pv(e, cs, sc, p, top, PATHS, 'account_rollup'); s.commit()
    r = dict(preview_seconds=round(time.time() - t0, 2), preview=strip(prev))
    seg = prev['derived'].get('segment', {}).get('changes', {})
    r['expect'] = dict(balances_unchanged=not prev['balances'], segment_moves=bool(seg),
                       segment_shift_nets_to_zero=sum(a - b for b, a in seg.values()) == 0,
                       raises_cc_entity_check=any(f[1] == 'cc_entity' and 'CC_Platforms_Inc_03' in f[2] for f in prev['checks']['raised']),
                       journals_for_p04_to_p06=sorted({j['period'] for j in prev['journals']}) == ['2026-04-30', '2026-05-31', '2026-06-30'])
    before_tx = s.one("select max(tx) from ul.commit_log where tenant_id = ul.t()")
    tx = lifecycle(s, e, cs, prev)
    e = Engine(s)
    # as-at reads: business date before the move, and the transaction view before the apply
    home = lambda d, t=None: e.code[s.one("select ul.mapped(1, 'cc_entity', %s, %s, %s)", (cc, d, t))]
    r['as_at'] = dict(mar_now=home(date(2026, 3, 31)), apr_now=home(date(2026, 4, 30)), apr_before_apply=home(date(2026, 4, 30), before_tx))
    con = e.consolidate(sc, p, top); cf = e.cash_flow(con)
    r['after_apply'] = dict(invariants=verify(e, con, cf), matches_preview=all(con['tb'].get(e.acc[a], 0) == v[1] for a, v in prev['balances'].items()))
    # post the proposed journals (as a person would, after review) and the check clears, totals unchanged
    for j in prev['journals']:
        pid = [q[0] for q in e.periods if e.pend[q[0]].isoformat() == j['period']][0]
        for l in j['lines']:
            g.post(l['entity'], l['account'], l['amount'], pid, cp=('IC_' + l['cp'][3:] if l.get('cp') and l['cp'].startswith('IC_') else l.get('cp')),
                   dims={'CostCentre': 'CC_Platforms_Inc_03'} if l['account'] == j['account'] else None)
    g.flush(); s.commit()
    con2 = e.consolidate(sc, p, top); cf2 = e.cash_flow(con2)
    k = checks(s, e, e.pend[p], sc, p)
    r['after_journals'] = dict(invariants=verify(e, con2, cf2), tb_unchanged=con2['tb'] == con['tb'],
                               cc_entity_check_cleared=not any(f[1] == 'cc_entity' and 'CC_Platforms_Inc_03' in f[2] for f in k))
    r['core_unchanged'] = same
    return r, s, e


# ------------------------------------------------------------------------------------------------ acquisition
def write_record(s, e, kind, sc, ent, inv, eff, **kw):
    """Draft a consolidation record from the claims (the engine) and freeze it (a preparer and a different approver)."""
    b, l = e.draft_record(kind, sc, ent, inv, eff, **kw)
    rid = s.one("select ul.record_create(%s, 1, %s, %s, %s, %s, %s, %s, %s, %s)",
                (kind, sc, ent, inv, eff, json.dumps(b), json.dumps(l), who(s, 'Admin'), who(s, 'Approver')))
    s.commit()
    return rid, b, l


def acquisition(record=True):
    out = copy.deepcopy(C.OIL)
    out['entities'].append(('Gulf_Offshore', 'USD', 'Upstream_Holdings', 1, 'full', 'North_America'))
    out['since'] = {'Gulf_Offshore': date(2026, 4, 1)}
    out['pending'] = ['Gulf_Offshore']
    paid = {}
    def hook(g, e):
        C.oil_hook(g, e)
        g.flush(); g.s.commit()
        p3 = e.pid['FY2026 P03']
        net = sum(v for en, a, f, cp, u, pid, v in e.local_tb(e.scenario['Actual'], p3)
                  if e.code[en] == 'Gulf_Offshore' and e.acls[a]['cls'] in ('asset', 'liability'))
        paid['x'] = int(net * F(13, 10)) // 100 * 100
        paid['net_at_acq'] = net
        g.jrn('Upstream_Holdings', e.pid['FY2026 P04'], ('Investment', {'cp': 'IC_Gulf_Offshore'}), 'Cash', paid['x'])
    s, e, g, same, L = build_company('oil_gas', out, hook)
    sc, p = e.scenario['Actual'], e.pid['FY2026 P06']
    top = node(e, 'TOTAL')
    tgt, parent = node(e, 'Gulf_Offshore'), node(e, 'Upstream_Holdings')
    eff = date(2026, 4, 1)
    cs = s.one("select ul.cs_open(1, 'acquisition', 'Acquire Gulf_Offshore', %s, %s)", (eff, who(s, 'Admin')))
    s.q("select ul.cs_add(%s, 'ownership', %s, %s, 1, %s)", (cs, tgt, parent, json.dumps({'method': 'full', 'voting': 1})))
    s.q("select ul.cs_add(%s, 'entity_rollup', %s, %s)", (cs, tgt, node(e, 'S_North_America')))
    s.commit()
    prev = pv(e, cs, sc, p, top, PATHS); s.commit()
    r = dict(preview=strip(prev))
    tx = lifecycle(s, e, cs, prev)
    e = Engine(s)
    con0 = e.consolidate(sc, p, top)        # what the approved change set did, before the record is posted
    if record:      # the acquisition accounting is a frozen record, drafted by the engine and approved by a person
        r['record'] = write_record(s, e, 'acquisition', sc, tgt, parent, eff)[1]
        e = Engine(s)
    con = e.consolidate(sc, p, top); cf = e.cash_flow(con)
    gw = sum(v for (x, a, f), v in con['lines'].items() if a == e.by_role['goodwill'][0])
    # independent: goodwill = consideration - net assets at the acquisition date (100%, USD so no translation)
    acq_cash = sum(v for en, a, f, cp, u, pid, v in e.local_tb(sc, e.pid['FY2026 P03']) if e.code[en] == 'Gulf_Offshore' and e.acls[a]['cf'] == 'cash')
    r['check'] = dict(consideration=paid['x'], net_assets_at_acquisition=paid['net_at_acq'], goodwill_engine=gw, goodwill_expected=paid['x'] - paid['net_at_acq'],
                      goodwill_ok=gw == paid['x'] - paid['net_at_acq'], acquisitions_net_of_cash=cf.get('acquisitions_net_of_cash'),
                      acquisitions_expected=-(paid['x'] - acq_cash), cfa_ok=cf.get('acquisitions_net_of_cash') == -(paid['x'] - acq_cash),
                      acquired=con['acquired'], invariants=verify(e, con, cf),
                      matches_preview=all(con0['tb'].get(e.acc[a], 0) == v[1] for a, v in prev['balances'].items()))
    r['core_unchanged'] = same
    return r, s, e


# ------------------------------------------------------------------------------------------------ disposal
def disposal():
    info = {}
    def hook(g, e):
        C.apple_hook(g, e)
        g.flush(); g.s.commit()
        sc = e.scenario['Actual']
        inv = sum(v for en, a, f, cp, u, pid, v in e.local_tb(sc, e.pid['FY2026 P01'])
                  if e.code[en] == 'Devices_Inc' and e.acls[a]['role'] == 'investment' and cp and e.code[cp] == 'IC_Retail_Brazil')
        proceeds = int(inv * F(5, 4)) // 100 * 100
        info.update(inv=inv, proceeds=proceeds)
        p6 = e.pid['FY2026 P06']
        g.post('Devices_Inc', 'Cash', proceeds, p6)
        g.post('Devices_Inc', 'Investment', -inv, p6, cp='IC_Retail_Brazil')
        g.post('Devices_Inc', 'Gain_on_Disposal', -(proceeds - inv), p6, cp='IC_Retail_Brazil')
    s, e, g, same, L = build_company('apple_like', hook=hook)
    sc, p = e.scenario['Actual'], e.pid['FY2026 P06']
    top = node(e, 'TOTAL')
    br, parent = node(e, 'Retail_Brazil'), node(e, 'Devices_Inc')
    eff = date(2026, 6, 1)
    link = s.one("""select l.link_id from ul.link l join ul.link_type t on t.tenant_id = l.tenant_id and t.link_type_id = l.link_type_id
                    where l.tenant_id = ul.t() and t.code = 'ownership' and l.from_member_id = %s and l.tx_to is null and l.change_set_id is null""", (br,))
    cs = s.one("select ul.cs_open(1, 'disposal', 'Sell Retail_Brazil', %s, %s)", (eff, who(s, 'Admin')))
    s.q("select ul.cs_end(%s, %s)", (cs, link))
    s.commit()
    prev = pv(e, cs, sc, p, top, PATHS); s.commit()
    r = dict(preview=strip(prev))
    lifecycle(s, e, cs, prev)
    e = Engine(s)
    con = e.consolidate(sc, p, top); cf = e.cash_flow(con)
    # independent: translate Brazil alone at the disposal month (May) and apply the IFRS 10 formula
    p5 = e.pid['FY2026 P05']
    rows = [x for x in e.local_tb(sc, p5) if x[0] == br]
    tr, _ = e.translate(rows, p5)
    na = sum(v for (x, a, f, cp), v in tr.items() if e.acls[a]['cls'] in ('asset', 'liability'))
    cta = sum(v for (x, a, f, cp), v in tr.items() if a == e.by_role['cta'][0])      # debit balance (a loss if positive)
    cash = sum(v for (x, a, f, cp), v in tr.items() if e.acls[a]['cf'] == 'cash')
    sh = F(7, 10)
    o = [x for x in e.local_tb(sc, e.pid['FY2026 P01']) if x[0] == br and e.flow_code[x[2]] == 'F_OPEN' and e.acls[x[1]]['role'] in ('share_capital', 'retained_earnings')]
    brl = o[0][4]
    eq_open = rnd(sum(F(x[6]) for x in o) * e.rate(brl, e.pprev[e.pid['FY2026 P01']], 'closing'))
    # Brazil was formed by the group, not bought: no acquisition record, so no goodwill. The difference between the
    # investment's cost and the share of equity it eliminated already sits in consolidated equity.
    gw = 0
    expected = info['proceeds'] - rnd(sh * na) - rnd(sh * cta)
    disp = [r_ for r_ in ('disposal_gain', 'disposal_net_assets', 'cta_recycled', 'nci_derecognised', 'retained_fv_gain')]
    engine_gain = -sum(con['tb'].get(a, 0) for r_ in disp for a in e.by_role.get(r_, ()))
    r['check'] = dict(proceeds=info['proceeds'], investment_cost=info['inv'], brazil_net_assets=na, brazil_cta_debit=cta, goodwill=gw,
                      gain_expected_ifrs10=expected, gain_engine=engine_gain, gain_diff=engine_gain - expected,
                      nci_share_of_cta=rnd((1 - sh) * cta),
                      disposals_net_of_cash=cf.get('disposals_net_of_cash'), disposals_expected=info['proceeds'] - cash,
                      disposed=con['disposed'], cash_flow={k: v for k, v in cf.items() if not k.startswith('_') or k == '_cash_change'},
                      invariants=verify(e, con, cf), matches_preview=all(con['tb'].get(e.acc[a], 0) == v[1] for a, v in prev['balances'].items()))
    # nothing of Brazil's stays on the consolidated balance sheet
    left = defaultdict(int)
    for (x, a, f), v in con['lines'].items():
        if x == br and e.acls[a]['cls'] in ('asset', 'liability'):
            left[e.code[a]] += v
    for el in con['elims']:
        if el[0] in ('disposal', 'investment') and el[2] == br:
            for (x, a, f, v) in el[3]:
                if x == br and e.acls[a]['cls'] in ('asset', 'liability'):
                    left[e.code[a]] += v
    r['check']['brazil_bs_left'] = {k: v for k, v in left.items() if v}
    r['core_unchanged'] = same
    return r, s, e


# ------------------------------------------------------------------------------------------------ reclass
def reclass():
    s, e, g, same, L = build_company('anthropic_like')
    sc, p = e.scenario['Actual'], e.pid['FY2026 P06']
    top = node(e, 'TOTAL')
    L.apply({'members': {'Account': [{'code': 'Cost_of_Revenue', 'state': 'proposed'}]}}, 'new statement line'); s.commit()
    e = Engine(s)
    cor, plr = mid(e, 'Account', 'Cost_of_Revenue'), mid(e, 'Account', 'PL')
    r = {'ready_before_links': refused(s, "select ul.set_state(%s, 'ready', %s, %s)", (cor, date(2026, 6, 1), who(s, 'Admin')), 'not ready')}
    eff = date(2026, 1, 1)
    cs = s.one("select ul.cs_open(1, 'reclass', 'Cost of revenue line', %s, %s)", (eff, who(s, 'Admin')))
    s.q("select ul.cs_add(%s, 'account_rollup', %s, %s)", (cs, cor, plr))
    for a in ('COGS', 'Compute_Cost'):
        s.q("select ul.cs_move(%s, 'account_rollup', %s, %s)", (cs, e.acc[a], cor))
    s.commit()
    prev = pv(e, cs, sc, p, top, PATHS, 'account_rollup'); s.commit()
    r['preview'] = strip(prev)
    st = prev.get('statement', {})
    r['expect'] = dict(balances_unchanged=not prev['balances'], no_journals=not prev['journals'],
                       new_line=st.get('Cost_of_Revenue', (None, 0))[0] == 0 and st.get('Cost_of_Revenue', (0, 0))[1] != 0,
                       lines_net_to_zero=sum(a - b for b, a in st.values()) == 0)
    lifecycle(s, e, cs, prev)
    s.q("select ul.set_state(%s, 'ready', %s, %s)", (cor, eff, who(s, 'Admin'))); s.q("select ul.set_state(%s, 'active', %s, %s)", (cor, eff, who(s, 'Admin'))); s.commit()
    r['state_after'] = s.one("select ul.state_at(%s, %s)", (cor, date(2026, 6, 30)))
    r['core_unchanged'] = same
    return r, s, e


# ------------------------------------------------------------------------------------------------ approval rules
def approval_rules(s, e):
    sc, p = e.scenario['Actual'], e.pid['FY2026 P06']
    top = node(e, 'TOTAL')
    admin, appr = who(s, 'Admin'), who(s, 'Approver')
    s.q("insert into ul.principal (tenant_id, principal_id, kind, display_name) values (ul.t(), gen_random_uuid(), 'agent', 'Assistant')"); s.commit()
    agent = who(s, 'Assistant')
    cc = mid(e, 'CostCentre', 'CC_Platforms_Inc_02')
    r = {}
    def fresh(title):
        cs = s.one("select ul.cs_open(1, 'reorg', %s, %s, %s)", (title, date(2026, 5, 1), admin))
        s.q("select ul.cs_move(%s, 'cc_location', %s, %s)", (cs, cc, mid(e, 'Location', 'DUBLIN')))
        s.q("select ul.cs_submit(%s)", (cs,)); s.commit()
        return cs, s.one("select ul.cs_fingerprint(%s)", (cs,))
    cs, fp = fresh('rules 1')
    r['creator_cannot_approve'] = refused(s, "select ul.cs_approve(%s, %s, %s)", (cs, admin, fp), 'cannot approve')
    r['agent_cannot_approve'] = refused(s, "select ul.cs_approve(%s, %s, %s)", (cs, agent, fp), 'AI agent cannot approve')
    # a claim on members the change set does not touch leaves the preview fresh (scoped fingerprint, v3)
    g = Gen(s, e); g.post('Platforms_Inc', 'Other_Opex', 1_00, p, dims={'CostCentre': 'CC_Platforms_Inc_01'}); g.post('Platforms_Inc', 'Payables', -1_00, p); g.flush(); s.commit()
    r['unrelated_claim_keeps_preview'] = dict(ok=s.one("select ul.cs_fingerprint(%s)", (cs,)) == fp)
    # a claim on the cost centre being moved lands after the preview: the approval is refused, the approver must preview again
    g.post('Platforms_Inc', 'Other_Opex', 1_00, p, dims={'CostCentre': 'CC_Platforms_Inc_02'}); g.post('Platforms_Inc', 'Payables', -1_00, p); g.flush(); s.commit()
    r['stale_preview_refused'] = refused(s, "select ul.cs_approve(%s, %s, %s)", (cs, appr, fp), 'out of date')
    fp2 = s.one("select ul.cs_fingerprint(%s)", (cs,))
    s.q("select ul.cs_approve(%s, %s, %s)", (cs, appr, fp2)); s.commit()
    r['agent_cannot_apply'] = refused(s, "select ul.cs_apply(%s, %s)", (cs, agent), 'AI agent cannot apply')
    # data moves between approval and apply: apply is refused
    g.post('Platforms_Inc', 'Other_Opex', 1_00, p, dims={'CostCentre': 'CC_Platforms_Inc_02'}); g.post('Platforms_Inc', 'Payables', -1_00, p); g.flush(); s.commit()
    r['changed_after_approval_refused'] = refused(s, "select ul.cs_apply(%s, %s)", (cs, admin), 'changed since')
    s.q("update ul.change_set set status = 'withdrawn' where tenant_id = ul.t() and change_set_id = %s", (cs,)); s.commit()
    # staged edits are invisible to the main line until applied
    cs3, fp3 = fresh('rules 3')
    loc = lambda c=None: e.code[[l[3] for l in e.links(date(2026, 6, 30), c) if l[1] == cc and e.ltype_code[l[0]] == 'cc_location'][0]]
    r['staged_invisible'] = dict(main_line=loc(), with_change_set=loc(cs3), ok=loc() != 'DUBLIN' and loc(cs3) == 'DUBLIN')
    r['edit_after_submit_refused'] = refused(s, "select ul.cs_add(%s, 'cc_location', %s, %s)", (cs3, cc, mid(e, 'Location', 'LULEA')), 'not a draft')
    s.q("select ul.cs_approve(%s, %s, %s)", (cs3, appr, fp3)); s.q("select ul.cs_apply(%s, %s)", (cs3, admin)); s.commit()
    r['applied_twice_refused'] = refused(s, "select ul.cs_apply(%s, %s)", (cs3, admin), 'not approved')
    r['fingerprint_scope_note'] = 'v3: only claims, links and lifecycle on members the change set touches make a preview stale'
    # decision 181: one request for a reorg (a new member, a rename, a move) under the cost centres' policy: only an author
    # with the request_structure capability may submit it, and only the owner of the subtree approves it
    root = s.one("""select m.code from ul.member m join ul.link l on l.tenant_id = m.tenant_id and l.to_member_id = m.member_id and l.tx_to is null
        where m.tenant_id = ul.t() and l.link_type_id = ul.lt(1, 'cc_rollup') and not exists (select 1 from ul.link p where p.tenant_id = m.tenant_id
          and p.from_member_id = m.member_id and p.link_type_id = l.link_type_id and p.tx_to is null) limit 1""")
    grp = s.one("""select ul.member_code(l.to_member_id) from ul.link l where l.tenant_id = ul.t() and l.link_type_id = ul.lt(1, 'cc_rollup')
        and l.from_member_id = %s and l.tx_to is null and l.change_set_id is null""", (cc,))
    other = s.one("""select ul.member_code(l.to_member_id) from ul.link l where l.tenant_id = ul.t() and l.link_type_id = ul.lt(1, 'cc_rollup')
        and l.tx_to is null and l.change_set_id is null and ul.member_code(l.to_member_id) <> %s and ul.member_code(l.to_member_id) <> %s
        and ul.member_code(l.to_member_id) like 'CCG%%' limit 1""", (grp, root))
    L = Loader(s, actor=admin); L.app = 1
    L.apply({'principals': [{'name': 'CC Lead'}, {'name': 'Requester'}],
             'attrs': [{'dim': 'CostCentre', 'code': 'name', 'type': 'text', 'role': 'label'}],
             'links': [{'type': 'cc_owner', 'from': root, 'to': 'CC Lead'},
                       {'type': 'cc_owner', 'from': root, 'to': 'Requester', 'props': {'access': 'read', 'capabilities': ['request_structure']}}],
             'definitions': [dict(kind='approval_policy', code='cc_structure', applies_to='structure', dimension='CostCentre',
                                  request='request_structure', approve='subtree_owner')]}, 'cost centre policy')
    s.commit()
    lead, req = who(s, 'CC Lead'), who(s, 'Requester')
    def reorg_request(author):
        cs = s.one("select ul.cs_open(1, 'reorg', 'Ops reorg', %s, %s)", (date(2026, 7, 1), author))
        s.q("select ul.ci_stage(%s, 'member', 'add', '{\"dim\": \"CostCentre\", \"code\": \"CC_NEW_TEAM\"}', '{\"state\": \"proposed\"}', 'new team', %s)", (cs, author))
        s.q("select ul.ci_stage(%s, 'attribute', 'set', %s, '{\"value\": \"Platforms Dublin\"}', 'rename', %s)",
            (cs, json.dumps({'dim': 'CostCentre', 'code': 'CC_Platforms_Inc_02', 'attr': 'name'}), author))
        s.q("select ul.cs_move(%s, 'cc_rollup', %s, %s)", (cs, cc, mid(e, 'CostCentre', other)))
        return cs
    cs4 = reorg_request(admin); s.commit()
    r['d181_author_without_the_capability_cannot_request'] = refused(s, "select ul.cs_submit(%s)", (cs4,), 'request_structure')
    cs5 = reorg_request(req); s.q("select ul.cs_submit(%s)", (cs5,)); s.commit()
    fp5 = s.one("select ul.cs_fingerprint(%s)", (cs5,))
    r['d181_one_request_holds_the_reorg'] = s.one("select count(*) from ul.change_item where tenant_id = ul.t() and change_set_id = %s", (cs5,)) >= 3
    r['d181_its_author_cannot_approve'] = refused(s, "select ul.cs_approve(%s, %s, %s)", (cs5, req, fp5), 'cannot approve')
    r['d181_an_agent_cannot_approve'] = refused(s, "select ul.cs_approve(%s, %s, %s)", (cs5, agent, fp5), 'AI agent')
    r['d181_an_approver_who_does_not_own_the_subtree_cannot'] = refused(s, "select ul.cs_approve(%s, %s, %s)", (cs5, appr, fp5), 'subtree')
    try:
        s.q("select ul.cs_approve(%s, %s, %s)", (cs5, lead, fp5)); s.q("select ul.cs_apply(%s, %s)", (cs5, admin)); s.commit()
        r['d181_the_subtree_owner_approves'] = s.one("""select ul.member_code(l.to_member_id) from ul.link l where l.tenant_id = ul.t()
            and l.link_type_id = ul.lt(1, 'cc_rollup') and l.from_member_id = %s and l.tx_to is null and l.change_set_id is null
            and l.valid @> date '2026-07-15'""", (cc,)) == other
    except Exception as x:
        s.rollback(); r['d181_the_subtree_owner_approves'] = dict(ok=False, got=str(x)[:200])
    # decision 181: a policy on one link type, approved by a role. Moving a cost centre's location takes a location
    # steward as well as the subtree's owner; the owner without the role is refused, and approves once given it
    L.apply({'roles': [{'code': 'location_steward', 'name': 'Location steward'}],
             'definitions': [dict(kind='approval_policy', code='cc_location_links', applies_to='links', link_type='cc_location',
                                  approve='role:location_steward')]}, 'location policy')
    s.commit()
    cs6 = s.one("select ul.cs_open(1, 'reorg', 'Move to Lulea', %s, %s)", (date(2026, 8, 1), req))
    s.q("select ul.cs_move(%s, 'cc_location', %s, %s)", (cs6, cc, mid(e, 'Location', 'LULEA'))); s.q("select ul.cs_submit(%s)", (cs6,)); s.commit()
    fp6 = s.one("select ul.cs_fingerprint(%s)", (cs6,))
    r['d181_link_type_policy_needs_the_role'] = refused(s, "select ul.cs_approve(%s, %s, %s)", (cs6, lead, fp6), 'role location_steward')
    L.apply({'roles': [{'code': 'location_steward', 'principals': ['CC Lead'], 'from': '2026-01-01'}]}, 'a steward'); s.commit()
    try:
        s.q("select ul.cs_approve(%s, %s, %s)", (cs6, lead, s.one("select ul.cs_fingerprint(%s)", (cs6,)))); s.q("select ul.cs_apply(%s, %s)", (cs6, admin)); s.commit()
        r['d181_the_role_holder_approves'] = dict(ok=e.code[[l[3] for l in e.links(date(2026, 8, 15)) if l[1] == cc
                                                                                       and e.ltype_code[l[0]] == 'cc_location'][0]] == 'LULEA')
    except Exception as x:
        s.rollback(); r['d181_the_role_holder_approves'] = dict(ok=False, got=str(x)[:200])
    # decision 185: a tree exports as of any date, and a file of it comes back as one change request of its differences
    exp = lambda d: [list(x) for x in s.q("select member, parent, depth from ul.structure_export(1, 'cc_rollup', %s)", (d,))]
    before = exp(date(2026, 8, 31)); s.commit()
    rows = [{'member': m, 'parent': p_} for m, p_, d_ in before]
    leaves = [x for x in rows if x['parent'] and x['member'].startswith('CC_')]
    groups = sorted({x['parent'] for x in leaves})
    a, b_ = leaves[0], leaves[-1]
    a['parent'] = next(g_ for g_ in groups if g_ != a['parent'])
    b_['parent'] = next(g_ for g_ in groups if g_ != b_['parent'])
    rows.append({'member': 'CC_IMPORTED', 'parent': groups[0]})
    try:
        res = s.one("select ul.structure_import(1, 'cc_rollup', %s, %s, 'Import of the cost-centre tree', %s)", (date(2026, 9, 1), json.dumps(rows), req))
        s.commit()
        r['d185_a_file_with_three_changes_is_one_request_of_three'] = dict(result=res, ok=res['changes'] == 3 and sorted(res['moved']) == sorted([a['member'], b_['member']])
                                                                      and res['added'] == ['CC_IMPORTED'])
        cs6 = res['change_set']
        s.q("select ul.cs_submit(%s)", (cs6,)); fp6 = s.one("select ul.cs_fingerprint(%s)", (cs6,))
        s.q("select ul.cs_approve(%s, %s, %s)", (cs6, lead, fp6)); s.q("select ul.cs_apply(%s, %s)", (cs6, admin)); s.commit()
        after = {m: p_ for m, p_, d_ in exp(date(2026, 9, 15))}
        r['d185_export_as_of_a_past_date_equals_the_tree_then'] = exp(date(2026, 8, 31)) == before
        r['d185_the_import_applied'] = dict(a=after.get(a['member']), b=after.get(b_['member']), new=after.get('CC_IMPORTED'),
                                            ok=after.get(a['member']) == a['parent'] and after.get(b_['member']) == b_['parent'] and after.get('CC_IMPORTED') == groups[0])
        again = s.one("select ul.structure_import(1, 'cc_rollup', %s, %s, 'Same file again', %s)", (date(2026, 9, 15), json.dumps(rows), req))
        r['d185_the_same_file_again_changes_nothing'] = again['changes'] == 0
        s.rollback()
        # the Structure workspace (DH5): a compare of the two dates lists the two moves and the new member, nothing else
        cmp = sorted(map(tuple, s.q("select member, before, after, change from ul.structure_compare(1, 'cc_rollup', %s, %s)",
                                    (date(2026, 8, 31), date(2026, 9, 15)))))
        r['dh5_compare_lists_what_changed_between_two_dates'] = dict(got=cmp, ok=cmp == sorted([
            (a['member'], next(p_ for m, p_, d_ in before if m == a['member']), a['parent'], 'moved'),
            (b_['member'], next(p_ for m, p_, d_ in before if m == b_['member']), b_['parent'], 'moved'),
            ('CC_IMPORTED', None, groups[0], 'added')]))
        s.rollback()
    except Exception as x:
        s.rollback(); r['d185_a_file_with_three_changes_is_one_request_of_three'] = dict(ok=False, got=str(x)[:300])
    return r


# ------------------------------------------------------------------------------------------------ what a change triggers
def effects_rules():
    """Each link type's effects inherit its semantic's set or narrow it, never widen it; the preview computes only
    the declared parts; verify finds anything that moved outside a too-narrow declaration. Plus three change kinds
    the four scenarios above do not cover: a classification (cost centre -> function), an allocation share and a
    close-calendar dependency."""
    s, e, g, same, L = build_company('meta_like')
    sc, p = e.scenario['Actual'], e.pid['FY2026 P06']
    top, admin = node(e, 'TOTAL'), who(s, 'Admin')
    r = {}
    sem = dict(s.q("select code, effects from ul.link_semantic"))
    r['mapping_semantic_has_no_cta_nci_cfa'] = not ({'cta', 'nci', 'cfa'} & set(sem['mapping']))
    r['ownership_semantic_has_cta'] = 'cta' in sem['ownership']
    # a type declared with no effects inherits its semantic's set
    r['inherits'] = s.one("select effects = (select effects from ul.link_semantic where code = 'allocation') from ul.link_type where tenant_id = ul.t() and code = 'cc_allocation'")
    # widening is refused on declaration and on a later change
    s.begin(who(s, 'Admin'), 'config', 'widen on declare')   # decision 105: a declaration belongs to a commit
    r['widen_on_declare_refused'] = refused(s, "insert into ul.link_type (tenant_id, link_type_id, application_id, code, semantic, from_dim_id, to_dim_id, max_per_from, effects) "
                                            "select ul.t(), 999, 1, 'cc_function_wide', 'mapping', from_dim_id, to_dim_id, 1, '{mappings,cta}' from ul.link_type "
                                            "where tenant_id = ul.t() and code = 'cc_function'", None, 'may narrow')
    r['widen_on_update_refused'] = refused(s, "update ul.link_type set effects = '{mappings,nci}' where tenant_id = ul.t() and code = 'cc_function'", None, 'may narrow')
    # a declaration that is too narrow: verify reports what moved outside it
    L.apply({'link_types': [{'code': 'cc_function_alt', 'semantic': 'mapping', 'from': 'CostCentre', 'to': 'Function', 'effects': ['checks']}],
             'links': [{'type': 'cc_function_alt', 'from': cc, 'to': 'Operations'} for cc in ('CC_Platforms_Inc_03', 'CC_Platforms_Ireland_01')]}, 'ext'); s.commit()
    e = Engine(s)
    cc = mid(e, 'CostCentre', 'CC_Platforms_Inc_03')
    def cs_of(title, moves):
        cs = s.one("select ul.cs_open(1, 'reorg', %s, %s, %s)", (title, date(2026, 4, 1), admin))
        for typ, f, t_, w in moves:
            s.q("select ul.cs_move(%s, %s, %s, %s, %s)", (cs, typ, f, t_, w))
        s.commit()
        return cs
    paths = PATHS + [('function_alt', ['cc_function_alt', 'function_line'], 'd1')]
    cs = cs_of('too narrow', [('cc_function_alt', cc, mid(e, 'Function', 'Research_Development'), 1)])
    v = pv(e, cs, sc, p, top, paths)
    r['too_narrow'] = dict(declared=v['_effects']['declared'], undeclared=v['_effects']['undeclared'], ok=v['_effects']['undeclared'] == ['derived'])
    # a classification: only derived views, checks and definitions are computed; consolidation is skipped and does not move
    cs = cs_of('cc function', [('cc_function', cc, mid(e, 'Function', 'Research_Development'), 1)])
    v = pv(e, cs, sc, p, top, paths)
    r['classification'] = dict(v['_effects'], function_moves=bool(v['derived'].get('function')), balances_unchanged=not v['balances'],
                               cta_unchanged=not v['cta_by_entity'])
    # an allocation share: only allocations (and checks, definitions, plans) are computed, and the allocation moves
    cs = cs_of('allocation', [('cc_allocation', mid(e, 'CostCentre', 'CC_Platforms_Inc_01'), mid(e, 'CostCentre', 'CC_Platforms_Inc_03'), 1)])
    v = pv(e, cs, sc, p, top, paths)
    r['allocation'] = dict(v['_effects'], shared_services_moves=bool(v['allocations'].get('shared_services')),
                           definitions=v['definitions'], balances_unchanged=not v['balances'])
    # a close-calendar dependency: FX rates now wait for IC matching; the critical path grows from 28 to 31 hours
    cs = s.one("select ul.cs_open(1, 'reorg', 'close calendar', %s, %s)", (date(2026, 4, 1), admin))
    s.q("select ul.cs_add(%s, 'task_after', %s, %s)", (cs, mid(e, 'CloseTask', 'T05_FX_Rates'), mid(e, 'CloseTask', 'T04_IC_Matching'))); s.commit()
    v = pv(e, cs, sc, p, top, paths)
    w = v['workflow'].get('critical_path', {}).get('close_calendar', {})
    r['close_calendar'] = dict(v['_effects'], finish=w.get('finish'), critical_after=w.get('critical_after'),
                               ok=w.get('finish') == (28.0, 31.0), dependents=v['workflow'].get('dependents'))
    # a cycle in the close calendar is refused like any other forbidden cycle
    r['close_cycle_refused'] = refused(s, "insert into ul.link (tenant_id, link_type_id, from_member_id, to_member_id, valid, tx_from) "
                                       "values (ul.t(), ul.lt(1, 'task_after'), %s, %s, '(,)', (select max(tx) from ul.commit_log where tenant_id = ul.t()))",
                                       (mid(e, 'CloseTask', 'T01_Subledger_Cutoff'), mid(e, 'CloseTask', 'T09_Publish')), 'cycle')
    r['core_unchanged'] = same
    r['ok'] = all([r['mapping_semantic_has_no_cta_nci_cfa'], r['ownership_semantic_has_cta'], r['inherits'], r['widen_on_declare_refused']['refused'],
                   r['widen_on_update_refused']['refused'], r['too_narrow']['ok'], r['classification']['undeclared'] == [],
                   'consolidation' in r['classification']['skipped'], r['classification']['function_moves'], r['classification']['balances_unchanged'],
                   r['allocation']['undeclared'] == [], r['allocation']['shared_services_moves'], r['close_calendar']['ok'],
                   r['close_calendar']['undeclared'] == [], r['close_cycle_refused']['refused']])
    return r, s, e


if __name__ == '__main__':
    rc = 0
    for name, fn in (('reorg', reorg), ('acquisition', acquisition), ('disposal', disposal), ('reclass', reclass), ('effects', effects_rules)):
        if len(sys.argv) > 1 and name not in sys.argv[1:]:
            continue
        t0 = time.time()
        res, s, e = fn()
        if name == 'reorg':
            res['approval_rules'] = approval_rules(s, e)
        res['seconds'] = round(time.time() - t0, 1)
        res['effects'] = res.get('preview', {}).get('_effects')
        R[name] = res
        print(name, json.dumps({k: v for k, v in res.items() if k not in ('preview',)}, default=str)[:3000])
        # a preview must compute nothing it did not declare
        rc |= finish(res, f'results/t03_{name}.json',
                     extra={'nothing_undeclared': not (res['effects'] or {}).get('undeclared')})
        s.close()
    sys.exit(rc)
