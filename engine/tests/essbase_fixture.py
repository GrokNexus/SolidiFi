"""A synthetic Essbase application, for testing the Essbase-to-vNext config builder (ulp/ai.py). NOT real Essbase.

No Essbase server was available, so this file writes what one would give a migration team, in the layouts they
come in, and computes the upper levels the way Essbase does, independently of the platform (it shares no code
with ulp/):
  outline.csv     parent/child outline extract (Dimension, Parent, Member, Alias, Consolidation, DataStorage,
                  TimeBalance, Expense, Formula, UDA), as outline-extraction tools write it
  calc.csc        the application's calc script (a member assignment, CALC DIM / AGG, a currency conversion and
                  a DATACOPY the builder cannot convert)
  export.txt      a column export of every stored cell, all levels ("Period" "Scenario" "Entity" "Account" value)
  retrieve.txt    a retrieve of the dynamic calc member (Gross_Margin_Pct) at every entity and period, 2 decimals
  outline_previous.csv  last year's outline in the same layout: the builder compares the two for renames and moves
What it exercises: + and - consolidation operators, ~ (excluded from its parent), contra members (Returns under
revenue, Accumulated_Depreciation under assets), shared members in an alternate rollup of accounts and of entities
(Growth_Markets, a second entity root), an attribute dimension (Market_Size, with each entity's association in an
Attribute column), several UDAs on one member (';'-separated: an account type plus others such as Flash), TB Last
balances and headcount, a stored member assignment in the calc script, a two-pass dynamic ratio, and between last
year's outline and this year's one rename (Service_Revenue became Sales_Services, same alias and parent) and one
move (Freight moved from Opex to Cost_of_Sales). Single currency (USD). Every name and number here is made up.
"""
import os, random, csv
from fractions import Fraction as F

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, 'fixtures', 'essbase')

