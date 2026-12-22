class Component extends DCLogic {
  renderVals() {
    const f = (this.state && this.state.f) || 'all';
    const ALL = [
      { kind: 'Close task', c: '#B83A16', g: 'close', title: 'Intercompany matching, March', sub: 'Close · on the critical path, 6 h left', due: 'Today 17:00', hot: 'Due today', href: 'Intercompany.dc.html' },
      { kind: 'Break', c: '#B83A16', g: 'close', title: 'Dividend difference, Germany Holding and US Services', sub: 'Consolidation · 12,400 EUR declared, 11,950 received', due: 'Tomorrow 09:00', hot: 'Due tomorrow', href: 'Consolidation.dc.html' },
      { kind: 'Proposal', c: '#16130F', g: 'review', title: 'Planning agent: price per unit 125.00 for Q2', sub: 'Revenue · one check fails now, needs your decision', due: 'Wed 7 Apr', href: 'Approvals.dc.html' },
      { kind: 'Reviews', c: '#16130F', g: 'review', title: 'Three plan reviews from other units', sub: 'Planning · 2 pass every check and can be approved together', due: 'Wed 7 Apr', href: 'Approvals.dc.html' },
      { kind: 'AI finding', c: '#16130F', g: 'review', title: 'Travel booked to a retired cost centre', sub: 'Variance agent · 3 actual lines, March', due: 'Thu 8 Apr', href: 'Approvals.dc.html' },
      { kind: 'Variance', c: '#6B6458', g: 'plan', title: 'Travel 13.3% over budget in H1, needs a comment', sub: 'Planning · Operating expenses', due: 'Thu 8 Apr', href: 'Grid.dc.html' },
      { kind: 'Comment', c: '#6B6458', g: 'plan', title: 'Engineering finance replied on Other opex, April', sub: 'Planning · the design tool renewal moved from May', due: 'No due date', href: 'Grid.dc.html' }
    ];
    const pick = (k) => () => this.setState({ f: k });
    const filters = [['all', 'All 9'], ['close', 'Close 2'], ['review', 'Decisions 5'], ['plan', 'Planning 2']].map(([k, l]) => ({ label: l, on: f === k, pick: pick(k) }));
    const items = ALL.filter((x) => f === 'all' || x.g === f).map((x, i) => ({
      n: String(i + 1).padStart(2, '0'), kind: x.kind, title: x.title, sub: x.sub, due: x.due, href: x.href,
      dot: 'background:' + x.c, dueStyle: x.hot ? 'color:#B83A16;font-weight:600' : 'color:#4A443B', due: x.hot ? x.hot + ' · ' + x.due.split(' ').pop() : x.due
    }));
    const dots = [];
    for (let i = 0; i < 50; i++) dots.push('aspect-ratio:1;' + (i < 34 ? 'background:#16130F' : i < 38 ? 'background:#B83A16' : 'border:1px solid #16130F;box-sizing:border-box'));
    return { filters, items, dots };
  }
}
