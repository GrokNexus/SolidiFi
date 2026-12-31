"""Decision 131: the gateway (milestone M1.4). FastAPI over the ledger API only, run as the person signed in.

On a fresh tenant with plan data and an Opex form: a request with no session is refused; the development sign-in
picks a person; a grid page, the valid members of a cell, a submit, a retry with the same request id (same commit),
a stale submit (refused, with the cell it names), an explanation and the change feed all go through the gateway's
own login with a signed identity per transaction. No float leaves the gateway, a forged session is refused, the
development sign-in is off unless configured, and api/openapi.json is the contract the app serves. Synthetic data."""
import sys, os, json, uuid, time
sys.path.insert(0, os.environ.get('UL_ROOT', '.'))
sys.path.insert(0, os.path.join(os.path.dirname(os.environ.get('UL_ROOT', '.')) or '..', 'api'))
from tests.common import *
from tests.t01_dayone import OUT
from tests.t14_ledger_api import su
from tests.t18_capability_gaps import plan_data
from ulp.pack import Loader
from ulp.db import PG
from fastapi.testclient import TestClient
from solidifi_api.app import Settings, create_app, openapi_text

RESULTS = 'results'
# Decision 147: a grid with a context, hierarchy rows and the same writable accounts as the form (the browser opens it too)
OPEX_TREE = dict(kind='grid', code='opex_tree', title='Opex by cost centre', source='ledger', scenarios=['Plan'],
                 **{'from': 'FY2026 P01', 'to': 'FY2026 P03'},
                 context=[{'dim': 'Entity', 'select': 'OpsUS', 'set': 'idescendants(TOTAL)'}, {'dim': 'Scenario', 'select': 'Plan'}],
                 rows=[{'dim': 'CostCentre', 'set': 'idescendants(CCG_OpsUS)', 'expand': 'collapsed'},
                       {'dim': 'Account', 'set': 'idescendants(Operating_Expense)', 'expand': 'all'}],
                 columns=['Period'], writable={'model': 'Opex', 'accounts': ['Rent', 'Other_Opex']})
API = os.path.join(os.path.dirname(os.path.abspath(os.environ.get('UL_ROOT', '.'))), 'api')


def floats(x):
    if isinstance(x, float):
        return 1
    if isinstance(x, dict):
        return sum(floats(v) for v in x.values())
    if isinstance(x, list):
        return sum(floats(v) for v in x)
    return 0


def seed(name='gateway', web_dist=None):
    """A tenant with plan data, the Opex form, the gateway's login and key, and the Planner and Approver bound to it.
    Also used by api/dev_server.py for the browser test. Returns the session, the settings and the cost centres."""
    s, e, g, same, L = build(name, OUT, clearance='restricted')
    e = Engine(s)
    plan_data(s, e)
    e = Engine(s)
    P = {n: s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (n,)) for n in ('Admin', 'Planner', 'Approver')}
    La = Loader(s, actor=P['Admin']); La.app = 1
    La.apply({'links': [{'type': 'entity_controller', 'from': 'TOTAL', 'to': 'Approver'}, {'type': 'entity_controller', 'from': 'OpsUS', 'to': 'Planner'}],
              'definitions': [dict(kind='grid', code='opex_form', source='ledger', scenarios=['Plan'], **{'from': 'FY2026 P07', 'to': 'FY2026 P07'},
                                   rows=['Entity', 'CostCentre', 'Account'], columns='Period', filters={'Entity': ['OpsUS']},
                                   writable={'model': 'Opex', 'accounts': ['Rent', 'Other_Opex']}), OPEX_TREE]}, 'gateway form')
    s.commit()
    s.q("select ul.derive_security(1, %s)", (e.pend[e.pid['FY2026 P06']],)); s.commit()
    s.q("update ul.principal set clearance = 'restricted' where tenant_id = ul.t() and principal_id = %s", (P['Approver'],)); s.commit()
    # the gateway's login and key, and two people reached only through it (no database role of their own)
    a0 = su()
    tag = str(s.tenant)[:6]
    gw, secret = f'gw_{tag}', os.urandom(32)
    a0.execute(f'drop role if exists {gw}'); a0.execute(f'create role {gw} login in role ledger_gateway')
    a0.execute("insert into ul.gateway_key (key_id, gateway_login, secret) values (%s, %s, %s)", ('k_' + gw, gw, secret))
    logins = {}
    for n_ in ('Planner', 'Approver'):
        ln = f'web_{n_.lower()}_{tag}'
        a0.execute("insert into ul.login_binding (login_name, tenant_id, principal_id, may_approve) values (%s, %s, %s, %s)", (ln, s.tenant, P[n_], n_ == 'Approver'))
        logins[n_] = ln
    pg = f"host={PG['host']} port={PG['port']} dbname={PG['dbname']}"
    st = Settings(pg=pg, gateway_login=gw, key_id='k_' + gw, secret=secret, session_secret=os.urandom(32), dev_logins=logins)
    st.web_dist = web_dist
    ccs = sorted(r[0] for r in s.q("""select m.code from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                                      where m.tenant_id = ul.t() and d.code = 'CostCentre' and m.code like 'CC_OpsUS_%%'"""))
    return s, st, ccs