# (dimension, parent, member, alias, consolidation, storage, time balance, expense, formula, uda)
OUTLINE = [
    ('Account', '', 'Net_Income', 'Net income', '+', 'Store', '', '', '', ''),
    ('Account', 'Net_Income', 'Gross_Profit', 'Gross profit', '+', 'Store', '', '', '', ''),
    ('Account', 'Gross_Profit', 'Total_Revenue', 'Revenue', '+', 'Store', '', '', '', 'Revenue;Flash'),
    ('Account', 'Total_Revenue', 'Sales_Product', 'Product sales', '+', 'Store', '', '', '', ''),
    ('Account', 'Total_Revenue', 'Sales_Services', 'Services', '+', 'Store', '', '', '', ''),
    ('Account', 'Total_Revenue', 'Returns', 'Returns and allowances', '-', 'Store', '', '', '', ''),
    ('Account', 'Gross_Profit', 'Cost_of_Sales', 'Cost of sales', '-', 'Store', '', 'E', '', 'Expense;Flash'),
    ('Account', 'Cost_of_Sales', 'Materials', 'Materials', '+', 'Store', '', 'E', '', ''),
    ('Account', 'Cost_of_Sales', 'Freight', 'Freight in', '+', 'Store', '', 'E', '', ''),
    ('Account', 'Net_Income', 'Opex', 'Operating expenses', '-', 'Store', '', 'E', '', 'Expense'),
    ('Account', 'Opex', 'Salaries', 'Salaries', '+', 'Store', '', 'E', '', ''),
    ('Account', 'Opex', 'Bonus_Accrual', 'Bonus accrual', '+', 'Store', '', 'E', '', ''),
    ('Account', 'Opex', 'Rent', 'Rent', '+', 'Store', '', 'E', '', ''),
    ('Account', 'Opex', 'Depreciation', 'Depreciation', '+', 'Store', '', 'E', '', ''),
    ('Account', '', 'Balance_Sheet', 'Balance sheet', '~', 'Label Only', '', '', '', ''),
    ('Account', 'Balance_Sheet', 'Total_Assets', 'Total assets', '~', 'Store', 'Last', '', '', 'Asset'),
    ('Account', 'Total_Assets', 'Cash', 'Cash', '+', 'Store', 'Last', '', '', ''),
    ('Account', 'Total_Assets', 'Receivables', 'Receivables', '+', 'Store', 'Last', '', '', ''),
    ('Account', 'Total_Assets', 'PPE', 'Property, plant and equipment', '+', 'Store', 'Last', '', '', ''),
    ('Account', 'Total_Assets', 'Accumulated_Depreciation', 'Accumulated depreciation', '-', 'Store', 'Last', '', '', ''),
    ('Account', 'Balance_Sheet', 'Total_Liabilities', 'Total liabilities', '~', 'Store', 'Last', '', '', 'Liability'),
    ('Account', 'Total_Liabilities', 'Payables', 'Payables', '+', 'Store', 'Last', '', '', ''),
    ('Account', 'Total_Liabilities', 'Accrued_Bonus', 'Accrued bonus', '+', 'Store', 'Last', '', '', ''),
    ('Account', 'Balance_Sheet', 'Total_Equity', 'Total equity', '~', 'Store', 'Last', '', '', 'Equity'),
    ('Account', 'Total_Equity', 'Share_Capital', 'Share capital', '+', 'Store', 'Last', '', '', ''),
    ('Account', 'Total_Equity', 'Retained_Earnings', 'Retained earnings', '+', 'Store', 'Last', '', '', ''),
    ('Account', '', 'Statistics', 'Statistics', '~', 'Label Only', '', '', '', ''),
    ('Account', 'Statistics', 'Headcount', 'Headcount', '~', 'Store', 'Last', '', '', 'Statistical;HR_Owned'),
    ('Account', 'Statistics', 'Gross_Margin_Pct', 'Gross margin %', '~', 'Dynamic Calc', '', '', '"Gross_Profit" / "Total_Revenue" * 100;', 'Statistical'),
    ('Account', '', 'Revenue_KPI', 'Revenue (KPI view)', '~', 'Store', '', '', '', 'Revenue'),
    ('Account', 'Revenue_KPI', 'Sales_Product', '', '+', 'Shared Member', '', '', '', ''),
    ('Account', 'Revenue_KPI', 'Sales_Services', '', '+', 'Shared Member', '', '', '', ''),
    ('Entity', '', 'Total_Group', 'Total group', '+', 'Store', '', '', '', ''),
    ('Entity', 'Total_Group', 'NA', 'North America', '+', 'Store', '', '', '', ''),
    ('Entity', 'NA', 'E_US', 'US Inc', '+', 'Store', '', '', '', ''),
    ('Entity', 'NA', 'E_CA', 'Canada Ltd', '+', 'Store', '', '', '', 'Local_GAAP'),
    ('Entity', 'Total_Group', 'EU', 'Europe', '+', 'Store', '', '', '', ''),
    ('Entity', 'EU', 'E_UK', 'UK Ltd', '+', 'Store', '', '', '', ''),
    ('Entity', 'EU', 'E_DE', 'Germany GmbH', '+', 'Store', '', '', '', 'Local_GAAP;Works_Council'),
    # an alternate entity rollup: a second root whose children are shared members
    ('Entity', '', 'Growth_Markets', 'Growth markets', '~', 'Store', '', '', '', ''),
    ('Entity', 'Growth_Markets', 'E_CA', '', '+', 'Shared Member', '', '', '', ''),
    ('Entity', 'Growth_Markets', 'E_DE', '', '+', 'Shared Member', '', '', '', ''),
    ('Period', '', 'YearTotal', 'Year', '+', 'Store', '', '', '', ''),
] + [('Period', 'YearTotal', f'Qtr{q}', f'Quarter {q}', '+', 'Store', '', '', '', '') for q in range(1, 5)] + [
    ('Period', f'Qtr{i // 3 + 1}', m, m, '+', 'Store', '', '', '', '')
    for i, m in enumerate(['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'])] + [
    ('Scenario', '', 'Actual', 'Actual', '+', 'Store', '', '', '', '')]

