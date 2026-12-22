class Component extends DCLogic {
  renderVals() {
    const s = Object.assign({ st: { JPY: 'Missing' }, v: { JPY: ['', ''] }, ap: false }, this.state || {});
    const R = [
      { ccy: 'EUR', close: '1.0870', avg: '1.0832', prev: 1.0791, src: 'Central bank feed, 31 Mar 17:00', state: 'Approved' },
      { ccy: 'GBP', close: '1.2655', avg: '1.2610', prev: 1.2580, src: 'Central bank feed, 31 Mar 17:00', state: 'Approved' },
      { ccy: 'JPY', close: '', avg: '', prev: 0.006690, src: 'Feed failed on 31 Mar; enter by hand', state: 'Missing' },
      { ccy: 'CAD', close: '0.7390', avg: '0.7366', prev: 0.7402, src: 'Central bank feed, 31 Mar 17:00', state: 'Approved' }
    ];
    const msgs = { Missing: 'JPY has no March rate, so Japan KK is not translated and consolidation covers 4 of 5 entities.',
      Draft: 'Enter both rates, then submit. The Treasury lead approves it.', Submitted: 'Submitted. The Treasury lead approves it; you entered it, so you can\u2019t.',
      Approved: 'JPY approved. Japan KK translates on the next read, and consolidation covers all 5 entities.' };
    const st = s.st.JPY;
    const jc = Number(s.v.JPY[0]), jmove = jc ? Math.abs(jc / 0.006690 - 1) : 0;
    return {
      msg: st === 'Draft' && jmove > 0.05 ? 'That closing rate is ' + Math.round(jmove * 100) + '% away from February\u2019s 0.006690. Check the quote; a move this size needs a comment before it can go.' : msgs[st],
      rates: R.map((r) => {
        const j = r.ccy === 'JPY', state = j ? st : r.state, vals = j ? s.v.JPY : [r.close, r.avg];
        const c = Number(vals[0]), move = j && c ? Math.abs(c / r.prev - 1) : 0;
        const set = (i) => (e) => { const v = s.v.JPY.slice(); v[i] = e.target.value; this.setState({ v: { JPY: v } }); };
        const go = (n) => { this.setState({ st: { JPY: n } }); };
        return { ccy: r.ccy, close: vals[0] || '—', avg: vals[1] || '—', src: j && st !== 'Missing' ? 'Entered by you from the bank quote' : r.src,
          state: j && st === 'Submitted' ? 'Waiting for approval' : state, tagCls: state === 'Approved' ? 'tag ok' : state === 'Missing' ? 'tag bad' : state === 'Submitted' ? 'tag pend' : 'tag wip',
          edit: j && st === 'Draft', view: !(j && st === 'Draft'), onClose: set(0), onAvg: set(1),
          canEnter: j && st === 'Missing', canSubmit: j && st === 'Draft', canApprove: j && st === 'Submitted', approveOff: true,
          bad: !(Number(vals[0]) > 0 && Number(vals[1]) > 0) || move > 0.05,
          enter: () => go('Draft'), submit: () => go('Submitted'), approve: () => go('Approved') };
      })
    };
  }
}
