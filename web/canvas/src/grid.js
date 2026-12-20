class Component extends DCLogic {
  renderVals() {
    /*GRIDDEF*/
    const D = { collapsed: {}, act: GRID.start, anc: null, ed: null, edits: {}, saved: {}, hist: [], fut: [], compare: true, dense: true, scale: 'units', paste: null, msg: '', receipt: null, drag: false, unit: 'progress', spread: null, panel: true, xp: false, xpStep: 0 };
    const s = Object.assign({}, D, this.state || {});
    const G = GRID, M = G.months, R = G.rows, ORDER = G.order, AN = G.actualN;
    const hiddenRow = (id) => { let p = R[id].p; while (p) { if (s.collapsed[p]) return true; p = R[p].p; } return false; };
    const VIS = ORDER.filter((id) => !hiddenRow(id));
    const NC = s.compare ? 10 : 7;
    const clamp = (n, lo, hi) => Math.max(lo, Math.min(hi, n));
    const act = { r: clamp(s.act.r, 0, VIS.length - 1), c: clamp(s.act.c, 0, NC - 1) };
    const anc = s.anc ? { r: clamp(s.anc.r, 0, VIS.length - 1), c: clamp(s.anc.c, 0, NC - 1) } : act;
    const r0 = Math.min(act.r, anc.r), r1 = Math.max(act.r, anc.r), c0 = Math.min(act.c, anc.c), c1 = Math.max(act.c, anc.c);
    const inRange = (r, c) => r >= r0 && r <= r1 && c >= c0 && c <= c1;

    const base = (id, c) => { const k = id + ':' + c; return s.saved[k] != null ? s.saved[k] : R[id].v[c]; };
    const val = (id, c) => {
      const r = R[id];
      if (c === 6) {
        const xs = [0, 1, 2, 3, 4, 5].map((i) => val(id, i));
        if (r.h1 === 'avg') return xs.reduce((a, b) => a + b, 0) / 6;
        if (r.h1 === 'last') return xs[5];
        return xs.reduce((a, b) => a + b, 0);
      }
      if (r.kids) return r.kids.reduce((a, k) => a + val(k, c), 0);
      if (r.f) { const x = val(r.f[1], c), y = typeof r.f[2] === 'number' ? r.f[2] : val(r.f[2], c); return r.f[0] === 'mul' ? x * y * (r.f[3] || 1) : x * y / 100; }
      const k = id + ':' + c;
      return s.edits[k] != null ? s.edits[k] : base(id, c);
    };
    const bud = (id) => { const r = R[id]; if (r.b === null) return null; if (r.b != null) return r.b; return r.kids ? r.kids.reduce((a, k) => { const x = bud(k); return x == null ? a : a + x; }, 0) : null; };
    const ben = (id) => R[id].ben != null ? R[id].ben : G.ben;
    const money = (id) => R[id].money !== false;
    // cells whose shown value includes an unsubmitted edit: provisional until the receipt and re-read
    const prov = {};
    const markUp = (id, c) => { let x = id; while (x) { prov[x + ':' + c] = 1; prov[x + ':6'] = 1; prov[x + ':v'] = 1; x = R[x].p; } };
    Object.keys(s.edits).forEach((k) => { const [id, c] = k.split(':'); markUp(id, c); ORDER.forEach((o) => { const f = R[o].f; if (f && (f[1] === id || f[2] === id)) markUp(o, c); }); });

    const editable = (id, c) => !R[id].kids && R[id].kind === 'in' && c >= AN && c <= 5;
    const why = (id, c) => {
      const r = R[id];
      if (c >= 7) return 'Budget and variance columns are calculated.';
      if (c === 6) return r.kids || r.f ? G.totalLabel + ' is a total.' : G.totalLabel + ' is a total. Use Spread in the details panel to set it.';
      if (r.kids) return r.label + ' is a total of the lines under it.';
      if (c < AN) return M[c] + ' is an actual, locked when ' + M[c] + ' was closed. Planned months start in ' + M[AN] + '.';
      if (r.kind === 'rcv') return r.label + ' comes from the ' + r.src + ' plan. Change it there.';
      if (r.f) return r.label + ' is calculated: ' + r.ftext + '. Change the drivers instead.';
      return '';
    };
    const fmtN = (n, id) => { const d = id ? (R[id].dec || 0) : 0; if (s.scale === 'k' && (!id || money(id))) return (n / 1000).toLocaleString('en-US', { minimumFractionDigits: 1, maximumFractionDigits: 1 }).replace('-', '−'); return n.toLocaleString('en-US', { minimumFractionDigits: d, maximumFractionDigits: d }).replace('-', '−'); };
    const signed = (n) => (n > 0 ? '+' : n < 0 ? '−' : '') + fmtN(Math.abs(n));
    const parse = (t, id) => { const x = String(t).replace(/,/g, '').trim(); if (x === '') return null; const n = Number(x.replace(/^\((.*)\)$/, '-$1').replace('−', '-')); if (!isFinite(n)) return NaN; const d = id ? (R[id].dec || 0) : 0; const m = s.scale === 'k' && (!id || money(id)) ? 1000 : 1; return Math.round(n * m * Math.pow(10, d)) / Math.pow(10, d); };
    const raw = (id, c) => {
      if (c <= 6) return val(id, c);
      const b = bud(id); if (b == null) return null;
      const d = val(id, 6) - b;
      if (c === 7) return b; if (c === 8) return d; return b ? d / Math.abs(b) * 100 : null;
    };
    const cellText = (id, c) => {
      const x = raw(id, c);
      if (x == null) return '';
      if (c === 8) return (x > 0 ? '+' : x < 0 ? '−' : '') + fmtN(Math.abs(x), id);
      if (c === 9) return (x > 0 ? '+' : x < 0 ? '−' : '') + Math.abs(x).toFixed(1) + '%';
      return fmtN(x, id);
    };
    const focusGrid = () => setTimeout(() => { if (this.g && this.g.focus) this.g.focus(); }, 0);
    const commitEdit = (dr, dc) => {
      const e = s.ed; if (!e) return;
      const id = VIS[e.r], n = parse(e.text, id), k = id + ':' + e.c;
      const next = { ed: null, act: { r: clamp(e.r + dr, 0, VIS.length - 1), c: clamp(e.c + dc, 0, NC - 1) }, anc: null };
      if (n === null || Number.isNaN(n)) { next.msg = n === null ? 'Left as it was: an empty cell is missing, not zero.' : '"' + e.text + '" is not a number, so nothing changed.'; this.setState(next); focusGrid(); return; }
      const prev = s.edits[k];
      if (n === base(id, e.c)) { const ed2 = Object.assign({}, s.edits); delete ed2[k]; next.edits = ed2; }
      else { const ed2 = Object.assign({}, s.edits); ed2[k] = n; next.edits = ed2; }
      next.hist = s.hist.concat([[{ k, prev, next: next.edits[k] }]]); next.fut = []; next.msg = '';
      this.setState(next); focusGrid();
    };
    const startEdit = (r, c, text) => {
      const id = VIS[r];
      if (!editable(id, c)) { this.setState({ msg: why(id, c) }); return; }
      this.setState({ ed: { r, c, text: text != null ? text : String(val(id, c) / (s.scale === 'k' && money(id) ? 1000 : 1)), fresh: text == null }, msg: '' });
    };
    const applyBatch = (batch, extra) => {
      if (!batch.length) { this.setState(Object.assign({}, extra || {}, { paste: null })); return; }
      const ed2 = Object.assign({}, s.edits);
      batch.forEach((x) => { if (x.next == null) delete ed2[x.k]; else ed2[x.k] = x.next; });
      this.setState(Object.assign({ edits: ed2, hist: s.hist.concat([batch]), fut: [] }, extra || {}));
    };
    const undo = () => {
      if (!s.hist.length) return;
      const h = s.hist.slice(), last = h.pop(), ed2 = Object.assign({}, s.edits);
      last.slice().reverse().forEach((x) => { if (x.prev == null) delete ed2[x.k]; else ed2[x.k] = x.prev; });
      this.setState({ edits: ed2, hist: h, fut: s.fut.concat([last]), msg: 'Undone.' });
    };
    const redo = () => {
      if (!s.fut.length) return;
      const f = s.fut.slice(), last = f.pop(), ed2 = Object.assign({}, s.edits);
      last.forEach((x) => { if (x.next == null) delete ed2[x.k]; else ed2[x.k] = x.next; });
      this.setState({ edits: ed2, fut: f, hist: s.hist.concat([last]), msg: 'Redone.' });
    };
    const nEdits = Object.keys(s.edits).length;
    const submit = () => {
      if (!nEdits) return;
      this.setState({ saved: Object.assign({}, s.saved, s.edits), edits: {}, hist: [], fut: [], ed: null, paste: null,
        receipt: (48218 + Object.keys(s.saved).length).toLocaleString('en-US'), msg: nEdits + (nEdits === 1 ? ' change' : ' changes') + ' submitted. The grid was read again at the receipt.' });
    };
    const rangeTSV = () => { const L = []; for (let r = r0; r <= r1; r++) { const row = []; for (let c = c0; c <= c1; c++) row.push(String(raw(VIS[r], c) ?? '')); L.push(row.join('\t')); } return L.join('\n'); };
    const fillDown = () => {
      if (r1 === r0) { this.setState({ msg: 'Select a range of two rows or more to fill down.' }); return; }
      const batch = [], refused = [];
      for (let c = c0; c <= c1; c++) { const top = raw(VIS[r0], c); for (let r = r0 + 1; r <= r1; r++) { const id = VIS[r], k = id + ':' + c; if (editable(id, c)) batch.push({ k, prev: s.edits[k], next: top }); else refused.push(R[id].label + ' ' + (M[c] || '')); } }
      applyBatch(batch, { msg: 'Filled ' + batch.length + (refused.length ? '; skipped ' + refused.length + ' cells you can\u2019t edit.' : '.') });
    };
    const onPaste = (e) => {
      if (s.ed) return;
      e.preventDefault();
      const text = (e.clipboardData && e.clipboardData.getData('text/plain')) || '';
      const lines = text.replace(/\r/g, '').replace(/\n$/, '').split('\n');
      const ok = [], bad = [];
      lines.forEach((ln, i) => ln.split('\t').forEach((t, j) => {
        const r = act.r + i, c = act.c + j;
        if (r >= VIS.length || c >= NC) { bad.push({ where: 'Row ' + (i + 1) + ', column ' + (j + 1), why: 'falls outside the grid' }); return; }
        const id = VIS[r], where = R[id].label + ', ' + (M[c] || [G.totalLabel, 'Budget', 'Δ', 'Δ %'][c - 6]);
        if (!editable(id, c)) { bad.push({ where, why: why(id, c) }); return; }
        const n = parse(t, id);
        if (n === null) { bad.push({ where, why: 'empty in the paste: left as it was' }); return; }
        if (Number.isNaN(n)) { bad.push({ where, why: '"' + t + '" is not a number' }); return; }
        ok.push({ k: id + ':' + c, prev: s.edits[id + ':' + c], next: n, where, text: fmtN(n, id) });
      }));
      this.setState({ paste: { ok, bad }, msg: '' });
    };
    const onKeyDown = (e) => {
      if (s.ed) return;
      const k = e.key, ctl = e.ctrlKey || e.metaKey;
      const mv = (dr, dc) => { e.preventDefault(); const n = { r: clamp(act.r + dr, 0, VIS.length - 1), c: clamp(act.c + dc, 0, NC - 1) }; this.setState({ act: n, anc: e.shiftKey ? anc : null, msg: '' }); };
      if (k === 'ArrowDown') return mv(ctl ? VIS.length : 1, 0);
      if (k === 'ArrowUp') return mv(ctl ? -VIS.length : -1, 0);
      if (k === 'ArrowRight') return mv(0, ctl ? NC : 1);
      if (k === 'ArrowLeft') return mv(0, ctl ? -NC : -1);
      if (k === 'Home') return mv(ctl ? -VIS.length : 0, -NC);
      if (k === 'End') return mv(ctl ? VIS.length : 0, NC);
      if (k === 'PageDown') return mv(10, 0);
      if (k === 'PageUp') return mv(-10, 0);
      if (k === 'Tab') return mv(0, e.shiftKey ? -1 : 1);
      if (ctl && (k === 'z' || k === 'Z')) { e.preventDefault(); return e.shiftKey ? redo() : undo(); }
      if (ctl && (k === 'y' || k === 'Y')) { e.preventDefault(); return redo(); }
      if (ctl && (k === 'c' || k === 'C')) { e.preventDefault(); try { navigator.clipboard.writeText(rangeTSV()); } catch (x) {} return this.setState({ msg: 'Copied ' + ((r1 - r0 + 1) * (c1 - c0 + 1)) + ' cells.' }); }
      if (ctl && (k === 'd' || k === 'D')) { e.preventDefault(); return fillDown(); }
      if (ctl && k === 'Enter') { e.preventDefault(); return submit(); }
      if (ctl && (k === 'a' || k === 'A')) { e.preventDefault(); return this.setState({ anc: { r: 0, c: 0 }, act: { r: VIS.length - 1, c: NC - 1 } }); }
      if (k === 'Enter' || k === 'F2') { e.preventDefault(); return startEdit(act.r, act.c); }
      if (k === 'Escape') { e.preventDefault(); return this.setState({ anc: null, paste: null, msg: '' }); }
      if (k === 'Delete' || k === 'Backspace') { e.preventDefault(); return startEdit(act.r, act.c, ''); }
      if (k === '+' || k === '-') { const id = VIS[act.r]; if (R[id].kids) { e.preventDefault(); const cl = Object.assign({}, s.collapsed); cl[id] = k === '-'; return this.setState({ collapsed: cl }); } }
      if (k === 'i' && !ctl) { e.preventDefault(); return this.setState({ panel: !s.panel }); }
      if (k === 'x' && !ctl) { e.preventDefault(); return this.setState({ xp: true, xpStep: 1 }); }
      if (k.length === 1 && !ctl && !e.altKey && /[0-9.\-(]/.test(k)) { e.preventDefault(); return startEdit(act.r, act.c, k); }
    };
    const onEdKey = (e) => {
      const k = e.key;
      if (k === 'Enter') { e.preventDefault(); return commitEdit(e.shiftKey ? -1 : 1, 0); }
      if (k === 'Tab') { e.preventDefault(); return commitEdit(0, e.shiftKey ? -1 : 1); }
      if (k === 'Escape') { e.preventDefault(); this.setState({ ed: null, msg: 'Edit cancelled.' }); return focusGrid(); }
      if (k === 'ArrowDown' || k === 'ArrowUp') { if (!s.ed.fresh) { e.preventDefault(); return commitEdit(k === 'ArrowDown' ? 1 : -1, 0); } }
    };

    const headers = [];
    for (let c = 0; c < NC; c++) {
      const t = c < 6 ? M[c] : [G.totalLabel, 'Budget', 'Δ vs budget', 'Δ %'][c - 6];
      const sub = c < AN ? 'Actual' : c < 6 ? 'Forecast' : c === 6 ? 'Forecast' : c === 7 ? G.totalLabel : c === 8 ? 'forecast − budget' : 'of budget';
      headers.push({ t, sub, cls: 'h' + (c === 6 ? ' bl' : '') + (c === 7 ? ' bl2' : '') });
    }
    const rows = VIS.map((id, r) => {
      const R0 = R[id], grp = !!R0.kids, open = !s.collapsed[id];
      const cells = [];
      for (let c = 0; c < NC; c++) {
        const ed = s.edits[id + ':' + c] != null, isAct = act.r === r && act.c === c, sel = inRange(r, c);
        const pv = c <= 6 ? !!prov[id + ':' + c] : !!prov[id + ':v'];
        const tier = c < AN ? 'lock' : editable(id, c) ? 'edit' : 'der';
        const v = c === 8 ? raw(id, 8) : 0;
        const fav = c === 8 && v && ben(id) ? (v * ben(id) > 0 ? 'fav' : 'unf') : '';
        const cls = 'gc ' + tier + (grp ? ' grp' : '') + (R0.lvl === 0 ? ' top' : '') + (sel ? ' sel' : '') + (isAct ? ' act' : '') + (ed ? ' pend' : '') + (pv ? ' prov' : '') + (c === 6 ? ' bl' : '') + (c === 7 ? ' bl2' : '') + (fav ? ' ' + fav : '');
        const desc = [tier === 'lock' ? 'actual, locked' : tier === 'edit' ? 'you can edit' : R0.kind === 'rcv' && c < 6 ? 'from the ' + R0.src + ' plan' : R0.f ? 'calculated: ' + R0.ftext : 'calculated', ed ? 'your change, not submitted' : '', pv ? 'provisional' : '', fav === 'fav' ? 'favourable' : fav === 'unf' ? 'unfavourable' : '', R0.note && R0.note[c] ? 'has a comment' : ''].filter(Boolean).join(', ');
        const editing = !!(s.ed && s.ed.r === r && s.ed.c === c);
        cells.push({ id: 'g-' + r + '-' + c, cls, text: cellText(id, c), desc, sel: sel ? 'true' : 'false', ro: editable(id, c) ? 'false' : 'true',
          note: !!(R0.note && R0.note[c]), pend: ed, mark: fav === 'fav' ? '▲' : fav === 'unf' ? '▼' : '', editing, notEditing: !editing,
          down: (e) => { if (s.ed) commitEdit(0, 0); this.setState({ act: { r, c }, anc: e.shiftKey ? anc : null, drag: true, msg: '' }); },
          enter: () => { if (s.drag) this.setState({ act: { r, c }, anc }); },
          dbl: () => startEdit(r, c) });
      }
      return { label: R0.label, src: R0.src || '', hasSrc: !!R0.src, hasKids: grp, leaf: !grp, open, chevron: open ? '▾' : '▸', level: String(R0.lvl + 1),
        expanded: grp ? (open ? 'true' : 'false') : undefined, toggleLabel: (open ? 'Collapse ' : 'Expand ') + R0.label,
        toggle: () => { const cl = Object.assign({}, s.collapsed); cl[id] = !cl[id]; this.setState({ collapsed: cl }); },
        headCls: 'gh l' + R0.lvl, cells };
    });

    // selection statistics (status bar)
    let sum = 0, cnt = 0;
    for (let r = r0; r <= r1; r++) for (let c = c0; c <= Math.min(c1, 8); c++) { const x = raw(VIS[r], c); if (x != null && c !== 9) { sum += x; cnt++; } }
    const aid = VIS[act.r], ar = R[aid], ac = act.c;
    const when = ac < 6 ? M[ac] + ' ' + G.year : ac === 6 ? G.totalLabel + ' ' + G.year : G.totalLabel + ' ' + G.year + ' · ' + headers[ac].t;
    let badge = 'You can edit this', lines = [];
    if (ac >= 7) { badge = 'Calculated'; lines = [{ k: 'Budget', v: G.budgetName }, { k: 'Favourable when', v: ben(aid) > 0 ? 'higher than budget' : ben(aid) < 0 ? 'lower than budget' : 'no direction: plain change' }]; }
    else if (ar.kids || ac === 6) { badge = 'Total'; lines = [{ k: 'Made of', v: ac === 6 ? (ar.h1 === 'avg' ? 'average of the six months' : ar.h1 === 'last' ? 'the last month' : 'the six months') : ar.kids.length + ' lines below' }]; }
    else if (ac < AN) { badge = 'Actual · locked'; lines = [{ k: 'Source', v: G.actualSource + ', ' + M[ac] + ' close' }, { k: 'Locked', v: 'When ' + M[ac] + ' was closed' }]; }
    else if (ar.kind === 'rcv') { badge = 'From the ' + ar.src + ' plan'; lines = (ar.info || []).concat([{ k: 'Contract', v: ar.contract || '' }]); }
    else if (ar.f) { badge = 'Calculated'; lines = [{ k: 'Rule', v: ar.ftext }].concat(ar.info || []); }
    else { lines = (ar.info || []).concat(ar.b != null ? [{ k: 'Budget a month', v: fmtN(ar.b / 6, aid) }] : []); }
    const canSpread = !ar.kids && ar.kind === 'in' && !ar.h1 && ac === 6;
    let fsum = 0; for (let i = AN; i < 6; i++) fsum += val(aid, i);
    const sp = s.spread || { total: String(fsum), prof: 'even' };
    const doSpread = () => {
      const tot = parse(sp.total, aid); if (tot === null || Number.isNaN(tot)) return this.setState({ msg: 'Type the total for the forecast months first.' });
      const n = 6 - AN, w = sp.prof === 'even' ? Array(n).fill(1) : Array(n).fill(0).map((_, i) => (i === 0 || i === n - 1) ? 2 : 3);
      const W = w.reduce((a, b) => a + b, 0), parts = w.map((x) => Math.floor(tot * x / W)), rem = w.map((x, i) => tot * x / W - parts[i]);
      let left = tot - parts.reduce((a, b) => a + b, 0);
      rem.map((x, i) => [x, i]).sort((a, b) => b[0] - a[0]).forEach(([, i]) => { if (left > 0) { parts[i]++; left--; } });
      applyBatch(parts.map((v, i) => ({ k: aid + ':' + (i + AN), prev: s.edits[aid + ':' + (i + AN)], next: v })), { spread: null, msg: 'Spread ' + fmtN(tot, aid) + ' over ' + M[AN] + ' to ' + M[5] + '; the parts add up exactly.' });
    };
    const d = { title: ar.label + ' · ' + when, value: cellText(aid, ac), badge, lines, hasNote: !!(ar.note && ar.note[ac]), note: ar.note ? (ar.note[ac] || '') : '',
      canSpread, spTotal: sp.total, spEven: sp.prof === 'even', spPhase: sp.prof === 'phase',
      onSpTotal: (e) => this.setState({ spread: { total: e.target.value, prof: sp.prof } }),
      onSpProf: (e) => this.setState({ spread: { total: sp.total, prof: e.target.value } }), doSpread };

    // Explain drawer: the cell's claims, the request, staging and the file, over the grid (UX review 6.5)
    const xv = val(aid, Math.min(ac, 6)), xid = aid + ':' + ac;
    let xclaims = [], xkind = '', xhidden = null, xhidAmt = '', xsteps = ['Cell', 'Claims', 'Request', 'Staging', 'Source file'];
    if (ac >= 6 || ar.kids || ar.f) { xkind = 'calc'; xsteps = ['Cell', 'How it is calculated', 'The cells it reads']; }
    else if (ac < AN) {
      xkind = 'actual';
      if (!money(aid)) { xclaims = [{ who: 'HR roster load, ' + M[ac], when: M[ac] + ' close', kind: 'Actual, loaded', amt: cellText(aid, ac) }]; }
      else {
        const hid = (aid === 'sal' || aid === 'ben') ? Math.round(xv * 0.13) : 0, part = Math.round((xv - hid) * 0.7), part2 = xv - hid - part;
        xclaims = [{ who: 'Load batch LB-2027-0' + (ac + 3) + ' (general ledger)', when: M[ac] + ' close', kind: 'Actual, loaded', amt: fmtN(part, aid) }, { who: 'Journal JE-' + (410 + ac) + ', accrual', when: M[ac] + ' close', kind: 'Actual, journal', amt: fmtN(part2, aid) }];
        if (hid) { xhidden = 'Detail you\u2019re not cleared for (pay by person)'; xhidAmt = fmtN(hid, aid); }
      }
    } else if (ar.kind === 'rcv') { xkind = 'rcv'; xsteps = ['Cell', 'Contract', 'Source plan']; }
    else { xkind = 'input'; xclaims = [{ who: (ar.info && ar.info[0] ? ar.info[0].v : 'Planner'), when: '12 Mar 13:58', kind: s.edits[xid] != null ? 'Your change, not submitted' : 'Input', amt: cellText(aid, ac) }]; }
    const xp = { on: s.xp, title: ar.label + ' · ' + when, value: cellText(aid, Math.min(ac, 9)), steps: xsteps.map((t, i) => ({ t, n: String(i + 1), cls: 'xst' + (i === s.xpStep ? ' on' : ''), pick: () => this.setState({ xpStep: i }) })),
      claims: xclaims, hasClaims: xclaims.length > 0 && s.xpStep <= 1, hidden: xhidden || '', hidAmt: xhidAmt, hasHidden: !!xhidden && s.xpStep <= 1,
      isCalc: xkind === 'calc', isRcv: xkind === 'rcv', calcText: ar.f ? ar.ftext : ar.kids ? 'Sum of ' + ar.kids.map((k) => R[k].label).join(', ') : G.totalLabel + ' of ' + M[0] + ' to ' + M[5],
      rcvText: ar.kind === 'rcv' ? 'Calculated on read from the ' + ar.src + ' plan through ' + (ar.contract || 'a contract') + '. Nothing is stored here, so there is no claim to show.' : '',
      showReq: (xkind === 'actual' || xkind === 'input') && s.xpStep >= 2, showFile: (xkind === 'actual' || xkind === 'input') && s.xpStep >= 3,
      reqId: xkind === 'actual' ? (money(aid) ? 'load LB-2027-0' + (ac + 3) : 'HR roster load')  : 'request 7c1e…' + (40 + ac), file: xkind === 'actual' && !money(aid) ? 'hr_roster_' + M[ac].toLowerCase() + '_2027.csv' : xkind === 'actual' ? 'gl_tb_' + M[ac].toLowerCase() + '_2027.csv' : 'opex_plan_' + M[ac].toLowerCase() + '.csv',
      total: cellText(aid, Math.min(ac, 6)),
      close: () => { this.setState({ xp: false }); focusGrid(); }, open: () => this.setState({ xp: true, xpStep: 1 }),
      key: (e) => { if (e.key === 'Escape') { e.preventDefault(); this.setState({ xp: false }); focusGrid(); } } };
    const KR = G.kpiRow, H = val(KR, 6), B = bud(KR), V = H - B, good = V * ben(KR) > 0;
    return {
      headers, rows, d, xp, nc: String(NC + 1), nr: String(VIS.length + 1),
      gridRef: (el) => { this.g = el; }, onKeyDown, onPaste, upAll: () => { if (s.drag) this.setState({ drag: false }); },
      activeId: 'g-' + act.r + '-' + act.c,
      edText: s.ed ? s.ed.text : '', onEd: (e) => this.setState({ ed: Object.assign({}, s.ed, { text: e.target.value }) }), onEdKey,
      edFocus: (e) => { const t = e.target; const n = t.value.length; if (s.ed && s.ed.fresh) t.select(); else t.setSelectionRange(n, n); }, yes: true,
      msg: s.msg, hasMsg: !!s.msg,
      paste: s.paste, hasPaste: !!s.paste, pasteOk: s.paste ? s.paste.ok : [], pasteBad: s.paste ? s.paste.bad : [],
      pasteHead: s.paste ? s.paste.ok.length + ' of ' + (s.paste.ok.length + s.paste.bad.length) + ' pasted cells can be applied' : '',
      applyPaste: () => applyBatch(s.paste.ok.map((x) => ({ k: x.k, prev: x.prev, next: x.next })), { paste: null, msg: 'Pasted ' + s.paste.ok.length + ' cells.' }),
      cancelPaste: () => this.setState({ paste: null, msg: 'Paste cancelled.' }),
      tableCls: 'g' + (s.dense ? ' dense' : ''), panelOn: s.panel, togglePanel: () => this.setState({ panel: !s.panel }), panelText: s.panel ? 'Hide details' : 'Show details',
      compareOn: s.compare, toggleCompare: () => this.setState({ compare: !s.compare }),
      denseOn: s.dense, setDense: () => this.setState({ dense: true }), setComfy: () => this.setState({ dense: false }), comfyOn: !s.dense,
      unitsOn: s.scale === 'units', kOn: s.scale === 'k', setUnits: () => this.setState({ scale: 'units' }), setK: () => this.setState({ scale: 'k' }),
      expandAll: () => this.setState({ collapsed: {} }), collapseAll: () => this.setState({ collapsed: { pers: true, fac: true } }),
      noEdits: nEdits === 0, noHist: !s.hist.length, noFut: !s.fut.length, undo, redo, submit,
      statusText: nEdits ? nEdits + (nEdits === 1 ? ' change not submitted · totals are provisional' : ' changes not submitted · totals are provisional') : (s.receipt ? 'Submitted · receipt tx ' + s.receipt : 'Everything submitted'),
      statusCls: nEdits ? 'gst pendt' : 'gst',
      submitText: nEdits ? 'Submit ' + nEdits + (nEdits === 1 ? ' change' : ' changes') : 'Submit changes',
      kH1: fmtN(H, KR), kBud: fmtN(B, KR), kVar: fmtN(Math.abs(V), KR), kPct: Math.abs(V / B * 100).toFixed(1) + '%', kWord: V > 0 ? 'above budget' : 'below budget', kFav: good ? '▲ favourable' : '▼ unfavourable', kFavCls: good ? 'favw' : 'unfw', kProv: nEdits ? ' (provisional)' : '', kNoun: G.kpiNoun,
      gTitle: G.title, gCrumb: G.crumb, gSub: G.sub, gAria: G.aria, nRows: String(VIS.length), spLabel: 'Spread ' + M[AN] + ' to ' + M[5], spHelp: 'Total for the ' + (6 - AN) + ' forecast months', spPhase: 'Middle-heavy: ' + (6 - AN === 4 ? '20, 30, 30, 20%' : 'ends lighter'),
      selStats: 'Sum ' + fmtN(sum) + ' · Count ' + cnt + ' · Average ' + (cnt ? fmtN(sum / cnt) : ''),
      unitText: s.scale === 'k' ? G.unit + ' thousands' : G.unit,
      unitSubmitted: s.unit === 'review', unitOpen: s.unit !== 'review',
      sendReview: () => { if (nEdits) return this.setState({ msg: 'Submit your ' + nEdits + ' changes before sending the unit for review.' }); this.setState({ unit: 'review', msg: 'Sent for review. The Finance director approves it; you can\u2019t approve your own unit.' }); }
    };
  }
}
