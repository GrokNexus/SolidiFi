"""Milestone M1.2: the demo company behind the Opex screen. Applied to a tenant made by the gateway test's seed
(engine/tests/t23_gateway.py), by api/dev_server.py, so `make demo` and `make gateway-dev` open it. Every figure is a
claim; the typed ones equal the canvas's (web/canvas/src/grids/opex.json). Salaries and Benefits come from Workforce and
Depreciation from Capex through their contracts; they show in a grid when the calculation runs live (milestone M2)."""
import json, os
from ulp.engine import Engine
from ulp.pack import Loader
from tests.t18_capability_gaps import Writer

HERE = os.path.dirname(os.path.abspath(__file__))
OPEX_JSON = os.path.join(HERE, '..', '..', 'web', 'canvas', 'src', 'grids', 'opex.json')
MONTHS = [f'FY2027 P{i:02d}' for i in range(1, 7)]
TYPED = (('Rent', 'rent'), ('Travel_Expense', 'travel'), ('Other_Opex', 'other'))


def split(total, n=6):
    """A total over n months, largest remainder (integers in minor units)."""
    q, r = divmod(total, n)
    return [q + (1 if i < r else 0) for i in range(n)]


def demo_opex(s):
    rows = json.load(open(OPEX_JSON))['rows']
    admin = s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = 'Admin'")
    L = Loader(s, actor=admin); L.app = 1
    L.apply({'scenarios': [{'code': 'Budget', 'class': 'plan'}],
             'members': {'Entity': [{'code': 'US_Parent', 'attrs': {'currency': 'USD'}}], 'CostCentre': ['Platform_Engineering'],
                         'Position': ['POS_Platform_Engineers']},
             'links': [{'type': 'entity_rollup', 'from': 'US_Parent', 'to': 'TOTAL'},
                       {'type': 'cc_entity', 'from': 'Platform_Engineering', 'to': 'US_Parent'},
                       {'type': 'cc_rollup', 'from': 'Platform_Engineering', 'to': 'ALL_CC'},
                       {'type': 'position_cc', 'from': 'POS_Platform_Engineers', 'to': 'Platform_Engineering', 'weight': 1},
                       {'type': 'entity_controller', 'from': 'US_Parent', 'to': 'Planner'}]}, 'demo company')
    s.commit()
    e = Engine(s)
    W = Writer(s, e)
    cc = {'CostCentre': 'Platform_Engineering'}
    pos = dict(cc, Position='POS_Platform_Engineers')
    # the forecast: 12 engineers at 8,200 a month, a raise to 8,400 in March, a hire in May; benefits 22% of pay
    fc = [(1200, 820000), (1200, 820000), (1200, 840000), (1200, 840000), (1300, 840000), (1300, 840000)]
    # the budget: a hire and raises in the second quarter, benefits 22% then 22.2%
    bu = [(1100, 800000, 220000), (1000, 890000, 220000), (1000, 890000, 220000), (1000, 1130000, 222000), (1000, 1130000, 222000), (1200, 950000, 222000)]
    for i, per in enumerate(MONTHS):
        for scen, hc, sal, rate in (('Forecast', fc[i][0], fc[i][1], 220000), ('Budget',) + bu[i]):
            W.add('Workforce', scen, per, 'US_Parent', 'Headcount', hc, 'EA', pos)
            W.add('Workforce', scen, per, 'US_Parent', 'Avg_Salary', sal, 'USD', pos)
            W.add('Workforce', scen, per, 'US_Parent', 'Benefit_Rate', rate, 'PCT')
        for acc, key in TYPED:
            W.add('Opex', 'Forecast', per, 'US_Parent', acc, rows[key]['v'][i] * 100, 'USD', cc)
    for acc, key in TYPED:
        for i, v in enumerate(split(rows[key]['b'] * 100)):
            W.add('Opex', 'Budget', MONTHS[i], 'US_Parent', acc, v, 'USD', cc)
    # the build cluster, 149,400 in December: 36 months of depreciation from January
    for scen in ('Forecast', 'Budget'):
        W.add('Capex', scen, 'FY2026 P12', 'US_Parent', 'PPE', 149400_00, 'USD')
    W.flush('demo plan')
    s.q("select ul.derive_security(1, %s)", (e.pend[e.pid[MONTHS[-1]]],)); s.commit()
    L = Loader(s, actor=admin); L.app = 1
    L.apply({'definitions': [
        dict(kind='grid', code='plan_opex', title='Operating expenses', source='ledger', scenarios=['Forecast'],
             **{'from': MONTHS[0], 'to': MONTHS[-1]},
             context=[{'dim': 'Entity', 'select': 'US_Parent'}, {'dim': 'Scenario', 'select': 'Forecast'}],
             rows=[{'dim': 'Account', 'set': 'idescendants(Operating_Expense)', 'expand': 'all'}], columns=['Period'], suppress='empty',
             writable={'model': 'Opex', 'accounts': [a for a, _ in TYPED]}),
        dict(kind='grid', code='plan_opex_h1', title='Operating expenses, H1 against budget', source='ledger', scenarios=['Forecast', 'Budget'],
             **{'from': MONTHS[0], 'to': MONTHS[-1]}, rows=['Account'], columns='Scenario',
             filters={'Entity': ['US_Parent'], 'Account': [a for a, _ in TYPED]}, variance={'observed': 'Forecast', 'baseline': 'Budget'})]},
            'demo grids')
    s.commit()
