class Component extends DCLogic {
  renderVals() {
    const s = Object.assign({ f: 'all', id: 'JE-412', st: {}, lines: null, n: 0 }, this.state || {});
    const J = [
      { id: 'JE-412', title: 'Reclass travel to the new cost centre', entity: 'US Parent Inc', type: 'Manual · one-off', prep: 'You', mine: true, state: 'Draft', ev: 'finding from the Variance agent, 3 lines',
        lines: [['Travel_Expense', 'CC-410', '2,840', ''], ['Travel_Expense', 'CC-118 (retired)', '', '2,840']] },
      { id: 'JE-409', title: 'Accrue March consulting', entity: 'Germany Holding GmbH', type: 'Reversing · reverses 1 Apr', prep: 'Group reporting', mine: false, state: 'Waiting for you', ev: 'purchase order PO-7781, 1 file',
        lines: [['Consulting_Fees', 'CC-220', '18,500', ''], ['Accrued_Liabilities', '—', '', '18,500']] },
      { id: 'JE-405', title: 'Office rent, March', entity: 'US Parent Inc', type: 'Recurring · monthly', prep: 'Facilities team', mine: false, state: 'Posted', ev: 'lease schedule',
        lines: [['Rent', 'CC-900', '18,000', ''], ['Accounts_Payable', '—', '', '18,000']] },
      { id: 'JE-398', title: 'Bonus accrual correction', entity: 'UK Trading Ltd', type: 'Manual · one-off', prep: 'You', mine: true, state: 'Sent back', ev: 'none attached',
        lines: [['Salaries', 'CC-510', '6,200', ''], ['Accrued_Liabilities', '—', '', '5,700']] }
    ];
    const ACCTS = ['Travel_Expense', 'Rent', 'Salaries', 'Consulting_Fees', 'Accrued_Liabilities', 'Accounts_Payable'];
    const state = (j) => s.st[j.id] || j.state;
    const tagCls = (t) => t === 'Posted' ? 'tag ok' : t === 'Sent back' ? 'tag bad' : t === 'Waiting for you' ? 'tag bad' : t === 'Waiting for approval' ? 'tag pend' : 'tag wip';
    const F = [['all', 'All'], ['mine', 'Mine'], ['wait', 'Waiting'], ['posted', 'Posted']];
    const inF = (j) => s.f === 'all' || (s.f === 'mine' && j.mine) || (s.f === 'wait' && state(j).startsWith('Waiting')) || (s.f === 'posted' && state(j) === 'Posted');
    const all = s.n ? J.concat([{ id: 'JE-413', title: 'New journal', entity: 'US Parent Inc', type: 'Manual · one-off', prep: 'You', mine: true, state: 'Draft', ev: 'none attached', lines: [['Travel_Expense', 'CC-410', '', ''], ['Accrued_Liabilities', '—', '', '']] }]) : J;
    const x = all.find((j) => j.id === s.id) || all[0];
    const xs = state(x), editable = x.mine && (xs === 'Draft' || xs === 'Sent back');
    const L = (s.lines && s.lines.id === x.id) ? s.lines.rows : x.lines;
    const num = (t) => { const v = Number(String(t).replace(/,/g, '')); return isFinite(v) ? v : 0; };
    const dr = L.reduce((a, l) => a + num(l[2]), 0), cr = L.reduce((a, l) => a + num(l[3]), 0), diff = Math.round((dr - cr) * 100) / 100;
    const setL = (i, k, v) => { const rows = L.map((l) => l.slice()); rows[i][k] = v; this.setState({ lines: { id: x.id, rows } }); };
    const fmt = (n) => n.toLocaleString('en-US', { minimumFractionDigits: 0, maximumFractionDigits: 2 });
    const set = (t) => { const st = Object.assign({}, s.st); st[x.id] = t; this.setState({ st }); };
    const notes = { 'Draft': diff ? 'Debits and credits differ, so it can\u2019t go for approval yet.' : 'Balanced. Submit it and the Finance director approves; you can\u2019t approve your own journal.',
      'Sent back': 'Sent back by the Finance director on 3 Apr: "Credits are short by 500; attach the bonus schedule." Fix it and submit again.',
      'Waiting for approval': 'Waiting for the Finance director. You prepared it, so you can\u2019t approve it.', 'Waiting for you': 'Group reporting prepared it; you can approve or send it back.',
      'Posted': 'Posted at tx 48,201 to the actuals of March. Reversing and recurring copies are created by the schedule, not by hand.' };
    return {
      filters: F.map((f) => ({ label: f[1], n: String(all.filter((j) => f[0] === 'all' || (f[0] === 'mine' && j.mine) || (f[0] === 'wait' && state(j).startsWith('Waiting')) || (f[0] === 'posted' && state(j) === 'Posted')).length), on: s.f === f[0], pick: () => this.setState({ f: f[0] }) })),
      list: all.filter(inF).map((j) => ({ id: j.id, title: j.title, sub: j.entity + ' · ' + j.type, state: state(j), tagCls: tagCls(state(j)), cur: j.id === x.id, pick: () => this.setState({ id: j.id }) })),
      sel: { id: x.id, title: x.title, entity: x.entity, type: x.type, prep: x.prep, state: xs, tagCls: tagCls(xs), meta: L.length + ' lines', evidence: x.ev, editable,
        canSubmit: editable, canApprove: !x.mine && xs === 'Waiting for you', note: notes[xs] || '' },
      accts: ACCTS,
      lines: L.map((l, i) => ({ n: String(i + 1), acct: l[0], cc: l[1], dr: l[2], cr: l[3], memo: i === 0 ? x.title : '', edit: editable, view: !editable,
        onAcct: (e) => setL(i, 0, e.target.value), onDr: (e) => setL(i, 2, e.target.value), onCr: (e) => setL(i, 3, e.target.value) })),
      totDr: fmt(dr), totCr: fmt(cr), unbalanced: !!diff || dr === 0,
      balText: diff ? 'Out by ' + fmt(Math.abs(diff)) : dr ? 'Balanced' : 'Empty', balCls: diff ? 'tag bad' : dr ? 'tag ok' : 'tag',
      addLine: () => this.setState({ lines: { id: x.id, rows: L.concat([['Travel_Expense', 'CC-410', '', '']]) } }),
      submit: () => { if (!diff && dr) set('Waiting for approval'); },
      approve: () => set('Posted'), reject: () => set('Sent back'),
      newJe: () => this.setState({ n: 1, id: 'JE-413' })
    };
  }
}
