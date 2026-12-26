"""Decisions 147 to 149: one grid for any application (Pentatope's "1 and 2", 2026-12-26 16:59: build the configurable
grid, server first).

ledger.grid_view reads any grid definition: a context (a member the whole grid reads at, a parent meaning its leaves),
rows and columns of any of the grid's dimensions with member sets and hierarchy rows that open and close, and a pivot at
run time. Every number still comes from ledger.pivot, the one read. ledger.grid_model and ledger.members give a screen
what it needs to build a grid for any application; ledger.submit_grid saves the values a person typed (the database
works the change). Checked on the Meridian-style tenant the gateway test seeds, and on the Anthropic-style company (GPU
hours by model family and cluster) built from the default plus its pack, with no platform code for it. Every expected
value is summed here from the claims themselves. Synthetic data only."""
import sys, os, json, uuid, time
sys.path.insert(0, os.environ.get('UL_ROOT', '.'))
from tests.common import *
from tests.t14_ledger_api import su, login
from tests.t23_gateway import seed
from tests.companies import COMPANIES
from ulp.pack import Loader

RESULTS = 'results'


def logins_for(s, names, tag):
    a0 = su(); C = {}
    for n_ in names:
        pid = s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (n_,))
        # one login per person: the gateway seed bound one already (reached through the gateway); give it a database role
        ln = a0.execute("select login_name from ul.login_binding where tenant_id = %s and principal_id = %s", (s.tenant, pid)).fetchone()
        ln = ln[0] if ln else f'gv_{tag}_{n_.lower()}_{str(s.tenant)[:6]}'
        a0.execute(f'drop role if exists {ln}'); a0.execute(f'create role {ln} login in role ledger_login')
        a0.execute("insert into ul.login_binding (login_name, tenant_id, principal_id, may_approve) values (%s, %s, %s, %s) on conflict do nothing",
                   (ln, s.tenant, pid, n_ == 'Approver'))
        C[n_] = login(ln)
    return C


def view(c, grid, v=None):
    r = c.execute('select ledger.grid_view(%s, %s)', (grid, json.dumps(v or {}))).fetchone()[0]
    c.commit()
    return r


def refused(c, sql, args, needle):
    try:
        c.execute(sql, args); c.rollback()
        return dict(ok=False, got='accepted')
    except Exception as x:
        c.rollback()
        return dict(ok=needle in str(x), got=str(x).splitlines()[0][:200])


def table(p):
    """{(row key without Unit as tuple, column key as tuple): value text}"""
    out = {}
    for row, vals in zip(p['rows'], p['values']):
        rk = tuple(row['key'].get(d) for d in p['axes']['rows'])
        for col, v in zip(p['columns'], vals):
            out[(rk, tuple(col['key'].get(d) for d in p['axes']['columns']))] = v
    return out


def claims_sum(s, scenario, entities, accounts, periods, dims=None, cut=None, max_sens=None):
    """The sum of the live claims at those members, worked out here from ul.claim (retractions taken out)."""
    q = """select sum(c.amount) from ul.claim c join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id
           join ul.scenario sc on sc.tenant_id = c.tenant_id and sc.scenario_id = c.scenario_id
           join ul.member me on me.tenant_id = c.tenant_id and me.member_id = c.entity_id
           join ul.member ma on ma.tenant_id = c.tenant_id and ma.member_id = c.account_id
           where c.tenant_id = ul.t() and c.workspace_id is null and sc.code = %s and me.code = any (%s) and ma.code = any (%s) and p.label = any (%s)
             and (%s::bigint is null or c.tx <= %s)
             and (%s::text is null or ul.sensitivity_rank(c.sensitivity) <= ul.sensitivity_rank(%s))
             and not exists (select 1 from ul.claim_retraction r where r.tenant_id = c.tenant_id and r.claim_id = c.claim_id
                             and (%s::bigint is null or r.tx <= %s))"""
    args = [scenario, list(entities), list(accounts), list(periods), cut, cut, max_sens, max_sens, cut, cut]
    for dim, members in (dims or {}).items():
        slot = s.one("select slot from ul.dim where tenant_id = ul.t() and code = %s", (dim,))
        q += f" and (select code from ul.member where tenant_id = ul.t() and member_id = c.d{slot}) = any (%s)"
        args.append(list(members))
    v = s.one(q, args)
    return None if v is None else str(int(v))


