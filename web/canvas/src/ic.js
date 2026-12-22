class Component extends DCLogic {
  renderVals() {
    const s = Object.assign({ f: 'open', st: {} }, this.state || {});
    const P = [
      { id: 'p1', a: 'US Parent Inc', aAmt: '412,000.00', aAcct: 'IC receivable', b: 'Germany Holding GmbH', bAmt: '412,000.00', bAcct: 'IC payable (EUR 379,040 at 1.0870)', state: 'Matched', why: 'Within tolerance.' },
      { id: 'p2', a: 'US Parent Inc', aAmt: '96,500.00', aAcct: 'Management fee receivable', b: 'UK Trading Ltd', bAmt: '95,820.00', bAcct: 'Management fee payable', state: 'Open', why: 'Difference 680, over the 500 tolerance. UK booked at the March average rate, US at the invoice date rate.' },
      { id: 'p3', a: 'Germany Holding GmbH', aAmt: '64,000.00', aAcct: 'IC receivable', b: 'UK Trading Ltd', bAmt: '0.00', bAcct: 'Nothing booked', state: 'Open', why: 'The invoice is dated 30 March; UK has not booked it. This is likely timing.' },
      { id: 'p4', a: 'US Parent Inc', aAmt: '1,250,000.00', aAcct: 'Dividend receivable', b: 'Japan KK', bAmt: 'No rate yet', bAcct: 'Dividend payable (JPY 187,500,000)', state: 'Open', why: 'Japan cannot be compared until the March JPY rate is approved in FX rates.' },
      { id: 'p5', a: 'UK Trading Ltd', aAmt: '22,310.00', aAcct: 'IC receivable', b: 'US Parent Inc', bAmt: '22,310.00', bAcct: 'IC payable', state: 'Matched', why: 'Exact.' }
    ];
    const diffOf = (p) => { const a = Number(p.aAmt.replace(/,/g, '')), b = Number(p.bAmt.replace(/,/g, '')); return isFinite(b) ? a - b : null; };
    const st = (p) => s.st[p.id] || p.state;
    const inF = (p) => s.f === 'all' || (s.f === 'open' && st(p) === 'Open') || (s.f === 'done' && st(p) !== 'Open');
    const set = (id, v) => { const o = Object.assign({}, s.st); o[id] = v; this.setState({ st: o }); };
    const open = P.filter((p) => st(p) === 'Open').length;
    return {
      summary: open ? (48 - open) + ' of 48 pairs are settled; ' + open + ' need you. Below are the open ones and two that matched, for comparison. Consolidation can still run; open pairs go to IC difference.' : 'All 48 pairs are settled. The close task can be marked done.',
      filters: [['open', 'Need you'], ['done', 'Settled'], ['all', 'All']].map((f) => ({ label: f[1], n: String(P.filter((p) => f[0] === 'all' || (f[0] === 'open' ? st(p) === 'Open' : st(p) !== 'Open')).length), on: s.f === f[0], pick: () => this.setState({ f: f[0] }) })),
      pairs: P.filter(inF).map((p) => {
        const d = diffOf(p), t = st(p);
        return { a: p.a, aAmt: p.aAmt, aAcct: p.aAcct, b: p.b, bAmt: p.bAmt, bAcct: p.bAcct,
          diff: d === null ? 'Can\u2019t compare' : d === 0 ? '0.00' : d.toLocaleString('en-US', { minimumFractionDigits: 2 }),
          state: t, tagCls: t === 'Matched' || t === 'Matched with reason' ? 'tag ok' : t === 'Disputed' ? 'tag pend' : 'tag bad',
          open: t === 'Open' && d !== null, why: true,
          whyText: t === 'Disputed' ? 'Dispute sent to ' + p.b + '. They see it in their Inbox.' : t === 'Matched with reason' ? 'Matched by you: rate difference, booked to IC difference.' : p.why,
          match: () => set(p.id, 'Matched with reason'), dispute: () => set(p.id, 'Disputed') };
      })
    };
  }
}
