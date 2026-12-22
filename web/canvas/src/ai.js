class Component extends DCLogic {
  renderVals() {
    const s = Object.assign({ v: 'agents', a: 'planning', pack: 'waiting' }, this.state || {});
    const V = [['agents', 'Agents', '4'], ['builder', 'Essbase builder', '1'], ['journals', 'Drafted journals', '4'], ['goal', 'Goal seek', '1'], ['text', 'Checked explanations', '5']];
    const A = [
      { id: 'planning', name: 'Planning agent', may: 'Propose plan input, goal seek', wait: '1', asis: '18 / 22', chg: '3', rej: '1', ver: 'planner-2027.03', caps: 'propose_input, allocate', over: 'Revenue and Opex · Meridian Group', clr: 'Internal',
        last: 'Changed by you on 28 Mar: travel spread over Q2 instead of April only. Reason: phasing.' },
      { id: 'journal', name: 'Journal agent', may: 'Draft consolidation journals', wait: '0', asis: '9 / 12', chg: '2', rej: '1', ver: 'journal-2027.02', caps: 'propose_journal', over: 'Group consolidation', clr: 'Internal',
        last: 'Rejected by Group reporting on 4 Mar: elimination drafted before the JPY rate was approved. Reason: stale_input.' },
      { id: 'variance', name: 'Variance agent', may: 'Explain variances, raise findings', wait: '1', asis: '31 / 33', chg: '1', rej: '1', ver: 'variance-2027.03', caps: 'explain', over: 'All entities · as each reader', clr: 'Internal',
        last: 'Rejected by the Europe controller on 2 Mar: named a cost centre outside their scope. Reason: wrong_scope.' },
      { id: 'builder', name: 'Essbase builder', may: 'Propose an extension pack', wait: '0', asis: '0 / 0', chg: '0', rej: '0', ver: 'builder-2027.01', caps: 'propose_structure', over: 'Sandbox application only', clr: 'Internal',
        last: 'No decisions yet; its first pack is waiting for approval.' }
    ];
    const views = V.map((x) => ({ label: x[1], n: x[2], on: s.v === x[0], pick: () => this.setState({ v: x[0] }) }));
    const agents = A.map((a) => ({ name: a.name, may: a.may, wait: a.wait, asis: a.asis, chg: a.chg, rej: a.rej, cur: a.id === s.a, rowCls: a.id === s.a ? 'sel' : '', pick: () => this.setState({ a: a.id }) }));
    const x = A.find((a) => a.id === s.a) || A[0];
    const ag = { name: x.name, ver: x.ver, caps: x.caps, over: x.over, clr: x.clr, last: x.last };
    const done = s.pack !== 'waiting';
    return { views, agents, ag,
      showAgents: s.v === 'agents', showBuilder: s.v === 'builder', showJournals: s.v === 'journals', showGoal: s.v === 'goal', showText: s.v === 'text',
      packWaiting: !done, packDone: done,
      packState: s.pack === 'approved' ? 'Approved' : 'Rejected', packCls: s.pack === 'approved' ? 'tag ok' : 'tag bad',
      packNext: s.pack === 'approved' ? 'The database reconciled it again. Activating and applying it are separate steps.' : 'Reason recorded: wrong_mapping. Nothing was applied; the builder can propose a new pack.',
      approvePack: () => this.setState({ pack: 'approved' }), rejectPack: () => this.setState({ pack: 'rejected' }) };
  }
}
