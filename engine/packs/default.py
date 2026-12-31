"""The universal default model: a template an organisation may pick (decision 232), never there unless picked; an
organisation starts empty (ulp.onboard). Picked, it works on day one, whatever the industry. A company extends it
(packs/<company>.py) and never edits it. Everything here is data applied by ulp.pack.Loader through DML.

Booked grain (claim slots): Entity, Account, Flow, Origin, Counterparty + d1 CostCentre, d2 Product, d3 Project,
d4 Position. d5 and d6 are left free for the company's own dimensions.
Derived grain (no slot, reached through links): Function, Location, Region, Segment, Person, Group, Book view,
ProfitCentre, CloseTask, Control, Process.

Effects: a link type with no 'effects' inherits its semantic's set (ul.link_semantic.effects). The types below that
declare a narrower set were checked with Engine.preview(verify=True): nothing outside the set moved (t03).
"""

PERSON_DIMS = ('Person',)

# a classification only re-keys derived views, checks and definitions: it never moves a consolidated balance
MAP_ONLY = ['mappings', 'claims', 'plans', 'checks', 'definitions']

# The enterprise plan of the default (decisions 75 and 76): five models joined by contracts, written in the rule language.
#   WORKFORCE --salaries, benefits (position -> cost centre)--> OPEX --pay, same month--> CASH FLOW
#   CAPEX --depreciation, 36 months from the next--> OPEX --suppliers, a month later--> CASH FLOW
#   CAPEX --spend, same month--> CASH FLOW        REVENUE --receipts, 60% after 1 month, 40% after 2--> CASH FLOW
PLAN_RULES = [
    ('rule', 'wf_salaries', """rule wf_salaries "Pay: headcount times average salary"
  model Workforce
  Salaries = Headcount * Avg_Salary
end"""),
    ('rule', 'wf_benefits', """rule wf_benefits "Benefits: a rate of pay, set per entity"
  model Workforce
  Benefits = Salaries * Benefit_Rate[CostCentre = none, Position = none]
end"""),
    ('rule', 'rev_revenue', """rule rev_revenue "Revenue: units sold times price, booked as a credit"
  model Revenue
  Revenue = -(Units_Sold * Price_Per_Unit)
end"""),
    ('rule', 'cf_net', """rule cf_net "Net cash flow of the plan"
  model CashFlow
  CF_Net = CF_Receipts + CF_Payroll_Paid + CF_Supplier_Paid + CF_Capex_Paid
end"""),
    ('model_contract', 'wf_to_opex', """contract wf_to_opex "Workforce cost into operating expenses, by cost centre"
  from Workforce to Opex
  move Salaries -> Salaries, Benefits -> Benefits
  grain Position -> CostCentre via position_cc
  timing same_month
end"""),
    ('model_contract', 'capex_to_opex', """contract capex_to_opex "Depreciation of planned capital spend, 36 months from the month after"
  from Capex to Opex
  move PPE -> Depreciation
  grain all -> none
  timing straight_line 36 after 1
end"""),
    ('model_contract', 'opex_to_cash_payroll', """contract opex_to_cash_payroll "Pay and benefits are paid in the month"
  from Opex to CashFlow
  move Salaries -> CF_Payroll_Paid negate, Benefits -> CF_Payroll_Paid negate
  grain all -> none
  timing same_month
end"""),
    ('model_contract', 'opex_to_cash_suppliers', """contract opex_to_cash_suppliers "Suppliers are paid a month later"
  from Opex to CashFlow
  move Rent -> CF_Supplier_Paid negate, Other_Opex -> CF_Supplier_Paid negate, Travel_Expense -> CF_Supplier_Paid negate
  grain all -> none
  timing lag 1
end"""),
    ('model_contract', 'capex_to_cash', """contract capex_to_cash "Capital spend is paid in the month"
  from Capex to CashFlow
  move PPE -> CF_Capex_Paid negate
  grain all -> none
  timing same_month
end"""),
    ('model_contract', 'rev_to_cash', """contract rev_to_cash "Customers pay 60% a month after the sale and 40% two months after"
  from Revenue to CashFlow
  move Revenue -> CF_Receipts negate
  grain all -> none
  timing profile (1: 60%, 2: 40%)
end"""),
]

