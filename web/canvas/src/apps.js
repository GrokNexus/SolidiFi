class Component extends DCLogic {
  renderVals() {
    const s = Object.assign({ app: 'main', c: 'capex_to_cash' }, this.state || {});
    const fmt = (n) => n.toLocaleString('en-US');
    const M = [
      ['Close', 'Ledger', 'Actuals, intercompany, translation and the consolidated read', 'entity × account', 'Actual · March closing', 'Close.dc.html', 'tag ink', 'Closing', '—', '—', '—'],
      ['Workforce', 'Plan', 'Headcount and salary by position', 'position × month', 'Forecast 3+9', 'Workforce.dc.html', 'tag', 'Working', '3', '2', '0'],
      ['Revenue', 'Plan', 'Units and price by product', 'product × month', 'Forecast 3+9', 'Revenue.dc.html', 'tag', 'Working', '2', '1', '0'],
      ['Opex', 'Plan', 'Running costs by cost centre', 'cost centre × month', 'Forecast 3+9', 'Grid.dc.html', 'tag', 'Working', '3', '0', '3'],
      ['Capex', 'Plan', 'Spending on property and equipment by project', 'project × month', 'Forecast 3+9', 'Capex.dc.html', 'tag bad', '1 break', '1', '0', '0'],
      ['Cash flow', 'Plan', 'Receipts and payments by entity', 'entity × month', 'Forecast 3+9', 'CashFlow.dc.html', 'tag', 'Working', '0', '1', '4']
    ];
    const models = M.map((m) => ({ name: m[0], kind: m[1] + ' model', what: m[2], grain: m[3], open: m[4], href: m[5], tagCls: m[6], state: m[7], inp: m[8], calc: m[9], recv: m[10], aria: 'Open the ' + m[0] + ' model' }));
    // amounts in whole USD; source = actuals + placed + after window + unplaced
    const C = [
      { code: 'wf_to_opex', route: 'Workforce → Opex', v: 2, what: 'Salaries and benefits land on the cost centre each position charges, in the same month.', def: 'contract wf_to_opex\n  from Workforce to Opex\n  move Salaries, Benefits\n  grain Position -> CostCentre via position_cc\n  timing same month\nend', src: 18240000, act: 4410000, placed: 13830000, after: 0, unpl: 0 },
      { code: 'opex_to_cash_payroll', route: 'Opex → Cash flow', v: 1, what: 'Payroll is paid in the month it is earned.', def: 'contract opex_to_cash_payroll\n  from Opex to CashFlow\n  move Salaries, Benefits -> CF_Payroll_Paid negate\n  grain CostCentre -> Entity\n  timing same month\nend', src: 18240000, act: 4410000, placed: 13830000, after: 0, unpl: 0 },
      { code: 'opex_to_cash_suppliers', route: 'Opex → Cash flow', v: 1, what: 'Suppliers are paid a month after the cost is booked.', def: 'contract opex_to_cash_suppliers\n  from Opex to CashFlow\n  move Rent, Travel_Expense, Other_Opex -> CF_Supplier_Paid negate\n  grain CostCentre -> Entity\n  timing profile (1: 100%)\nend', src: 9620000, act: 2330000, placed: 6560000, after: 730000, unpl: 0 },
      { code: 'capex_to_cash', route: 'Capex → Cash flow', v: 3, what: 'Capital spending is paid in the month it is made.', def: 'contract capex_to_cash\n  from Capex to CashFlow\n  move PPE -> CF_Capex_Paid negate\n  grain Project -> Entity via project_entity\n  timing same month\nend', src: 6400000, act: 1150000, placed: 5130000, after: 0, unpl: 120000, why: 'Project PRJ-77 has no project_entity link from April, so 120,000 has no entity to land on.' },
      { code: 'capex_to_opex', route: 'Capex → Opex', v: 2, what: 'Equipment depreciates straight line over 36 months, starting the month after it is bought.', def: 'contract capex_to_opex\n  from Capex to Opex\n  move PPE -> Depreciation\n  grain Project -> CostCentre via project_cc\n  timing straight_line 36 from next month\nend', src: 6400000, act: 0, placed: 1084444, after: 5315556, unpl: 0 },
      { code: 'rev_to_cash', route: 'Revenue → Cash flow', v: 4, what: 'Customers pay 60% a month after the sale and 40% two months after.', def: 'contract rev_to_cash\n  from Revenue to CashFlow\n  move Revenue -> CF_Receipts negate\n  grain all -> none\n  timing profile (1: 60%, 2: 40%)\nend', src: 196400000, act: 48620000, placed: 117300000, after: 30480000, unpl: 0 }
    ];
    const contracts = C.map((c) => ({ code: c.code, route: c.route, v: String(c.v), src: fmt(c.src), state: c.unpl ? 'Break' : 'Reconciles', tagCls: c.unpl ? 'tag bad' : 'tag ok',
      cur: c.code === s.c, rowCls: c.code === s.c ? 'sel' : '', pick: () => this.setState({ c: c.code }) }));
    const x = C.find((c) => c.code === s.c) || C[0];
    const total = x.act + x.placed + x.after + x.unpl;
    const sel = { code: x.code, route: x.route, v: String(x.v), what: x.what, def: x.def, why: x.why || '',
      broken: x.unpl > 0, ok: x.unpl === 0 && total === x.src,
      lines: [{ k: 'Source amount', v: fmt(x.src) }, { k: 'Replaced by actuals (Jan–Mar)', v: fmt(x.act) }, { k: 'Placed in FY2027', v: fmt(x.placed) }, { k: 'After the window (FY2028)', v: fmt(x.after) }, { k: 'Unplaced', v: fmt(x.unpl) }] };
    const apps = [['main', 'Meridian EPM', 'prod'], ['sb', 'Essbase import', 'sandbox']].map((a) => ({ label: a[1], env: a[2], on: s.app === a[0], pick: () => this.setState({ app: a[0] }) }));
    return { apps, isMain: s.app === 'main', isSandbox: s.app === 'sb', models, contracts, sel };
  }
}
