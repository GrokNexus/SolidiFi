class Component extends DCLogic {
  renderVals() {
    const s = Object.assign({ t: 'derived', stale: true, sent: false, sel: 'CC-410', mv: { 'CC-410': 'CCG Platform Engineering' }, tgt: null }, this.state || {});
    const GROUPS = ['CCG Platform Engineering', 'CCG Infrastructure', 'CCG Product'];
    const HOME = { 'CC-401': 'CCG Platform Engineering', 'CC-405': 'CCG Platform Engineering', 'CC-410': 'CCG Infrastructure', 'CC-412': 'CCG Infrastructure', 'CC-415': 'CCG Infrastructure', 'CC-510': 'CCG Product', 'CC-518': 'CCG Product' };
    const NAME = { 'CC-401': 'Core services', 'CC-405': 'Developer tools', 'CC-410': 'Cloud platform', 'CC-412': 'Networks', 'CC-415': 'Data centres', 'CC-510': 'Product management', 'CC-518': 'Design' };
    const BUD = { 'CC-401': 1910, 'CC-405': 860, 'CC-410': 1284, 'CC-412': 640, 'CC-415': 1120, 'CC-510': 980, 'CC-518': 410 };
    const parentOf = (c) => s.mv[c] || HOME[c];
    const tree = [{ lvl: '1', label: 'CCG Engineering and Product', meta: '', id: 'root', pad: 'padding-left:6px', cls: '' }];
    GROUPS.forEach((g) => {
      const tot = Object.keys(HOME).filter((c) => parentOf(c) === g).reduce((a, c) => a + BUD[c], 0);
      tree.push({ lvl: '2', id: g, label: g.replace('CCG ', ''), meta: tot.toLocaleString('en-US') + 'k Apr–Dec', pad: 'padding-left:22px', cls: '' });
      Object.keys(HOME).forEach((c) => {
        const moved = s.mv[c] && s.mv[c] !== HOME[c];
        if (parentOf(c) === g) tree.push({ lvl: '3', id: c, label: c + ' ' + NAME[c], meta: moved ? 'moves in 1 Apr' : '', pad: 'padding-left:40px', cls: moved ? 'mv' : '' });
        else if (HOME[c] === g && moved) tree.push({ lvl: '3', id: c, label: c + ' ' + NAME[c], meta: 'leaves 31 Mar', pad: 'padding-left:40px', cls: 'gone' });
      });
    });
    const isCC = !!HOME[s.sel], tgt = s.tgt || parentOf(s.sel);
    const edits = [];
    Object.keys(s.mv).forEach((c) => {
      if (s.mv[c] === HOME[c]) return;
      const un = () => { const m = Object.assign({}, s.mv); delete m[c]; this.setState({ mv: m, stale: true, sent: false }); };
      edits.push({ kind: 'End', tagCls: 'tag', type: 'cc_rollup', from: c, to: HOME[c].replace('CCG ', ''), date: '31 Mar 2027', undo: false, unstage: un });
      edits.push({ kind: 'Add', tagCls: 'tag pend', type: 'cc_rollup', from: c, to: s.mv[c].replace('CCG ', ''), date: '1 Apr 2027', undo: true, unstage: un });
    });
    if (s.mv['CC-410'] === 'CCG Platform Engineering') edits.push({ kind: 'Move', tagCls: 'tag pend', type: 'cc_function', from: 'CC-410', to: 'R&D', date: '1 Apr 2027', undo: false, unstage: () => {} });
    const moves = Object.keys(s.mv).filter((c) => s.mv[c] !== HOME[c]);
    const T = [
      ['derived', 'Derived totals', '2', 'cc_rollup and cc_function map into totals and functions', [{ k: 'Platform Engineering, Apr–Dec', v: '+1,284,000' }, { k: 'Infrastructure, Apr–Dec', v: '−1,284,000' }, { k: 'R&D function', v: '+1,284,000' }]],
      ['claims', 'Claims touching', '1,906', 'Claims on CC-410 from 1 April, read again under the new links', [{ k: 'Plan and forecast claims', v: '1,872' }, { k: 'Actual claims (April)', v: '34' }, { k: 'Restated', v: 'none: history keeps its links' }]],
      ['access', 'Access', '3', 'Security follows responsibility links through the hierarchy', [{ k: 'Gains read of CC-410', v: 'Platform Eng. controller' }, { k: 'Loses read of CC-410', v: 'Infrastructure controller' }, { k: 'Unchanged', v: 'Group controller' }]],
      ['checks', 'Checks', '0', 'Checks that read these link types', [{ k: 'Combinations broken', v: '0' }, { k: 'Members left without a parent', v: '0' }, { k: 'Contracts with a break', v: '0' }]],
      ['workflow', 'Critical path', '0', 'cc_rollup feeds review routing', [{ k: 'Reviews re-routed', v: '1 planning unit' }, { k: 'New reviewer', v: 'Platform Eng. controller' }]]
    ];
    const cur = T.find((x) => x[0] === s.t);
    return {
      headline: moves.length === 1 ? 'Move ' + moves[0] + ' to ' + s.mv[moves[0]].replace('CCG ', '') : moves.length ? moves.length + ' cost centres move' : 'No moves staged',
      tree: tree.map((n) => ({ lvl: n.lvl, label: n.label, meta: n.meta, pad: n.pad, cls: n.cls, cur: n.id === s.sel, pick: () => this.setState({ sel: n.id, tgt: null }) })),
      canMove: isCC, selName: s.sel + ' ' + (NAME[s.sel] || ''), parents: GROUPS, target: tgt, sameParent: tgt === parentOf(s.sel),
      pickTarget: (e) => this.setState({ tgt: e.target.value }),
      stage: () => { const m = Object.assign({}, s.mv); m[s.sel] = tgt; this.setState({ mv: m, stale: true, sent: false, tgt: null }); },
      edits, nEdits: String(edits.length),
      tabs: T.map((x) => ({ label: x[1], n: x[2], on: x[0] === s.t, pick: () => this.setState({ t: x[0] }) })),
      tab: { why: s.stale ? 'Preview out of date: preview again to see what these edits touch.' : cur[3], lines: cur[4].map((l) => ({ k: l.k, v: l.v })) },
      stale: s.stale, refresh: () => this.setState({ stale: false }),
      fp: s.stale ? 'e41c…9a02 (old)' : '7b90…d13f',
      submitText: s.sent ? 'Submitted for approval' : 'Submit for approval',
      submitStyle: s.stale ? 'opacity:.4;cursor:default;box-shadow:none' : '',
      submit: () => { if (!s.stale) this.setState({ sent: true }); }
    };
  }
}