PACK = {
    'units': [
        {'code': 'USD', 'kind': 'currency', 'scale': 2}, {'code': 'EUR', 'kind': 'currency', 'scale': 2},
        {'code': 'GBP', 'kind': 'currency', 'scale': 2}, {'code': 'JPY', 'kind': 'currency', 'scale': 0},
        {'code': 'CAD', 'kind': 'currency', 'scale': 2}, {'code': 'BRL', 'kind': 'currency', 'scale': 2},
        {'code': 'INR', 'kind': 'currency', 'scale': 2}, {'code': 'SGD', 'kind': 'currency', 'scale': 2},
        {'code': 'EA', 'kind': 'count', 'scale': 2}, {'code': 'HR', 'kind': 'time', 'scale': 2},
        {'code': 'PCT', 'kind': 'ratio', 'scale': 4},        # 35.5% is stored as 355000
        # activity units for emissions (decision 50): litres of fuel, kilowatt hours of electricity
        {'code': 'L', 'kind': 'volume', 'scale': 2}, {'code': 'KWH', 'kind': 'energy', 'scale': 2},
    ],
    'calendar': {'pattern': 'month_12', 'fy_start_month': 1},
    'fiscal_years': [2025, 2026, 2027],
    'application': {'code': 'main', 'name': 'Universal default', 'reporting_currency': 'USD'},
    'scenarios': [
        {'code': 'Actual', 'class': 'actual'}, {'code': 'Plan', 'class': 'plan'}, {'code': 'Forecast', 'class': 'forecast'},
        {'code': 'Rates', 'class': 'actual', 'purpose': 'rate_set'},
    ],
    # Close and the generic Plan, then five component models of one enterprise plan that work as one application
    # (decision 75): each holds its own accounts (model_accounts below) and reaches another only through a contract
    'models': [{'code': 'Close', 'kind': 'close'}, {'code': 'Plan', 'kind': 'plan'},
               {'code': 'Workforce', 'kind': 'plan'}, {'code': 'Revenue', 'kind': 'plan'}, {'code': 'Opex', 'kind': 'plan'},
               {'code': 'Capex', 'kind': 'plan'}, {'code': 'CashFlow', 'kind': 'plan'}],
    'dims': [
        {'code': 'Entity', 'role': 'entity'}, {'code': 'Account', 'role': 'account'}, {'code': 'Flow', 'role': 'flow'},
        {'code': 'Origin', 'role': 'origin'}, {'code': 'Counterparty', 'role': 'counterparty'}, {'code': 'Book', 'role': 'book'},
        {'code': 'CostCentre', 'role': 'custom', 'slot': 1}, {'code': 'Product', 'role': 'custom', 'slot': 2},
        {'code': 'Project', 'role': 'custom', 'slot': 3}, {'code': 'Position', 'role': 'custom', 'slot': 4, 'sensitivity': 'personal'},
        {'code': 'Function', 'role': 'derived'}, {'code': 'Location', 'role': 'derived'}, {'code': 'Region', 'role': 'derived'},
        {'code': 'Segment', 'role': 'derived'}, {'code': 'Person', 'role': 'derived', 'sensitivity': 'personal', 'identity': True},
        {'code': 'Group', 'role': 'derived'},
        # profit centres: management P&L responsibility, derived from the cost centre (like SAP's CC -> PC)
        {'code': 'ProfitCentre', 'role': 'derived'},
        # the close and its controls: tasks that wait on each other, controls that cover key accounts per entity
        {'code': 'CloseTask', 'role': 'derived'}, {'code': 'Control', 'role': 'derived'}, {'code': 'Process', 'role': 'derived'},
        # Pillar Two (decision 46): where an entity is taxed, and a GloBE sub-group computed on its own; emission scopes (decision 50)
        {'code': 'Jurisdiction', 'role': 'derived'}, {'code': 'TaxGroup', 'role': 'derived'}, {'code': 'EmissionScope', 'role': 'derived'},
    ],
    # flows make translation, CTA and the cash flow statement work without configuration
    'flows': ['F_OPEN', 'F_MVT', 'F_ACQ', 'F_DISP', 'F_RECLASS', 'F_FX', 'F_DIV'],
    'origins': ['O_LEDGER', 'O_ADJ', 'O_ALLOC', 'O_ELIM'],
    'engine_origins': ['O_ELIM'],      # consolidation entries are engine output, never posted
    'attrs': [
        {'dim': 'Entity', 'code': 'currency', 'type': 'text'},
        {'dim': 'Person', 'code': 'annual_pay', 'type': 'number', 'sensitivity': 'personal'},
        {'dim': 'Position', 'code': 'grade', 'type': 'text'},
        # who a counterparty is: a customer, a vendor, a group company (then it must be an entity), a JV partner
        {'dim': 'Counterparty', 'code': 'kind', 'type': 'list', 'allowed': ['customer', 'vendor', 'intercompany', 'partner', 'other']},
        {'dim': 'Account', 'code': 'key_control', 'type': 'bool'},       # a control must cover it in every entity that books it
        # a monetary item keeps its amount under hyperinflation; a non-monetary one is restated by the price index (IAS 29)
        {'dim': 'Account', 'code': 'monetary', 'type': 'bool'},
        # what an account is in the GloBE computation (decision 46)
        {'dim': 'Account', 'code': 'pillar_two', 'type': 'list', 'allowed': ['covered_tax', 'excluded_income', 'payroll', 'tangible_asset']},
        # a jurisdiction with a qualified domestic minimum top-up tax collects its own top-up
        {'dim': 'Jurisdiction', 'code': 'qdmtt', 'type': 'bool'},
        {'dim': 'CloseTask', 'code': 'duration_hours', 'type': 'number'},
        # a price account is money per one of this unit (decision 76: the rule language's types)
        {'dim': 'Account', 'code': 'per_unit', 'type': 'text'},
    ],
    'members': {
        'Account': [
            # balance sheet
            {'code': 'Cash', 'class': 'asset', 'cf': 'cash', 'attrs': {'key_control': True, 'monetary': True}},
            {'code': 'Receivables', 'class': 'asset', 'cf': 'operating', 'attrs': {'key_control': True, 'monetary': True}},
            {'code': 'IC_Receivable', 'class': 'asset', 'cf': 'operating', 'role': 'ic_receivable', 'attrs': {'monetary': True}},
            {'code': 'Inventory', 'class': 'asset', 'cf': 'operating'},
            # stock bought from a group company, claimed with that company as counterparty (unrealised profit)
            {'code': 'IC_Inventory', 'class': 'asset', 'cf': 'operating', 'role': 'ic_inventory'},
            {'code': 'PPE', 'class': 'asset', 'cf': 'investing', 'attrs': {'pillar_two': 'tangible_asset'}},
            {'code': 'Accumulated_Depreciation', 'class': 'asset', 'cf': 'non_cash', 'attrs': {'pillar_two': 'tangible_asset'}},
            {'code': 'Investment', 'class': 'asset', 'cf': 'investing', 'role': 'investment', 'rate': 'historical'},
            {'code': 'Goodwill', 'class': 'asset', 'cf': 'non_cash', 'role': 'goodwill'},
            {'code': 'Payables', 'class': 'liability', 'cf': 'operating', 'attrs': {'key_control': True, 'monetary': True}},
            {'code': 'IC_Payable', 'class': 'liability', 'cf': 'operating', 'role': 'ic_payable', 'attrs': {'monetary': True}},
            {'code': 'Accrued_Payroll', 'class': 'liability', 'cf': 'operating', 'attrs': {'monetary': True}},
            {'code': 'Debt', 'class': 'liability', 'cf': 'financing', 'attrs': {'monetary': True}},
            {'code': 'Share_Capital', 'class': 'equity', 'cf': 'financing', 'role': 'share_capital'},
            {'code': 'Retained_Earnings', 'class': 'equity', 'cf': 'none', 'role': 'retained_earnings'},
            {'code': 'Dividends_Declared', 'class': 'equity', 'cf': 'financing', 'role': 'ic_dividend_paid'},
            {'code': 'CTA', 'class': 'equity', 'cf': 'none', 'role': 'cta'},
            {'code': 'NCI_Equity', 'class': 'equity', 'cf': 'none', 'role': 'nci_equity'},
            {'code': 'Consol_Equity_Adj', 'class': 'equity', 'cf': 'none', 'role': 'consol_equity_adj'},
            {'code': 'IC_Diff_BS', 'class': 'equity', 'cf': 'none', 'role': 'ic_diff_bs'},
            # a merger: intercompany between the merged entities extinguished, and the merged entity's equity (decision 40)
            {'code': 'Merger_Reserve', 'class': 'equity', 'cf': 'none', 'role': 'merger_reserve'},
            # consolidation: lines the consolidation operator writes, and lines of frozen consolidation records
            {'code': 'FV_Uplift', 'class': 'asset', 'cf': 'non_cash', 'role': 'fv_uplift'},
            {'code': 'FV_Uplift_Acc_Dep', 'class': 'asset', 'cf': 'non_cash', 'role': 'uplift_acc_dep'},
            {'code': 'FV_Retained_Interest', 'class': 'asset', 'cf': 'investing', 'role': 'fv_retained_interest'},
            {'code': 'Investment_Sold', 'class': 'asset', 'cf': 'investing', 'role': 'investment_sold', 'rate': 'historical'},
            {'code': 'Investment_Bought_From_NCI', 'class': 'asset', 'cf': 'financing', 'role': 'investment_bought_nci', 'rate': 'historical'},
            {'code': 'Deferred_Tax_Liability', 'class': 'liability', 'cf': 'non_cash', 'role': 'dtl'},
            {'code': 'DTL_Unwind', 'class': 'liability', 'cf': 'non_cash', 'role': 'dtl_unwind'},
            {'code': 'PreAcq_Earnings', 'class': 'equity', 'cf': 'none', 'role': 'preacq_earnings'},
            {'code': 'Acq_Investment_Diff', 'class': 'equity', 'cf': 'none', 'role': 'acq_investment_diff'},
            {'code': 'Ownership_Change_Equity', 'class': 'equity', 'cf': 'financing', 'role': 'ownership_change_equity'},
            {'code': 'CTA_NCI_Reclass', 'class': 'equity', 'cf': 'none', 'role': 'cta_nci_reclass'},
            {'code': 'Assoc_OCI', 'class': 'equity', 'cf': 'none', 'role': 'assoc_oci'},
            {'code': 'Disposed_Ops_Transfer', 'class': 'equity', 'cf': 'none', 'role': 'disposed_ops_transfer'},
            # income statement
            {'code': 'Revenue', 'class': 'revenue', 'cf': 'operating', 'attrs': {'key_control': True}},
            {'code': 'IC_Revenue', 'class': 'revenue', 'cf': 'operating', 'role': 'ic_revenue'},
            {'code': 'Dividend_Income', 'class': 'revenue', 'cf': 'operating', 'role': 'ic_dividend_income', 'attrs': {'pillar_two': 'excluded_income'}},
            {'code': 'Share_of_Associates', 'class': 'revenue', 'cf': 'non_cash', 'role': 'equity_pickup'},
            {'code': 'Gain_on_Disposal', 'class': 'revenue', 'cf': 'investing', 'role': 'disposal_gain'},
            {'code': 'Disposal_Proceeds', 'class': 'revenue', 'cf': 'investing', 'role': 'disposal_proceeds'},
            {'code': 'Disposal_Net_Assets', 'class': 'expense', 'cf': 'investing', 'role': 'disposal_net_assets'},
            {'code': 'CTA_Recycled', 'class': 'expense', 'cf': 'investing', 'role': 'cta_recycled'},
            {'code': 'Retained_Interest_FV_Gain', 'class': 'revenue', 'cf': 'investing', 'role': 'retained_fv_gain'},
            {'code': 'NCI_Derecognised', 'class': 'expense', 'cf': 'investing', 'role': 'nci_derecognised'},
            {'code': 'PrevHeld_Carrying', 'class': 'expense', 'cf': 'non_cash', 'role': 'prevheld_carrying'},
            {'code': 'PrevHeld_FV', 'class': 'revenue', 'cf': 'non_cash', 'role': 'prevheld_fv'},
            {'code': 'Assoc_OCI_Recycled', 'class': 'revenue', 'cf': 'non_cash', 'role': 'assoc_oci_recycled'},
            {'code': 'COGS', 'class': 'expense', 'cf': 'operating'},
            {'code': 'IC_Cost', 'class': 'expense', 'cf': 'operating', 'role': 'ic_cost'},
            {'code': 'Unrealised_IC_Profit', 'class': 'expense', 'cf': 'operating', 'role': 'urp'},
            {'code': 'Salaries', 'class': 'expense', 'cf': 'operating', 'attrs': {'pillar_two': 'payroll'}},
            {'code': 'Benefits', 'class': 'expense', 'cf': 'operating', 'attrs': {'pillar_two': 'payroll'}},
            {'code': 'Travel_Expense', 'class': 'expense', 'cf': 'operating'},
            {'code': 'Rent', 'class': 'expense', 'cf': 'operating'},
            {'code': 'Depreciation', 'class': 'expense', 'cf': 'non_cash'},
            {'code': 'Uplift_Depreciation', 'class': 'expense', 'cf': 'non_cash', 'role': 'uplift_depreciation'},
            {'code': 'Goodwill_Impairment', 'class': 'expense', 'cf': 'non_cash', 'role': 'goodwill_impairment'},
            {'code': 'Other_Opex', 'class': 'expense', 'cf': 'operating'},
            {'code': 'Allocated_In', 'class': 'expense', 'cf': 'non_cash'},
            {'code': 'Allocated_Out', 'class': 'expense', 'cf': 'non_cash'},
            {'code': 'Interest', 'class': 'expense', 'cf': 'operating'},
            {'code': 'Tax', 'class': 'expense', 'cf': 'operating', 'attrs': {'pillar_two': 'covered_tax'}},
            {'code': 'Deferred_Tax_Credit', 'class': 'expense', 'cf': 'non_cash', 'role': 'deferred_tax_credit', 'attrs': {'pillar_two': 'covered_tax'}},
            {'code': 'NCI_Income', 'class': 'expense', 'cf': 'none', 'role': 'nci_income'},
            {'code': 'IC_Diff_PL', 'class': 'expense', 'cf': 'none', 'role': 'ic_diff_pl'},
            {'code': 'IC_Diff_Dividend', 'class': 'expense', 'cf': 'none', 'role': 'ic_diff_dividend'},
            # gain or loss on a hyperinflationary entity's net monetary position (IAS 29, decision 45)
            {'code': 'Hyperinflation_NMP', 'class': 'expense', 'cf': 'non_cash', 'role': 'hyperinflation_nmp'},
            # statistics
            {'code': 'Headcount', 'class': 'statistical', 'measure': 'count', 'unit': 'EA'},
            {'code': 'FTE', 'class': 'statistical', 'measure': 'count', 'unit': 'EA'},
            {'code': 'Hours', 'class': 'statistical', 'measure': 'quantity', 'unit': 'HR', 'time': 'flow'},
            # quantities sold (price-volume-mix, decision 49) and emission activities (decision 50)
            {'code': 'Units_Sold', 'class': 'statistical', 'measure': 'quantity', 'unit': 'EA', 'time': 'flow'},
            {'code': 'Fuel_Litres', 'class': 'statistical', 'measure': 'quantity', 'unit': 'L', 'time': 'flow'},
            {'code': 'Electricity_kWh', 'class': 'statistical', 'measure': 'quantity', 'unit': 'KWH', 'time': 'flow'},
            # the seller's margin on what it sells to a group company: claimed by the seller, counterparty = the buyer,
            # per month (the latest month at or before the read applies), as a share of the selling price
            {'code': 'IC_Margin', 'class': 'statistical', 'measure': 'ratio', 'unit': 'PCT', 'time': 'last', 'role': 'ic_margin', 'agg': 'none'},
            # planning drivers of the component models (decision 75): money per head, a rate of pay, money per unit sold
            {'code': 'Avg_Salary', 'class': 'statistical', 'measure': 'price', 'time': 'last', 'agg': 'none', 'attrs': {'per_unit': 'EA'}},
            {'code': 'Benefit_Rate', 'class': 'statistical', 'measure': 'ratio', 'unit': 'PCT', 'time': 'last', 'agg': 'none'},
            {'code': 'Price_Per_Unit', 'class': 'statistical', 'measure': 'price', 'time': 'last', 'agg': 'none', 'attrs': {'per_unit': 'EA'}},
            # the plan's cash flow lines (money, not ledger accounts): what is received and paid, and the net
            {'code': 'CF_Receipts', 'class': 'statistical', 'measure': 'money', 'time': 'flow'},
            {'code': 'CF_Payroll_Paid', 'class': 'statistical', 'measure': 'money', 'time': 'flow'},
            {'code': 'CF_Supplier_Paid', 'class': 'statistical', 'measure': 'money', 'time': 'flow'},
            {'code': 'CF_Capex_Paid', 'class': 'statistical', 'measure': 'money', 'time': 'flow'},
            {'code': 'CF_Net', 'class': 'statistical', 'measure': 'money', 'time': 'flow'},
            # functional P&L lines: report lines the Function mapping points at
            'PL_Cost_of_Sales', 'PL_Research_Development', 'PL_Sales_Marketing', 'PL_General_Admin', 'PL_Operations',
        ],
        'Function': ['Cost_of_Sales', 'Research_Development', 'Sales_Marketing', 'General_Admin', 'Operations'],
        # GAAP adjustment books on top of the ledger, and GAAP views: a view is the books that are members of it (decision 43)
        'Book': ['LEDGER', 'MGMT_ADJ', 'LOCAL_ADJ', 'TAX_ADJ', 'IFRS_ADJ', 'USGAAP_ADJ', 'GAAP_LOCAL', 'GAAP_IFRS', 'GAAP_USGAAP'],
        'Process': ['Record_to_Report', 'Order_to_Cash', 'Procure_to_Pay', 'Hire_to_Retire'],
        'EmissionScope': ['SCOPE_1', 'SCOPE_2', 'SCOPE_3'],
        # a standard month-end close any company starts from (hours); a company adds, removes and re-links tasks
        'CloseTask': [{'code': c, 'attrs': {'duration_hours': h}} for c, h in (
            ('T01_Subledger_Cutoff', 8), ('T02_Accruals', 6), ('T03_Bank_Reconciliations', 4), ('T04_IC_Matching', 6),
            ('T05_FX_Rates', 1), ('T06_Translation', 2), ('T07_Consolidation', 3), ('T08_Review', 4), ('T09_Publish', 1))],
    },
    'link_types': [
        # hierarchies
        {'code': 'account_rollup', 'semantic': 'hierarchy', 'from': 'Account', 'to': 'Account', 'purpose': 'statement', 'min_per_from': 1,
         'effects': ['statements', 'checks', 'definitions']},
        {'code': 'entity_rollup', 'semantic': 'hierarchy', 'from': 'Entity', 'to': 'Entity', 'purpose': 'management'},
        {'code': 'cc_rollup', 'semantic': 'hierarchy', 'from': 'CostCentre', 'to': 'CostCentre', 'purpose': 'management',
         'effects': ['mappings', 'claims', 'plans', 'security', 'checks', 'definitions']},
        {'code': 'product_rollup', 'semantic': 'hierarchy', 'from': 'Product', 'to': 'Product', 'purpose': 'management'},
        {'code': 'project_rollup', 'semantic': 'hierarchy', 'from': 'Project', 'to': 'Project', 'purpose': 'management'},
        {'code': 'location_rollup', 'semantic': 'hierarchy', 'from': 'Location', 'to': 'Location'},
        {'code': 'book_rollup', 'semantic': 'hierarchy', 'from': 'Book', 'to': 'Book', 'purpose': 'statutory'},
        # a book in a GAAP view: one ledger read under several GAAPs, each with its own adjustment book (many views per book)
        {'code': 'book_in_view', 'semantic': 'membership', 'from': 'Book', 'to': 'Book', 'effects': ['mappings', 'checks', 'definitions']},
        # the legal (statutory) entity tree beside the management tree: the same ledger consolidated by legal sub-group
        {'code': 'entity_legal_rollup', 'semantic': 'hierarchy', 'from': 'Entity', 'to': 'Entity', 'purpose': 'statutory'},
        # Pillar Two (decision 46): entity -> jurisdiction (one at a date); an entity in a GloBE sub-group blends on its own
        {'code': 'entity_jurisdiction', 'semantic': 'mapping', 'from': 'Entity', 'to': 'Jurisdiction', 'effects': MAP_ONLY},
        {'code': 'entity_tax_group', 'semantic': 'membership', 'from': 'Entity', 'to': 'TaxGroup'},
        # transfer pricing (decision 48): a service cost centre charges its cost plus a markup (props) to the entities it serves
        {'code': 'tp_service', 'semantic': 'allocation', 'from': 'CostCentre', 'to': 'Entity', 'weights': 'sum_to_one', 'props_required': ['markup']},
        # emissions (decision 50): an activity account is in one scope
        {'code': 'activity_scope', 'semantic': 'mapping', 'from': 'Account', 'to': 'EmissionScope', 'effects': MAP_ONLY},
        {'code': 'pc_rollup', 'semantic': 'hierarchy', 'from': 'ProfitCentre', 'to': 'ProfitCentre', 'purpose': 'management',
         'effects': ['mappings', 'claims', 'plans', 'security', 'checks', 'definitions']},
        # legal structure
        {'code': 'ownership', 'semantic': 'ownership', 'from': 'Entity', 'to': 'Entity', 'change_control': 'change_set'},
        {'code': 'counterparty_entity', 'semantic': 'equivalence', 'from': 'Counterparty', 'to': 'Entity'},
        {'code': 'entity_segment', 'semantic': 'mapping', 'from': 'Entity', 'to': 'Segment', 'min_per_from': 1, 'effects': MAP_ONLY},
        # cost centre classifications (the backbone of functional P&L, location and legal reporting)
        # a cost centre moving entity moves no consolidated balance (claims keep their entity): it proposes journals
        {'code': 'cc_entity', 'semantic': 'mapping', 'from': 'CostCentre', 'to': 'Entity', 'min_per_from': 1,
         'observed': {'from': 'd1', 'to': 'entity_id'}, 'effects': MAP_ONLY + ['journals', 'security']},
        {'code': 'cc_function', 'semantic': 'mapping', 'from': 'CostCentre', 'to': 'Function', 'min_per_from': 1, 'effects': MAP_ONLY},
        {'code': 'cc_location', 'semantic': 'mapping', 'from': 'CostCentre', 'to': 'Location', 'min_per_from': 1, 'effects': MAP_ONLY},
        {'code': 'cc_profit_centre', 'semantic': 'mapping', 'from': 'CostCentre', 'to': 'ProfitCentre', 'min_per_from': 1, 'effects': MAP_ONLY},
        {'code': 'profit_centre_segment', 'semantic': 'mapping', 'from': 'ProfitCentre', 'to': 'Segment', 'min_per_from': 1, 'effects': MAP_ONLY},
        {'code': 'function_line', 'semantic': 'mapping', 'from': 'Function', 'to': 'Account', 'min_per_from': 1, 'effects': MAP_ONLY},
        {'code': 'location_region', 'semantic': 'mapping', 'from': 'Location', 'to': 'Region', 'min_per_from': 1, 'effects': MAP_ONLY},
        {'code': 'product_segment', 'semantic': 'mapping', 'from': 'Product', 'to': 'Segment', 'effects': MAP_ONLY},
        # workforce: position is booked (d4); person is derived and personal
        {'code': 'position_cc', 'semantic': 'assignment', 'from': 'Position', 'to': 'CostCentre', 'min_per_from': 1,
         'observed': {'from': 'd4', 'to': 'd1', 'statement_class': ['expense']}, 'effects': MAP_ONLY},
        {'code': 'position_location', 'semantic': 'mapping', 'from': 'Position', 'to': 'Location', 'min_per_from': 1, 'effects': MAP_ONLY},
        # decision 74: cc_entity and position_cc above also decide which plan combinations are valid (a cost centre is
        # planned in its entity, a position in its cost centres). An exception is a dated link of one of these types,
        # added only through an approved change set, with a reason
        {'code': 'cc_entity_exception', 'semantic': 'membership', 'from': 'CostCentre', 'to': 'Entity', 'input_check': 'allow',
         'change_control': 'change_set', 'props_required': ['reason'], 'effects': ['checks', 'definitions']},
        {'code': 'position_cc_exception', 'semantic': 'membership', 'from': 'Position', 'to': 'CostCentre', 'input_check': 'allow',
         'change_control': 'change_set', 'props_required': ['reason'], 'effects': ['checks', 'definitions']},
        {'code': 'person_position', 'semantic': 'assignment', 'from': 'Person', 'to': 'Position', 'max_per_to': 1,
         'sensitivity': 'personal'},
        {'code': 'person_principal', 'semantic': 'equivalence', 'from': 'Person', 'to_kind': 'principal', 'sensitivity': 'personal'},
        # responsibilities (security and workflow derive from these)
        {'code': 'entity_controller', 'semantic': 'responsibility', 'from': 'Entity', 'to_kind': 'principal'},
        {'code': 'cc_owner', 'semantic': 'responsibility', 'from': 'CostCentre', 'to_kind': 'principal'},
        {'code': 'pc_owner', 'semantic': 'responsibility', 'from': 'ProfitCentre', 'to_kind': 'principal'},
        {'code': 'recon_preparer', 'semantic': 'responsibility', 'from': 'Account', 'qualifier': 'Entity', 'to_kind': 'principal', 'max_per_from': 1},
        {'code': 'recon_reviewer', 'semantic': 'responsibility', 'from': 'Account', 'qualifier': 'Entity', 'to_kind': 'principal', 'max_per_from': 1},
        # allocation, membership, lineage
        {'code': 'cc_allocation', 'semantic': 'allocation', 'from': 'CostCentre', 'to': 'CostCentre', 'weights': 'sum_to_one'},
        {'code': 'entity_group', 'semantic': 'membership', 'from': 'Entity', 'to': 'Group'},
        {'code': 'cc_lineage', 'semantic': 'lineage', 'from': 'CostCentre', 'to': 'CostCentre', 'props_required': ['kind']},
        {'code': 'entity_lineage', 'semantic': 'lineage', 'from': 'Entity', 'to': 'Entity', 'props_required': ['kind']},
        # dependency: the close calendar (a task needs the tasks it links to), controls over key accounts, the rule graph
        {'code': 'task_after', 'semantic': 'dependency', 'from': 'CloseTask', 'to': 'CloseTask'},
        {'code': 'task_owner', 'semantic': 'responsibility', 'from': 'CloseTask', 'to_kind': 'principal', 'max_per_from': 1},
        {'code': 'control_process', 'semantic': 'mapping', 'from': 'Control', 'to': 'Process', 'min_per_from': 1, 'effects': ['checks', 'definitions']},
        {'code': 'process_account', 'semantic': 'membership', 'from': 'Process', 'to': 'Account', 'effects': ['checks', 'definitions']},
        {'code': 'control_covers', 'semantic': 'dependency', 'from': 'Control', 'to': 'Account', 'qualifier': 'Entity', 'min_per_from': 1},
        {'code': 'control_owner', 'semantic': 'responsibility', 'from': 'Control', 'to_kind': 'principal', 'max_per_from': 1},
        # a rule that must run after another without reading it (a supply plan after the demand plan); what a rule
        # reads comes from its own body (definition_ref), so it never needs a link
        {'code': 'rule_after', 'semantic': 'dependency', 'from_kind': 'definition', 'to_kind': 'definition'},
    ],
    # decision 177: Entity has two trees (management and legal), so every model names the one it reads through
    'model_trees': [{'model': m, 'dim': 'Entity', 'tree': 'entity_rollup'} for m in ('Close', 'Plan', 'Workforce', 'Revenue', 'Opex', 'Capex', 'CashFlow')],
    'trees': [
        {'type': 'account_rollup', 'tree': {'TB': {
            'BS': {'Assets': ['Cash', 'Receivables', 'IC_Receivable', 'Inventory', 'IC_Inventory', 'PPE', 'Accumulated_Depreciation', 'Investment', 'Goodwill',
                              'FV_Uplift', 'FV_Uplift_Acc_Dep', 'FV_Retained_Interest', 'Investment_Sold', 'Investment_Bought_From_NCI'],
                   'Liabilities': ['Payables', 'IC_Payable', 'Accrued_Payroll', 'Debt', 'Deferred_Tax_Liability', 'DTL_Unwind'],
                   'Equity': ['Share_Capital', 'Retained_Earnings', 'Dividends_Declared', 'CTA', 'NCI_Equity', 'Consol_Equity_Adj', 'IC_Diff_BS', 'Merger_Reserve',
                              'PreAcq_Earnings', 'Acq_Investment_Diff', 'Ownership_Change_Equity', 'CTA_NCI_Reclass', 'Assoc_OCI',
                              'Disposed_Ops_Transfer']},
            'PL': {'Net_Revenue': ['Revenue', 'IC_Revenue', 'Dividend_Income', 'Share_of_Associates', 'Gain_on_Disposal',
                                   'Disposal_Proceeds', 'Disposal_Net_Assets', 'CTA_Recycled', 'Retained_Interest_FV_Gain', 'NCI_Derecognised',
                                   'PrevHeld_Carrying', 'PrevHeld_FV', 'Assoc_OCI_Recycled'],
                   'Operating_Expense': ['COGS', 'IC_Cost', 'Unrealised_IC_Profit', 'Salaries', 'Benefits', 'Travel_Expense', 'Rent', 'Depreciation', 'Other_Opex',
                                         'Allocated_In', 'Allocated_Out', 'Uplift_Depreciation', 'Goodwill_Impairment'],
                   'Below_Line': ['Interest', 'Tax', 'NCI_Income', 'IC_Diff_PL', 'IC_Diff_Dividend', 'Deferred_Tax_Credit', 'Hyperinflation_NMP']}},
            'STAT': ['Headcount', 'FTE', 'Hours', 'IC_Margin', 'Units_Sold', 'Fuel_Litres', 'Electricity_kWh',
                     'Avg_Salary', 'Benefit_Rate', 'Price_Per_Unit'],
            'PLAN_CASH_FLOW': ['CF_Receipts', 'CF_Payroll_Paid', 'CF_Supplier_Paid', 'CF_Capex_Paid'],
            # the plan's net cash flow is the rule cf_net over the lines above, so it is not one of them: under the same
            # parent it counted twice in the parent's total (found by Explore, phase G1)
            'PLAN_NET_CASH': ['CF_Net'],
            'FUNCTIONAL_PL': ['PL_Cost_of_Sales', 'PL_Research_Development', 'PL_Sales_Marketing', 'PL_General_Admin', 'PL_Operations']}},
        {'type': 'book_rollup', 'tree': {'MGMT': ['LEDGER', 'MGMT_ADJ'], 'LOCAL': {'LOCAL_BASE': ['LOCAL_ADJ']}, 'TAX': ['TAX_ADJ']}},
    ],
    'links': [
        {'type': 'activity_scope', 'from': 'Fuel_Litres', 'to': 'SCOPE_1'}, {'type': 'activity_scope', 'from': 'Electricity_kWh', 'to': 'SCOPE_2'},
        {'type': 'activity_scope', 'from': 'COGS', 'to': 'SCOPE_3'},
        # GAAP views (decision 43): each reads the ledger plus its own adjustment book
        *[{'type': 'book_in_view', 'from': b, 'to': v} for b, v in (
            ('LEDGER', 'GAAP_LOCAL'), ('LOCAL_ADJ', 'GAAP_LOCAL'), ('LEDGER', 'GAAP_IFRS'), ('IFRS_ADJ', 'GAAP_IFRS'),
            ('LEDGER', 'GAAP_USGAAP'), ('USGAAP_ADJ', 'GAAP_USGAAP'))],
        # the standard close: each task needs the tasks it points at
        *[{'type': 'task_after', 'from': a, 'to': b} for a, b in (
            ('T02_Accruals', 'T01_Subledger_Cutoff'), ('T03_Bank_Reconciliations', 'T01_Subledger_Cutoff'),
            ('T04_IC_Matching', 'T02_Accruals'), ('T06_Translation', 'T05_FX_Rates'), ('T06_Translation', 'T02_Accruals'),
            ('T07_Consolidation', 'T04_IC_Matching'), ('T07_Consolidation', 'T06_Translation'), ('T07_Consolidation', 'T03_Bank_Reconciliations'),
            ('T08_Review', 'T07_Consolidation'), ('T09_Publish', 'T08_Review'))],
        # which accounts each process covers (a control covering an account must sit in a process that covers it)
        *[{'type': 'process_account', 'from': p, 'to': a} for p, a in (
            ('Record_to_Report', 'Cash'), ('Order_to_Cash', 'Receivables'), ('Order_to_Cash', 'Revenue'), ('Procure_to_Pay', 'Payables'))],
        {'type': 'function_line', 'from': 'Cost_of_Sales', 'to': 'PL_Cost_of_Sales'},
        {'type': 'function_line', 'from': 'Research_Development', 'to': 'PL_Research_Development'},
        {'type': 'function_line', 'from': 'Sales_Marketing', 'to': 'PL_Sales_Marketing'},
        {'type': 'function_line', 'from': 'General_Admin', 'to': 'PL_General_Admin'},
        {'type': 'function_line', 'from': 'Operations', 'to': 'PL_Operations'},
    ],
    'definitions': [
        # two routes from a position to a location must agree (where the person sits vs where the CC is)
        {'kind': 'check', 'code': 'position_location_agrees', 'template': 'path_agreement',
         'left': ['position_location'], 'right': ['position_cc', 'cc_location'], 'owner': 'vendor'},
        {'kind': 'check', 'code': 'recon_sod', 'template': 'segregation_of_duties', 'roles': ['recon_preparer', 'recon_reviewer'], 'owner': 'vendor'},
        # payroll declared against observed: pay booked on a cost centre no position is assigned to
        {'kind': 'check', 'code': 'payroll_has_positions', 'template': 'observed_needs_link', 'column': 'd1', 'accounts': ['Salaries', 'Benefits'],
         'link_type': 'position_cc', 'end': 'to', 'owner': 'vendor'},
        # intercompany declared against observed: an IC account booked against a counterparty that is no group entity,
        # or against the booking entity itself (found before consolidation runs)
        {'kind': 'check', 'code': 'ic_partner_is_group_entity', 'template': 'observed_needs_link', 'column': 'counterparty_id',
         'account_roles': ['ic_receivable', 'ic_payable', 'ic_revenue', 'ic_cost', 'ic_inventory', 'ic_dividend_income', 'ic_dividend_paid'],
         'link_type': 'counterparty_entity', 'end': 'from', 'self_entity': True, 'owner': 'vendor'},
        # a counterparty of kind intercompany is a group entity, and only those are
        {'kind': 'check', 'code': 'ic_counterparty_kind', 'template': 'attr_requires_link', 'dim': 'Counterparty', 'attr': 'kind',
         'value': 'intercompany', 'link_type': 'counterparty_entity', 'exclusive': True, 'owner': 'vendor'},
        # key accounts: a control covers each one in every entity that books it, and sits in a process covering it
        {'kind': 'check', 'code': 'key_accounts_controlled', 'template': 'covered', 'link_type': 'control_covers',
         'subject_column': 'account_id', 'qualifier_column': 'entity_id', 'subject_attr': 'key_control', 'owner': 'vendor'},
        {'kind': 'check', 'code': 'control_in_its_process', 'template': 'path_agreement',
         'left': ['control_covers'], 'right': ['control_process', 'process_account'], 'owner': 'vendor'},
        # the close calendar: critical path over task_after with each task's hours
        {'kind': 'workflow', 'code': 'close_calendar', 'link_type': 'task_after', 'duration_attr': 'duration_hours', 'owner': 'vendor'},
        # Pillar Two parameters (decision 46): the minimum rate and the substance carve-out rates for years starting in 2026
        # (payroll 9.4%, tangible assets 7.4%, the transition rates); de minimis in the reporting currency, in cents
        {'kind': 'consolidation_settings', 'code': 'pillar_two', 'minimum_rate': '0.15', 'sbie_payroll': '0.094', 'sbie_tangible': '0.074',
         'de_minimis_revenue': '1000000000', 'de_minimis_income': '100000000', 'owner': 'vendor'},
        # transfer pricing (decision 48): what a service charge is booked on and how far it may be from cost plus markup
        {'kind': 'check', 'code': 'transfer_pricing', 'template': 'tp_margin', 'link_type': 'tp_service', 'cost_class': ['expense'],
         'exclude_accounts': ['Allocated_In', 'Allocated_Out', 'IC_Cost'], 'charge_role': 'ic_revenue', 'tolerance_bp': 50, 'owner': 'vendor'},
        # emission factors (decision 50): kg CO2e per unit of activity ('*' everywhere, or by the region of the cost
        # centre's location), and spend-based scope 3 in kg per reporting-currency unit
        {'kind': 'rule', 'code': 'emission_factors', 'factors': {'Fuel_Litres': {'*': '2.68'}, 'Electricity_kWh': {'*': '0.40'}},
         'spend': {'COGS': '0.25'}, 'owner': 'vendor'},
        # default allocation rule: shared-service CCs allocate opex to receiving CCs by fixed shares
        {'kind': 'allocation', 'code': 'shared_services', 'link_type': 'cc_allocation', 'sender_col': 'd1', 'receiver_col': 'd1',
         'statement_class': ['expense'], 'exclude_accounts': ['Allocated_In', 'Allocated_Out'],
         'in_account': 'Allocated_In', 'out_account': 'Allocated_Out', 'owner': 'vendor'},
        # decisions 75 and 76: the enterprise plan's rules and the contracts between its five models, in the rule language
        *[{'kind': k, 'code': c, 'lang': 'ulr', 'source': src, 'owner': 'vendor'} for k, c, src in PLAN_RULES],
        # decision 79: files arrive under a data contract and are transformed in recorded steps before they become claims
        {'kind': 'data_contract', 'code': 'trial_balance', 'fields': ['company', 'account', 'cost_centre', 'partner', 'period', 'debit', 'credit'],
         'control_totals': ['rows', 'amount_by_unit'], 'owner': 'vendor'},
        {'kind': 'data_contract', 'code': 'plan_file', 'fields': ['entity', 'account', 'period', 'amount', 'dims'],
         'control_totals': ['rows', 'amount_by_unit'], 'owner': 'vendor'},
        {'kind': 'transform', 'code': 'erp_trial_balance', 'steps': ['derive amount = (debit - credit) in minor units, unit = company currency',
                                                                      'convert period code to month and flow', 'map company, account, cost centre, partner',
                                                                      'filter zero balances'], 'owner': 'vendor'},
        # decision 81: a certified plan version is exported as its canonical rows (csv-v1); decision 128: or as one Parquet file
        # of the same rows (needs the engine's parquet extra, pyarrow)
        {'kind': 'export', 'code': 'plan_version_csv', 'format': 'csv', 'encoding': 'csv-v1', 'scope': 'every model of the plan, every cell',
         'owner': 'vendor'},
        {'kind': 'export', 'code': 'plan_version_parquet', 'format': 'parquet', 'encoding': 'csv-v1', 'scope': 'every model of the plan, every cell',
         'owner': 'vendor'},
        # decision 77: the forecast rolls a month forward as each actual month closes; actuals replace it up to there
        {'kind': 'rolling_forecast', 'code': 'rolling_forecast', 'scenario': 'Forecast', 'actual': 'Actual', 'horizon': 12,
         'seed': 'carry_forward', 'owner': 'vendor'},
    ],
    'external_systems': [{'code': 'ERP', 'kind': 'erp'}, {'code': 'FILE', 'kind': 'file_drop'}],
    # decision 234: the shape of the plan's measures where it is not the whole application's: the dimensions each does not
    # carry (a received measure carries what its contract keeps, read from the contract itself)
    'measure_qualifiers': [
        *[{'measure': m, 'dim': d, 'requirement': 'not_allowed'} for m in ('Rent', 'Travel_Expense', 'Other_Opex') for d in ('Position',)],
        *[{'measure': 'Benefit_Rate', 'dim': d, 'requirement': 'not_allowed'} for d in ('CostCentre', 'Position')],
        *[{'measure': 'CF_Net', 'dim': d, 'requirement': 'not_allowed'} for d in ('CostCentre', 'Product', 'Project', 'Position')],
    ],
    'model_accounts': {
        'Workforce': {'input': ['Headcount', 'Avg_Salary', 'Benefit_Rate'], 'calc': ['Salaries', 'Benefits']},
        'Revenue': {'input': ['Units_Sold', 'Price_Per_Unit'], 'calc': ['Revenue']},
        'Opex': {'input': ['Rent', 'Other_Opex', 'Travel_Expense'], 'receives': ['Salaries', 'Benefits', 'Depreciation']},
        'Capex': {'input': ['PPE']},
        'CashFlow': {'receives': ['CF_Receipts', 'CF_Payroll_Paid', 'CF_Supplier_Paid', 'CF_Capex_Paid'], 'calc': ['CF_Net']},
    },
}

# decision 202: a meaning card on every measure and qualifier the default declares (packs/meanings.py)
from packs.meanings import cards as _cards   # noqa: E402
PACK['meanings'] = _cards()
