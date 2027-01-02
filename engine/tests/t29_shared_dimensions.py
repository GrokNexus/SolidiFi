"""Shared dimensions, step SD0, decisions 237 to 239 (Pentatope's "Start it", 2026-12-31): a dimension belongs to the
organisation's library and an application binds it.

237 one library per organisation: a dimension can sit there before any application uses it, its code is unique in the
organisation (a second "Entity" is refused, with a pointer to the one already there), and an application's own (local)
dimension stays invisible to other applications until it is promoted to the library; 238 one binding per application
and dimension, carrying the claim slot, so one library dimension can sit in a different slot in each application, a
binding is never removed and its slot never moves; 239 a model and a tree can use only dimensions bound in their
application.

Proven on Larkspur Software (built from its document, tests/orgs/) plus a second application, Larkspur Workforce, made
here in the same organisation. Synthetic data only."""
import sys, os, json, uuid
sys.path.insert(0, os.environ.get('UL_ROOT', '.'))
from tests.common import *
from tests.explore_orgs import build_orgs
from tests.t28_explore import person
from tests.t14_ledger_api import su

RESULTS = 'results'


def refused(s, sql, args, needle):
    """True when the statement is refused with an error that contains needle; the session is rolled back either way."""
    try:
        s.q(sql, args)
        s.rollback()
        return dict(ok=False, error=None)
    except Exception as x:
        s.rollback()
        return dict(ok=needle in str(x), error=str(x).splitlines()[0])


def dims(s, app):
    return {r[0]: (r[1], r[2]) for r in s.q("select code, dim_id, slot from ul.dim where tenant_id = ul.t() and application_id = %s", (app,))}