# The attribute dimension Market_Size and each entity's association (the outline's Attribute column)
ATTRIBUTE_DIMS = [('Market_Size', '', 'Market_Size', 'Market size'), ('Market_Size', 'Market_Size', 'Small', 'Small market'),
                  ('Market_Size', 'Market_Size', 'Large', 'Large market')]
ATTRIBUTE_OF = {'E_US': 'Market_Size:Large', 'E_UK': 'Market_Size:Large', 'E_CA': 'Market_Size:Small', 'E_DE': 'Market_Size:Small'}
# last year's outline: Sales_Services was called Service_Revenue (same alias and parent), Freight sat under Opex
PREVIOUS_NAMES = {'Sales_Services': 'Service_Revenue'}
PREVIOUS_PARENT = {'Freight': 'Opex'}

CALC = """/* Monthly close: Actual. Generated test fixture, not a real application. */
SET UPDATECALC OFF;
SET AGGMISSG ON;
FIX ("Actual")
  FIX (@LEVMBRS("Entity", 0), @LEVMBRS("Period", 0))
    "Bonus_Accrual" = "Salaries" * 0.1;
  ENDFIX
  CALC DIM ("Account", "Entity");
  AGG ("Entity");
ENDFIX
/* translate local books to the reporting currency */
CCONV "Act_Rate"->"USD";
DATACOPY "Actual" TO "Forecast";
"""
MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec']


def essbase_values(seed=11):
    """Level-0 data and every upper cell, computed as Essbase would. Values in cents (Fractions for ratios)."""
    r = random.Random(seed)
    rows = [o for o in OUTLINE if o[5] != 'Shared Member']
    kids = {}
    for d, p, m, *_ in OUTLINE:
        kids.setdefault((d, p), []).append(m)
    op = {(o[1], o[2]): o[4] for o in OUTLINE}
    store = {o[2]: o[5] for o in rows}
    tbal = {o[2]: o[6] for o in rows}
    leaves = lambda d: [o[2] for o in rows if o[0] == d and not kids.get((d, o[2])) and o[5] not in ('Label Only', 'Dynamic Calc')]
    ents, accts = leaves('Entity'), leaves('Account')
    data = {}
    for e in ents:
        for i, m in enumerate(MONTHS):
            for a in accts:
                if a == 'Bonus_Accrual':
                    continue
                if a == 'Headcount':
                    v = r.randint(20, 400) * 100
                elif a == 'Salaries':
                    v = r.randint(50_000, 150_000) * 100           # whole dollars, so the bonus is whole cents
                elif tbal.get(a) == 'Last':
                    v = r.randint(1_000_000, 90_000_000)
                else:
                    v = r.randint(*{'Sales_Product': (40_000_000, 90_000_000), 'Sales_Services': (10_000_000, 30_000_000),
                                    'Returns': (500_000, 3_000_000), 'Materials': (15_000_000, 35_000_000)}.get(a, (500_000, 4_000_000)))
                data[(m, e, a)] = v
            data[(m, e, 'Bonus_Accrual')] = data[(m, e, 'Salaries')] // 10    # the calc script
    # Entity dimension: + rollup (an alternate root adds up its shared members)
    def eleaves(x):
        """The leaf entities an entity adds up: ~ children are left out; shared members count under their alternate parent."""
        ch = kids.get(('Entity', x))
        if not ch:
            return [x]
        return [y for c in ch if op[(x, c)] != '~' for y in eleaves(c)]
    ent_all = [o[2] for o in rows if o[0] == 'Entity']
    acc_all = [o[2] for o in OUTLINE if o[0] == 'Account' and o[5] not in ('Label Only', 'Dynamic Calc', 'Shared Member')]
    acc_parents = [(o[1], o[2]) for o in OUTLINE if o[0] == 'Account']

    def acct_value(m, e, a, memo):
        """Account dimension rollup with operators (+, -, ~), shared members included under their alternate parent."""
        k = (m, e, a)
        if k in memo:
            return memo[k]
        ch = kids.get(('Account', a))
        if not ch:
            v = sum((data.get((m, x, a), 0) for x in eleaves(e)), 0)
        else:
            v = 0
            for c in ch:
                o = op[(a, c)]
                if o == '~':
                    continue
                cv = acct_value(m, e, c, memo)
                v += cv if o == '+' else -cv
        memo[k] = v
        return v
    memo, cells = {}, {}
    for e in ent_all:
        for a in acc_all:
            for m in MONTHS:
                cells[(m, e, a)] = acct_value(m, e, a, memo)
            # Period: TB Last members take the quarter's / year's last month; flows sum
            for q in range(1, 5):
                ms = MONTHS[3 * (q - 1):3 * q]
                cells[(f'Qtr{q}', e, a)] = cells[(ms[-1], e, a)] if tbal.get(a) == 'Last' else sum(cells[(x, e, a)] for x in ms)
            cells[('YearTotal', e, a)] = cells[('Dec', e, a)] if tbal.get(a) == 'Last' else sum(cells[(x, e, a)] for x in MONTHS)
    ratio = {}
    for (m, e, a), v in list(cells.items()):
        if a == 'Total_Revenue' and v:
            ratio[(m, e)] = F(cells[(m, e, 'Gross_Profit')], v) * 100
    return cells, ratio