def kids(s, lt, parent):
    return [r[0] for r in s.q("""select f.code from ul.link l join ul.link_type t on t.tenant_id = l.tenant_id and t.link_type_id = l.link_type_id
                                  join ul.member f on f.tenant_id = l.tenant_id and f.member_id = l.from_member_id
                                  join ul.member p on p.tenant_id = l.tenant_id and p.member_id = l.to_member_id
                                  where l.tenant_id = ul.t() and t.code = %s and p.code = %s and l.tx_to is null order by l.sort, f.code""", (lt, parent))]


def leaves(s, lt, node):
    k = kids(s, lt, node)
    return [node] if not k else [x for c in k for x in leaves(s, lt, c)]


def meridian(R):
    s, st, ccs = seed('gridview')
    C = logins_for(s, ('Planner', 'Approver'), 'm')
    pl, ap = C['Planner'], C['Approver']
    months = ['FY2026 P01', 'FY2026 P02', 'FY2026 P03']
    cc_leaves = leaves(s, 'cc_rollup', 'CCG_OpsUS')
    opex = leaves(s, 'account_rollup', 'Operating_Expense')

    # ---------------------------------------------------------------- 147: hierarchy rows, folded and opened
    T = R['tree'] = {}
    p0 = view(ap, 'opex_tree')
    t0 = table(p0)
    T['collapsed_shows_the_group_only'] = dict(rows=len(p0['rows']), ok=all(r['key']['CostCentre'] == 'CCG_OpsUS' for r in p0['rows'])
                                               and p0['rows'][0]['nodes']['CostCentre'] == dict(depth=0, leaf=False, children=True, expanded=False))
    accs = sorted({r['key']['Account'] for r in p0['rows']} - {'Operating_Expense'})
    bad = []
    for a in accs:
        for m in months:
            want = claims_sum(s, 'Plan', ['OpsUS'], [a], [m], {'CostCentre': cc_leaves})
            if t0.get((('CCG_OpsUS', a), (m,))) != want:
                bad.append((a, m, t0.get((('CCG_OpsUS', a), (m,))), want))
    T['group_row_is_the_sum_of_its_cost_centres'] = dict(accounts=accs, bad=bad[:5], ok=bool(accs) and not bad)
    bad = []
    for m in months:
        want = claims_sum(s, 'Plan', ['OpsUS'], [a for a in opex if a in accs or True], [m], {'CostCentre': cc_leaves})
        if t0.get((('CCG_OpsUS', 'Operating_Expense'), (m,))) != want:
            bad.append((m, t0.get((('CCG_OpsUS', 'Operating_Expense'), (m,))), want))
    T['parent_account_is_the_sum_of_its_leaf_accounts'] = dict(bad=bad, ok=not bad)
    p1 = view(ap, 'opex_tree', {'expanded': {'CostCentre': ['CCG_OpsUS']}})
    t1 = table(p1)
    order = []
    for r in p1['rows']:
        if r['key']['CostCentre'] not in order:
            order.append(r['key']['CostCentre'])
    T['opened_group_lists_its_children_in_order'] = dict(order=order, ok=order == ['CCG_OpsUS'] + kids(s, 'cc_rollup', 'CCG_OpsUS'))
    bad = []
    for cc in cc_leaves:
        for a in accs:
            for m in months:
                want = claims_sum(s, 'Plan', ['OpsUS'], [a], [m], {'CostCentre': [cc]})
                if t1.get(((cc, a), (m,))) != want:
                    bad.append((cc, a, m, t1.get(((cc, a), (m,))), want))
    T['each_cost_centre_equals_its_claims'] = dict(bad=bad[:5], ok=not bad)
    T['the_group_is_the_same_open_or_closed'] = all(t1.get((('CCG_OpsUS', a), (m,))) == t0.get((('CCG_OpsUS', a), (m,))) for a in accs for m in months)
    T['amounts_are_text_and_units_carry_scale'] = dict(units=p1['units'], ok=all(v is None or isinstance(v, str) for row in p1['values'] for v in row)
                                                       and p1['units'].get('USD', {}).get('scale') == 2)
    T['pinned_to_one_commit'] = p1['as_of_tx'] == s.one("select max(tx) from ul.commit_log where tenant_id = ul.t()")

    # ---------------------------------------------------------------- 147: pivot at run time and the context
    V = R['pivot_and_context'] = {}
    p2 = view(ap, 'opex_tree', {'rows': ['Account'], 'columns': ['CostCentre'], 'expanded': {'CostCentre': ['CCG_OpsUS']},
                                'from': 'FY2026 P02', 'to': 'FY2026 P02'})
    t2 = table(p2)
    bad = [(cc, a) for cc in ['CCG_OpsUS'] + cc_leaves for a in accs
           if t2.get(((a,), (cc,))) != claims_sum(s, 'Plan', ['OpsUS'], [a], ['FY2026 P02'], {'CostCentre': leaves(s, 'cc_rollup', cc)})]
    V['cost_centres_on_columns'] = dict(columns=[c['key'] for c in p2['columns']], bad=bad[:5], ok=not bad and len(p2['columns']) == 1 + len(cc_leaves))
    V['pivot_by_a_dimension_the_grid_does_not_have_refused'] = refused(ap, 'select ledger.grid_view(%s, %s)', ('opex_tree', json.dumps({'rows': ['Product']})),
                                                                       'may be pivoted only by its own dimensions')
    V['a_dimension_on_rows_and_columns_refused'] = refused(ap, 'select ledger.grid_view(%s, %s)',
                                                           ('opex_tree', json.dumps({'rows': ['Account'], 'columns': ['Account']})), 'either a row or a column')
    p3 = view(ap, 'opex_tree', {'context': {'Entity': 'S_Americas'}})
    V['a_parent_in_the_context_reads_its_leaves'] = dict(context=p3['context'], ok=table(p3) == t0 and p3['context'][0]['member'] == 'S_Americas')
    p4 = view(ap, 'opex_tree', {'context': {'Entity': 'OpsUK'}})
    V['another_entity_reads_its_own_cost_centres'] = dict(rows=len(p4['rows']), ok=len(p4['rows']) == 0)
    V['a_member_not_in_the_dimension_refused'] = refused(ap, 'select ledger.grid_view(%s, %s)', ('opex_tree', json.dumps({'context': {'Entity': 'Nowhere'}})),
                                                         'is not a member of Entity')
    V['a_scenario_not_in_the_grid_refused'] = refused(ap, 'select ledger.grid_view(%s, %s)', ('opex_tree', json.dumps({'context': {'Scenario': 'Actual'}})),
                                                      'is not in grid')
    old = view(ap, 'opex_form')
    V['a_plain_definition_reads_as_before'] = dict(rows=len(old['rows']), ok=len(old['rows']) > 0 and old['axes']['rows'] == ['Entity', 'CostCentre', 'Account'])

    # ---------------------------------------------------------------- cell states
    S = R['states'] = {}
    st1 = {}
    for row, sts in zip(p1['rows'], p1['states']):
        for col, x in zip(p1['columns'], sts):
            st1[(row['key']['CostCentre'], row['key']['Account'], col['key']['Period'])] = x
    S['a_leaf_input_cell_is_editable'] = st1.get((cc_leaves[0], 'Rent', months[0]), {}).get('editable') is True
    S['a_group_cell_is_a_total_not_typed_into'] = st1.get(('CCG_OpsUS', 'Rent', months[0]), {}) == {**st1.get(('CCG_OpsUS', 'Rent', months[0]), {}),
                                                                                                    'editable': False, 'why': 'not_at_write_grain', 'via': 'rollup'}
    S['a_parent_account_is_a_total'] = st1.get((cc_leaves[0], 'Operating_Expense', months[0]), {}).get('why') == 'not_at_write_grain'
    S['a_not_writable_account_says_why'] = st1.get((cc_leaves[0], 'Salaries', months[0]), {}).get('editable') is False

    # ---------------------------------------------------------------- hidden detail stays hidden in every total
    H = R['hidden'] = {}
    pp = view(pl, 'opex_tree', {'expanded': {'CostCentre': ['CCG_OpsUS']}})
    tp = table(pp)
    seen_accs = sorted({r['key']['Account'] for r in pp['rows']} - {'Operating_Expense'})
    bad = [m for m in months for cc in ['CCG_OpsUS'] + cc_leaves
           if tp.get(((cc, 'Operating_Expense'), (m,))) != claims_sum(s, 'Plan', ['OpsUS'], seen_accs, [m], {'CostCentre': leaves(s, 'cc_rollup', cc)})]
    H['planner_totals_hold_only_what_the_planner_sees'] = dict(planner_accounts=seen_accs, approver_accounts=accs, bad=bad[:4],
                                                               ok=not bad and 'Salaries' not in seen_accs and 'Salaries' in accs)
    H['hidden_as_of_reported'] = dict(v=pp['hidden_as_of'], ok='hidden_as_of' in pp)

    # ---------------------------------------------------------------- 148: model and members
    M = R['model_members'] = {}
    md = pl.execute('select ledger.grid_model()').fetchone()[0]; pl.commit()
    M['model'] = dict(dims=len(md['dimensions']), grids=[g['code'] for g in md['grids']],
                      ok='opex_tree' in [g['code'] for g in md['grids']] and any(d['code'] == 'CostCentre' and 'cc_rollup' in d['hierarchies'] for d in md['dimensions'])
                      and md['units']['USD']['scale'] == 2)
    ch = pl.execute("select code, parent, has_children from ledger.members('CostCentre', 'CCG_OpsUS')").fetchall(); pl.commit()
    M['children_in_order'] = dict(got=[c[0] for c in ch], ok=[c[0] for c in ch] == kids(s, 'cc_rollup', 'CCG_OpsUS') and all(c[1] == 'CCG_OpsUS' for c in ch))
    top = pl.execute("select code from ledger.members('CostCentre')").fetchall(); pl.commit()
    M['top_of_the_hierarchy'] = dict(got=[t[0] for t in top], ok='ALL_CC' in [t[0] for t in top] and 'CCG_OpsUS' not in [t[0] for t in top])
    se = pl.execute("select code, parent from ledger.members('Account', null, 'rent')").fetchall(); pl.commit()
    M['search'] = dict(got=se, ok=('Rent', 'Operating_Expense') in [tuple(x) for x in se])

    # ---------------------------------------------------------------- 149: saved by the values typed
    W = R['submit_by_value'] = {}
    ctx = {'Entity': 'OpsUS', 'Scenario': 'Plan'}
    cell = lambda cc, a, m, v: {'row': {'CostCentre': cc, 'Account': a, 'Unit': 'USD'}, 'column': {'Period': m}, 'value': v}
    at = p1['as_of_tx']
    before = t1.get(((cc_leaves[0], 'Rent'), (months[0],)))
    sub = lambda c_, cells, read_at: c_.execute('select ledger.submit_grid(%s, %s, %s, %s, %s)',
                                                (str(uuid.uuid4()), 'opex_tree', json.dumps(cells), read_at, json.dumps(ctx))).fetchone()[0]
    tx1 = sub(pl, [cell(cc_leaves[0], 'Rent', months[0], '1234567')], at); pl.commit()
    after = table(view(pl, 'opex_tree', {'expanded': {'CostCentre': ['CCG_OpsUS']}}))
    W['the_cell_reads_the_value_typed'] = dict(before=before, after=after.get(((cc_leaves[0], 'Rent'), (months[0],))), commit=tx1,
                                               ok=after.get(((cc_leaves[0], 'Rent'), (months[0],))) == '1234567'
                                               and claims_sum(s, 'Plan', ['OpsUS'], ['Rent'], [months[0]], {'CostCentre': [cc_leaves[0]]}) == '1234567')
    W['the_group_moves_with_it'] = after.get((('CCG_OpsUS', 'Rent'), (months[0],))) == claims_sum(s, 'Plan', ['OpsUS'], ['Rent'], [months[0]], {'CostCentre': cc_leaves})
    W['nothing_changed_refused'] = refused(pl, 'select ledger.submit_grid(%s, %s, %s, %s, %s)',
                                           (str(uuid.uuid4()), 'opex_tree', json.dumps([cell(cc_leaves[0], 'Rent', months[0], '1234567')]), tx1, json.dumps(ctx)),
                                           'nothing changed')
    # someone else changes the second cost centre; a save read before names the cell of this request (cell 2: cell 1 is unchanged)
    sub(ap, [cell(cc_leaves[1], 'Rent', months[0], '777')], None); ap.commit()
    W['stale_cell_named_by_its_place_in_the_request'] = refused(pl, 'select ledger.submit_grid(%s, %s, %s, %s, %s)',
        (str(uuid.uuid4()), 'opex_tree', json.dumps([cell(cc_leaves[0], 'Rent', months[0], '1234567'), cell(cc_leaves[1], 'Rent', months[0], '5')]), tx1, json.dumps(ctx)),
        'conflict: cell 2')
    W['a_total_cannot_be_typed_into'] = refused(pl, 'select ledger.submit_grid(%s, %s, %s, %s, %s)',
                                                (str(uuid.uuid4()), 'opex_tree', json.dumps([{'row': {'Account': 'Rent'}, 'column': {'Period': months[0]}, 'value': '5'}]),
                                                 None, json.dumps({'Scenario': 'Plan'})), 'spread a total')
    W['not_a_whole_number_refused'] = refused(pl, 'select ledger.submit_grid(%s, %s, %s, %s, %s)',
                                              (str(uuid.uuid4()), 'opex_tree', json.dumps([cell(cc_leaves[0], 'Rent', months[0], '12.5')]), None, json.dumps(ctx)),
                                              'whole number in minor units')
    W['an_account_the_form_does_not_write_refused'] = refused(pl, 'select ledger.submit_grid(%s, %s, %s, %s, %s)',
                                                              (str(uuid.uuid4()), 'opex_tree', json.dumps([cell(cc_leaves[0], 'Travel_Expense', months[0], '5')]), None, json.dumps(ctx)),
                                                              'not writable')
    # an earlier commit still reads as it was (decision 95 through the view)
    W['a_read_at_an_earlier_commit_is_unchanged'] = table(view(ap, 'opex_tree', {'expanded': {'CostCentre': ['CCG_OpsUS']}, 'cut': at})) == t1


