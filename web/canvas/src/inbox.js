class Component extends DCLogic {
  renderVals() {
    const s = Object.assign({ chk: {}, done: {}, f: 'all', id: 'p1', opt: null, reason: 'checks_overridden', comment: '', mod: '119.00', decided: {} }, this.state || {});
    const K = { break: ['Break', '#B83A16'], close_task: ['Close task', '#B83A16'], planning_unit: ['Planning unit', '#16130F'], proposal: ['Proposal', '#16130F'],
                ai_finding: ['AI finding', '#16130F'], variance_item: ['Variance', '#6B6458'], comment: ['Comment', '#6B6458'] };
    const ALL = [
      { id: 'c1', k: 'close_task', title: 'Intercompany matching, March', sub: 'Close · on the critical path, 6 hours left', due: 'Today 17:00', hot: true, ref: 'Close task T04', body: 'Translation and consolidation wait for this task. Three pairs are still open: one rate difference, one invoice Germany has booked and UK has not, and Japan, which waits for the JPY rate.',
        facts: [{ k: 'Waits for it', v: 'T06 Translation, T07 Consolidation' }, { k: 'Pairs matched', v: '45 of 48' }, { k: 'Hours left', v: '6' }], action: 'Open intercompany matching', href: 'Intercompany.dc.html', waits: 'Done when the three pairs are matched or disputed.',
        events: [{ t: 'Fri 17:30', x: 'Accruals closed' }, { t: 'Mon 08:00', x: 'Task opened' }] },
      { id: 'b1', k: 'break', title: 'Dividend difference, Germany Holding and US Services', sub: 'Consolidation · declared 12,400, received 11,950 EUR', due: 'Tomorrow 09:00', hot: true, ref: 'Break · dividend difference', body: 'The payer declared more than the payee booked as income. Consolidation books the 450 EUR difference to IC_Diff_Dividend until one side is corrected.',
        facts: [{ k: 'Payer', v: 'Germany Holding GmbH' }, { k: 'Payee', v: 'US Services LLC' }, { k: 'Difference', v: '450.00 EUR' }, { k: 'Tolerance', v: '0.5%' }], action: 'Open consolidation', href: 'Consolidation.dc.html', waits: 'Either entity\u2019s controller can correct it.',
        events: [{ t: 'Sun 18:02', x: 'Found by the March consolidation read' }, { t: 'Mon 08:15', x: 'Assigned to you as group controller' }] },
      { id: 'p1', k: 'proposal', title: 'Planning agent: price per unit 125.00 for Q2', sub: 'Revenue · Edge Router · solved for the June cash target', due: 'Wed 7 Apr', ref: 'Proposal 7f3a…c2', body: 'The agent solved one driver, the Q2 price, so June net cash reaches its target. It books nothing until a person approves it.',
        events: [{ t: 'Mon 09:12', x: 'Proposed by the Planning agent' }, { t: 'Mon 09:12', x: 'Checks run: 3 of 3 pass' }, { t: 'Mon 11:40', x: 'Price list for April changed' }] },
      { id: 'u1', k: 'planning_unit', title: 'Platform Engineering opex, submitted for review', sub: 'Planning · you submitted it, 3 changes', due: 'Wed 7 Apr', ref: 'Planning unit PU-OPX-410', body: 'You submitted this unit, so you can\u2019t approve it yourself. The Finance director reviews it.',
        facts: [{ k: 'Submitted by', v: 'You, Mon 10:05' }, { k: 'Changes', v: '3 cells' }, { k: 'Reviewer', v: 'Finance director' }], action: 'Open the plan', href: 'Grid.dc.html', waits: 'Waiting for the Finance director.',
        events: [{ t: 'Mon 10:05', x: 'Submitted by you, receipt tx 48,213' }] },
      { id: 'f1', k: 'ai_finding', title: 'Travel booked to a retired cost centre', sub: 'Variance agent · 3 actual lines, March', due: 'Thu 8 Apr', ref: 'Finding · check: no postings to a retired cost centre', body: 'Three March travel lines carry CC-118, retired on 1 March. The agent suggests CC-410 and has not booked anything.',
        facts: [{ k: 'Lines', v: '3' }, { k: 'Amount', v: '2,840 USD' }, { k: 'Suggested', v: 'CC-410' }], action: 'Explain the lines', href: 'Variance.dc.html', waits: 'A journal fixes it; the agent can propose one.',
        events: [{ t: 'Mon 07:10', x: 'Found by the Variance agent' }] },
      { id: 'v1', k: 'variance_item', title: 'Travel 13.3% over budget in H1, needs a comment', sub: 'Planning · Operating expenses', due: 'Thu 8 Apr', ref: 'Variance item · materiality 10%', body: 'Over the 10% threshold, so the pack needs a comment before it can be approved.',
        facts: [{ k: 'Forecast H1', v: '40,800' }, { k: 'Budget H1', v: '36,000' }, { k: 'Variance', v: '−4,800 (−13.3%)' }], action: 'Add the comment', href: 'Grid.dc.html', waits: 'The Q1 pack waits for it.',
        events: [{ t: 'Mon 10:06', x: 'Raised when your plan was submitted' }] },
      { id: 'm1', k: 'comment', title: 'Engineering finance replied on Other opex, April', sub: 'Planning · the design tool renewal moved from May', due: 'No due date', ref: 'Comment on a cell', body: '\u201cThe design tool renewal moved here from May, so April is one-off and May stays flat.\u201d',
        facts: [{ k: 'Cell', v: 'Other opex · Apr 2027' }, { k: 'Anchored at', v: 'tx 48,190 · still live' }], action: 'Open the cell', href: 'Grid.dc.html', waits: '',
        events: [{ t: 'Mon 12:20', x: 'Reply from Engineering finance' }] },
      { id: 'r1', k: 'planning_unit', title: 'UK Trading opex, submitted by the UK controller', sub: 'Planning · review · all 4 checks pass', due: 'Wed 7 Apr', ref: 'Planning unit PU-OPX-UK', body: 'The UK controller submitted Q2 to Q4 opex. Every check passes, so it can be approved together with other passing reviews.', bulk: true,
        facts: [{ k: 'Submitted by', v: 'UK controller, Mon 09:40' }, { k: 'Changes', v: '22 cells' }, { k: 'Checks', v: '4 of 4 pass' }], action: 'Open the plan', href: 'Grid.dc.html', waits: 'You are the reviewer.', events: [{ t: 'Mon 09:40', x: 'Submitted, receipt tx 48,209' }] },
      { id: 'r2', k: 'planning_unit', title: 'Product opex, submitted by Product finance', sub: 'Planning · review · all 4 checks pass', due: 'Wed 7 Apr', ref: 'Planning unit PU-OPX-510', body: 'Product finance submitted Q2 to Q4 opex for CC-510 and CC-518. Every check passes.', bulk: true,
        facts: [{ k: 'Submitted by', v: 'Product finance, Mon 11:02' }, { k: 'Changes', v: '9 cells' }, { k: 'Checks', v: '4 of 4 pass' }], action: 'Open the plan', href: 'Grid.dc.html', waits: 'You are the reviewer.', events: [{ t: 'Mon 11:02', x: 'Submitted, receipt tx 48,215' }] },
      { id: 'r3', k: 'planning_unit', title: 'Germany headcount, submitted by Germany HR finance', sub: 'Planning · review · 1 check fails', due: 'Wed 7 Apr', ref: 'Planning unit PU-WF-DE', body: 'Salaries rise 14% against budget with no comment, over the 10% threshold. It needs your own look, so it is left out of bulk approval.', bulk: false,
        facts: [{ k: 'Submitted by', v: 'Germany HR finance, Mon 12:30' }, { k: 'Changes', v: '16 cells' }, { k: 'Checks', v: '3 of 4 pass' }], action: 'Open the plan', href: 'Workforce.dc.html', waits: 'Send it back for a comment, or open it to approve.', events: [{ t: 'Mon 12:30', x: 'Submitted, receipt tx 48,217' }] }
    ];
    const kinds = [{ k: 'all', label: 'All', n: ALL.length }].concat(Object.keys(K).map((k) => ({ k, label: K[k][0], n: ALL.filter((x) => x.k === k).length })))
      .map((x) => ({ label: x.label, n: String(x.n), on: s.f === x.k, pick: () => this.setState({ f: x.k }) }));
    const shown = ALL.filter((x) => s.f === 'all' || x.k === s.f);
    const items = shown.map((x) => ({ kind: K[x.k][0] + (s.done[x.id] ? ' · approved' : ''), title: x.title, sub: x.sub, due: x.due, cur: x.id === s.id, dot: 'background:' + K[x.k][1],
      dueStyle: x.hot ? 'color:#B83A16' : 'color:#4A443B', pick: () => this.setState({ id: x.id, opt: null }),
      chk: !!s.chk[x.id], chkLabel: 'Select ' + x.title, toggle: () => { const c = Object.assign({}, s.chk); c[x.id] = !c[x.id]; this.setState({ chk: c }); } }));
    const picked = ALL.filter((y) => s.chk[y.id] && !s.done[y.id]), ok = picked.filter((y) => y.bulk), no = picked.filter((y) => !y.bulk);
    const iShown = shown.findIndex((y) => y.id === s.id);
    const move = (d) => { const n = shown[Math.max(0, Math.min(shown.length - 1, (iShown < 0 ? 0 : iShown) + d))]; if (n) this.setState({ id: n.id, opt: null }); };
    const bulk = {
      text: !picked.length ? 'Tick items to act on several at once, or select the reviews that pass every check.' : ok.length + ' of ' + picked.length + ' selected can be approved together.' + (no.length ? ' Left out: ' + no.map((y) => y.title.split(',')[0]).join(', ') + ' (needs its own decision).' : ''),
      cant: !ok.length, label: ok.length ? 'Approve ' + ok.length : 'Approve selected',
      selPass: () => { const c = {}; ALL.forEach((y) => { if (y.bulk && !s.done[y.id]) c[y.id] = true; }); this.setState({ chk: c }); },
      clear: () => this.setState({ chk: {} }),
      approve: () => { const d = Object.assign({}, s.done); ok.forEach((y) => { d[y.id] = 'Approved in bulk with 4 of 4 checks passing · tx 48,232'; }); this.setState({ done: d, chk: {} }); },
      onKey: (e) => { const k = e.key; if (k === 'j' || k === 'ArrowDown') { e.preventDefault(); move(1); } else if (k === 'k' || k === 'ArrowUp') { e.preventDefault(); move(-1); } else if (k === 'x') { e.preventDefault(); const c = Object.assign({}, s.chk); c[s.id] = !c[s.id]; this.setState({ chk: c }); } }
    };
    const x = ALL.find((y) => y.id === s.id) || ALL[0];
    const dec = s.decided[x.id] || s.done[x.id];
    const sel = { kind: K[x.k][0], ref: x.ref, title: x.title, body: x.body, events: x.events, isProposal: x.k === 'proposal', isOther: x.k !== 'proposal',
      facts: x.facts || [], action: x.action || '', href: x.href || '#', waits: x.waits || '', open: !dec, decided: !!dec, decision: dec || '' };
    const decide = (t) => { const d = Object.assign({}, s.decided); d[x.id] = t; this.setState({ decided: d, opt: null }); };
    const O = [
      { k: 'as', label: 'Approve as proposed', note: 'Not available: the price check fails now. Approve anyway, modify or reject.', off: true },
      { k: 'anyway', label: 'Approve anyway', note: 'Books the lines as proposed and records why the failing check was overridden.' },
      { k: 'modify', label: 'Modify the lines', note: 'Book a different price; the difference and a reason are kept.' },
      { k: 'reject', label: 'Reject', note: 'Nothing is booked; the reason goes to the agent\u2019s record.' }];
    const opts = O.map((o) => ({ label: o.label, note: o.note, off: !!o.off, on: s.opt === o.k, cls: 'decb' + (s.opt === o.k ? ' on' : ''), pick: () => this.setState({ opt: o.k, reason: o.k === 'anyway' ? 'checks_overridden' : o.k === 'modify' ? 'price_changed' : 'wrong_amount' }) }));
    const R = { anyway: [['checks_overridden', 'Check is out of date, the proposal still holds']], modify: [['price_changed', 'Price list changed'], ['wrong_amount', 'Wrong amount']], reject: [['wrong_amount', 'Wrong amount'], ['wrong_period', 'Wrong period'], ['policy', 'Against policy'], ['not_needed', 'Not needed']] };
    const mp = Number(String(s.mod).replace(/,/g, ''));
    const units = 3300, diff = isFinite(mp) ? Math.round((mp - 125) * units) : null;
    return {
      kinds, items, bulk, sel, opts, reason: s.reason, comment: s.comment, modPrice: s.mod,
      reasons: (R[s.opt] || []).map((r) => ({ v: r[0], t: r[1] })),
      showModify: s.opt === 'modify', needReason: !!s.opt,
      modDiff: diff == null ? 'Type a number.' : 'Revenue ' + (diff < 0 ? '−' : '+') + Math.abs(diff).toLocaleString('en-US') + ' against the proposal (3,300 units in Q2).',
      onModPrice: (e) => this.setState({ mod: e.target.value }), onReason: (e) => this.setState({ reason: e.target.value }), onComment: (e) => this.setState({ comment: e.target.value }),
      cantRecord: !s.opt || (s.opt !== 'anyway' && !s.comment.trim() && s.opt === 'reject'),
      recordHint: !s.opt ? 'Pick one of the four.' : s.opt === 'reject' && !s.comment.trim() ? 'A rejection needs a comment.' : 'Recorded with your name; the agent never approves its own work.',
      countText: (9 - Object.keys(s.done).length) + ' need you · 1 waiting on others · nearest due first · j and k move, x selects',
      record: () => decide(s.opt === 'anyway' ? 'Approved anyway · reason checks_overridden · booked at tx 48,231' : s.opt === 'modify' ? 'Approved with changes · price ' + s.mod + ' instead of 125.00 · difference kept · tx 48,231' : 'Rejected · reason ' + s.reason + ' · nothing booked · tx 48,231')
    };
  }
}
