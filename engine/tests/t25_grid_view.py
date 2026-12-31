"""Decisions 147 to 149: one grid for any application (Pentatope's "1 and 2", 2026-12-26 16:59: build the configurable
grid, server first).

ledger.grid_view reads any grid definition: a context (a member the whole grid reads at, a parent meaning its leaves),
rows and columns of any of the grid's dimensions with member sets and hierarchy rows that open and close, and a pivot at
run time. Every number still comes from ledger.pivot, the one read. ledger.grid_model and ledger.members give a screen
what it needs to build a grid for any application; ledger.submit_grid saves the values a person typed (the database
works the change). Checked on the Meridian-style tenant the gateway test seeds, and on the Anthropic-style company (GPU
hours by model family and cluster) built from the default plus its pack, with no platform code for it. Every expected
value is summed here from the claims themselves. Synthetic data only."""
import sys, os, json, uuid, time, threading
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
    # OpsUK holds none of these cost centres, and the links do not allow them with it, so no row is offered (decision 155)
    V['another_entity_reads_its_own_cost_centres'] = dict(rows=len(p4['rows']), ok=len(p4['rows']) == 0)
    V['a_member_not_in_the_dimension_refused'] = refused(ap, 'select ledger.grid_view(%s, %s)', ('opex_tree', json.dumps({'context': {'Entity': 'Nowhere'}})),
                                                         'is not a member of Entity')
    V['a_scenario_not_in_the_grid_refused'] = refused(ap, 'select ledger.grid_view(%s, %s)', ('opex_tree', json.dumps({'context': {'Scenario': 'Actual'}})),
                                                      'is not in grid')
    # ---------------------------------------------------------------- 177: a dimension with two trees names one
    N = R['named_tree'] = {}
    adm = s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = 'Admin'")
    Ln = Loader(s, actor=adm); Ln.app = 1
    ent = lambda code, **h: dict(kind='grid', code=code, source='ledger', scenarios=['Plan'], **{'from': 'FY2026 P01', 'to': 'FY2026 P01'},
                                 context=[{'dim': 'Account', 'select': 'Rent'}, {'dim': 'Scenario', 'select': 'Plan'}],
                                 rows=[dict({'dim': 'Entity', 'set': 'idescendants(TOTAL)', 'expand': 'all'}, **h)], columns=[{'dim': 'Period'}])
    Ln.apply({'definitions': [ent('ent_unnamed'), ent('ent_mgmt', hierarchy='entity_rollup'), ent('ent_legal', hierarchy='entity_legal_rollup')]}, 'trees')
    s.commit()
    N['two_trees_and_none_named_refused'] = refused(ap, 'select ledger.grid_view(%s, %s)', ('ent_unnamed', '{}'), 'has 2 trees (entity_legal_rollup, entity_rollup)')
    pm, pg = view(ap, 'ent_mgmt'), view(ap, 'ent_legal')
    # the legal tree holds no links in the default, so it reads with nothing under TOTAL and no rows to show
    N['naming_either_tree_reads_it'] = dict(mgmt=len(pm['rows']), legal=len(pg['rows']), ok=len(pm['rows']) > 1 and 'rows' in pg and len(pg['rows']) < len(pm['rows']))
    N['a_leaf_needs_no_tree'] = dict(rows=len(view(ap, 'opex_tree', {'context': {'Entity': 'OpsUS'}})['rows']), ok=True)
    N['a_model_names_its_tree'] = s.one("""select lt.code from ul.model_dimension x join ul.model m on m.tenant_id = x.tenant_id and m.model_id = x.model_id
        join ul.dim d on d.tenant_id = x.tenant_id and d.dim_id = x.dim_id join ul.link_type lt on lt.tenant_id = x.tenant_id and lt.link_type_id = x.link_type_id
        where x.tenant_id = ul.t() and m.code = 'Opex' and d.code = 'Entity' and x.tx_to is null""") == 'entity_rollup'
    # ---------------------------------------------------------------- 179: each tree's coverage, totals drop nothing
    K = R['coverage'] = {}
    cov = lambda code: s.one("select ul.tree_coverage(link_type_id) from ul.link_type where tenant_id = ul.t() and code = %s", (code,))
    K['named_tree_complete_other_tree_partial'] = dict(entity_rollup=cov('entity_rollup'), legal=cov('entity_legal_rollup'), cc=cov('cc_rollup'),
                                                       ok=cov('entity_rollup') == 'complete' and cov('entity_legal_rollup') == 'partial'
                                                          and cov('cc_rollup') == 'partial')
    cc_root = s.one("""select m.code from ul.member m join ul.link l on l.tenant_id = m.tenant_id and l.to_member_id = m.member_id and l.tx_to is null
        where m.tenant_id = ul.t() and l.link_type_id = ul.lt(1, 'cc_rollup')
          and not exists (select 1 from ul.link p where p.tenant_id = m.tenant_id and p.from_member_id = m.member_id and p.tx_to is null
                          and p.link_type_id = l.link_type_id) order by m.code limit 1""")
    span = {'from': 'FY2026 P01', 'to': 'FY2026 P01'}
    # the Opex model names the cost-centre tree, which makes it complete (decision 179)
    Ln.apply({'members': {'CostCentre': [{'code': 'CC_ORPHAN'}]}, 'model_trees': [{'model': 'Opex', 'dim': 'CostCentre', 'tree': 'cc_rollup'}],
              'definitions': [dict(kind='grid', code='cc_all', source='ledger', scenarios=['Plan'], **span,
                                   context=[{'dim': 'Account', 'select': 'Rent'}, {'dim': 'Scenario', 'select': 'Plan'}],
                                   rows=[{'dim': 'CostCentre', 'set': f'idescendants({cc_root})', 'expand': '1', 'hierarchy': 'cc_rollup'}],
                                   columns=[{'dim': 'Period'}]),
                              dict(kind='grid', code='ent_legal_sa', source='ledger', scenarios=['Plan'], **span,
                                   context=[{'dim': 'Account', 'select': 'Rent'}, {'dim': 'Scenario', 'select': 'Plan'}],
                                   rows=[{'dim': 'Entity', 'set': 'idescendants(S_Americas)', 'expand': 'all', 'hierarchy': 'entity_legal_rollup'}],
                                   columns=[{'dim': 'Period'}])],
              'links': [{'type': 'entity_legal_rollup', 'from': 'OpsUS', 'to': 'S_Americas'}]}, 'coverage')
    s.commit()
    # a grid page leaves out rows with no numbers, so the tree the page reads is checked as ul.grid_tree builds it
    K['a_model_naming_a_tree_makes_it_complete'] = cov('cc_rollup') == 'complete'
    gt = lambda exp: s.q("""select code, depth, parent, leaves from ul.grid_tree(1, 'CostCentre', %s, %s, '2026-01-31', null)""",
                         (json.dumps({'set': f'idescendants({cc_root})', 'expand': '1', 'hierarchy': 'cc_rollup'}), json.dumps(exp)))
    g0 = gt([]); s.commit()
    un = [x for x in g0 if x[0] == 'Unassigned (cc_rollup)']
    K['complete_tree_reads_an_unassigned_node'] = dict(root=cc_root, node=list(un[0][:3]) if un else None,
                                                       ok=bool(un) and un[0][1] == 1 and un[0][2] == cc_root and un[0][3] == ['CC_ORPHAN']
                                                          and 'CC_ORPHAN' in [x for x in g0 if x[0] == cc_root][0][3])
    g1 = gt(['Unassigned (cc_rollup)']); s.commit()
    K['unassigned_node_opens_to_its_members'] = [list(x[:3]) for x in g1][-1:] == [['CC_ORPHAN', 2, 'Unassigned (cc_rollup)']]
    pc = view(ap, 'cc_all')
    K['the_page_reads_with_an_unassigned_member'] = dict(rows=len(pc['rows']), ok=len(pc['rows']) > 0)
    K['unassigned_member_is_a_finding'] = bool(s.one("""select count(*) from ul.run_checks(1, '2026-01-31') where check_code = 'coverage'
                                                       and link_type = 'cc_rollup' and subject = 'CC_ORPHAN'"""))
    s.commit()
    pl_ = view(ap, 'ent_legal_sa')
    out = [r for r in pl_['rows'] if r['key']['Entity'] == 'Outside (entity_legal_rollup)']
    outside = [x[0] for x in s.q("""select ul.member_code(x) from ul.tree_outside(ul.lt(1, 'entity_legal_rollup'), '2026-01-31') x""")]
    s.commit()
    want = claims_sum(s, 'Plan', outside, ['Rent'], ['FY2026 P01'])
    # one line per unit (the outside entities book in more than one currency); the claims are summed the same way
    got = str(sum(int(v[0]) for r, v in zip(pl_['rows'], pl_['values']) if r['key']['Entity'] == 'Outside (entity_legal_rollup)' and v[0] is not None))
    K['partial_tree_reads_one_outside_line'] = dict(rows=[r['key']['Entity'] for r in pl_['rows']], members=len(outside), got=got, want=want,
                                                    ok=len(out) >= 1 and 'OpsUS' not in outside and len(outside) > 0 and got == want)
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
    # a defect found on 2026-12-31: a filter naming a code that is not a member was dropped, so the read took the whole
    # dimension; it is refused now, and an empty list reads nothing
    M['an_unknown_member_in_a_filter_is_refused'] = refused(pl, "select * from ledger.grid('Plan', 'FY2026 P01', null, %s)",
                                                           (json.dumps({'CostCentre': ['CC_NOPE']}),), 'CC_NOPE is not a member of CostCentre')
    M['an_empty_filter_reads_nothing'] = pl.execute("select count(*) from ledger.grid('Plan', 'FY2026 P01', null, %s)", (json.dumps({'CostCentre': []}),)).fetchone()[0] == 0
    pl.commit()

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

    # ---------------------------------------------------------------- 163, 164: one door; a conflict shows both numbers
    D = R['one_door'] = {}
    me = pl.execute('select current_user').fetchone()[0]; pl.commit()
    pl2 = login(me)                        # the same person on a second screen: the edit keys do not care who
    dm = months[2]
    dcell = lambda v: cell(cc_leaves[-1], 'Rent', dm, v)
    dval = lambda: claims_sum(s, 'Plan', ['OpsUS'], ['Rent'], [dm], {'CostCentre': [cc_leaves[-1]]})

    def second(c_, cells, read_at, out):
        """A save on another connection, run in a thread: it either lands (commit) or is refused (SQLSTATE and DETAIL)."""
        try:
            out['tx'] = sub(c_, cells, read_at); c_.commit()
        except Exception as x:
            c_.rollback()
            d_ = getattr(x, 'diag', None)
            out['error'] = str(x).splitlines()[0][:200]
            out['code'] = d_.sqlstate if d_ else None
            out['detail'] = json.loads(d_.message_detail) if d_ and d_.message_detail else None

    def interleaved(first_value, second_value, read_at):
        """The first save holds its transaction open; the second starts and must wait for it; then the first commits."""
        out = {}
        sub(pl, [dcell(first_value)], read_at)                  # booked, not committed: holds the edit key
        th = threading.Thread(target=second, args=(pl2, [dcell(second_value)], read_at, out)); th.start()
        th.join(1.0)
        waited = th.is_alive()
        pl.commit(); th.join(30)
        return out, waited

    sub(pl, [dcell('1000000')], None); pl.commit()
    # decision 163: two saves of one cell with no read_at, interleaved: the second works its change from what the first
    # left, so the cell ends at the value the second typed (20,000.00), never the sum of the two changes (25,000.00)
    o1, waited = interleaved('1500000', '2000000', None)
    D['two_saves_without_read_at_end_at_one_typed_value'] = dict(got=dval(), second=o1, waited=waited,
                                                              ok=dval() == '2000000' and waited and 'tx' in o1)
    # with read_at, the second save read before the first landed: a conflict, nothing saved, both numbers shown
    r0 = view(pl, 'opex_tree', {'expanded': {'CostCentre': ['CCG_OpsUS']}})['as_of_tx']
    o2, waited2 = interleaved('3000000', '4000000', r0)
    k2 = ((o2.get('detail') or {}).get('conflicts') or [{}])[0]
    D['two_saves_read_at_one_commit_the_second_is_a_conflict'] = dict(got=dval(), second=o2.get('error'), code=o2.get('code'), waited=waited2,
                                                                     ok=dval() == '3000000' and o2.get('code') == 'UL409' and waited2)
    D['the_conflict_shows_read_now_yours_and_who'] = dict(got=k2, ok=k2.get('cell') == 1 and k2.get('read') == '2000000' and k2.get('now') == '3000000'
                                                          and k2.get('yours') == '4000000' and k2.get('changed_by') == 'Planner' and 'hidden' not in k2
                                                          and k2.get('row', {}).get('CostCentre') == cc_leaves[-1] and k2.get('column') == {'Period': dm})
    # Keep mine: the same value sent again at the commit the dialog showed as now; it lands
    now_at = (o2.get('detail') or {}).get('now_at')
    km = {}
    second(pl2, [dcell('4000000')], now_at, km)
    D['keep_mine_saves_at_the_commit_shown'] = dict(now_at=now_at, got=dval(), ok=bool(now_at) and 'tx' in km and dval() == '4000000')
    # a cell typed and a cell cleared in one save are both locked and both checked (decision 154 with 163, 164)
    r1 = view(pl, 'opex_tree', {'expanded': {'CostCentre': ['CCG_OpsUS']}})['as_of_tx']
    sub(ap, [cell(cc_leaves[0], 'Rent', dm, '55')], None); ap.commit()
    D['a_clear_and_a_typed_cell_both_checked'] = refused(pl, 'select ledger.submit_grid(%s, %s, %s, %s, %s)',
        (str(uuid.uuid4()), 'opex_tree', json.dumps([dcell(None), cell(cc_leaves[0], 'Rent', dm, '66')]), r1, json.dumps(ctx)), 'conflict: cell 2')
    D['nothing_was_saved'] = dval() == '4000000'
    D['a_read_at_beyond_the_last_commit_is_refused'] = refused(pl, 'select ledger.submit_grid(%s, %s, %s, %s, %s)',
        (str(uuid.uuid4()), 'opex_tree', json.dumps([dcell('1')]), 10 ** 12, json.dumps(ctx)), 'no such commit')
    pl2.close()

    # ---------------------------------------------------------------- 155: a form shows the rows a person could fill
    E = R['empty_rows'] = {}
    ex = {'expanded': {'CostCentre': ['CCG_OpsUS']}}
    pe = view(pl, 'opex_tree', ex)
    keys_shown = {(r['key']['CostCentre'], r['key']['Account']) for r in pe['rows']}
    want_keys = {(cc, a) for cc in ['CCG_OpsUS'] + cc_leaves for a in ['Rent', 'Other_Opex', 'Operating_Expense']}
    E['every_cost_centre_and_writable_account_is_a_row'] = dict(missing=sorted(want_keys - keys_shown)[:5], empty_rows=pe['empty_rows'],
                                                                ok=want_keys <= keys_shown and pe['empty_rows'] == 'shown')
    E['every_period_of_the_form_is_a_column'] = dict(columns=[c['key'] for c in pe['columns']], ok=[c['key'].get('Period') for c in pe['columns']] == months)
    E['empty_rows_carry_the_unit_they_book_in'] = all(r['key'].get('Unit') == 'USD' for r in pe['rows'] if r['key']['Account'] in ('Rent', 'Other_Opex'))
    E['a_row_nobody_can_fill_is_not_added'] = dict(planner_salary_rows=[r['key'] for r in pe['rows'] if r['key']['Account'] == 'Salaries'][:3],
                                                   ok=not any(r['key']['Account'] == 'Salaries' and all(v is None for v in vs) for r, vs in zip(pe['rows'], pe['values'])))
    # the seed fills every cell of the form, and OpsUK's own cost centres are not this grid's (the links refuse them)
    pk = view(ap, 'opex_tree', dict(ex, context={'Entity': 'OpsUK'}))
    E['cost_centres_the_links_refuse_are_not_rows'] = dict(rows=len(pk['rows']), ok=len(pk['rows']) == 0 and pk['empty_rows'] == 'shown')
    E['an_empty_total_says_it_is_a_total'] = all(x.get('why') == 'not_at_write_grain' for r, sts in zip(pe['rows'], pe['states']) for x in sts
                                                 if r['key']['CostCentre'] == 'CCG_OpsUS' or r['key']['Account'] == 'Operating_Expense')
    E['a_total_row_has_the_unit_of_its_accounts'] = dict(units=sorted({str(r['key'].get('Unit')) for r in pe['rows']}),
                                                         ok={r['key'].get('Unit') for r in pe['rows']} == {'USD'})
    ro = view(pl, 'opex_tree', dict(ex, suppress='empty'))
    E['suppress_empty_still_hides_them'] = dict(rows=len(ro['rows']), empty_rows=ro['empty_rows'],
                                                ok=all(any(v is not None for v in vs) for vs in ro['values']) and ro['empty_rows'] == 'not_shown')

    # ---------------------------------------------------------------- 154: a cleared cell is empty again, never 0
    K = R['clear_to_blank'] = {}
    rk = next(r['key'] for r in pe['rows'] if r['key']['CostCentre'] == cc_leaves[0] and r['key']['Account'] == 'Rent')
    ck = {'Period': months[1]}
    kc = lambda v: {'row': {d: x for d, x in rk.items() if x is not None}, 'column': ck, 'value': v}
    cellv = lambda p_: table(p_).get(((rk['CostCentre'], rk['Account']), (ck['Period'],)))
    pk = pe
    ctx_uk = ctx
    sub_uk = lambda c_, cells, read_at, rq_=None: c_.execute('select ledger.submit_grid(%s, %s, %s, %s, %s)',
                                                             (rq_ or str(uuid.uuid4()), 'opex_tree', json.dumps(cells), read_at, json.dumps(ctx_uk))).fetchone()[0]
    exk = ex
    # a seeded value cleared: the cell reads missing (the seed is the form's own input), then typed into again
    rq = str(uuid.uuid4())
    t_clear = sub_uk(pl, [kc(None)], pk['as_of_tx'], rq); pl.commit()
    pc = view(pl, 'opex_tree', exk)
    stc = [x for r, sts in zip(pc['rows'], pc['states']) for c_, x in zip(pc['columns'], sts) if r['key'] == rk and c_['key'] == ck]
    K['cleared_reads_missing_not_0'] = dict(got=cellv(pc), state=[f"{x.get('state')} editable={x.get('editable')}" for x in stc[:1]],
                                            ok=cellv(pc) is None and bool(stc) and stc[0].get('state') == 'missing' and stc[0].get('editable') is True)
    K['no_live_claim_is_left'] = claims_sum(s, 'Plan', ['OpsUS'], [rk['Account']], [ck['Period']], {'CostCentre': [rk['CostCentre']]}) is None
    n_ret = s.one("select count(*) from ul.claim_retraction r where r.tenant_id = ul.t() and r.tx = %s", (t_clear,))
    n_new = s.one("select count(*) from ul.claim where tenant_id = ul.t() and tx = %s", (t_clear,))
    K['the_claim_is_retracted_not_offset'] = dict(retracted=n_ret, new_claims=n_new, ok=n_ret >= 1 and n_new == 0)
    E['the_cleared_cell_shows_as_an_empty_cell_open_for_input'] = K['cleared_reads_missing_not_0']['ok']
    again = sub_uk(pl, [kc(None)], pk['as_of_tx'], rq); pl.commit()
    sub_uk(pl, [kc('4242')], pc['as_of_tx']); pl.commit()
    pt = view(pl, 'opex_tree', exk)
    K['typed_into_the_empty_cell'] = dict(got=cellv(pt), ok=cellv(pt) == '4242')
    sub_uk(pl, [kc(None)], pt['as_of_tx']); pl.commit()
    pc = view(pl, 'opex_tree', exk)
    K['a_retry_returns_the_same_commit'] = dict(first=t_clear, retry=again, ok=again == t_clear)
    K['clearing_an_empty_cell_changes_nothing'] = refused(pl, 'select ledger.submit_grid(%s, %s, %s, %s, %s)',
                                                          (str(uuid.uuid4()), 'opex_tree', json.dumps([kc(None)]), pc['as_of_tx'], json.dumps(ctx_uk)), 'nothing changed')
    # the cell changes after the page was read: clearing from that page is a conflict, not a silent retraction
    sub_uk(pl, [kc('10')], pc['as_of_tx']); pl.commit()
    pc2 = view(pl, 'opex_tree', exk)
    sub_uk(ap, [kc('11')], None); ap.commit()
    K['a_clear_read_before_a_change_is_a_conflict'] = refused(pl, 'select ledger.submit_grid(%s, %s, %s, %s, %s)',
                                                              (str(uuid.uuid4()), 'opex_tree', json.dumps([kc(None)]), pc2['as_of_tx'], json.dumps(ctx_uk)), 'conflict: cell 1')
    # one save that types one cell and clears another: both land (two commits in one transaction), the later returned
    pm = view(pl, 'opex_tree', exk)
    o2 = {'row': {'CostCentre': cc_leaves[2], 'Account': 'Rent', 'Unit': 'USD'}, 'column': ck, 'value': '77'}
    tm = sub_uk(pl, [o2, kc(None)], pm['as_of_tx']); pl.commit()
    pm2 = table(view(pl, 'opex_tree', exk))
    K['typed_and_cleared_in_one_save'] = dict(commit=tm, typed=pm2.get(((cc_leaves[2], 'Rent'), (ck['Period'],))), cleared=cellv(view(pl, 'opex_tree', exk)),
                                              ok=pm2.get(((cc_leaves[2], 'Rent'), (ck['Period'],))) == '77' and pm2.get(((rk['CostCentre'], 'Rent'), (ck['Period'],))) is None
                                              and tm == s.one("select max(tx) from ul.commit_log where tenant_id = ul.t()"))
    # a cell that also holds numbers nobody typed into this form (a load) cannot be made empty
    slot = s.one("select slot from ul.dim where tenant_id = ul.t() and code = 'CostCentre'")
    admin = s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = 'Admin'")
    occ, oac, oper = cc_leaves[1], 'Other_Opex', months[2]
    ltx = s.begin(admin, 'load', 'a plan load at one cell')
    s.cur.execute(f"""insert into ul.claim (tenant_id, scenario_class, fiscal_year, tx, application_id, model_id, scenario_id, period_id, entity_id, account_id,
                                            flow_id, origin_id, counterparty_id, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10, unit_id, amount, kind)
                      select c.tenant_id, c.scenario_class, c.fiscal_year, %s, c.application_id, c.model_id, c.scenario_id, c.period_id, c.entity_id, c.account_id,
                             c.flow_id, c.origin_id, c.counterparty_id, c.d1, c.d2, c.d3, c.d4, c.d5, c.d6, c.d7, c.d8, c.d9, c.d10, c.unit_id, 100, 'fact'
                      from ul.claim c join ul.member me on me.tenant_id = c.tenant_id and me.member_id = c.entity_id and me.code = 'OpsUS'
                      join ul.member ma on ma.tenant_id = c.tenant_id and ma.member_id = c.account_id and ma.code = %s
                      join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id and p.label = %s
                      join ul.scenario sc on sc.tenant_id = c.tenant_id and sc.scenario_id = c.scenario_id and sc.code = 'Plan'
                      join ul.member mc on mc.tenant_id = c.tenant_id and mc.member_id = c.d{slot} and mc.code = %s
                      where c.tenant_id = ul.t() and c.workspace_id is null limit 1""", (ltx, oac, oper, occ))
    s.commit()
    K['a_cell_with_other_numbers_cannot_be_made_empty'] = refused(pl, 'select ledger.submit_grid(%s, %s, %s, %s, %s)',
        (str(uuid.uuid4()), 'opex_tree', json.dumps([{'row': {'CostCentre': occ, 'Account': oac}, 'column': {'Period': oper}, 'value': None}]), None, json.dumps(ctx)),
        'cannot be made empty')

    # ---------------------------------------------------------------- 156: each member says which totals it adds into
    U = R['ancestors'] = {}
    pu = view(pl, 'opex_tree', ex)
    ups = {r['key']['CostCentre']: r['nodes']['CostCentre'].get('up') for r in pu['rows']}
    U['a_cost_centre_names_its_group'] = dict(got=ups.get(cc_leaves[0]), ok=ups.get(cc_leaves[0]) == {'CCG_OpsUS': 1} and ups.get('CCG_OpsUS') is None)
    aups = {r['key']['Account']: r['nodes']['Account'].get('up') for r in pu['rows']}
    w = s.one("""select w.weight from ul.closure((select link_type_id from ul.link_type where tenant_id = ul.t() and code = 'account_rollup'), current_date) w
                 join ul.member a on a.tenant_id = ul.t() and a.member_id = w.ancestor_id and a.code = 'Operating_Expense'
                 join ul.member d on d.tenant_id = ul.t() and d.member_id = w.descendant_id and d.code = 'Rent'""")
    U['an_account_names_its_parent_with_its_weight'] = dict(got=aups.get('Rent'), closure=str(w),
                                                           ok=w is not None and aups.get('Rent') == {'Operating_Expense': float(w) if w % 1 else int(w)})

    # ---------------------------------------------------------------- 184: members have labels
    B = R['labels'] = {}
    Ln.apply({'attrs': [{'dim': 'CostCentre', 'code': 'name', 'type': 'text', 'role': 'label'}]}, 'label set'); s.commit()
    lab = s.one("select attr_id from ul.attr_definition where tenant_id = ul.t() and code = 'name' and role = 'label'")
    c0, c1, c2 = cc_leaves[0], cc_leaves[1], cc_leaves[2]
    cidl = lambda c: s.one("select member_id from ul.member where tenant_id = ul.t() and code = %s", (c,))
    def label(c, v, lo, hi):
        tx_ = s.begin(adm, 'config', 'label ' + c + v)
        s.q("insert into ul.member_attr (tenant_id, member_id, attr_id, value, valid, tx_from) values (ul.t(), %s, %s, %s, daterange(%s, %s), %s)",
            (cidl(c), lab, json.dumps(v), lo, hi, tx_))
    label(c0, 'Ops US Main', None, '2026-04-01'); label(c0, 'Ops US Central', '2026-04-01', None); label(c1, 'Ops US East', None, None)
    s.commit()
    mem = lambda **k: {r[0]: r[4] for r in ap.execute('select * from ledger.members(%s, %s, %s, %s, %s, %s::date)',
                                                         ('CostCentre', k.get('parent'), k.get('search'), None, k.get('labels'), k.get('date'))).fetchall()}
    before, after = mem(parent='CCG_OpsUS', labels='name', date='2026-02-01'), mem(parent='CCG_OpsUS', labels='name', date='2026-06-01')
    ap.commit()
    B['a_renamed_member_reads_its_old_name_then_its_new_one'] = dict(before=before.get(c0), after=after.get(c0),
                                                                    ok=before.get(c0) == 'Ops US Main' and after.get(c0) == 'Ops US Central')
    found = mem(search='central', labels='name'); ap.commit()
    B['a_search_finds_a_label'] = dict(found=found, ok=list(found) == [c0])
    B['no_set_asked_no_label'] = mem(parent='CCG_OpsUS').get(c0) is None
    ap.commit()
    # the reader's own set: kept on their principal and used when a read asks for none
    ap.execute("select ledger.set_label_set('name')"); ap.commit()
    B['the_readers_own_set_is_used_when_none_is_asked'] = dict(got=mem(parent='CCG_OpsUS', date='2026-06-01').get(c0),
                                                             ok=mem(parent='CCG_OpsUS', date='2026-06-01').get(c0) == 'Ops US Central')
    ap.commit()
    B['an_unknown_set_refused'] = refused(ap, "select ledger.set_label_set('nickname')", (), 'no label set')
    ap.execute("select ledger.set_label_set(null)"); ap.commit()
    B['cleared_it_reads_codes_again'] = mem(parent='CCG_OpsUS').get(c0) is None
    ap.commit()
    def clash():
        label(c2, 'ops us central', '2026-05-01', None)
    try:
        clash(); s.commit(); B['two_members_cannot_share_a_name'] = dict(ok=False, got='accepted')
    except Exception as x:
        s.rollback(); B['two_members_cannot_share_a_name'] = dict(ok='is ' + c0 + "'s already" in str(x), got=str(x).splitlines()[0][:200])
    # the same name on dates that do not overlap is allowed (the old name freed on 1 April)
    try:
        label(c2, 'OPS US MAIN', '2026-06-01', None); s.rollback(); B['a_freed_name_can_be_taken_later'] = True
    except Exception as x:
        s.rollback(); B['a_freed_name_can_be_taken_later'] = dict(ok=False, got=str(x)[:200])

    # ---------------------------------------------------------------- 224: master data reconciled with the numbers
    RC = R['reconcile'] = {}
    Ln.apply({'members': {'CostCentre': ['CC_NO_DATA']}}, 'a cost centre with no data'); s.commit()
    rec = lambda d: [list(r_) for r_ in s.q("select finding, dimension, member, detail from ul.md_reconcile(1, %s) where dimension = 'CostCentre'", (d,))]
    r1 = rec('2026-12-31')
    RC['a_cost_centre_with_no_data_is_found_with_a_retire_fix'] = dict(got=[x_ for x_ in r1 if x_[2] == 'CC_NO_DATA'],
        ok=['no_data_18_months', 'CostCentre', 'CC_NO_DATA', 'no data ever'] in r1
           and s.one("select fix from ul.md_reconcile(1, '2026-12-31') where member = 'CC_NO_DATA'") == {'selector': 'member(CC_NO_DATA)', 'action': {'retire': True}})
    RC['a_cost_centre_with_recent_data_is_not'] = dict(member=c0, ok=not any(x_[2] == c0 for x_ in r1))
    RC['nor_is_a_group'] = not any(x_[2] == 'CCG_OpsUS' for x_ in r1)
    s.commit()
    t5 = s.begin(adm)
    s.q("select ul.dated_set('ul.member_state', %s, '{\"state\": \"retired\"}', '2026-01-01', %s)", (json.dumps({'member_id': cidl(c0)}), t5))
    RC['data_on_a_retired_member_is_found'] = dict(got=[x_ for x_ in rec('2026-12-31') if x_[2] == c0],
                                                   ok=any(x_[0] == 'data_on_a_retired_member' and x_[2] == c0 for x_ in rec('2026-12-31')))
    s.rollback()
    RC['and_not_once_it_is_active_again'] = not any(x_[0] == 'data_on_a_retired_member' and x_[2] == c0 for x_ in rec('2026-12-31'))
    s.commit()

    # ---------------------------------------------------------------- 175: one structure argument (as_was, as_of, as_is)
    W = R['structure'] = {}
    mover = kids(s, 'cc_rollup', 'CCG_OpsUS')[-1]
    old_l, new_l = leaves(s, 'cc_rollup', 'CCG_OpsUS'), leaves(s, 'cc_rollup', 'CCG_OpsEU')
    ppl = [x[0] for x in s.q("select principal_id from ul.principal where tenant_id = ul.t() and kind = 'person' and display_name <> 'Admin' order by display_name")]
    cs = s.one("select ul.cs_open(1, 'structure', 'Move a cost centre', %s, %s)", ('2026-04-01', adm))
    cid = lambda c: s.one("select member_id from ul.member where tenant_id = ul.t() and code = %s", (c,))
    s.q("select ul.cs_move(%s, 'cc_rollup', %s, %s)", (cs, cid(mover), cid('CCG_OpsEU')))
    s.q("select ul.cs_submit(%s)", (cs,)); s.q("select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs, ppl[0], cs)); s.q("select ul.cs_apply(%s, %s)", (cs, adm))
    Ln.apply({'definitions': [dict(kind='grid', code='cc_moved', source='ledger', scenarios=['Plan'], **{'from': 'FY2026 P01', 'to': 'FY2026 P06'},
                                   context=[{'dim': 'Account', 'select': 'Rent'}, {'dim': 'Scenario', 'select': 'Plan'}],
                                   rows=[{'dim': 'CostCentre', 'set': ['CCG_OpsUS', 'CCG_OpsEU'], 'hierarchy': 'cc_rollup'}], columns=[{'dim': 'Period'}]),
                              dict(kind='grid', code='cc_moved_actual', source='ledger', scenarios=['Actual'], **{'from': 'FY2026 P01', 'to': 'FY2026 P06'},
                                   context=[{'dim': 'Account', 'select': 'Rent'}, {'dim': 'Scenario', 'select': 'Actual'}],
                                   rows=[{'dim': 'CostCentre', 'set': ['CCG_OpsUS', 'CCG_OpsEU'], 'hierarchy': 'cc_rollup'}], columns=[{'dim': 'Period'}])]}, 'moved')
    s.commit()
    ents = [x[0] for x in s.q("select m.code from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id where m.tenant_id = ul.t() and d.code = 'Entity'")]
    s.commit()
    want = lambda ccs, per: claims_sum(s, 'Plan', ents, ['Rent'], [per], {'CostCentre': ccs})
    was, now = view(ap, 'cc_moved', {'structure': 'as_was'}), view(ap, 'cc_moved')
    def by_cc(page):
        # one row per unit (the EU group books in euros and, after the move, in dollars): the claims are summed the same way
        out = {}
        for r, vals in zip(page['rows'], page['values']):
            for col, v in zip(page['columns'], vals):
                if v is not None:
                    k = ((r['key']['CostCentre'],), (col['key']['Period'],))
                    out[k] = str(int(out.get(k, 0)) + int(v))
        return out
    tw, tn = by_cc(was), by_cc(now)
    q1, q2 = 'FY2026 P02', 'FY2026 P05'
    old_after = [c for c in old_l if c != mover]
    W['as_was_q1_under_the_old_parent'] = dict(got=tw.get((('CCG_OpsUS',), (q1,))), want=want(old_l, q1), ok=tw.get((('CCG_OpsUS',), (q1,))) == want(old_l, q1)
                                                and want(old_l, q1) != want(old_after, q1))
    W['as_was_q2_under_the_new_parent'] = (tw.get((('CCG_OpsUS',), (q2,))) == want(old_after, q2)
                                           and tw.get((('CCG_OpsEU',), (q2,))) == want(new_l + [mover], q2)
                                           and tw.get((('CCG_OpsEU',), (q1,))) == want(new_l, q1))
    W['as_of_the_end_reads_every_month_under_the_new_parent'] = (tn.get((('CCG_OpsUS',), (q1,))) == want(old_after, q1)
                                                                 and tn.get((('CCG_OpsEU',), (q1,))) == want(new_l + [mover], q1))
    W['the_page_names_its_structure'] = dict(was=was['structure'], now=now['structure'],
                                             ok=was['structure']['basis'] == 'as_was' and was['structure']['trees'] == 2 and now['structure']['basis'] == 'as_of')
    act = view(ap, 'cc_moved_actual')
    # decision 176's gate failed (benchmarks/structure): every grid reads as of its last period unless it asks for as_was
    W['grids_read_as_of_their_last_period_by_default'] = dict(actual=act['structure'], plan=now['structure'],
                                                             ok=act['structure']['basis'] == 'as_of' and now['structure']['basis'] == 'as_of')
    jan = view(ap, 'cc_moved', {'structure': {'as_of': '2026-01-31'}})
    W['as_of_a_date_reads_that_tree'] = by_cc(jan).get((('CCG_OpsUS',), (q2,))) == want(old_l, q2)
    W['a_wrong_structure_refused'] = refused(ap, 'select ledger.grid_view(%s, %s)', ('cc_moved', json.dumps({'structure': 'sometimes'})), 'structure is')
    # a split: from 1 April a cost centre's history goes 70% to a sibling and 30% to a cost centre of the other group;
    # read as of June, its February is handed over by those shares, split by largest remainder
    split = [c for c in old_after if want([c], q1)][0]
    s_us, s_eu = [c for c in old_after if c != split][0], new_l[0]
    # decision 176: the closure cache by structure epoch; a commit from 1 April closes the epochs after it only
    ccl = s.one("select ul.lt(1, 'cc_rollup')")
    for d in ('2026-02-28', '2026-06-30'):
        s.q("select count(*) from ul.closure(%s, %s)", (ccl, d))
    s.commit()
    ep = lambda d: s.one("""select upper_inf(tx) from ul_cache.structure_epoch where tenant_id = ul.t() and link_type_id = %s and valid @> %s::date
                             order by lower(tx) desc limit 1""", (ccl, d))
    cs = s.one("select ul.cs_open(1, 'structure', 'Split a cost centre', %s, %s)", ('2026-04-01', adm))
    lid = s.one("""select l.link_id from ul.link l where l.tenant_id = ul.t() and l.change_set_id is null and l.tx_to is null
                     and l.link_type_id = ul.lt(1, 'cc_rollup') and l.from_member_id = %s and l.valid @> date '2026-04-01'""", (cid(split),))
    s.q("select ul.cs_end(%s, %s)", (cs, lid))
    s.q("select ul.cs_add(%s, 'cc_lineage', %s, %s, 0.7, %s)", (cs, cid(split), cid(s_us), json.dumps({'kind': 'split'})))
    s.q("select ul.cs_add(%s, 'cc_lineage', %s, %s, 0.3, %s)", (cs, cid(split), cid(s_eu), json.dumps({'kind': 'split'})))
    s.q("select ul.cs_submit(%s)", (cs,)); s.q("select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs, ppl[0], cs)); s.q("select ul.cs_apply(%s, %s)", (cs, adm))
    s.commit()
    W['a_commit_closes_only_the_later_epochs'] = dict(epochs=[f"february {'open' if ep('2026-02-28') else 'closed'}", f"june {'open' if ep('2026-06-30') else 'closed'}"],
                                                       ok=ep('2026-02-28') is True and ep('2026-06-30') is False)
    s.commit()
    bad = []
    cut = s.one("select max(tx) from ul.commit_log where tenant_id = ul.t()")
    for d in ('2026-01-31', '2026-03-31', '2026-04-01', '2026-06-30', '2026-12-31'):
        for tx in (None, cut):
            for _ in range(2):   # the first read builds the epoch, the second reads it
                a = sorted(map(tuple, s.q("select descendant_id, ancestor_id, depth, weight from ul.closure(%s, %s, %s)", (ccl, d, tx))))
            w_ = sorted(map(tuple, s.q("select descendant_id, ancestor_id, depth, weight from ul.closure_walk(%s, %s, %s)", (ccl, d, tx))))
            if a != w_ or not a:
                bad.append((d, tx, len(a), len(w_)))
    s.commit()
    W['the_cached_closure_equals_the_walk_on_every_epoch'] = dict(bad=bad, epochs=s.one("""select count(*) from ul_cache.structure_epoch where tenant_id = ul.t()
                                                                   and link_type_id = %s""", (ccl,)), ok=not bad)
    s.commit()
    v = int(want([split], q1) or 0)
    from fractions import Fraction as Fr
    ws, names = (Fr(7, 10), Fr(3, 10)), (s_us, s_eu)
    fl = [(v * w).__floor__() for w in ws]
    n = v - sum(fl)                                  # the shares sum to one
    order = sorted(range(2), key=lambda i: (-(v * ws[i] - fl[i]), names[i]))
    pieces = [fl[i] + (1 if order.index(i) < n else 0) for i in range(2)]
    hs = by_cc(view(ap, 'cc_moved'))
    rest_us = [c for c in old_after if c != split]
    W['as_of_hands_a_split_member_on_by_its_shares'] = dict(
        split=split, value=v, pieces=pieces, got=[hs.get((('CCG_OpsUS',), (q1,))), hs.get((('CCG_OpsEU',), (q1,)))],
        want=[str(int(want(rest_us, q1)) + pieces[0]), str(int(want(new_l + [mover], q1)) + pieces[1])],
        ok=v != 0 and sum(pieces) == v and hs.get((('CCG_OpsUS',), (q1,))) == str(int(want(rest_us, q1)) + pieces[0])
           and hs.get((('CCG_OpsEU',), (q1,))) == str(int(want(new_l + [mover], q1)) + pieces[1]))

    # decision 212: a merge hands the merged member's history to its survivor in the SQL read: from 1 May a cost centre
    # of the US group merges into one of the EU group, so read as of June its February sits under the EU group
    m2 = [c for c in rest_us if c != s_us and want([c], q1)][0]
    cs = s.one("select ul.cs_open(1, 'structure', 'Merge a cost centre', %s, %s)", ('2026-05-01', adm))
    lid = s.one("""select l.link_id from ul.link l where l.tenant_id = ul.t() and l.change_set_id is null and l.tx_to is null
                     and l.link_type_id = ul.lt(1, 'cc_rollup') and l.from_member_id = %s and l.valid @> date '2026-05-01'""", (cid(m2),))
    s.q("select ul.cs_end(%s, %s)", (cs, lid))
    s.q("select ul.cs_add(%s, 'cc_lineage', %s, %s, 1, %s)", (cs, cid(m2), cid(s_eu), json.dumps({'kind': 'merge'})))
    s.q("select ul.cs_submit(%s)", (cs,)); s.q("select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs, ppl[0], cs)); s.q("select ul.cs_apply(%s, %s)", (cs, adm))
    s.commit()
    hm = by_cc(view(ap, 'cc_moved'))
    iv = lambda x: int(x or 0)   # the expected sum of members some of which hold nothing
    rest_us2 = [c for c in rest_us if c != m2]
    W['as_of_hands_a_merged_member_to_its_survivor'] = dict(
        merged=m2, got=[hm.get((('CCG_OpsUS',), (q1,))), hm.get((('CCG_OpsEU',), (q1,)))],
        want=[str(iv(want(rest_us2, q1)) + pieces[0]), str(iv(want(new_l + [mover], q1)) + pieces[1] + iv(want([m2], q1)))],
        ok=hm.get((('CCG_OpsUS',), (q1,))) == str(iv(want(rest_us2, q1)) + pieces[0])
           and hm.get((('CCG_OpsEU',), (q1,))) == str(iv(want(new_l + [mover], q1)) + pieces[1] + iv(want([m2], q1))))
    hw = by_cc(view(ap, 'cc_moved', {'structure': 'as_was'}))
    W['as_was_keeps_the_merged_member_where_it_was_booked'] = hw.get((('CCG_OpsUS',), (q1,))) == want(old_l, q1)

    # ---------------------------------------------------------------- 182: a derived tree, computed from attributes on read
    G = R['derived_tree'] = {}
    Ln.apply({'attrs': [{'dim': 'Entity', 'code': 'geo_country', 'type': 'list', 'allowed': ['US', 'GB', 'FR']},
                        {'dim': 'Entity', 'code': 'geo_region', 'type': 'list', 'allowed': ['AMER', 'EMEA']}],
              'members': {'Entity': [{'code': 'Geo_A', 'attrs': {'geo_country': 'US', 'geo_region': 'AMER'}},
                                     {'code': 'Geo_B', 'attrs': {'geo_country': [{'value': 'US', 'to': '2026-04-01'}, {'value': 'FR', 'from': '2026-04-01'}],
                                                                 'geo_region': [{'value': 'AMER', 'to': '2026-04-01'}, {'value': 'EMEA', 'from': '2026-04-01'}]}},
                                     {'code': 'Geo_C', 'attrs': {'geo_country': 'GB', 'geo_region': 'EMEA'}}]},
              'link_types': [{'code': 'geography', 'semantic': 'hierarchy', 'from': 'Entity', 'to': 'Entity', 'derived_attrs': ['geo_region', 'geo_country']}]},
             'derived tree')
    s.commit()
    gtree = lambda d: [(r[0], r[6]) for r in s.q("""select * from ul.grid_tree(1, 'Entity', %s, null, %s, null)""",
                       (json.dumps({'set': ['geo_region:AMER', 'geo_region:EMEA'], 'expand': 'all', 'hierarchy': 'geography'}), d))
                       if r[0].startswith(('geo_', 'Geo_'))]
    before, after = gtree('2026-03-31'), gtree('2026-04-30')
    G['the_tree_rolls_up_through_the_attributes'] = dict(tree=before, ok=('Geo_A', 'geo_country:US') in before and ('geo_country:US', 'geo_region:AMER') in before
                                                         and ('Geo_C', 'geo_country:GB') in before and ('geo_country:GB', 'geo_region:EMEA') in before)
    G['a_changed_country_moves_the_member_from_that_date_and_not_before'] = dict(
        before=[x for x in before if x[0] == 'Geo_B'], after=[x for x in after if x[0] == 'Geo_B'],
        ok=('Geo_B', 'geo_country:US') in before and ('Geo_B', 'geo_country:FR') in after and ('geo_country:FR', 'geo_region:EMEA') in after
           and ('geo_country:FR', 'geo_region:EMEA') not in before)
    # two entities the reader sees, placed by the same attributes (the new members above are outside the reader's access)
    s.q("""insert into ul.member_attr (tenant_id, member_id, attr_id, value, valid, tx_from)
           select ul.t(), m.member_id, a.attr_id, to_jsonb(v.val), '(,)', (select max(tx) from ul.commit_log where tenant_id = ul.t())
           from (values ('OpsUS', 'geo_country', 'US'), ('OpsUS', 'geo_region', 'AMER'), ('OpsUK', 'geo_country', 'GB'), ('OpsUK', 'geo_region', 'EMEA')) v(mc, ac, val)
           join ul.member m on m.tenant_id = ul.t() and m.code = v.mc join ul.attr_definition a on a.tenant_id = ul.t() and a.code = v.ac and a.dim_id = m.dim_id""")
    s.commit()
    Ln.apply({'definitions': [dict(kind='grid', code='geo_grid', source='ledger', scenarios=['Plan'], **{'from': 'FY2026 P01', 'to': 'FY2026 P01'},
                                   context=[{'dim': 'Account', 'select': 'Rent'}, {'dim': 'Scenario', 'select': 'Plan'}],
                                   rows=[{'dim': 'Entity', 'set': ['geo_region:AMER', 'geo_region:EMEA'], 'expand': 'all', 'hierarchy': 'geography'}],
                                   columns=[{'dim': 'Period'}])]}, 'geo grid')
    s.commit()
    pg = view(ap, 'geo_grid', {'suppress': 'none'})   # the new members hold no claims
    G['a_grid_reads_the_derived_tree'] = dict(rows=[r['key']['Entity'] for r in pg['rows']][:10],
                                              ok={'geo_region:AMER', 'geo_country:US', 'OpsUS', 'geo_region:EMEA', 'geo_country:GB', 'OpsUK'} <= {r['key']['Entity'] for r in pg['rows']})
    tg = table(pg)
    G['a_region_is_the_sum_of_its_entities'] = dict(amer=tg.get((('geo_region:AMER',), ('FY2026 P01',))), us=tg.get((('OpsUS',), ('FY2026 P01',))),
                                                    ok=tg.get((('geo_region:AMER',), ('FY2026 P01',))) is not None
                                                       and tg.get((('geo_region:AMER',), ('FY2026 P01',))) == tg.get((('OpsUS',), ('FY2026 P01',))))
    G['the_tree_stores_no_links'] = s.one("select count(*) from ul.link where tenant_id = ul.t() and link_type_id = ul.lt(1, 'geography')") == 0
    G['its_closure_reads_the_same_edges'] = s.one("""select count(*) from ul.closure(ul.lt(1, 'geography'), '2026-04-30')
        where descendant_id = (select member_id from ul.member where tenant_id = ul.t() and code = 'Geo_B') and depth = 2
          and ul.member_code(ancestor_id) = 'geo_region:EMEA'""") == 1
    try:
        Ln.apply({'links': [{'type': 'geography', 'from': 'Geo_A', 'to': 'Geo_C'}]}, 'link into a derived tree'); s.commit()
        G['a_link_into_it_refused'] = dict(ok=False, got='accepted')
    except Exception as x:
        s.rollback()
        G['a_link_into_it_refused'] = dict(ok='computed from attributes' in str(x), got=str(x).splitlines()[0][:200])

    # ---------------------------------------------------------------- 207: a lens reads through an unapplied change set
    Lz = R['lens'] = {}
    mover_l = cc_leaves[0]
    eu_grp = s.one("""select ul.member_code(l.to_member_id) from ul.link l where l.tenant_id = ul.t() and l.link_type_id = ul.lt(1, 'cc_rollup')
        and l.tx_to is null and l.change_set_id is null and l.valid @> date '2026-03-31'
        and ul.member_code(l.to_member_id) like 'CCG%%' and ul.member_code(l.to_member_id) <> 'CCG_OpsUS' limit 1""")
    csl = s.one("select ul.cs_open(1, 'structure', 'What if one cost centre moved', '2026-01-01', %s)", (adm,))
    s.q("select ul.cs_move(%s, 'cc_rollup', (select member_id from ul.member where tenant_id = ul.t() and code = %s), (select member_id from ul.member where tenant_id = ul.t() and code = %s))",
        (csl, mover_l, eu_grp)); s.commit()
    plain, lensed = view(ap, 'opex_tree', {'structure': 'as_of'}), view(ap, 'opex_tree', {'structure': 'as_of', 'lens': {'with': [str(csl)]}})
    tp, tl = table(plain), table(lensed)
    rest = [c_ for c_ in cc_leaves if c_ != mover_l]
    want_l = claims_sum(s, 'Plan', ['OpsUS'], ['Rent'], ['FY2026 P03'], {'CostCentre': rest})
    want_p = claims_sum(s, 'Plan', ['OpsUS'], ['Rent'], ['FY2026 P03'], {'CostCentre': cc_leaves})
    Lz['the_group_reads_without_the_moved_cost_centre'] = dict(plain=tp.get((('CCG_OpsUS', 'Rent'), ('FY2026 P03',))), lensed=tl.get((('CCG_OpsUS', 'Rent'), ('FY2026 P03',))),
        want=[want_p, want_l], ok=want_p != want_l and tp.get((('CCG_OpsUS', 'Rent'), ('FY2026 P03',))) == want_p and tl.get((('CCG_OpsUS', 'Rent'), ('FY2026 P03',))) == want_l)
    Lz['the_page_names_its_lens'] = dict(got=lensed['structure'].get('with'), ok=[x['title'] for x in lensed['structure'].get('with', [])] == ['What if one cost centre moved']
                                         and plain['structure'].get('with') == [])
    Lz['nothing_was_applied'] = s.one("select status from ul.change_set where tenant_id = ul.t() and change_set_id = %s", (csl,)) == 'draft' \
        and table(view(ap, 'opex_tree', {'structure': 'as_of'})) == tp
    Lz['a_lens_with_as_was_refused'] = refused(ap, 'select ledger.grid_view(%s, %s)', ('opex_tree', json.dumps({'structure': 'as_was', 'lens': {'with': [str(csl)]}})),
                                               'reads one structure date')
    Lz['a_lens_on_an_unknown_set_refused'] = refused(ap, 'select ledger.grid_view(%s, %s)', ('opex_tree', json.dumps({'lens': {'with': ['00000000-0000-0000-0000-000000000000']}})),
                                                     'not an open request')
    # several sets in order: a second request moves another cost centre out, and the two read together; where two move
    # the same member, the later in the list wins
    mover2 = cc_leaves[1]
    g3 = s.one("""select ul.member_code(l.to_member_id) from ul.link l where l.tenant_id = ul.t() and l.link_type_id = ul.lt(1, 'cc_rollup')
        and l.tx_to is null and l.change_set_id is null and l.valid @> date '2026-03-31' and ul.member_code(l.to_member_id) like 'CCG%%'
        and ul.member_code(l.to_member_id) not in ('CCG_OpsUS', %s) limit 1""", (eu_grp,))
    mv = lambda cs_, who_, to_: s.q("select ul.cs_move(%s, 'cc_rollup', (select member_id from ul.member where tenant_id = ul.t() and code = %s), (select member_id from ul.member where tenant_id = ul.t() and code = %s))", (cs_, who_, to_))
    csl2 = s.one("select ul.cs_open(1, 'structure', 'What if a second one moved', '2026-01-01', %s)", (adm,)); mv(csl2, mover2, eu_grp)
    csl3 = s.one("select ul.cs_open(1, 'structure', 'What if the first went elsewhere', '2026-01-01', %s)", (adm,)); mv(csl3, mover_l, g3 or eu_grp); s.commit()
    both = view(ap, 'opex_tree', {'structure': 'as_of', 'lens': {'with': [str(csl), str(csl2)]}})
    want_b = claims_sum(s, 'Plan', ['OpsUS'], ['Rent'], ['FY2026 P03'], {'CostCentre': [c_ for c_ in cc_leaves if c_ not in (mover_l, mover2)]})
    Lz['two_sets_read_together'] = dict(got=table(both).get((('CCG_OpsUS', 'Rent'), ('FY2026 P03',))), want=want_b,
        ok=want_b not in (want_l, want_p) and table(both).get((('CCG_OpsUS', 'Rent'), ('FY2026 P03',))) == want_b
           and [x['title'] for x in both['structure']['with']] == ['What if one cost centre moved', 'What if a second one moved'])
    par_ = lambda sets: s.one("""select ul.member_code(to_member_id) from ul.links_at_sets('2026-03-31', null, %s::uuid[])
        where link_type_id = ul.lt(1, 'cc_rollup') and from_member_id = (select member_id from ul.member where tenant_id = ul.t() and code = %s)""", (sets, mover_l))
    Lz['the_later_set_wins'] = dict(first_then_third=par_([csl, csl3]), third_then_first=par_([csl3, csl]),
                                    ok=par_([csl, csl3]) == (g3 or eu_grp) and par_([csl3, csl]) == eu_grp and g3 is not None)
    Lz['a_set_named_twice_refused'] = refused(ap, 'select ledger.grid_view(%s, %s)', ('opex_tree', json.dumps({'lens': {'with': [str(csl), str(csl)]}})), 'each change set once')
    for c_ in (csl2, csl3):
        s.q("update ul.change_set set status = 'withdrawn' where tenant_id = ul.t() and change_set_id = %s", (c_,))
    s.commit()

    # ---------------------------------------------------------------- 208: the preview's before and after by basis
    bb = [list(r_) for r_ in s.q("select tree, node, depth, basis, scenario, fiscal_year, unit, before, after, change from ul.cs_basis(%s)", (csl,))]
    mover_pl = s.q("""select (select code from ul.unit u where u.tenant_id = ul.t() and u.unit_id = c.unit_id), sum(c.amount)
        from ul.claim c join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id
        join ul.account_class a on a.tenant_id = c.tenant_id and a.account_id = c.account_id and a.tx_to is null
        join ul.scenario sc on sc.tenant_id = c.tenant_id and sc.scenario_id = c.scenario_id and sc.scenario_class = 'plan' and sc.purpose = 'main'
        where c.tenant_id = ul.t() and p.fiscal_year = 2026 and c.workspace_id is null and a.statement_class in ('revenue', 'expense')
          and c.d1 = (select member_id from ul.member where tenant_id = ul.t() and code = %s)
          and not exists (select 1 from ul.claim_retraction x where x.tenant_id = c.tenant_id and x.scenario_class = c.scenario_class
                          and x.fiscal_year = c.fiscal_year and x.claim_id = c.claim_id)
        group by 1""", (mover_l,))
    plan_rows = [r_ for r_ in bb if r_[3] == 'plan']
    ch = {(r_[1], r_[6]): r_[7:10] for r_ in plan_rows}
    PB = R['preview_by_basis'] = {}
    # the group it leaves changes by its plan; the group it joins gains it (with no figure there before in that unit, its
    # before is missing and so is its change, never zero); the top of the tree does not change
    PB['the_plan_moves_with_the_cost_centre'] = dict(mover=mover_pl, rows=plan_rows[:12],
        ok=bool(mover_pl) and all(ch[('CCG_OpsUS', u)][2] == -int(v) and ch[(eu_grp, u)][1] == int(v) + int(ch[(eu_grp, u)][0] or 0)
                                  and (ch[(eu_grp, u)][2] is None) == (ch[(eu_grp, u)][0] is None) for u, v in mover_pl)
           and all(r_[9] == 0 for r_ in plan_rows if r_[2] == 0))
    pv_ = ap.execute("select ledger.cs_preview(%s)", (csl,)).fetchone()[0]; ap.commit()
    PB['the_preview_carries_it'] = dict(rows=len(pv_.get('by_basis', [])), ok=len(pv_.get('by_basis', [])) == len(bb) and 'consumers' in pv_)
    # ---------------------------------------------------------------- 208: compare today with after through the request
    Cz = R['compare'] = {}
    cp_ = view(ap, 'opex_tree', {'structure': 'as_of', 'compare': {'with': [str(csl)]}})
    T_, A_, C_ = table(cp_), table(dict(cp_, values=cp_['compare']['after'])), table(dict(cp_, values=cp_['compare']['change']))
    keys = {k[0] for k in T_}
    at = lambda tb, rk, ck: tb.get((rk, ck), 'absent')
    g_today, g_after, g_change = (at(T_, ('CCG_OpsUS', 'Rent'), ('FY2026 P03',)), at(A_, ('CCG_OpsUS', 'Rent'), ('FY2026 P03',)),
                                  at(C_, ('CCG_OpsUS', 'Rent'), ('FY2026 P03',)))
    Cz['each_cell_shows_today_after_and_change'] = dict(today=g_today, after=g_after, change=g_change,
        ok=g_today == want_p and g_after == want_l and g_change == str(int(want_l) - int(want_p)))
    ce = view(ap, 'opex_tree', {'structure': 'as_of', 'expanded': {'CostCentre': ['CCG_OpsUS']}, 'compare': {'with': [str(csl)]}})
    TE, AE = table(ce), table(dict(ce, values=ce['compare']['after']))
    Cz['the_moved_cost_centre_is_today_only'] = dict(today=at(TE, (mover_l, 'Rent'), ('FY2026 P03',)), after=at(AE, (mover_l, 'Rent'), ('FY2026 P03',)),
        ok=at(TE, (mover_l, 'Rent'), ('FY2026 P03',)) == claims_sum(s, 'Plan', ['OpsUS'], ['Rent'], ['FY2026 P03'], {'CostCentre': [mover_l]})
           and at(AE, (mover_l, 'Rent'), ('FY2026 P03',)) is None)
    Cz['the_compare_names_its_request_and_counts_changes'] = dict(with_=cp_['compare']['with'], changed=cp_['compare']['cells_changed'],
        ok=[w['title'] for w in cp_['compare']['with']] == ['What if one cost centre moved'] and cp_['compare']['cells_changed'] > 0
           and cp_['structure'].get('with') == [])
    Cz['today_is_the_plain_page'] = table(cp_) == tp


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