def anthropic(R):
    """The same grid code on another application: GPU hours by model family and cluster (packs/anthropic_like)."""
    c = COMPANIES['anthropic_like']
    s, e, g, same, L = build('gv_anthropic', c['outline'], extension=c['ext'], ext_master=c['master'](), hook=c['hook'],
                             plants=c['plants'], base_rates=c.get('rates'))
    P = {n: s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (n,)) for n in ('Admin', 'Approver')}
    s.q("update ul.principal set clearance = 'restricted' where tenant_id = ul.t() and principal_id = %s", (P['Approver'],)); s.commit()
    La = Loader(s, actor=P['Admin']); La.app = 1
    La.apply({'links': [{'type': 'entity_controller', 'from': 'TOTAL', 'to': 'Approver'}],
              'definitions': [dict(kind='grid', code='gpu_hours', title='GPU hours by model and cluster', source='ledger', scenarios=['Actual'],
                                   **{'from': 'FY2026 P01', 'to': 'FY2026 P06'},
                                   context=[{'dim': 'Entity', 'select': 'AI_Lab_PBC'}, {'dim': 'Account', 'select': 'GPU_Hours'}, {'dim': 'Scenario', 'select': 'Actual'}],
                                   rows=[{'dim': 'Model', 'set': 'idescendants(ALL_MODELS)', 'expand': 1}],
                                   columns=[{'dim': 'Cluster', 'set': ['CL_IOWA', 'CL_OREGON', 'CL_EU']}])]}, 'gpu grid')
    s.commit()
    s.q("select ul.derive_security(1, %s)", (e.pend[e.pid['FY2026 P06']],)); s.commit()
    ap = logins_for(s, ('Approver',), 'a')['Approver']
    A = R['another_application'] = {}
    months = [r[0] for r in s.q("select label from ul.period where tenant_id = ul.t() and grain = 'period' and label between 'FY2026 P01' and 'FY2026 P06' order by starts")]
    p = view(ap, 'gpu_hours')
    t = table(p)
    shown = [r['key']['Model'] for r in p['rows']]
    A['model_family_tree_one_level_open'] = dict(rows=shown, ok=shown[:1] == ['ALL_MODELS'] and 'FRONTIER' in shown and 'MODEL_L' not in shown)
    bad = []
    for node in shown:
        for cl in ['CL_IOWA', 'CL_OREGON', 'CL_EU']:
            want = claims_sum(s, 'Actual', ['AI_Lab_PBC'], ['GPU_Hours'], months, {'Model': leaves(s, 'model_family', node), 'Cluster': [cl]})
            if t.get(((node,), (cl,))) != want:
                bad.append((node, cl, t.get(((node,), (cl,))), want))
    A['every_cell_equals_its_claims'] = dict(bad=bad[:5], cells=len(t), ok=not bad and any(v is not None for v in t.values()))
    A['hours_carry_their_own_unit'] = dict(units=p['units'], ok=set(p['units']) == {'HR'})
    p2 = view(ap, 'gpu_hours', {'expanded': {'Model': ['FRONTIER']}, 'rows': ['Cluster'], 'columns': ['Model']})
    t2 = table(p2)
    A['pivoted_and_opened_the_same_numbers'] = all(t2.get(((cl,), (node,))) == t.get(((node,), (cl,))) for node in shown for cl in ['CL_IOWA', 'CL_OREGON', 'CL_EU'])
    A['no_platform_code_for_it'] = same


def main():
    R = {}
    meridian(R)
    anthropic(R)
    return R


if __name__ == '__main__':
    t0 = time.time()
    R = main()
    R['seconds'] = round(time.time() - t0, 1)
    print(json.dumps(R, default=str)[:4000], flush=True)
    sys.exit(finish(R, f'{RESULTS}/t25_grid_view.json', info=('seconds',)))