def main():
    R = {}
    (doc, s), = build_orgs(files=('larkspur_software.json',))
    app1 = s.one("select application_id from ul.application where tenant_id = ul.t()")
    unit = s.one("select reporting_unit_id from ul.application where tenant_id = ul.t() and application_id = %s", (app1,))
    s.q("insert into ul.application (tenant_id, application_id, code, name, calendar_id, reporting_unit_id) values (ul.t(), 2, 'workforce', 'Larkspur Workforce', 1, %s)", (unit,))
    s.commit()
    d1 = dims(s, app1)

    # ------------------------------------------------------------------ 237: one library, codes unique in it
    L = R['library'] = {}
    lib = s.one("select ul.library_dimensions()")
    L['every_dimension_of_the_first_application_is_a_library_dimension'] = dict(
        got=[(x['code'], x['owner'], [b['application'] for b in x['bound_in']]) for x in lib],
        ok=sorted(x['code'] for x in lib) == sorted(d1) and all(x['owner'] == 'library' and [b['application'] for b in x['bound_in']] == ['main'] for x in lib))
    region = s.one("select ul.library_dimension('Region', 'custom')"); s.commit()
    lib = {x['code']: x for x in s.one("select ul.library_dimensions()")}
    L['a_dimension_can_sit_in_the_library_before_any_application_binds_it'] = dict(
        got=lib.get('Region'), ok=lib.get('Region', {}).get('bound_in') == [] and 'Region' not in dims(s, app1) and 'Region' not in dims(s, 2))
    L['a_second_entity_is_refused_and_names_the_one_there'] = refused(
        s, "insert into ul.dim (tenant_id, dim_id, application_id, code, role) values (ul.t(), 900, 2, 'Entity', 'entity')", None,
        'already has a dimension coded Entity')
    L['the_library_refuses_a_second_code_too'] = refused(s, "select ul.library_dimension('Department', 'custom')", None, 'already has a dimension coded Department')

    # ------------------------------------------------------------------ 238: bind, with this application's slots
    B = R['binding'] = {}
    for code, slot in (('Entity', None), ('Account', None), ('Flow', None), ('Origin', None), ('Department', 3), ('Region', 1)):
        s.q("select ul.bind_dimension(2, %s, %s::smallint)", (code, slot))
    s.commit()
    d2 = dims(s, 2)
    B['the_second_application_reads_the_same_dimensions'] = dict(
        got={k: d2[k] for k in ('Entity', 'Account', 'Department')},
        ok=all(d2[k][0] == d1[k][0] for k in ('Entity', 'Account', 'Department')))
    members = lambda app, code: [r[0] for r in s.q("""select m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                                                       where m.tenant_id = ul.t() and d.application_id = %s and d.code = %s order by 1""", (app, code))]
    B['and_the_same_members'] = dict(n=len(members(app1, 'Department')),
                                     ok=members(app1, 'Department') == members(2, 'Department') and len(members(2, 'Department')) > 0
                                     and members(app1, 'Entity') == members(2, 'Entity'))
    B['department_is_slot_1_in_main_and_slot_3_in_workforce'] = dict(got=[d1['Department'][1], d2['Department'][1]],
                                                                       ok=(d1['Department'][1], d2['Department'][1]) == (1, 3))
    B['region_is_in_workforce_only'] = dict(ok='Region' in d2 and 'Region' not in dims(s, app1))
    lib = {x['code']: x for x in s.one("select ul.library_dimensions()")}
    B['the_library_lists_both_bindings'] = dict(got=lib['Department']['bound_in'],
                                                ok=lib['Department']['bound_in'] == [{'application': 'main', 'slot': 1}, {'application': 'workforce', 'slot': 3}])
    B['binding_twice_is_refused'] = refused(s, "select ul.bind_dimension(2, 'Entity')", None, 'already bound')
    B['a_binding_is_never_removed'] = refused(s, "delete from ul.app_dimension where tenant_id = ul.t() and application_id = 2 and dim_id = %s",
                                              (d2['Region'][0],), 'never removed')
    B['a_slot_never_moves'] = refused(s, "update ul.dim set slot = 4 where tenant_id = ul.t() and application_id = 2 and code = 'Department'", None, 'slot never moves')
    B['slot_11_still_refused'] = refused(s, "select ul.bind_dimension(2, 'Product', 11::smallint)", None, 'dim_slot_check')
    B['one_entity_per_application'] = refused(
        s, "insert into ul.dim (tenant_id, dim_id, application_id, code, role) values (ul.t(), 901, 2, 'Entity2', 'entity')", None, 'dim_one_conformed_role')

    # ------------------------------------------------------------------ 237: a local dimension, then promoted
    P = R['local_dimension'] = {}
    nid = s.one("select max(dim_id) + 1 from ul.dim_def where tenant_id = ul.t()")
    s.q("insert into ul.dim (tenant_id, dim_id, application_id, code, role, slot, owner_application_id) values (ul.t(), %s, 2, 'Hiring_wave', 'custom', 2, 2)", (nid,))
    s.commit()
    lib = {x['code']: x for x in s.one("select ul.library_dimensions()")}
    P['owned_by_workforce'] = dict(got=lib['Hiring_wave']['owner'], ok=lib['Hiring_wave']['owner'] == 'workforce')
    P['main_cannot_bind_it'] = refused(s, "select ul.bind_dimension(%s, 'Hiring_wave', 5::smallint)", (app1,), 'belongs to application workforce')
    s.q("update ul.dim_def set owner_application_id = null where tenant_id = ul.t() and code = 'Hiring_wave'"); s.commit()
    s.q("select ul.bind_dimension(%s, 'Hiring_wave', 5::smallint)", (app1,)); s.commit()
    P['promoted_then_main_binds_it'] = dict(ok='Hiring_wave' in dims(s, app1))
    P['a_library_dimension_never_moves_back_into_one_application'] = refused(
        s, "update ul.dim_def set owner_application_id = 2 where tenant_id = ul.t() and code = 'Hiring_wave'", None, 'never moves into one application')

    # ------------------------------------------------------------------ 239: models and trees use bound dimensions only
    M = R['models_and_trees'] = {}
    s.q("insert into ul.model (tenant_id, model_id, application_id, code, kind) values (ul.t(), 90, 2, 'Headcount', 'plan')")
    vt = ('(,)', s.one("select max(tx) from ul.commit_log where tenant_id = ul.t()"))
    s.q("insert into ul.model_dimension (tenant_id, model_id, application_id, dim_id, valid, tx_from) values (ul.t(), 90, 2, %s, %s::daterange, %s)",
        (d2['Department'][0], vt[0], vt[1]))
    s.commit()
    M['a_workforce_model_uses_the_library_department'] = dict(ok=s.one("select count(*) from ul.model_dimension where tenant_id = ul.t() and model_id = 90") == 1)
    M['a_dimension_not_bound_in_workforce_is_refused'] = refused(
        s, "insert into ul.model_dimension (tenant_id, model_id, application_id, dim_id, valid, tx_from) values (ul.t(), 90, 2, %s, %s::daterange, %s)",
        (d1['Product'][0], vt[0], vt[1]), 'model_dimension_bound_fkey')
    cols = [r[0] for r in s.q("""select column_name from information_schema.columns where table_schema = 'ul' and table_name = 'link_type'
                                  and is_generated = 'NEVER' order by ordinal_position""")]
    pick = lambda over: ', '.join(over.get(c, c) for c in cols)
    lt = s.one("""select link_type_id from ul.link_type where tenant_id = ul.t() and application_id = %s and from_dim_id = %s and to_dim_id = %s limit 1""",
               (app1, d1['Department'][0], d1['Department'][0]))
    nlt = s.one("select max(link_type_id) + 1 from ul.link_type where tenant_id = ul.t()")
    sql = f"insert into ul.link_type ({', '.join(cols)}) select {pick({'link_type_id': '%s', 'application_id': '2', 'code': chr(39) + 'WF_TREE' + chr(39)})} from ul.link_type where tenant_id = ul.t() and link_type_id = %s"
    s.q(sql, (nlt, lt)); s.commit()
    M['workforce_keeps_its_own_tree_over_the_library_department'] = dict(ok=s.one("select count(*) from ul.link_type where tenant_id = ul.t() and application_id = 2 and code = 'WF_TREE'") == 1)
    sql2 = f"insert into ul.link_type ({', '.join(cols)}) select {pick({'link_type_id': '%s', 'application_id': '2', 'code': chr(39) + 'WF_PRODUCT' + chr(39), 'from_dim_id': '%s', 'to_dim_id': '%s'})} from ul.link_type where tenant_id = ul.t() and link_type_id = %s"
    M['a_tree_on_a_dimension_not_bound_in_workforce_is_refused'] = refused(s, sql2, (nlt + 1, d1['Product'][0], d1['Product'][0], lt), 'not bound in this application')
    # ------------------------------------------------------------------ the Library page's read (ledger.library)
    W = R['library_page'] = {}
    c = person(s, doc)
    lp = c.execute('select ledger.library()').fetchone()[0]; c.commit()
    by = {x['code']: x for x in lp['dimensions']}
    W['signed_in_to_main_with_two_applications'] = dict(got=[lp['application'], [a['code'] for a in lp['applications']]],
                                                        ok=lp['application'] == 'main' and [a['code'] for a in lp['applications']] == ['main', 'workforce'])
    W['department_used_by_both_in_their_own_columns'] = dict(got=by['Department']['bound_in'],
                                                              ok=by['Department']['bound_in'] == [{'application': 'main', 'slot': 1}, {'application': 'workforce', 'slot': 3}])
    W['region_shows_workforce_only'] = dict(got=by['Region']['bound_in'], ok=by['Region']['bound_in'] == [{'application': 'workforce', 'slot': 1}] and by['Region']['owner'] == 'library')
    # ------------------------------------------------------------------ 238: the dimension picker (ledger.create_application)
    K = R['dimension_picker'] = {}
    def tried(conn, args, needle):
        try:
            conn.execute('select ledger.create_application(%s, %s, %s, %s, %s, %s)', args); conn.commit()
            return dict(ok=False, error=None)
        except Exception as x:
            conn.rollback(); return dict(ok=needle in str(x), error=str(x).splitlines()[0])
    K['a_planner_cannot_create_an_application'] = tried(c, ('sales', 'Larkspur Sales', ['Product'], 'main', 'USD', 'Pipeline'), 'only an administrator')
    admin = person(s, doc, 'Admin')
    su().execute("update ul.login_binding set may_approve = true where tenant_id = %s and principal_id = (select principal_id from ul.principal where tenant_id = %s and display_name = 'Admin')", (s.tenant, s.tenant))
    K['an_unknown_dimension_is_refused'] = tried(admin, ('sales', 'Larkspur Sales', ['Nope'], 'main', 'USD', 'Pipeline'), 'no dimension coded Nope')
    K['a_bad_code_is_refused'] = tried(admin, ('Sales Team', 'Larkspur Sales', ['Product'], 'main', 'USD', 'Pipeline'), 'application code')
    K['an_unknown_currency_is_refused'] = tried(admin, ('sales', 'Larkspur Sales', ['Product'], 'main', 'JPY', 'Pipeline'), 'no currency coded JPY')
    K['a_new_application_needs_a_first_model'] = tried(admin, ('sales', 'Larkspur Sales', ['Product'], 'main', 'USD', ''), 'starts with a model')
    s.q("insert into ul.unit (tenant_id, unit_id, code, kind, scale) values (ul.t(), (select max(unit_id) + 1 from ul.unit where tenant_id = ul.t()), 'EUR', 'currency', 2)"); s.commit()
    lp = admin.execute('select ledger.create_application(%s, %s, %s, %s, %s, %s)', ('sales', 'Larkspur Sales', ['Product', 'Region'], 'main', 'EUR', 'Pipeline')).fetchone()[0]; admin.commit()
    sales = next(a for a in lp['applications'] if a['code'] == 'sales')
    K['sales_reports_in_eur_with_its_pipeline_model'] = dict(got=sales, ok=sales['currency'] == 'EUR' and sales['models'] == [{'code': 'Pipeline', 'kind': 'plan'}])
    by = {x['code']: x for x in lp['dimensions']}
    app3 = s.one("select application_id from ul.application where tenant_id = ul.t() and code = 'sales'")
    d3 = dims(s, app3)
    K['sales_uses_product_in_d1_and_region_in_d2'] = dict(got={k: d3.get(k) for k in ('Product', 'Region')},
                                                         ok=d3.get('Product', (0, 0))[1] == 1 and d3.get('Region', (0, 0))[1] == 2)
    K['entity_account_flow_origin_come_with_it'] = dict(got=sorted(d3), ok={'Entity', 'Account', 'Flow', 'Origin'} <= set(d3) and 'Department' not in d3)
    K['the_library_answer_shows_it'] = dict(ok={'application': 'sales', 'slot': 1} in by['Product']['bound_in'])
    K['the_same_code_twice_is_refused'] = tried(admin, ('sales', 'Sales again', [], 'main', 'USD', 'Pipeline'), 'already has an application coded sales')
    K['the_pipeline_model_carries_every_sales_dimension'] = dict(ok=s.one("""select count(*) from ul.model_dimension md join ul.model m on m.tenant_id = md.tenant_id and m.model_id = md.model_id
                                                                              where md.tenant_id = ul.t() and m.code = 'Pipeline'""") == len(d3))
    # an administrator adds a dimension to the library and links it to an application (next free column)
    admin.execute("select ledger.create_dimension('Channel')"); admin.commit()
    lp = admin.execute("select ledger.link_dimension('sales', 'Channel')").fetchone()[0]; admin.commit()
    by = {x['code']: x for x in lp['dimensions']}
    K['channel_added_then_linked_in_the_next_free_column'] = dict(got=by['Channel']['bound_in'], ok=by['Channel']['bound_in'] == [{'application': 'sales', 'slot': 3}])
    def tried2(conn, sql, args, needle):
        try:
            conn.execute(sql, args); conn.commit(); return dict(ok=False)
        except Exception as x:
            conn.rollback(); return dict(ok=needle in str(x), error=str(x).splitlines()[0])
    K['a_planner_cannot_add_a_dimension'] = tried2(c, "select ledger.create_dimension('Other')", None, 'only an administrator')
    K['a_planner_cannot_link_one'] = tried2(c, "select ledger.link_dimension('sales', 'Department')", None, 'only an administrator')
    K['linking_twice_is_refused'] = tried2(admin, "select ledger.link_dimension('sales', 'Channel')", None, 'already bound')
    # ------------------------------------------------------------------ 238: switching between applications
    S = R['switching'] = {}
    one = lambda conn, q, args=None: (conn.execute(q, args).fetchone()[0], conn.commit())[0]
    mine = one(admin, 'select ledger.my_applications()')
    S['an_administrator_may_use_every_application'] = dict(got=mine, ok=mine['current'] == 'main' and sorted(a['code'] for a in mine['applications']) == ['main', 'sales', 'workforce'])
    one(admin, "select ledger.switch_application('sales')")
    S['after_switching_the_sign_in_reads_sales'] = dict(got=one(admin, 'select ledger.application()'), ok=one(admin, 'select ledger.application()')['code'] == 'sales')
    dl = [d['code'] for d in one(admin, 'select ledger.structure_dimensions()')]
    S['structure_shows_sales_dimensions'] = dict(got=dl, ok='Product' in dl and 'Channel' in dl and 'Department' not in dl)
    cat = one(admin, 'select ledger.explore_catalogue()')
    pg = one(admin, 'select ledger.explore(%s)', (json.dumps(cat['view']),))
    S['explore_opens_sales_on_its_first_scenario_with_no_numbers'] = dict(got=[cat['view'].get('pov'), len(pg['rows']), len(pg['columns'])],
        ok=cat['view']['pov'].get('Scenario') == 'Plan' and pg['rows'] == [] and len(pg['columns']) > 0)
    # data entry: the first model takes typed values, so a number typed in sales is kept there and nowhere else
    ent = next(m['code'] for d in cat['dims'] if d['dim'] == 'Entity' for m in d['members'] if m['leaf'])
    ve = dict(cat['view'], suppress='none', pov={'Scenario': 'Plan', 'Entity': ent})
    pe = one(admin, 'select ledger.explore(%s)', (json.dumps(ve),))
    ri = [r['key']['Account'] for r in pe['rows']].index('Salaries')
    ci = [k['key']['Period'] for k in pe['columns']].index('FY2027 P01')
    S['empty_rows_show_every_line_and_salaries_can_be_typed'] = dict(got=pe['states'][pe['cells'][ri][ci]], ok=pe['states'][pe['cells'][ri][ci]]['editable'])
    in_main = lambda: s.q("select count(*) from ul.claim c join ul.application a on a.tenant_id = c.tenant_id and a.application_id = c.application_id "
                          "where c.tenant_id = ul.t() and a.code = 'main'")[0][0]
    before = in_main()
    one(admin, 'select ledger.submit_grid(%s, null, %s, %s, %s)', (str(uuid.uuid4()), json.dumps([{'row': {'Account': 'Salaries'},
        'column': {'Period': 'FY2027 P01'}, 'value': '125000'}]), pe['as_of_tx'], json.dumps({'Scenario': 'Plan', 'Entity': ent})))
    pa = one(admin, 'select ledger.explore(%s)', (json.dumps(dict(ve, suppress='missing')),))
    ra = {r['key']['Account']: pa['values'][i] for i, r in enumerate(pa['rows'])}
    S['a_typed_value_is_kept_in_sales'] = dict(got=ra.get('Salaries', [])[:3], ok='125000' in (ra.get('Salaries') or []))
    S['nothing_lands_in_main'] = dict(got=[before, in_main()], ok=before == in_main())
    # the account tree: sales reads the library's account tree, so Personnel is Salaries plus Benefits and can't be typed
    one(admin, 'select ledger.submit_grid(%s, null, %s, null, %s)', (str(uuid.uuid4()), json.dumps([{'row': {'Account': 'Benefits'},
        'column': {'Period': 'FY2027 P01'}, 'value': '25000'}]), json.dumps({'Scenario': 'Plan', 'Entity': ent})))
    pt = one(admin, 'select ledger.explore(%s)', (json.dumps(dict(ve, suppress='missing')),))
    tv = {r['key']['Account']: pt['values'][i][ci] for i, r in enumerate(pt['rows'])}
    tn = {r['key']['Account']: r['nodes']['Account'] for r in pt['rows']}
    S['personnel_adds_salaries_and_benefits'] = dict(got=tv, ok=tv.get('Personnel') == '150000' and tv.get('Operating_Expense') == '150000'
                                                     and tn['Personnel']['depth'] == 2 and not tn['Personnel']['leaf'])
    rv = [r['key']['Account'] for r in pe['rows']].index('Revenue')
    S['revenue_is_a_total_not_typed'] = dict(got=pe['states'][pe['cells'][rv][ci]].get('why'), ok=not pe['states'][pe['cells'][rv][ci]]['editable'])
    S['typing_a_total_is_refused'] = tried2(admin, 'select ledger.submit_grid(%s, null, %s, null, %s)', (str(uuid.uuid4()), json.dumps([{'row': {'Account': 'Personnel'},
        'column': {'Period': 'FY2027 P01'}, 'value': '1'}]), json.dumps({'Scenario': 'Plan', 'Entity': ent})), 'Personnel is not typed into any model')
    # decision 79 on screen: a plan file loads into sales, every row staged with its lineage, or the whole file refused
    load = lambda rows: one(admin, 'select ledger.load_file(%s, %s)', ('plan.csv', json.dumps(rows)))
    row = lambda acc, amt, **dims: dict(account=acc, entity=ent, period='FY2027 P02', amount=amt, **dims)
    frows = [row('Office_Rent', '1,000.00'), row('Software_Tools', '500'), row('Marketing_Programs', ''),
             row('Subscription_Revenue', '9000', Product='Core_Platform')]
    kept = lambda: s.q("select (select count(*) from ul.claim where tenant_id = ul.t() and load_batch_id is not null), "
                       "(select count(*) from ul.staging_batch where tenant_id = ul.t())")[0]
    k0 = kept()
    pv = one(admin, 'select ledger.load_file(%s, %s, true)', ('plan.csv', json.dumps(frows)))
    S['a_preview_shows_the_lines_and_keeps_nothing'] = dict(got=[pv['claims'], [x['row'] for x in pv['lines']], pv['left_out'], k0, kept()],
        ok=pv['preview'] and pv['claims'] == 3 and [x['row'] for x in pv['lines']] == [1, 2, 4] and pv['lines'][0]['amount'] == '100000'
           and pv['left_out'] == [{'row': 3, 'period': 'FY2027 P02', 'reason': 'no amount'}] and kept() == k0)
    pu = one(admin, 'select ledger.load_file(%s, %s, true)', ('bad.csv', json.dumps([row('Office_Rent', '5'), row('Salries', '5')])))
    S['a_preview_lists_a_code_with_no_match'] = dict(got=pu.get('unmapped'), ok=pu.get('unmapped') == [{'dimension': 'Account', 'code': 'Salries', 'rows': [2]}]
                                                     and pu['claims'] == 0)
    lf = load(frows)
    S['a_plan_file_loads'] = dict(got=lf, ok=lf['claims'] == 3 and lf['dropped'] == 1 and lf['rows'] == 4)
    pl = one(admin, 'select ledger.explore(%s)', (json.dumps(dict(ve, suppress='missing')),))
    c2 = [k['key']['Period'] for k in pl['columns']].index('FY2027 P02')
    lv = {r['key']['Account']: pl['values'][i][c2] for i, r in enumerate(pl['rows'])}
    S['loaded_numbers_add_up_in_the_tree'] = dict(got=lv, ok=lv.get('Programs_And_Tools') == '150000' and lv.get('Office_Rent') == '100000')
    cid = s.q("select c.claim_id from ul.claim c join ul.member a on a.tenant_id = c.tenant_id and a.member_id = c.account_id "
              "where c.tenant_id = ul.t() and a.code = 'Office_Rent' and c.load_batch_id is not null order by c.claim_id desc limit 1")[0][0]
    lin = s.q('select ul.claim_lineage(%s)', (cid,))[0][0]
    S['a_loaded_number_traces_to_its_row'] = dict(got=[lin['file'], lin['source_rows'][0]['row']], ok=lin['file'] == 'plan.csv' and lin['source_rows'][0]['row'] == 1)
    n0 = s.q("select count(*) from ul.claim where tenant_id = ul.t() and load_batch_id is not null")[0][0]
    S['an_unknown_account_refuses_the_file_by_row'] = tried2(admin, 'select ledger.load_file(%s, %s)', ('bad.csv', json.dumps([row('Office_Rent', '5'), row('Salries', '5')])), 'row 2: no account Salries')
    S['too_many_decimals_refused'] = tried2(admin, 'select ledger.load_file(%s, %s)', ('bad.csv', json.dumps([row('Salaries', '5.123')])), 'more decimals than')
    S['a_total_is_not_loaded'] = tried2(admin, 'select ledger.load_file(%s, %s)', ('bad.csv', json.dumps([row('Personnel', '5')])), 'Personnel is a total')
    S['a_refused_file_posts_nothing'] = dict(ok=s.q("select count(*) from ul.claim where tenant_id = ul.t() and load_batch_id is not null")[0][0] == n0)
    # Pentatope's "Start mapping": another system's codes are mapped once, kept, and the file then loads
    erp = [dict(account='6100', entity='US01', period='FY2027 P05', amount='1000'), dict(account='6200', entity='US01', period='FY2027 P05', amount='500'),
           dict(account='4000', entity='US01', period='FY2027 P05', amount='9000', Product='CORE')]
    pm = one(admin, 'select ledger.load_file(%s, %s, true)', ('erp.csv', json.dumps(erp)))
    S['another_systems_codes_are_listed_to_map'] = dict(got=pm.get('unmapped'), ok=sorted((u['dimension'], u['code']) for u in pm.get('unmapped', []))
        == [('Account', '4000'), ('Account', '6100'), ('Account', '6200'), ('Entity', 'US01'), ('Product', 'CORE')])
    S['a_post_with_unmapped_codes_is_refused'] = tried2(admin, 'select ledger.load_file(%s, %s)', ('erp.csv', json.dumps(erp)), 'row 1: no account 6100 in this application and no mapping')
    maps = [dict(dimension='Account', code='6100', member='Office_Rent'), dict(dimension='Account', code='6200', member='Software_Tools'),
            dict(dimension='Account', code='4000', member='Subscription_Revenue'), dict(dimension='Entity', code='US01', member=ent),
            dict(dimension='Product', code='CORE', member='Core_Platform')]
    S['a_planner_cannot_map'] = tried2(c, 'select ledger.save_file_mappings(%s)', (json.dumps(maps),), 'only an administrator')
    S['a_mapping_to_no_member_is_refused'] = tried2(admin, 'select ledger.save_file_mappings(%s)', (json.dumps([dict(dimension='Account', code='6100', member='Nope')]),), 'no member Nope')
    one(admin, 'select ledger.save_file_mappings(%s)', (json.dumps(maps),))
    pm2 = one(admin, 'select ledger.load_file(%s, %s, true)', ('erp.csv', json.dumps(erp)))
    S['after_mapping_the_preview_shows_members'] = dict(got=[(x['account'], x['entity'], x.get('dims')) for x in pm2['lines']],
        ok=not pm2.get('unmapped') and [x['account'] for x in pm2['lines']] == ['Office_Rent', 'Software_Tools', 'Subscription_Revenue']
           and pm2['lines'][2].get('dims') == {'Product': 'Core_Platform'})
    lm = one(admin, 'select ledger.load_file(%s, %s)', ('erp.csv', json.dumps(erp)))
    pe5 = one(admin, 'select ledger.explore(%s)', (json.dumps(dict(ve, suppress='missing')),))
    c5 = [k['key']['Period'] for k in pe5['columns']].index('FY2027 P05')
    v5 = {r['key']['Account']: pe5['values'][i][c5] for i, r in enumerate(pe5['rows'])}
    S['a_mapped_file_loads_and_adds_up'] = dict(got=[lm['claims'], v5.get('Programs_And_Tools')], ok=lm['claims'] == 3 and v5.get('Programs_And_Tools') == '150000')
    raw = s.q("select r.raw->>'account' from ul.staging_row r join ul.staging_batch b on b.tenant_id = r.tenant_id and b.staging_id = r.staging_id "
              "where r.tenant_id = ul.t() and b.file_name = 'erp.csv' and r.row_no = 1 order by b.tx desc limit 1")[0][0]
    S['the_staged_row_keeps_the_files_own_code'] = dict(got=raw, ok=raw == '6100')
    one(admin, 'select ledger.save_file_mappings(%s)', (json.dumps([dict(dimension='Account', code='6100', member='Marketing_Programs')]),))
    pm3 = one(admin, 'select ledger.load_file(%s, %s, true)', ('erp.csv', json.dumps(erp[:1])))
    S['mapping_a_code_again_replaces_it'] = dict(got=pm3['lines'][0]['account'], ok=pm3['lines'][0]['account'] == 'Marketing_Programs')
    # Pentatope's "Add mapping list first": the list as it stands; a planner reads it, an administrator ends a mapping
    fm = one(admin, 'select ledger.file_mappings()')
    fl = {(m['dimension'], m['code']): m['member'] for m in fm['mappings']}
    S['the_list_shows_each_mapping_as_it_stands'] = dict(got={'|'.join(k): v for k, v in fl.items()}, ok=fl.get(('Account', '6100')) == 'Marketing_Programs' and fl.get(('Entity', 'US01')) == ent
        and fl.get(('Product', 'CORE')) == 'Core_Platform' and len(fl) == 5 and fm['may_change'] and 'Office_Rent' in fm['members']['Account'])
    fp = one(c, 'select ledger.file_mappings()')
    S['a_planner_reads_the_list_but_cannot_change_it'] = dict(got=str(fp['may_change']), ok=len(fp['mappings']) == 5 and fp['may_change'] is False)
    S['a_planner_cannot_end_a_mapping'] = tried2(c, 'select ledger.end_file_mapping(%s, %s)', ('Account', '6100'), 'only an administrator')
    fe = one(admin, 'select ledger.end_file_mapping(%s, %s)', ('Account', '6100'))
    pe6 = one(admin, 'select ledger.load_file(%s, %s, true)', ('erp.csv', json.dumps(erp[:1])))
    S['an_ended_mapping_leaves_the_code_unmatched'] = dict(got=pe6.get('unmapped'), ok=len(fe['mappings']) == 4
        and pe6.get('unmapped') == [{'dimension': 'Account', 'code': '6100', 'rows': [1]}])
    S['ending_a_mapping_that_is_gone_is_refused'] = tried2(admin, 'select ledger.end_file_mapping(%s, %s)', ('Account', '6100'), 'no mapping for Account 6100')
    # Pentatope's "Fill the load gaps": ranges and prefixes, months across, undoing a load
    one(admin, 'select ledger.save_file_mappings(%s)', (json.dumps([dict(dimension='Account', code='7100', to='7199', member='Office_Rent'),
        dict(dimension='Account', code='72', match='prefix', member='Software_Tools'), dict(dimension='Account', code='7150', member='Marketing_Programs')]),))
    S['a_range_that_runs_down_is_refused'] = tried2(admin, 'select ledger.save_file_mappings(%s)',
        (json.dumps([dict(dimension='Account', code='7199', to='7100', member='Office_Rent')]),), 'a range runs from 7199 up')
    wide = [{'account': '7105', 'entity': 'US01', 'FY2027 P09': '100', 'FY2027 P10': '200', 'FY2027 P11': ''},
            {'account': '7150', 'entity': 'US01', 'FY2027 P09': '5'}, {'account': '7299', 'entity': 'US01', 'FY2027 P09': '7'},
            {'account': '7105', 'entity': 'US01', 'FY2027 P11': ''}]
    pw = one(admin, 'select ledger.load_file(%s, %s, true)', ('wide.csv', json.dumps(wide)))
    S['months_across_and_range_prefix_exact_mapping'] = dict(got=[(x['row'], x['account'], x['period'], x['amount']) for x in pw['lines']],
        ok=[(x['row'], x['account'], x['period'], x['amount']) for x in pw['lines']] == [(1, 'Office_Rent', 'FY2027 P09', '10000'), (1, 'Office_Rent', 'FY2027 P10', '20000'),
            (2, 'Marketing_Programs', 'FY2027 P09', '500'), (3, 'Software_Tools', 'FY2027 P09', '700')] and [x['row'] for x in pw['left_out']] == [4])
    S['a_row_with_no_period_and_no_months_is_refused'] = tried2(admin, 'select ledger.load_file(%s, %s, true)',
        ('bad.csv', json.dumps([{'account': 'Office_Rent', 'entity': ent}])), 'needs Period and Amount columns, or one column per month')
    lw = one(admin, 'select ledger.load_file(%s, %s)', ('wide.csv', json.dumps(wide)))
    S['the_same_file_twice_is_refused'] = tried2(admin, 'select ledger.load_file(%s, %s)', ('wide.csv', json.dumps(wide)), 'undo that load first')
    rl = one(admin, 'select ledger.recent_loads()')
    S['recent_loads_lists_it_first'] = dict(got=json.dumps(rl[0]), ok=rl[0]['file'] == 'wide.csv' and rl[0]['numbers'] == 4 and not rl[0]['undone'] and rl[0]['tx'] == lw['tx'])
    p9 = lambda: (lambda pg: {r['key']['Account']: pg['values'][i][[k['key']['Period'] for k in pg['columns']].index('FY2027 P09')] for i, r in enumerate(pg['rows'])})(
        one(admin, 'select ledger.explore(%s)', (json.dumps(dict(ve, suppress='none')),)))
    before_undo = p9()
    ud = one(admin, 'select ledger.undo_load(%s)', (rl[0]['load'],))
    after_undo = p9()
    S['undo_takes_back_what_the_file_added'] = dict(got=[ud, before_undo.get('Office_Rent'), after_undo.get('Office_Rent'), after_undo.get('Marketing_Programs')],
        ok=ud['undone'] == 4 and before_undo.get('Office_Rent') == '10000' and after_undo.get('Office_Rent') is None and after_undo.get('Software_Tools') is None)
    S['undoing_twice_is_refused'] = tried2(admin, 'select ledger.undo_load(%s)', (rl[0]['load'],), 'already undone')
    rl2 = one(admin, 'select ledger.recent_loads()')
    S['an_undone_load_is_marked'] = dict(got=str(rl2[0]['undone']), ok=rl2[0]['undone'] is True)
    lw2 = one(admin, 'select ledger.load_file(%s, %s)', ('wide.csv', json.dumps(wide)))
    S['after_an_undo_the_file_loads_again'] = dict(got=lw2['claims'], ok=lw2['claims'] == 4)
    fm2 = one(admin, 'select ledger.end_file_mapping(%s, %s, %s, %s)', ('Account', '7100', 'range', '7199'))
    S['a_range_mapping_is_ended_by_its_range'] = dict(got=len(fm2['mappings']), ok=not any(m['code'] == '7100' for m in fm2['mappings']))
    # decision 188: a number under a dimension its measure doesn't carry is refused (Salaries has no Product); one it carries saves
    cell = lambda acc, val: json.dumps([{'row': {'Account': acc}, 'column': {'Period': 'FY2027 P02'}, 'value': val}])
    ctx = json.dumps({'Scenario': 'Plan', 'Entity': ent, 'Product': 'Core_Platform'})
    S['salaries_under_a_product_is_refused'] = tried2(admin, 'select ledger.submit_grid(%s, null, %s, null, %s)',
                                                      (str(uuid.uuid4()), cell('Salaries', '5000'), ctx), 'Salaries does not carry Product')
    try:
        one(admin, 'select ledger.submit_grid(%s, null, %s, null, %s)', (str(uuid.uuid4()), cell('Subscription_Revenue', '7000'), ctx))
        S['subscription_revenue_under_a_product_saves'] = dict(ok=True)
    except Exception as x:
        admin.rollback(); S['subscription_revenue_under_a_product_saves'] = dict(ok=False, error=str(x).splitlines()[0])
    s.q("insert into ul.application (tenant_id, application_id, code, name, calendar_id, reporting_unit_id) values (ul.t(), 9, 'bare', 'Bare', 1, 1)")
    for code in ('Entity', 'Account', 'Flow', 'Origin'):
        s.q("select ul.bind_dimension(9, %s)", (code,))
    s.commit()   # an application made without the form: dimensions but no scenario
    one(admin, "select ledger.switch_application('bare')")
    try:
        admin.execute("select ledger.explore('{}'::jsonb)"); admin.commit(); S['an_application_without_scenarios_says_so'] = dict(ok=False)
    except Exception as x:
        admin.rollback(); S['an_application_without_scenarios_says_so'] = dict(ok='no scenarios yet' in str(x), error=str(x).splitlines()[0])
    one(admin, "select ledger.switch_application('main')")
    S['switching_back'] = dict(ok=one(admin, 'select ledger.application()')['code'] == 'main')
    pm = one(c, 'select ledger.my_applications()')
    S['a_planner_sees_only_their_application'] = dict(got=pm, ok=[a['code'] for a in pm['applications']] == ['main'])
    S['a_planner_cannot_switch'] = tried2(c, "select ledger.switch_application('sales')", None, 'only the application your sign-in is bound to')
    S['an_unknown_application_is_refused'] = tried2(admin, "select ledger.switch_application('nope')", None, 'no application coded nope')
    return finish(R, f'{RESULTS}/t29_shared_dimensions.json')


if __name__ == '__main__':
    sys.exit(main())
