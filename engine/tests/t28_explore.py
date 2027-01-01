"""Phase G1, decisions 232 to 236 (Pentatope's "Yes, start G1", 2026-12-31): open the application, not a grid.

232 an organisation starts empty and picks the default model only if it wants it; 233 Explore reads the whole
application with every dimension in the point of view, any of them on rows or columns, each measure from its one
source; 234 a measure shows "n/a" (·) at the members of a dimension it doesn't carry; 235 one pass over the facts with
three trees open stays under 300 ms; 236 a value typed in Explore goes through the one door and the models that read it
move on the next read, once the calculation service catches up.

Proven on three organisations, each made from its own document (tests/orgs/) through ulp.onboard with no code or SQL
for any one of them: Larkspur Software and Ridgeline Components built from empty, Harbor Analytics on the default model.
Every expected number is worked here by hand from those documents. Synthetic data only."""
import sys, os, json, uuid, time
sys.path.insert(0, os.environ.get('UL_ROOT', '.'))
from tests.common import *
from tests.t14_ledger_api import su, login
from tests.explore_orgs import build_orgs, org_doc
from ulp.onboard import create_org
from ulp.calcd import catch_up, behind

RESULTS = 'results'
# Decision 235's read limit: 300 ms here and on a developer's machine; GitHub's shared runners are slower and missed
# 300 ms twice on 2026-12-31 (321 ms) with no code change, so CI runs allow 500 ms (Pentatope's "Raise it for CI").
READ_LIMIT_MS = 500 if os.environ.get('CI') else 300


def person(s, doc, name='Planner'):
    """A database login bound to one of the organisation's people (as the gateway would act for them)."""
    a0 = su()
    pid = s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (name,))
    ln = f"x28_{doc['org']}_{name.lower()}_{s.tenant[:6]}"
    a0.execute(f'drop role if exists {ln}'); a0.execute(f'create role {ln} login in role ledger_login')
    a0.execute("insert into ul.login_binding (login_name, tenant_id, principal_id) values (%s, %s, %s)", (ln, s.tenant, pid))
    return login(ln)


def explore(c, v):
    p = c.execute('select ledger.explore(%s)', (json.dumps(v),)).fetchone()[0]
    c.commit()
    return p


def cell(p, row, col):
    """(value, source, editable) at the row whose codes read row ("Engineering/Salaries") and the column col."""
    for i, r in enumerate(p['rows']):
        if '/'.join(r['key'][d] for d in p['axes']['rows']) == row:
            for j, c in enumerate(p['columns']):
                if '/'.join(c['key'][d] for d in p['axes']['columns']) == col:
                    st = p['states'][p['cells'][i][j]]
                    return p['values'][i][j], st['source'], st.get('editable', False)
    return ('no cell', row, col)


def expect(p, want):
    """{"row|col": (value text or None, source)}: every one as said."""
    got = {k: cell(p, *k.split('|'))[:2] for k in want}
    return dict(ok=all(got[k] == tuple(v) for k, v in want.items()), got={k: list(v) for k, v in got.items()})


def refused(c, v, needle, fn='explore', args=None):
    try:
        if fn == 'explore':
            c.execute('select ledger.explore(%s)', (json.dumps(v),))
        else:
            c.execute(fn, args)
        c.rollback()
        return dict(ok=False, got='accepted')
    except Exception as x:
        c.rollback()
        return dict(ok=needle in str(x), got=str(x).splitlines()[0][:200])


def save(c, p, context, cells):
    tx = c.execute('select ledger.submit_grid(%s, null, %s, %s, %s)',
                   (str(uuid.uuid4()), json.dumps(cells), p['as_of_tx'], json.dumps(context))).fetchone()[0]
    c.commit()
    return tx


def fastest(c, v, n=3):
    explore(c, v)                                  # warm
    return min(explore(c, v)['read_ms'] for _ in range(n))