def write(seed=11):
    os.makedirs(OUT, exist_ok=True)
    head = ['Dimension', 'Parent', 'Member', 'Alias', 'Consolidation', 'DataStorage', 'TimeBalance', 'Expense', 'Formula', 'UDA', 'Attribute']
    attr_rows = [(d, p, m, al, '', 'Attribute', '', '', '', '') for d, p, m, al in ATTRIBUTE_DIMS]

    def rows_of(outline):
        return [r + (ATTRIBUTE_OF.get(r[2], '') if r[0] == 'Entity' and r[5] != 'Shared Member' else '',) for r in outline + attr_rows]
    with open(os.path.join(OUT, 'outline.csv'), 'w', newline='') as f:
        w = csv.writer(f)
        w.writerow(head)
        w.writerows(rows_of(OUTLINE))
    prev = []
    for r in OUTLINE:
        r = list(r)
        if r[0] == 'Account':
            r[2] = PREVIOUS_NAMES.get(r[2], r[2])
            if r[5] != 'Shared Member':
                r[1] = PREVIOUS_PARENT.get(r[2], r[1])
        prev.append(tuple(r))
    with open(os.path.join(OUT, 'outline_previous.csv'), 'w', newline='') as f:
        w = csv.writer(f)
        w.writerow(head)
        w.writerows(rows_of(prev))
    with open(os.path.join(OUT, 'calc.csc'), 'w') as f:
        f.write(CALC)
    cells, ratio = essbase_values(seed)
    with open(os.path.join(OUT, 'export.txt'), 'w') as f:
        for (m, e, a), v in sorted(cells.items(), key=lambda kv: (kv[0][1], kv[0][2], kv[0][0])):
            if v:
                sign = '-' if v < 0 else ''
                f.write(f'"{m}" "Actual" "{e}" "{a}" {sign}{abs(v) // 100}.{abs(v) % 100:02d}\n')
    with open(os.path.join(OUT, 'retrieve.txt'), 'w') as f:
        f.write('Account\tScenario\tEntity\tPeriod\tValue\n')
        for (m, e), v in sorted(ratio.items(), key=lambda kv: (kv[0][1], kv[0][0])):
            q = round(v * 100)          # Python rounds a Fraction half to even
            f.write(f'Gross_Margin_Pct\tActual\t{e}\t{m}\t{"-" if q < 0 else ""}{abs(q) // 100}.{abs(q) % 100:02d}\n')
    return OUT


if __name__ == '__main__':
    print(write())