def main():
    R = {}
    s, st, ccs = seed()
    pg, gw, secret, logins = st.pg, st.gateway_login, st.secret, st.dev_logins
    app = create_app(st)
    pl, ap = TestClient(app), TestClient(app)
    line = lambda acc, cc, amt: dict(scenario='Plan', period='FY2026 P07', entity='OpsUS', account=acc, dims={'CostCentre': cc}, amount=amt)

    G = R['gateway'] = {}
    r0 = pl.get('/v1/grids/opex_form')
    G['no_session_refused'] = r0.status_code == 401 and r0.json()['message'] == 'not signed in' and bool(r0.headers.get('x-request-id'))
    G['unknown_person_refused'] = pl.post('/v1/dev/sign-in', json={'person': 'Nobody'}).status_code == 422
    G['planner_signs_in'] = pl.post('/v1/dev/sign-in', json={'person': 'Planner'}).json()['person'] == 'Planner'
    ap.post('/v1/dev/sign-in', json={'person': 'Approver'})
    G['me'] = pl.get('/v1/me').json()['person'] == 'Planner'
    page = pl.get('/v1/grids/opex_form').json()
    rows = page['rows']
    read_at = rows[0]['as_of_tx'] if rows else None
    G['grid_read'] = dict(rows=len(rows), columns=page['columns'], ok=bool(rows) and {'row_key', 'cells', 'as_of_tx', 'cell_states'} <= set(page['columns'])
                          and all(r['row_key']['Entity'] == 'OpsUS' for r in rows))
    vm = pl.get('/v1/valid-members', params=dict(period='FY2026 P07', dimension='CostCentre',
                                                 cell=json.dumps({'Entity': 'OpsUS', 'Account': 'Rent'}))).json()
    G['valid_members'] = dict(n=len(vm['rows']), ok=len(vm['rows']) > 0)
    before = {(r['row_key']['CostCentre'], r['row_key']['Account']): r['cells'] for r in rows}.get((ccs[1], 'Rent'), {}).get('FY2026 P07')
    rq = str(uuid.uuid4())
    r1 = pl.post('/v1/grids/opex_form/submit', json=dict(request_id=rq, cells=[line('Rent', ccs[1], 321_00)], read_at=read_at))
    c1 = r1.json().get('commit')
    G['submit'] = dict(status=r1.status_code, commit=c1, ok=r1.status_code == 200 and isinstance(c1, int) and c1 > (read_at or 0))
    r2 = pl.post('/v1/grids/opex_form/submit', json=dict(request_id=rq, cells=[line('Rent', ccs[1], 321_00)], read_at=read_at))
    G['retry_same_commit'] = r2.status_code == 200 and r2.json()['commit'] == c1
    # someone else changes the second cell; a submit read before that is refused and names the cell
    r3 = ap.post('/v1/grids/opex_form/submit', json=dict(request_id=str(uuid.uuid4()), read_at=c1, cells=[line('Rent', ccs[0], 7_00)]))
    r4 = pl.post('/v1/grids/opex_form/submit', json=dict(request_id=str(uuid.uuid4()), read_at=c1,
                                                        cells=[line('Other_Opex', ccs[0], 1_00), line('Rent', ccs[0], 9_00)]))
    p4 = r4.json()
    G['stale_refused_names_cell'] = dict(other=r3.status_code, status=r4.status_code, problem=p4,
                                         ok=r3.status_code == 200 and r4.status_code == 409 and 'conflict' in p4['message'] and p4['line'] == 2)
    r5 = pl.post('/v1/grids/opex_form/submit', json=dict(request_id=str(uuid.uuid4()), read_at=c1, cells=[line('Travel_Expense', ccs[0], 5_00)]))
    G['not_writable_refused'] = dict(status=r5.status_code, problem=r5.json(), ok=r5.status_code in (403, 409, 422) and bool(r5.json().get('message')))
    G['bad_request_validated'] = pl.post('/v1/grids/opex_form/submit', json=dict(request_id='not-a-uuid', cells=[])).status_code == 422
    ex = pl.get('/v1/explain', params=dict(scenario='Plan', period='FY2026 P07',
                                           cell=json.dumps({'Entity': 'OpsUS', 'CostCentre': ccs[1], 'Account': 'Rent'}))).json()
    G['explain'] = dict(n=len(ex['rows']), columns=ex['columns'], ok=len(ex['rows']) >= 1)
    ch = pl.get('/v1/changes', params=dict(after=read_at or 0)).json()
    G['changes_has_my_commit'] = any(r.get('tx') == c1 for r in ch['rows'])
    page2 = pl.get('/v1/grids/opex_form').json()
    cell = {(r['row_key']['CostCentre'], r['row_key']['Account']): r['cells'] for r in page2['rows']}
    after = cell.get((ccs[1], 'Rent'), {}).get('FY2026 P07')
    # a form line is an input claim: it adds to what the cell held (the screen sends the difference from what it read)
    G['reread_shows_the_saved_value'] = dict(before=before, after=after, ok=after == (before or 0) + 321_00)
    # decisions 147 to 149: the application's model, members, any grid's view, a save by new values, a spread
    md = pl.get('/v1/model').json()
    G['model'] = dict(grids=[g['code'] for g in md['grids']], ok='opex_tree' in [g['code'] for g in md['grids']] and md['units']['USD']['scale'] == 2)
    mb = pl.get('/v1/members', params=dict(dimension='CostCentre', parent='CCG_OpsUS')).json()
    # decision 185: a tree exports as JSON or CSV, parent-child or by level, and a file comes back as one change request
    ej = pl.get('/v1/trees/cc_rollup/export', params=dict(date='2026-06-30'))
    ec = pl.get('/v1/trees/cc_rollup/export', params=dict(date='2026-06-30', format='csv'))
    el = pl.get('/v1/trees/cc_rollup/export', params=dict(date='2026-06-30', layout='levels', format='csv'))
    tree_rows_ = ej.json().get('rows', [])
    leaf = next((r for r in tree_rows_ if r['member'] == ccs[0]), None)
    other_grp = next((r['member'] for r in tree_rows_ if r['member'].startswith('CCG') and leaf and r['member'] != leaf['parent']), None)
    body = 'member,parent\n' + '\n'.join(f"{r['member']},{(other_grp if r['member'] == ccs[0] else r['parent']) or ''}" for r in tree_rows_)
    im = pl.post('/v1/trees/cc_rollup/import', json=dict(date='2026-07-01', title='Move one cost centre', csv=body))
    G['trees_export_and_import'] = dict(export=ej.status_code, csv=ec.headers.get('content-type'), levels_head=el.text.splitlines()[0] if el.status_code == 200 else el.status_code,
                                        imported=im.json() if im.status_code == 200 else im.text[:200],
                                        ok=ej.status_code == 200 and ec.text.startswith('member,parent,label') and el.text.startswith('level_1')
                                        and im.status_code == 200 and im.json().get('changes') == 1 and im.json().get('moved') == [ccs[0]])
    # dimensions step DH5: the Structure workspace's dimension list, a member's page and a compare of two dates
    sd = pl.get('/v1/structure/dimensions', params=dict(date='2026-06-30'))
    cc_dim = next((d for d in (sd.json() if sd.status_code == 200 else []) if d['code'] == 'CostCentre'), {})
    mp = pl.get(f'/v1/dimensions/CostCentre/members/{ccs[0]}', params=dict(date='2026-06-30'))
    mpj = mp.json() if mp.status_code == 200 else {}
    cc_tree = next((x for x in mpj.get('trees', []) if x['tree'] == 'cc_rollup'), {})
    cp = pl.get('/v1/trees/cc_rollup/compare', params={'from': '2026-01-01', 'to': '2026-06-30'})
    ilinks = pl.get(f"/v1/change-sets/{im.json().get('change_set')}").json().get('links', []) if im.status_code == 200 else []
    G['a_structure_request_shows_its_staged_links'] = dict(links=ilinks, ok=sorted(l['op'] for l in ilinks) == ['add', 'end']
                                                           and {l['member'] for l in ilinks} == {ccs[0]}
                                                           and next(l['parent'] for l in ilinks if l['op'] == 'add') == other_grp)
    G['structure_workspace_reads'] = dict(
        dims=sd.status_code, trees=[x['code'] for x in cc_dim.get('trees', [])], member=mp.status_code, parent=cc_tree.get('parent'),
        requests=[r['title'] for r in mpj.get('requests', [])], compare=cp.status_code,
        missing=pl.get('/v1/dimensions/CostCentre/members/NoSuchCC').json(),
        ok=sd.status_code == 200 and 'cc_rollup' in [x['code'] for x in cc_dim.get('trees', [])] and cc_dim.get('members', 0) >= len(ccs)
           and mp.status_code == 200 and cc_tree.get('parent') == (leaf or {}).get('parent') and 'Move one cost centre' in [r['title'] for r in mpj.get('requests', [])]
           and cp.status_code == 200 and isinstance(cp.json().get('rows'), list)
           and 'is not a member of CostCentre' in pl.get('/v1/dimensions/CostCentre/members/NoSuchCC').json().get('message', ''))
    # decision 207: a grid read through the imported (unapplied) request names it and moves the cost centre's total
    lv = pl.post('/v1/grids/opex_tree/view', json={'expanded': {'CostCentre': ['CCG_OpsUS']}, 'from': 'FY2026 P07', 'to': 'FY2026 P07',
                                                   'lens': {'with': [im.json().get('change_set')]}}) if im.status_code == 200 else None
    lkeys = {r['key']['CostCentre'] for r in lv.json().get('rows', [])} if lv is not None and lv.status_code == 200 else set()
    G['a_grid_through_a_lens'] = dict(status=lv.status_code if lv is not None else None, with_=(lv.json().get('structure') or {}).get('with') if lv is not None else None,
        ok=lv is not None and lv.status_code == 200 and [w['title'] for w in lv.json()['structure']['with']] == ['Move one cost centre']
           and ccs[0] not in lkeys and 'CCG_OpsUS' in lkeys)
    # decision 208: today against the request: after and change per cell, and how many cells change
    cv_ = pl.post('/v1/grids/opex_tree/view', json={'expanded': {'CostCentre': ['CCG_OpsUS']}, 'from': 'FY2026 P07', 'to': 'FY2026 P07',
                                                    'compare': {'with': [im.json().get('change_set')]}}) if im.status_code == 200 else None
    cj = cv_.json() if cv_ is not None and cv_.status_code == 200 else {}
    G['today_against_a_request'] = dict(status=cv_.status_code if cv_ is not None else None, changed=(cj.get('compare') or {}).get('cells_changed'),
        ok=bool(cj.get('compare')) and len(cj['compare']['after']) == len(cj['values']) and cj['compare']['cells_changed'] > 0
           and ccs[0] in {r['key']['CostCentre'] for r in cj['rows']})
    # decision 225: one selector language; a broken one is refused with its fault named
    ms = pl.get('/v1/members/select', params=dict(dimension='CostCentre', expr='leaf and ancestor = CCG_OpsUS', date='2026-06-30'))
    mb_ = pl.get('/v1/members/select', params=dict(dimension='CostCentre', expr='leaf and', date='2026-06-30'))
    G['members_by_selector'] = dict(status=ms.status_code, got=[r['member'] for r in ms.json().get('rows', [])][:6], broken=mb_.json(),
                                    ok=ms.status_code == 200 and [r['member'] for r in ms.json()['rows']] == sorted(r['member'] for r in tree_rows_ if r['parent'] == 'CCG_OpsUS')
                                       and mb_.status_code == 422 and 'missing at its end' in mb_.json().get('message', ''))
    # decision 215: one operation through the gateway, previewed in the change set
    oc = pl.post('/v1/change-sets', json=dict(kind='structure', title='Move by selector', effective='2026-08-01')).json().get('change_set')
    op = pl.post(f'/v1/change-sets/{oc}/operations', json=dict(dimension='CostCentre', selector=f'member({ccs[3]})',
                                                               action={'move_under': {'parent': other_grp, 'tree': 'cc_rollup'}}))
    opv = pl.get(f'/v1/change-sets/{oc}').json()
    G['an_operation_through_the_gateway'] = dict(status=op.status_code, result=op.json(), operations=opv.get('operations'),
        ok=op.status_code == 200 and op.json().get('matched') == 1 and (opv.get('operations') or [{}])[0].get('matched') == 1
           and sorted(l['op'] for l in opv.get('links', [])) == ['add', 'end'])
    # decision 226: a member added in two open requests is a warning at submit, acknowledged and listed in my issues
    w1 = pl.post('/v1/change-sets', json=dict(kind='catalogue', title='Team one', effective='2026-08-01')).json().get('change_set')
    w2 = pl.post('/v1/change-sets', json=dict(kind='catalogue', title='Team two', effective='2026-08-01')).json().get('change_set')
    for w in (w1, w2):
        pl.post(f'/v1/change-sets/{w}/items', json=dict(kind='member', op='add', key={'dim': 'CostCentre', 'code': 'CC_GW_TEAM'}, after={'state': 'active'}))
    f1 = pl.get(f'/v1/change-sets/{w1}').json().get('findings', [])
    mi1 = pl.get('/v1/my-issues').json()
    ak = pl.post(f'/v1/change-sets/{w1}/findings/1/duplicate_code/acknowledge', params=dict(note='checked with the other team'))
    mi2 = pl.get('/v1/my-issues').json()
    G['findings_acknowledged_and_my_issues'] = dict(findings=f1, ack=ak.status_code, before=len(mi1.get('rows', [])), after=len(mi2.get('rows', [])),
        ok=[(f['check_code'], f['severity']) for f in f1] == [('duplicate_code', 'warn')] and ak.status_code == 200
           and len(mi2['rows']) == len(mi1['rows']) - 1 and any(r['title'] == 'Team two' for r in mi2['rows']))
    # decision 184: the picker asks for a label set and a date; a dimension without that set gives no label
    ml = pl.get('/v1/members', params=dict(dimension='CostCentre', parent='CCG_OpsUS', labels='name', date='2026-06-30'))
    G['members_take_a_label_set'] = dict(status=ml.status_code, columns=ml.json().get('columns'),
                                         ok=ml.status_code == 200 and 'label' in ml.json().get('columns', []) and len(ml.json().get('rows', [])) == len(mb.get('rows', [])))
    ls1, ls2 = pl.put('/v1/me/label-set', params={'set': 'no_such_set'}), pl.put('/v1/me/label-set')
    G['a_readers_label_set_is_checked_and_cleared'] = dict(unknown=ls1.status_code, cleared=ls2.status_code,
                                                           ok=ls1.status_code == 422 and ls2.status_code == 200 and ls2.json() == {'label_set': None})
    mm = pl.get('/v1/members/match', params=dict(dimension='CostCentre', code=ccs[0].upper()))
    G['match_candidates_before_an_add'] = dict(status=mm.status_code, rows=mm.json().get('rows'),
        ok=mm.status_code == 200 and mm.json()['columns'] == ['member', 'label', 'score', 'reasons'] and [r['member'] for r in mm.json()['rows']] == [ccs[0]])
    cd = pl.get('/v1/trees/cc_rollup/members/CCG_OpsUS/certification')
    cf = pl.post('/v1/trees/cc_rollup/members/CCG_OpsUS/certification', params={'answer': 'attested'})
    cr = pl.post('/v1/consumers/no_such_consumer/runs')
    G['certification_and_consumers_through_the_gateway'] = dict(diff=cd.status_code, certify=cf.status_code, certify_says=cf.text[:200], run=cr.status_code,
        ok=cd.status_code == 200 and cd.json()['columns'] == ['area', 'member', 'change', 'tx', 'request', 'approved_by']
           and (cf.status_code == 200 or (cf.status_code == 422 and 'owner' in cf.text)) and cr.status_code == 422)
    G['members'] = dict(got=[r['code'] for r in mb['rows']], ok=[r['code'] for r in mb['rows']] == ccs[:4] and mb['columns'][0] == 'code')
    v1 = pl.post('/v1/grids/opex_tree/view', json={'expanded': {'CostCentre': ['CCG_OpsUS']}}).json()
    keys = [(r['key']['CostCentre'], r['key']['Account']) for r in v1['rows']]
    G['view'] = dict(rows=len(keys), ok=('CCG_OpsUS', 'Rent') in keys and (ccs[0], 'Rent') in keys and len(v1['values']) == len(keys)
                     and all(v is None or isinstance(v, str) for row in v1['values'] for v in row) and v1['axes']['rows'] == ['CostCentre', 'Account'])
    at = v1['as_of_tx']
    ctx = {'Entity': 'OpsUS', 'Scenario': 'Plan'}
    cell = lambda cc, v: {'row': {'CostCentre': cc, 'Account': 'Rent', 'Unit': 'USD'}, 'column': {'Period': 'FY2026 P01'}, 'value': v}
    r6 = pl.post('/v1/grids/opex_tree/cells', json=dict(request_id=str(uuid.uuid4()), read_at=at, context=ctx, cells=[cell(ccs[2], '4444400')]))
    v2 = pl.post('/v1/grids/opex_tree/view', json={'expanded': {'CostCentre': ['CCG_OpsUS']}}).json()
    got = {(r['key']['CostCentre'], r['key']['Account']): vals for r, vals in zip(v2['rows'], v2['values'])}.get((ccs[2], 'Rent'), [None])[0]
    G['save_by_value'] = dict(status=r6.status_code, got=got, ok=r6.status_code == 200 and got == '4444400')
    r7 = pl.post('/v1/grids/opex_tree/cells', json=dict(request_id=str(uuid.uuid4()), read_at=at, context=ctx, cells=[cell(ccs[3], '1'), cell(ccs[2], '5')]))
    G['save_by_value_stale_names_cell'] = dict(status=r7.status_code, problem=r7.json(), ok=r7.status_code == 409 and r7.json()['line'] == 2)
    # decision 164: the conflict carries, per cell, what was read, what is there now, the value sent and who changed it
    k7 = (r7.json().get('detail') or {}).get('conflicts') or [{}]
    G['conflict_shows_both_numbers'] = dict(got=k7, ok=len(k7) == 1 and k7[0].get('cell') == 2 and k7[0].get('now') == '4444400'
                                        and k7[0].get('yours') == '5' and k7[0].get('changed_by') == 'Planner' and 'hidden' not in k7[0]
                                        and k7[0].get('row', {}).get('CostCentre') == ccs[2] and r7.json()['detail'].get('now_at', 0) >= at)
    # decision 163: every write route that takes values names the commit it was read at
    G['write_routes_name_a_read_commit'] = dict(
        cells=pl.post('/v1/grids/opex_tree/cells', json=dict(request_id=str(uuid.uuid4()), context=ctx, cells=[cell(ccs[3], '1')])).status_code,
        submit=pl.post('/v1/grids/opex_form/submit', json=dict(request_id=str(uuid.uuid4()), cells=[line('Rent', ccs[0], 1_00)])).status_code)
    G['write_routes_name_a_read_commit']['ok'] = set(G['write_routes_name_a_read_commit'].values()) == {422}
    # decision 154: a cell sent empty reads missing again, never 0
    r9 = pl.post('/v1/grids/opex_tree/cells', json=dict(request_id=str(uuid.uuid4()), read_at=v2['as_of_tx'], context=ctx, cells=[cell(ccs[2], None)]))
    v4 = pl.post('/v1/grids/opex_tree/view', json={'expanded': {'CostCentre': ['CCG_OpsUS']}}).json()
    got9 = {(r['key']['CostCentre'], r['key']['Account']): vals for r, vals in zip(v4['rows'], v4['values'])}.get((ccs[2], 'Rent'), ['absent'])[0]
    G['save_empty_reads_missing'] = dict(status=r9.status_code, got=got9, ok=r9.status_code == 200 and got9 is None)
    # decisions 155 and 156: a form lists the rows it can take; each member names the totals it adds into
    G['view_lists_empty_rows_and_ancestors'] = dict(empty_rows=v4.get('empty_rows'),
        ok=v4.get('empty_rows') == 'shown' and any(r['nodes'].get('CostCentre', {}).get('up') == {'CCG_OpsUS': 1} for r in v4['rows']))
    # decision 175: the structure argument goes through the gateway and the page names it
    vs = pl.post('/v1/grids/opex_tree/view', json={'structure': 'as_was'})
    vb = pl.post('/v1/grids/opex_tree/view', json={'structure': 'sometimes'})
    G['view_takes_a_structure'] = dict(status=vs.status_code, structure=vs.json().get('structure'), wrong=vb.status_code,
                                       ok=vs.status_code == 200 and vs.json().get('structure', {}).get('basis') == 'as_was' and vb.status_code == 422)
    # decision 165 (WP1): a spread is a preview that books nothing; the values go through the one door with the read commit
    v0 = pl.post('/v1/grids/opex_tree/view', json={}).json()
    pcell = dict(scenario='Plan', period='FY2026 P02', entity='OpsUS', account='Rent', dims={'CostCentre': 'CCG_OpsUS'}, over='CostCentre')
    r8 = pl.post('/v1/grids/opex_tree/spread-preview', json=dict(total='1000000', cell=pcell, holds=[ccs[0]]))
    pv = r8.json()
    v1b = pl.post('/v1/grids/opex_tree/view', json={}).json()
    leaves = pv.get('leaves', [])
    held = [x for x in leaves if x.get('kept') == 'held']
    G['spread_preview_books_nothing'] = dict(status=r8.status_code, held=held, ok=r8.status_code == 200 and v1b.get('as_of_tx') == v0.get('as_of_tx')
        and len(held) == 1 and held[0]['member'] == ccs[0] and held[0]['new'] == held[0]['now']
        and sum(int(x['new']) for x in leaves) == 1000000)
    moved = [x for x in leaves if not x.get('kept') and x['new'] != x['now']]
    spread_cells = [{'row': {'CostCentre': x['member'], 'Account': 'Rent', 'Unit': 'USD'}, 'column': {'Period': 'FY2026 P02'}, 'value': x['new']} for x in moved]
    # a leaf another save changed after the preview was read is a conflict at the spread's save (decision 165), not a rescale
    other = pl.post('/v1/grids/opex_tree/cells', json=dict(request_id=str(uuid.uuid4()), read_at=v1b['as_of_tx'], context=ctx,
                    cells=[dict(spread_cells[0], value='777')]))
    stale = pl.post('/v1/grids/opex_tree/cells', json=dict(request_id=str(uuid.uuid4()), read_at=v0['as_of_tx'], context=ctx, cells=spread_cells))
    G['spread_after_a_child_changed_is_a_conflict'] = dict(other=other.status_code, stale=stale.status_code, ok=other.status_code == 200 and stale.status_code == 409)
    now_at = pl.post('/v1/grids/opex_tree/view', json={}).json()['as_of_tx']
    sv = pl.post('/v1/grids/opex_tree/cells', json=dict(request_id=str(uuid.uuid4()), read_at=now_at, context=ctx, cells=spread_cells))
    v3 = pl.post('/v1/grids/opex_tree/view', json={}).json()
    grp = {(r['key']['CostCentre'], r['key']['Account']): dict(zip([c['key']['Period'] for c in v3['columns']], vals)) for r, vals in zip(v3['rows'], v3['values'])}
    G['spread_from_the_group'] = dict(status=sv.status_code, got=grp.get(('CCG_OpsUS', 'Rent'), {}).get('FY2026 P02'),
                                      ok=sv.status_code == 200 and grp.get(('CCG_OpsUS', 'Rent'), {}).get('FY2026 P02') == '1000000')
    ac = lambda cc: dict(scenario='Plan', period='FY2026 P02', entity='OpsUS', account='Rent', dims={'CostCentre': cc})
    held_cc = held[0]['member'] if held else ccs[0]
    mv = [x['member'] for x in moved]
    ad = pl.post('/v1/grids/opex_tree/adjust-preview', json=dict(cells=[ac(mv[0]), ac(mv[1]), dict(ac(ccs[2]), period='FY2026 P01')], op='percent', value='10', holds=[1])).json()
    G['adjust_unknown_member_refused'] = pl.post('/v1/grids/opex_tree/adjust-preview', json=dict(cells=[ac('CC_NONE')], op='amount', value='5')).status_code == 422
    now0 = int(ad['cells'][0]['now']) if ad.get('cells') else 0
    G['adjust_preview'] = dict(cells=ad.get('cells'), ok=len(ad.get('cells', [])) == 3
        and int(ad['cells'][0]['new']) == now0 + round(now0 / 10) and ad['cells'][1]['kept'] == 'held' and ad['cells'][1]['new'] == ad['cells'][1]['now']
        and ad['cells'][2]['kept'] == 'holds nothing' and ad['cells'][2]['new'] is None)
    G['adjust_needs_a_number'] = pl.post('/v1/grids/opex_tree/adjust-preview', json=dict(cells=[ac(mv[0])], op='percent', value='ten')).status_code == 422
    G['spread_total_must_be_whole'] = pl.post('/v1/grids/opex_tree/spread-preview', json=dict(total='1.5', cell={})).status_code == 422
    G['no_float_leaves'] = floats([page, page2, vm, ex, ch, md, mb, v1, v2, v3, v4]) == 0
    # decision 201: the catalogue routes (kinds, search, health), as the person signed in
    kinds = pl.get('/v1/catalogue/kinds').json()
    found = pl.get('/v1/catalogue/search', params=dict(q='debtors')).json()
    health = pl.get('/v1/catalogue/health')
    G['catalogue_kinds'] = dict(n=len(kinds.get('rows', [])), ok=len(kinds.get('rows', [])) == 19 and kinds['rows'][0].get('fields') is not None)
    G['catalogue_search_by_synonym'] = dict(top=found.get('rows', [{}])[:1], ok=found.get('rows', [{}])[0].get('code') == 'Receivables')
    G['catalogue_health_lists_findings'] = dict(status=health.status_code, ok=health.status_code == 200 and isinstance(health.json().get('rows'), list))
    G['catalogue_search_needs_words'] = pl.get('/v1/catalogue/search', params=dict(q='')).status_code == 422
    # decisions 201 and 203 (C4): a change set through the API. The planner drafts a meaning and submits; the planner
    # cannot approve their own; the approver approves the fingerprint they previewed; a stale fingerprint is refused
    o = pl.post('/v1/change-sets', json=dict(kind='catalogue', title='Receivables meaning'))
    cs = o.json().get('change_set')
    it = pl.post(f'/v1/change-sets/{cs}/items', json=dict(kind='meaning', op='set', key={'dim': 'Account', 'code': 'Receivables'},
                 after={'description': 'Money customers owe us for invoiced sales', 'synonyms': ['debtors', 'AR'], 'owner': 'Controller',
                        'example': 'An invoice of 1,000 unpaid at month end'}))
    pv = pl.get(f'/v1/change-sets/{cs}').json()
    sub = pl.post(f'/v1/change-sets/{cs}/submit')
    own = pl.post(f'/v1/change-sets/{cs}/approve', json=dict(fingerprint=pv.get('fingerprint', '0' * 64)))
    stale = ap.post(f'/v1/change-sets/{cs}/approve', json=dict(fingerprint='0' * 64))
    pv2 = ap.get(f'/v1/change-sets/{cs}').json()
    ok_ap = ap.post(f'/v1/change-sets/{cs}/approve', json=dict(fingerprint=pv2.get('fingerprint', '')))
    applied = ap.post(f'/v1/change-sets/{cs}/apply')
    after = ap.get(f'/v1/change-sets/{cs}').json()
    G['change_set_through_api'] = dict(open=o.status_code, item=it.status_code, items=len(pv.get('items', [])), submit=sub.status_code,
        own=own.status_code, stale=stale.status_code, approve=ok_ap.status_code, apply=applied.status_code, status=after.get('status'),
        ok=o.status_code == 200 and it.json().get('item') == 1 and len(pv.get('items', [])) == 1 and sub.status_code == 200
           and own.status_code >= 400 and stale.status_code >= 400 and 'preview again' in stale.json().get('message', '')
           and ok_ap.status_code == 200 and applied.status_code == 200 and after.get('status') == 'applied')
    mg = pl.get('/v1/models/Opex').json()
    mcs = pl.post('/v1/change-sets', json=dict(kind='model', title='Opex as read')).json().get('change_set')
    same = pl.post(f'/v1/change-sets/{mcs}/model', json=dict(document=mg.get('document', {}), read_hash=mg.get('hash', '')))
    stale = pl.post(f'/v1/change-sets/{mcs}/model', json=dict(document=mg.get('document', {}), read_hash='0' * 64))
    G['model_document_through_api'] = dict(measures=len(mg.get('document', {}).get('measures', [])), same=same.json(), stale=stale.status_code,
        ok=len(mg.get('document', {}).get('measures', [])) > 0 and same.json().get('item') == 0 and stale.status_code == 409)
    tray = ap.get('/v1/change-sets').json().get('rows', [])
    G['change_tray_lists_open_sets'] = dict(n=len(tray), ok=any(r['change_set'] == mcs and r['status'] == 'draft' for r in tray)
                                            and not any(r['change_set'] == cs for r in tray))
    # milestone M1.6: Salaries in Opex is received from Workforce; Explain names the contract and the positions behind it
    xr = pl.get('/v1/explain-received', params=dict(scenario='Plan', period='FY2026 P01',
                cell=json.dumps({'Entity': 'OpsUS', 'Account': 'Salaries', 'CostCentre': ccs[0]})))
    xj = xr.json(); thr = xj.get('received_through', [])
    pwf = next((c for c in thr if c['contract'] == 'wf_to_opex'), {})
    # the planner is not cleared for Position (personal data): the positions are kept hidden, counted, never named
    G['received_sources_hidden_from_the_uncleared'] = dict(sources=pwf.get('sources'), ok=bool(pwf.get('sources'))
        and all(x.get('hidden') and 'member' not in x and x['members'] > 0 for x in pwf['sources']))
    xr = ap.get('/v1/explain-received', params=dict(scenario='Plan', period='FY2026 P01',
                cell=json.dumps({'Entity': 'OpsUS', 'Account': 'Salaries', 'CostCentre': ccs[0]})))
    xj = xr.json(); thr = xj.get('received_through', [])
    wf = next((c for c in thr if c['contract'] == 'wf_to_opex'), {})
    G['received_cell_explained'] = dict(status=xr.status_code, message=xj.get('message'), contracts=[c['contract'] for c in thr], sources=len(wf.get('sources', [])),
        ok=xr.status_code == 200 and bool(wf) and wf.get('from_model') == 'Workforce' and len(wf.get('sources', [])) > 0
           and all(x['member'].startswith('POS_') and x['account'] == 'Salaries' and x['link_weight'] is not None for x in wf['sources']))
    xd = pl.get('/v1/explain-received', params=dict(scenario='Plan', period='FY2026 P06', cell=json.dumps({'Entity': 'OpsUS', 'Account': 'Depreciation'}))).json()
    cx = next((c for c in xd.get('received_through', []) if c['contract'] == 'capex_to_opex'), {})
    # Depreciation is received from Capex over 36 months; this tenant books no Capex, so it names the contract and no source
    G['depreciation_names_its_contract'] = dict(timing=cx.get('timing'), sources=len(cx.get('sources', [])),
        ok=cx.get('timing') == 'straight_line' and cx.get('from_model') == 'Capex' and all(x['timing_share'] == '1/36' for x in cx.get('sources', [])))
    G['change_set_bad_kind_refused'] = pl.post('/v1/change-sets', json=dict(kind='onboarding', title='x')).status_code == 422
    bad = TestClient(app); bad.cookies.set('solidifi_session', 'eyJsb2dpbiI6ICJ4In0=.00')
    G['forged_session_refused'] = bad.get('/v1/me').json()['person'] is None and bad.get('/v1/changes').status_code == 401
    off = TestClient(create_app(Settings(pg=pg, gateway_login=gw, key_id='k_' + gw, secret=secret, session_secret=os.urandom(32))))
    G['dev_sign_in_off_by_default'] = off.post('/v1/dev/sign-in', json={'person': 'Planner'}).status_code == 404
    wrong = TestClient(create_app(Settings(pg=pg, gateway_login=gw, key_id='k_' + gw, secret=os.urandom(32), session_secret=os.urandom(32), dev_logins=logins)))
    wrong.post('/v1/dev/sign-in', json={'person': 'Planner'})
    rw = wrong.get('/v1/grids/opex_form')
    G['wrong_gateway_secret_refused'] = dict(status=rw.status_code, ok=rw.status_code >= 400 and 'verify' in rw.json().get('message', ''))
    # milestone M1.7: section 19.10's budgets measured through the gateway (server side, this machine; the browser's
    # first paint is the browser test's). Figures, reported, not failing yet: a breach prints a warning
    def ms(f):
        t_ = time.perf_counter(); r_ = f(); return round((time.perf_counter() - t_) * 1000, 1), r_
    cold, _ = ms(lambda: TestClient(create_app(st)).post('/v1/dev/sign-in', json={'person': 'Planner'}) and None)
    fresh = TestClient(create_app(st)); fresh.post('/v1/dev/sign-in', json={'person': 'Planner'})
    first, _ = ms(lambda: fresh.post('/v1/grids/opex_tree/view', json={}))
    warm, vb = ms(lambda: fresh.post('/v1/grids/opex_tree/view', json={}))
    at = vb.json()['as_of_tx']
    sub_ms, _ = ms(lambda: (fresh.post('/v1/grids/opex_tree/cells', json=dict(request_id=str(uuid.uuid4()), read_at=at, context=ctx, cells=[cell(ccs[1], '12345')])),
                            fresh.post('/v1/grids/opex_tree/view', json={})))
    exp_ms, _ = ms(lambda: fresh.get('/v1/explain', params=dict(scenario='Plan', period='FY2026 P01', cell=json.dumps({'Entity': 'OpsUS', 'Account': 'Rent', 'CostCentre': ccs[1]}))))
    B = R['budgets'] = {'first_page_cold_ms': [first, 1000], 'page_warm_ms': [warm, 300], 'submit_to_refreshed_page_ms': [sub_ms, 1000],
                        'explain_ms': [exp_ms, 500], 'app_start_and_sign_in_ms': cold}
    over = [k for k, v in B.items() if isinstance(v, list) and v[0] > v[1]]
    B['over_budget'] = ', '.join(over) or 'none'
    if over:
        print('WARNING budgets over (milestone M1.7, warning only): ' + B['over_budget'], flush=True)
    with open(os.path.join(API, 'openapi.json')) as f:
        G['openapi_file_is_the_contract'] = f.read() == openapi_text()
    G['ok'] = all(v['ok'] if isinstance(v, dict) else v for v in G.values())
    R['pass_needs'] = 'gateway'
    return R


if __name__ == '__main__':
    t0 = time.time()
    R = main()
    R['seconds'] = round(time.time() - t0, 1)
    print(json.dumps(R, default=str)[:3000], flush=True)
    sys.exit(finish(R, f'{RESULTS}/t23_gateway.json', info=('seconds', 'pass_needs', 'budgets')))