def main():
    R = {}
    # ------------------------------------------------------------------ 232: empty, and the default only when picked
    E = R['empty_organisation'] = {}
    blank, _ = create_org({'org': 'blank', 'name': 'Blank', 'fiscal_years': [2027]})
    E['no_dimension_of_its_own'] = sorted(r[0] for r in blank.q("select code from ul.dim where tenant_id = ul.t()")) == ['Account', 'Entity', 'Flow', 'Origin']
    E['no_model_no_measure_no_scenario'] = blank.one("""select (select count(*) from ul.model where tenant_id = ul.t()) + (select count(*) from ul.scenario where tenant_id = ul.t())
                                                         + (select count(*) from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                                                            where m.tenant_id = ul.t() and d.role = 'account')""") == 0
    orgs = {doc['org']: (doc, s) for doc, s in build_orgs()}
    models = {k: sorted(r[0] for r in s.q("select code from ul.model where tenant_id = ul.t()")) for k, (_, s) in orgs.items()}
    E['built_from_empty_have_only_their_own_models'] = dict(got=models, ok=models['larkspur'] == ['CashFlow', 'Opex', 'Subscriptions', 'Workforce']
        and models['ridgeline'] == ['Capex', 'CashFlow', 'Operations', 'Production', 'Workforce'])
    E['the_default_is_there_when_picked'] = models['harbor'] == ['Capex', 'CashFlow', 'Close', 'Opex', 'Plan', 'Revenue', 'Workforce']
    E['no_organisation_document_is_code'] = all(os.path.exists(os.path.join(os.path.dirname(__file__), 'orgs', f)) and f.endswith('.json')
                                                 for f in ('larkspur_software.json', 'ridgeline_components.json', 'harbor_analytics.json'))
    E['every_number_has_its_file_row'] = all(s.one("""select count(*) = count(c.load_batch_id) and count(*) > 0 from ul.claim c where c.tenant_id = ul.t()""")
                                             for _, s in orgs.values())

    # ------------------------------------------------------------------ Larkspur Software (built from empty)
    doc, s = orgs['larkspur']
    c = person(s, doc)
    L = R['larkspur_software'] = {}
    cat = c.execute('select ledger.explore_catalogue()').fetchone()[0]; c.commit()
    L['catalogue_lists_every_dimension'] = dict(got=[d['dim'] for d in cat['dims']],
        ok=[d['dim'] for d in cat['dims']] == ['Account', 'Entity', 'Department', 'Product', 'Period', 'Scenario', 'Model'])
    p = explore(c, cat['view'] | {'to': 'FY2027 P03'})
    L['opens_with_every_other_dimension_in_the_point_of_view'] = dict(pov=[[x['dim'], x['member']] for x in p['pov']], ok=[x['dim'] for x in p['pov']] == ['Entity', 'Department', 'Product', 'Scenario', 'Model']
        and all(x['top'] for x in p['pov'] if x['dim'] not in ('Scenario',)))
    # March: pay 542,500.00 (Inc 440,500.00 + Labs 102,000.00); revenue 420 x 1,200 + 130 x 300; receipts a month later
    L['every_model_on_one_grid'] = expect(p, {'Salaries|FY2027 P03': ('54250000', 'total'), 'Subscription_Revenue|FY2027 P03': ('54300000', 'total'),
                                              'CF_Receipts|FY2027 P02': ('51600000', 'total'), 'CF_Payroll_Paid|FY2027 P03': ('-64896000', 'total'),
                                              'Headcount|FY2027 Q1': ('5900', 'total')})
    L['a_receipt_a_month_later_is_missing_in_january'] = cell(p, 'CF_Receipts', 'FY2027 P01')[0] is None
    v = dict(rows=['Department', 'Account'], columns=['Period'], pov={'Entity': 'Larkspur_Inc'}, expanded={'Department': 'all', 'Period': 'all'},
             **{'from': 'FY2027 P01', 'to': 'FY2027 P03'})
    p = explore(c, v)
    L['department_on_rows_cash_shows_not_applicable'] = expect(p, {
        'Engineering/Salaries|FY2027 P03': ('22000000', 'received'), 'Engineering/Benefits|FY2027 P03': ('4400000', 'received'),
        'Engineering/Headcount|FY2027 P03': ('2000', 'input'), 'Engineering/CF_Payroll_Paid|FY2027 P03': (None, 'n/a'),
        'Engineering/Subscription_Revenue|FY2027 P03': (None, 'n/a'), 'All_Departments/CF_Payroll_Paid|FY2027 P03': ('-52860000', 'received'),
        'Product_Development/Salaries|FY2027 Q1': ('76800000', 'total')})
    L['an_input_at_its_leaves_is_editable_a_total_is_not'] = dict(got=[cell(p, 'Engineering/Headcount', 'FY2027 P03'), cell(p, 'Engineering/Headcount', 'FY2027 Q1'),
                                                                       cell(p, 'Engineering/Salaries', 'FY2027 P03')],
        ok=cell(p, 'Engineering/Headcount', 'FY2027 P03')[2] and not cell(p, 'Engineering/Headcount', 'FY2027 Q1')[2] and not cell(p, 'Engineering/Salaries', 'FY2027 P03')[2])
    q = explore(c, dict(rows=['Product', 'Account'], columns=['Period'], pov={'Entity': 'Larkspur_Inc'}, expanded={'Product': 'all', 'Period': []},
                        **{'from': 'FY2027 P03', 'to': 'FY2027 P03'}))
    L['product_on_rows'] = expect(q, {'Core_Platform/Subscription_Revenue|FY2027 P03': ('50400000', 'rule'), 'Core_Platform/Salaries|FY2027 P03': (None, 'n/a'),
                                      'All_Products/Salaries|FY2027 P03': ('44050000', 'total')})
    q = explore(c, dict(rows=['Account'], columns=['Model'], pov={'Entity': 'Larkspur_Inc', 'Department': 'Engineering', 'Period': 'FY2027 P03'},
                        **{'from': 'FY2027 P01', 'to': 'FY2027 P03'}))
    L['model_on_columns_shows_each_models_own'] = expect(q, {'Salaries|Workforce': ('22000000', 'rule'), 'Salaries|Opex': ('22000000', 'received'),
                                                             'Headcount|Workforce': ('2000', 'input')})
    L['an_unknown_dimension_is_refused'] = refused(c, dict(rows=['Region']), 'no dimension Region')
    L['typing_a_received_number_is_refused'] = refused(c, None, 'is not typed into any model', 'select ledger.submit_grid(%s, null, %s, %s, %s)',
        (str(uuid.uuid4()), json.dumps([{'row': {'Department': 'Engineering', 'Account': 'Salaries'}, 'column': {'Period': 'FY2027 P03'}, 'value': '1'}]),
         p['as_of_tx'], json.dumps({'Entity': 'Larkspur_Inc', 'Scenario': 'Forecast'})))
    # 236: Engineering's March headcount 20 -> 21: pay +11,000.00, benefits +2,200.00, payroll paid 13,200.00 more
    save(c, p, {'Entity': 'Larkspur_Inc', 'Scenario': 'Forecast'},
         [{'row': {'Department': 'Engineering', 'Account': 'Headcount'}, 'column': {'Period': 'FY2027 P03'}, 'value': '2100'}])
    q = explore(c, v)
    L['after_a_save_the_page_says_calculating'] = dict(ok=q['calculating'] and behind(s) == ['Forecast'], behind=behind(s))
    catch_up(s)
    q = explore(c, v)
    L['the_receiving_models_move_on_the_next_read'] = expect(q, {
        'Engineering/Headcount|FY2027 P03': ('2100', 'input'), 'Engineering/Salaries|FY2027 P03': ('23100000', 'received'),
        'Engineering/Benefits|FY2027 P03': ('4620000', 'received'), 'All_Departments/CF_Payroll_Paid|FY2027 P03': ('-54180000', 'received'),
        'Engineering/Salaries|FY2027 P02': ('22000000', 'received')})
    L['and_the_page_no_longer_says_calculating'] = not q['calculating']
    ms = fastest(c, dict(v, **{'to': 'FY2027 P12'}))
    L['three_trees_open_read_in_one_pass_within_the_read_limit'] = dict(ms=ms, limit_ms=READ_LIMIT_MS, ok=ms < READ_LIMIT_MS)

    # ------------------------------------------------------------------ Ridgeline Components (built from empty)
    doc, s = orgs['ridgeline']
    c = person(s, doc)
    M = R['ridgeline_components'] = {}
    v = dict(rows=['Plant', 'Account'], columns=['Period'], pov={'Entity': 'Ridgeline_Components_Inc'}, expanded={'Plant': 'all', 'Period': 'all'},
             **{'from': 'FY2027 P01', 'to': 'FY2027 P06'})
    p = explore(c, v)
    # Toledo: 40 operators x 4,800.00; equipment 360,000.00 in March, 6,000.00 a month from April; suppliers paid a month later
    M['plant_on_rows'] = expect(p, {
        'Toledo_Plant/Wages|FY2027 P03': ('19200000', 'received'), 'Toledo_Plant/CF_Payroll_Paid|FY2027 P03': (None, 'n/a'),
        'All_Plants/CF_Payroll_Paid|FY2027 P03': ('-43900000', 'received'), 'Toledo_Plant/Depreciation|FY2027 P04': ('600000', 'received'),
        'Toledo_Plant/Depreciation|FY2027 P03': (None, 'missing'), 'All_Plants/CF_Capex_Paid|FY2027 P03': ('-36000000', 'received'),
        'All_Plants/CF_Supplier_Paid|FY2027 P03': ('-36150000', 'received'), 'Midwest/Materials_Cost|FY2027 Q1': ('55800000', 'total'),
        'Toledo_Plant/Operators|FY2027 P03': ('4000', 'input')})
    q = explore(c, dict(rows=['Product_Line', 'Account'], columns=['Period'], pov={'Entity': 'Ridgeline_Components_Inc'}, expanded={'Product_Line': 'all', 'Period': []},
                        **{'from': 'FY2027 P03', 'to': 'FY2027 P03'}))
    M['product_line_on_rows'] = expect(q, {'Gearboxes/Materials_Cost|FY2027 P03': ('10200000', 'total'), 'Gearboxes/Wages|FY2027 P03': (None, 'n/a'),
                                           'Drivetrain/Units_Produced|FY2027 P03': ('260000', 'total'), 'Pumps/Utilities|FY2027 P03': (None, 'n/a')})
    save(c, p, {'Entity': 'Ridgeline_Components_Inc', 'Scenario': 'Forecast'},
         [{'row': {'Plant': 'Toledo_Plant', 'Account': 'Operators'}, 'column': {'Period': 'FY2027 P03'}, 'value': '4200'}])
    catch_up(s)
    q = explore(c, v)
    M['operators_40_to_42_moves_wages_and_cash'] = expect(q, {'Toledo_Plant/Wages|FY2027 P03': ('20160000', 'received'),
                                                              'All_Plants/CF_Payroll_Paid|FY2027 P03': ('-44860000', 'received'),
                                                              'Toledo_Plant/Wages|FY2027 P04': ('19200000', 'received')})
    ms = fastest(c, dict(v, **{'to': 'FY2027 P12'}))
    M['three_trees_open_read_in_one_pass_within_the_read_limit'] = dict(ms=ms, limit_ms=READ_LIMIT_MS, ok=ms < READ_LIMIT_MS)

    # ------------------------------------------------------------------ Harbor Analytics (the default model, picked)
    doc, s = orgs['harbor']
    c = person(s, doc)
    H = R['harbor_analytics'] = {}
    v = dict(rows=['CostCentre', 'Account'], columns=['Period'], pov={'Entity': 'Harbor_US'}, expanded={'CostCentre': 'all', 'Period': 'all'},
             **{'from': 'FY2027 P01', 'to': 'FY2027 P06'})
    p = explore(c, v)
    # Platform Engineering: 12 x 8,400.00 in March, benefits 22%; depreciation 149,400.00 / 36 carries no cost centre
    H['cost_centre_on_rows'] = expect(p, {
        'Platform_Engineering/Salaries|FY2027 P03': ('10080000', 'received'), 'Platform_Engineering/Benefits|FY2027 P03': ('2217600', 'received'),
        'Platform_Engineering/CF_Payroll_Paid|FY2027 P03': (None, 'n/a'), 'Platform_Engineering/Depreciation|FY2027 P03': (None, 'n/a'),
        'All_Cost_Centres/Depreciation|FY2027 P03': ('415000', 'received'), 'All_Cost_Centres/CF_Payroll_Paid|FY2027 P03': ('-16323600', 'received'),
        'Platform_Engineering/Rent|FY2027 P03': ('1800000', 'input'), 'Platform_Engineering/Travel_Expense|FY2027 Q1': ('1980000', 'total')})
    H['the_plan_cash_flow_counts_each_line_once'] = dict(got=[cell(p, 'All_Cost_Centres/PLAN_CASH_FLOW', 'FY2027 P03'), cell(p, 'All_Cost_Centres/CF_Net', 'FY2027 P03')],
        ok=cell(p, 'All_Cost_Centres/PLAN_CASH_FLOW', 'FY2027 P03')[0] == cell(p, 'All_Cost_Centres/CF_Net', 'FY2027 P03')[0] == '-19653600')
    w = dict(rows=['Position', 'Account'], columns=['Period'], pov={'Entity': 'Harbor_US', 'CostCentre': 'Platform_Engineering', 'Model': 'Workforce'},
             expanded={'Position': 'all', 'Period': 'all'}, **{'from': 'FY2027 P01', 'to': 'FY2027 P06'})
    q = explore(c, w)
    H['a_workforce_view_by_position'] = expect(q, {'POS_Platform_Engineers/Headcount|FY2027 P03': ('1200', 'input'),
                                                   'POS_Platform_Engineers/Salaries|FY2027 P03': ('10080000', 'rule')})
    # 12 -> 13 in March: Opex pay 109,200.00, benefits 24,024.00, payroll paid 10,248.00 more
    save(c, q, {'Entity': 'Harbor_US', 'CostCentre': 'Platform_Engineering', 'Scenario': 'Forecast', 'Model': 'Workforce'},
         [{'row': {'Position': 'POS_Platform_Engineers', 'Account': 'Headcount'}, 'column': {'Period': 'FY2027 P03'}, 'value': '1300'}])
    catch_up(s)
    p = explore(c, v)
    H['headcount_12_to_13_moves_opex_and_cash'] = expect(p, {
        'Platform_Engineering/Salaries|FY2027 P03': ('10920000', 'received'), 'Platform_Engineering/Benefits|FY2027 P03': ('2402400', 'received'),
        'Platform_Engineering/Operating_Expense|FY2027 P03': ('16172400', 'total'), 'All_Cost_Centres/CF_Payroll_Paid|FY2027 P03': ('-17348400', 'received')})
    ms = fastest(c, dict(v, **{'to': 'FY2027 P06'}))
    H['three_trees_open_read_in_one_pass_within_the_read_limit'] = dict(ms=ms, limit_ms=READ_LIMIT_MS, ok=ms < READ_LIMIT_MS)
    return finish(R, f'{RESULTS}/t28_explore.json')


if __name__ == '__main__':
    sys.exit(main())
