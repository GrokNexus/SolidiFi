class Component extends DCLogic {
  renderVals() {
    const s = Object.assign({ st: 'pl', b: 'BU' }, this.state || {});
    // [code, name, AC, BU, FC, kind]; amounts in USD thousands, signed (cost negative); kind: l line, t total
    const P = [
      ['rev', 'Revenue', 48620, 47900, 48400, 'l'], ['cos', 'Cost of sales', -21410, -20950, -21300, 'l'], ['gm', 'Gross margin', 0, 0, 0, 't', ['rev', 'cos']],
      ['sal', 'Salaries and benefits', -4410, -4520, -4460, 'l'], ['rent', 'Rent', -1020, -1020, -1020, 'l'], ['trv', 'Travel', -312, -268, -305, 'l'],
      ['oth', 'Other opex', -998, -1040, -1010, 'l'], ['dep', 'Depreciation', -540, -560, -545, 'l'], ['op', 'Operating profit', 0, 0, 0, 't', ['gm', 'sal', 'rent', 'trv', 'oth', 'dep']],
      ['fin', 'Net finance', -210, -230, -215, 'l'], ['tax', 'Income tax', -4830, -4700, -4790, 'l'], ['np', 'Net profit', 0, 0, 0, 't', ['op', 'fin', 'tax']],
      ['nci', 'of which non-controlling interest', -403, -390, -400, 'l']
    ];
    const B = [
      ['ppe', 'Property and equipment', 28400, 28100, 28350, 'l'], ['rec', 'Receivables', 19760, 18900, 19500, 'l'], ['cash', 'Cash', 12320, 12960, 12485, 'l'],
      ['ta', 'Total assets', 0, 0, 0, 't', ['ppe', 'rec', 'cash']], ['pay', 'Payables', -9840, -9600, -9800, 'l'], ['debt', 'Borrowings', -15000, -15000, -15000, 'l'],
      ['eq', 'Equity', -35640, -35360, -35535, 'l'], ['tl', 'Total equity and liabilities', 0, 0, 0, 't', ['pay', 'debt', 'eq']]
    ];
    const C = [
      ['rcp', 'Customer receipts', 46100, 46600, 46300, 'l'], ['pp', 'Payroll paid', -4410, -4520, -4460, 'l'], ['sp', 'Suppliers paid', -23520, -23100, -23450, 'l'],
      ['ocf', 'Operating cash flow', 0, 0, 0, 't', ['rcp', 'pp', 'sp']], ['cx', 'Capital spending paid', -1150, -1300, -1200, 'l'], ['tx', 'Tax paid', -4200, -4200, -4200, 'l'],
      ['int', 'Interest paid', -210, -230, -215, 'l'], ['div', 'Dividends paid', -10000, -10000, -10000, 'l'],
      ['ncf', 'Net cash flow', 0, 0, 0, 't', ['ocf', 'cx', 'tx', 'int', 'div']], ['open', 'Opening cash', 9710, 9710, 9710, 'l'], ['clo', 'Closing cash, as on the balance sheet', 0, 0, 0, 't', ['open', 'ncf']]
    ];
    const set = s.st === 'pl' ? P : s.st === 'bs' ? B : C;
    const bi = s.b === 'BU' ? 3 : 4;
    const val = {};
    set.forEach((r) => { if (r[5] === 't') { r[2] = 0; r[3] = 0; r[4] = 0; r[6].forEach((k) => { r[2] += val[k][2]; r[3] += val[k][3]; r[4] += val[k][4]; }); } val[r[0]] = r; });
    const fmt = (n) => (n < 0 ? '−' : '') + Math.abs(n).toLocaleString('en-US');
    const sgn = (n) => (n > 0 ? '+' : n < 0 ? '−' : '') + Math.abs(n).toLocaleString('en-US');
    const dirn = s.st !== 'bs';
    const max = Math.max(1, ...set.map((r) => Math.abs(r[2] - r[bi])));
    const rows = set.map((r) => {
      const d = r[2] - r[bi];
      const w = Math.round(Math.abs(d) / max * 118);
      const fav = d > 0;
      const left = d >= 0 ? '0' : 'auto';
      let bar, dir;
      if (!dirn) { bar = 'position:absolute;top:0;bottom:0;left:0;width:' + w + 'px;background:repeating-linear-gradient(90deg,#4A443B 0 2px,transparent 2px 4px)'; dir = d === 0 ? '' : 'no direction'; }
      else if (d === 0) { bar = ''; dir = ''; }
      else if (fav) { bar = 'position:absolute;top:0;bottom:0;left:0;width:' + w + 'px;background:#16130F'; dir = '▲ favourable'; }
      else { bar = 'position:absolute;top:0;bottom:0;left:0;width:' + w + 'px;background:repeating-linear-gradient(135deg,#B83A16 0 3px,#F8E4D8 3px 6px);border:1px solid #B83A16;box-sizing:border-box'; dir = '▼ unfavourable'; }
      const base = Math.abs(r[bi]);
      const p = base === 0 ? '' : (d / base * 100 >= 0 ? '+' : '−') + Math.abs(d / base * 100).toFixed(1) + '%';
      return { name: r[1], ac: fmt(r[2]), bk: fmt(r[bi]), d: sgn(d), p, bar, dir, cls: r[5] === 't' ? 'tot' : '', ind: r[0] === 'nci' ? 'padding-left:28px;font-weight:400;color:var(--ink2)' : '' };
    });
    const np = val.np, ncf = val.ncf;
    const lede = s.st === 'pl' ? 'Net profit ' + fmt(np[2]) + 'k, ' + sgn(np[2] - np[bi]) + 'k against ' + (s.b === 'BU' ? 'budget' : 'forecast') + '. Revenue is ahead; cost of sales and travel run over.'
      : s.st === 'bs' ? 'Balance sheet lines have no good or bad direction of their own, so the change is drawn plain. Pick a direction per line in a report definition if you need one.'
      : 'Net cash flow ' + sgn(ncf[2]) + 'k after a 10.0m dividend. Customer receipts lag revenue by the 60/40 contract, so cash trails profit in a growing quarter.';
    const legend = dirn ? 'Favourable and unfavourable come from each account\'s benefit sign, never from the sign of the number · solid bar ▲ favourable · hatched bar ▼ unfavourable · a zero baseline shows no percentage'
      : 'Plain hatched bars: no direction · a zero baseline shows no percentage';
    return { lede, legend, rows,
      stmts: [['pl', 'Income statement'], ['bs', 'Balance sheet'], ['cf', 'Cash flow']].map((x) => ({ label: x[1], on: s.st === x[0], pick: () => this.setState({ st: x[0] }) })),
      bases: [['BU', 'Budget'], ['FC', 'Forecast 3+9']].map((x) => ({ label: x[1], on: s.b === x[0], pick: () => this.setState({ b: x[0] }) })) };
  }
}
