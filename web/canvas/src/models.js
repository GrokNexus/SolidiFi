class Component extends DCLogic {
  renderVals() {
    const s = Object.assign({ tab: 'accounts', id: 'Benefits' }, this.state || {});
    const A = [
      { code: 'Rent', name: 'Rent and occupancy', role: 'Input', cls: 'Expense flow · rollup sum', dims: 'Entity × Cost centre × Period', type: 'Money, entity currency', dir: 'Unfavourable', used: '4',
        src: 'Typed by planners in the Opex input form.\nPickers offer only cost centres the links allow.', u: [['Grids', 'Opex plan, Opex input'], ['Contracts', 'opex_to_cash'], ['Checks', 'opex_cap_by_cc']] },
      { code: 'Travel_Expense', name: 'Travel and entertainment', role: 'Input', cls: 'Expense flow · rollup sum', dims: 'Entity × Cost centre × Period', type: 'Money, entity currency', dir: 'Unfavourable', used: '3',
        src: 'Typed by planners. Spread from a quarter total by largest remainder.', u: [['Grids', 'Opex plan'], ['Contracts', 'opex_to_cash'], ['Reports', 'Q1 income statement']] },
      { code: 'Salaries', name: 'Salaries', role: 'Received', cls: 'Expense flow · rollup sum', dims: 'Entity × Cost centre × Period', type: 'Money, entity currency', dir: 'Unfavourable', used: '5',
        src: 'Received from Workforce by contract wf_to_opex v3:\nposition to cost centre, same month.', u: [['Rules that read it', 'opex_benefits'], ['Grids', 'Opex plan, Workforce'], ['Contracts out', 'opex_to_cash']] },
      { code: 'Benefits', name: 'Employee benefits', role: 'Calculated', cls: 'Expense flow · rollup sum', dims: 'Entity × Cost centre × Period', type: 'Money, entity currency', dir: 'Unfavourable', used: '3',
        src: 'rule opex_benefits v3 (active)\n  Benefits = Salaries * 22%\nDraft v4 adds 23% from July.', u: [['Grids', 'Opex plan'], ['Contracts', 'opex_to_cash'], ['Reports', 'Q1 income statement']] },
      { code: 'Depreciation', name: 'Depreciation', role: 'Received', cls: 'Expense flow · rollup sum', dims: 'Entity × Cost centre × Period', type: 'Money, entity currency', dir: 'Unfavourable', used: '2',
        src: 'Received from Capital spending by capex_to_opex v2:\n36 months straight line from the in-service month.', u: [['Grids', 'Opex plan'], ['Reports', 'Q1 income statement']] },
      { code: 'Headcount_Opex', name: 'Headcount shown in Opex', role: 'Received', cls: 'Statistic · rollup last', dims: 'Entity × Cost centre × Period', type: 'Quantity, people', dir: 'No direction', used: '1',
        src: 'Received from Workforce. A balance: a quarter shows its last month, never the sum.', u: [['Grids', 'Opex plan']] },
      { code: 'Opex_per_Head', name: 'Opex per head', role: 'Calculated', cls: 'Ratio · recalculated at every level', dims: 'Entity × Cost centre × Period', type: 'Price, money per person', dir: 'Unfavourable', used: '1',
        src: 'rule opex_per_head v1\n  Opex_per_Head = divide(Total_Opex, Headcount_Opex)\n  rollup recalculate', u: [['Boards', 'Cost per head']] },
      { code: 'Opex_Cap', name: 'Opex cap by cost centre', role: 'Input', cls: 'Statistic · rollup none', dims: 'Cost centre × Year', type: 'Money, group currency', dir: 'No direction', used: '1',
        src: 'Typed by the FP&A lead once a year. Read by the check opex_cap_by_cc.', u: [['Checks', 'opex_cap_by_cc']] }
    ];
    const rc = (r) => r === 'Input' ? 'tag' : r === 'Calculated' ? 'tag ink' : 'tag pend';
    const x = A.find((a) => a.code === s.id) || A[3];
    const T = [['accounts', 'Accounts', 8], ['dims', 'Dimensions', 4], ['contracts', 'Contracts', 3], ['rules', 'Rules and checks', 4], ['grids', 'Grids and forms', 3], ['history', 'Versions', 6]];
    const NOTES = { dims: 'Entity, Cost centre, Period and Scenario. Each account names the ones it uses, so pickers, the compiler and the grid designer read the shape from one place.',
      rules: 'opex_benefits (draft v4), opex_per_head, check opex_cap_by_cc, access rule frozen_cc. Each opens in the formula editor.',
      grids: 'Opex plan (grid v7), Opex input (form v3), Opex by quarter (report v2). Each opens in the screen designer.',
      history: 'Six versions of the model definition. Pick two to compare; the diff lists accounts added, retired and changed.' };
    return {
      tabs: T.map((t) => ({ label: t[1], n: String(t[2]), on: s.tab === t[0], pick: () => this.setState({ tab: t[0] }) })),
      view: { accounts: s.tab === 'accounts', contracts: s.tab === 'contracts', other: ['dims', 'rules', 'grids', 'history'].indexOf(s.tab) >= 0 },
      otherNote: NOTES[s.tab] || '',
      accts: A.map((a) => ({ code: a.code, name: a.name, role: a.role, roleCls: rc(a.role), cls: a.cls, dims: a.dims, type: a.type, used: a.used, sel: a.code === x.code ? 'sel' : '', pick: () => this.setState({ id: a.code }) })),
      sel: { code: x.code, name: x.name, role: x.role, roleCls: rc(x.role), cls: x.cls, dims: x.dims, type: x.type, dir: x.dir, src: x.src, used: x.u.map((u) => ({ k: u[0], v: u[1] })) }
    };
  }
}
