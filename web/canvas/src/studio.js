class Component extends DCLogic {
  renderVals() {
    const s = Object.assign({ f: 'all', id: 'r1', act: {}, src: {}, tool: 'diff' }, this.state || {});
    const D = [
      { id: 'r1', kind: 'rule', code: 'opex_benefits', v: 4, status: 'draft', author: 'Planning lead', what: 'Benefits from salaries, 23% from July',
        src: 'rule opex_benefits\n  model Opex\n  Benefits = Salaries * 22%\n  from FY2027 P07 Benefits = Salaries * 23%\nend',
        prev: 'rule opex_benefits\n  model Opex\n  Benefits = Salaries * 22%\nend', impact: [{ k: 'Cells it writes', v: '600 a month' }, { k: 'Grids that show them', v: 'Workforce, Opex plan' }, { k: 'Contracts downstream', v: 'payroll_cash' }] },
      { id: 'g1', kind: 'grid', code: 'opex_by_cc', v: 7, status: 'active', what: 'Opex by cost centre, months by scenario',
        src: '{ "source": "calculated", "model": "Opex",\n  "rows": ["Entity", "CostCentre", "Account"],\n  "columns": ["Scenario", "Period"],\n  "scenarios": ["Forecast 3+9", "Budget"] }', impact: [{ k: 'Used by', v: 'Opex plan screen' }, { k: 'Read path', v: 'calc_cache' }, { k: 'Last activated', v: '2 Apr by you' }] },
      { id: 'f1', kind: 'form', code: 'opex_input', v: 3, status: 'active', what: 'Opex input form, writable accounts',
        src: '{ "source": "ledger", "rows": ["Entity", "CostCentre", "Account"],\n  "writable": { "model": "Opex",\n    "accounts": ["Rent", "Travel_Expense", "Other_Opex"] } }', impact: [{ k: 'Writable accounts', v: '3' }, { k: 'Locked months', v: 'Jan, Feb' }, { k: 'Pickers', v: 'ledger.valid_members' }] },
      { id: 'c1', kind: 'check', code: 'cc_active', v: 2, status: 'active', what: 'No postings to a retired cost centre',
        src: 'check cc_active\n  on claim\n  refuse when state(CostCentre) = retired\nend', impact: [{ k: 'Findings this month', v: '3 lines' }, { k: 'Raised by', v: 'Variance agent' }] },
      { id: 'm1', kind: 'member_set', code: 'eng_ccs', v: 1, status: 'draft', author: 'Planning lead', what: 'Engineering cost centres',
        src: 'member_set eng_ccs\n  dimension CostCentre\n  under CCG Platform Engineering, CCG Infrastructure\nend', prev: '', impact: [{ k: 'Members today', v: '12' }, { k: 'After CS-112', v: '11' }] },
      { id: 'r2', kind: 'rule', code: 'rev_price_volume', v: 9, status: 'active', what: 'Revenue = units × price per unit',
        src: 'rule rev_price_volume\n  model Revenue\n  Revenue = Units_Sold * Price_Per_Unit\nend', impact: [{ k: 'Cells it writes', v: '456 a month' }, { k: 'Contracts downstream', v: 'receipts_lag_1' }] }
    ];
    const KNOWN = ['Opex', 'Revenue', 'Benefits', 'Salaries', 'CostCentre', 'Units_Sold', 'Price_Per_Unit', 'CCG', 'Platform', 'Engineering', 'Infrastructure', 'Product'];
    const compile = (d, src) => {
      if (d.kind === 'grid' || d.kind === 'form') { try { JSON.parse(src); return { ok: true, t: 'Valid JSON definition' }; } catch (e) { return { ok: false, t: 'Not valid: ' + e.message }; } }
      const L = src.split('\n');
      if (!(L[0] || '').trim().startsWith(d.kind + ' ' + d.code)) return { ok: false, t: 'Line 1: must start with "' + d.kind + ' ' + d.code + '"' };
      const last = L.map((l) => l.trim()).filter(Boolean).pop();
      if (last !== 'end') return { ok: false, t: 'Line ' + L.length + ': the definition needs a closing "end"' };
      for (let i = 1; i < L.length; i++) {
        const names = L[i].match(/\b[A-Z][A-Za-z_]*[a-z_][A-Za-z_]*\b/g) || [];
        const bad = names.find((n) => KNOWN.indexOf(n) < 0);
        if (bad) return { ok: false, t: 'Line ' + (i + 1) + ': no member, account or model called ' + bad };
        if (/%/.test(L[i])) { const p = Number((L[i].match(/(\d+(?:\.\d+)?)\s*%/) || [])[1]); if (!(p >= 0 && p <= 100)) return { ok: false, t: 'Line ' + (i + 1) + ': a rate must be between 0% and 100%' }; }
      }
      if (d.id === 'm1' && /CCG Infrastructure/.test(src)) return { ok: false, t: 'Line 3: CCG Infrastructure loses CC-410 on 1 April (change set CS-112); the set would shrink from 12 to 11 members. Confirm by naming the members, or remove it.' };
      if (d.kind === 'rule') return { ok: true, t: 'Compiles · reads Salaries · writes Benefits · money × rate = money' };
      return { ok: true, t: 'Valid' };
    };
    const st = (d) => s.act[d.id] ? 'active' : d.status;
    const x = D.find((d) => d.id === s.id) || D[0];
    const edited = s.src[x.id] !== undefined, src = edited ? s.src[x.id] : x.src;
    const draft = st(x) === 'draft', c = compile(x, src);
    const pl = (x.prev || '').split('\n').filter((l) => x.prev), cl = src.split('\n');
    const diff = !draft ? [{ cls: '', text: 'This is the active version; there is no draft to compare.' }]
      : pl.length ? cl.map((l) => ({ cls: pl.indexOf(l) < 0 ? 'a' : '', text: (pl.indexOf(l) < 0 ? '+ ' : '  ') + l })).concat(pl.filter((l) => cl.indexOf(l) < 0).map((l) => ({ cls: 'd', text: '- ' + l })))
      : cl.map((l) => ({ cls: 'a', text: '+ ' + l })).concat([{ cls: '', text: '  (new definition: nothing active to compare with)' }]);
    let test = [], testNote = '';
    if (x.id === 'r1') {
      const rates = (src.match(/(\d+(?:\.\d+)?)\s*%/g) || []).map((r) => Number(r.replace('%', '')));
      const r0 = rates[0], r1 = rates[1] !== undefined ? rates[1] : rates[0];
      const sal = 109200, f = (n) => Math.round(n).toLocaleString('en-US');
      testNote = c.ok ? 'Test run on US Parent Inc, Forecast 3+9, in a sandbox. Nothing is written.' : 'Fix the error first; the test run uses the compiled rule.';
      if (c.ok) test = [{ k: 'June: 109,200 × ' + r0 + '%', v: f(sal * r0 / 100) }, { k: 'July: 109,200 × ' + r1 + '%', v: f(sal * r1 / 100) }, { k: 'July to December, change against v3', v: '+' + f(sal * (r1 - 22) / 100 * 6) }];
    } else { testNote = 'Test runs are drawn for the benefits rule only in this design.'; }
    const sod = draft && edited;
    return {
      kinds: ['all', 'grid', 'form', 'rule', 'check', 'member_set'].map((k) => ({ label: k === 'all' ? 'All' : k.replace('_', ' '), on: s.f === k, pick: () => this.setState({ f: k }) })),
      defs: D.filter((d) => s.f === 'all' || d.kind === s.f).map((d) => ({ kind: d.kind.replace('_', ' '), code: d.code, what: d.what, v: String(d.v), status: st(d) + (s.src[d.id] !== undefined && st(d) === 'draft' ? ' · edited' : ''),
        tagCls: st(d) === 'active' ? 'tag ok' : 'tag wip', cur: d.id === s.id, pick: () => this.setState({ id: d.id, tool: 'diff' }) })),
      sel: { kind: x.kind.replace('_', ' '), code: x.code, v: String(x.v), what: x.what, src, comp: c.t, impact: x.impact, author: edited ? 'edited by you' : 'by ' + (x.author || ''),
        editable: draft, readonly: !draft, compCls: c.ok ? 'tag ok' : 'note', isDraft: draft, noActivate: !c.ok || sod,
        note: !draft ? 'Active. A change starts a new draft version.' : !c.ok ? 'Fix the error before it can be activated.' : sod ? 'You changed this draft, so someone else activates it. It is in the Planning lead\u2019s Inbox.' : 'The Planning lead wrote it, so you can activate it. Activating pins it in the next plan snapshot.' },
      edit: (e) => { const o = Object.assign({}, s.src); o[x.id] = e.target.value; this.setState({ src: o }); },
      tools: [['diff', 'Changes against active'], ['test', 'Test run']].map((t) => ({ label: t[1], on: s.tool === t[0], pick: () => this.setState({ tool: t[0] }) })),
      view: { diff: s.tool === 'diff', test: s.tool === 'test' }, diff, test, testNote,
      activate: () => { if (c.ok && !sod) { const a = Object.assign({}, s.act); a[x.id] = true; this.setState({ act: a }); } }
    };
  }
}
