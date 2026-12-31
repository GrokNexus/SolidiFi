// The one production grid (ADR 0007): any grid definition of any application, read through ledger.grid_view and
// saved through ledger.submit_grid. Rows and columns are virtualised (TanStack Virtual); the header and the row labels
// stay in place while the cells scroll. Every number on screen is the gateway's (section 19.0).
import { useMemo, useRef, useState, useEffect, KeyboardEvent, ClipboardEvent } from 'react';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { useVirtualizer } from '@tanstack/react-virtual';
import * as api from './api.gen';
import {
  Choice, Clash, Edits, Page, Pos, WHY, cellId, cellsToSend, conflictsOf, contextOf, copyText, editable, fillDown, format, move, parse, placeOf, planPaste,
  previewTotals, range, resolve, scaleAt,
} from './grid';

type View = { context: Record<string, string>; rows?: string[]; columns?: string[]; expanded: Record<string, string[]>; page: number; page_size: number;
  structure?: 'as_was' | 'as_of' | 'as_is'; lens?: { with: string[] }; compare?: { with: string[] } };
const ROW_H = 28, COL_W = 120, LABEL_W = 180, HEAD_H = 30;

type Received = { account: string; received_through: { contract: string; title: string; from_model: string; timing: string;
  sources: { period: string; account: string; member?: string; amount?: string; link_weight?: string | null; timing_share: string; hidden?: boolean; members?: number }[] }[] };

export function Grid({ grid }: { grid: string }) {
  const qc = useQueryClient();
  const [view, setView] = useState<View>({ context: {}, expanded: {}, page: 1, page_size: 200 });
  const q = useQuery({ queryKey: ['view', grid, view], queryFn: () => api.gridView(grid, view) as unknown as Promise<Page>, placeholderData: (prev) => prev });
  const p = q.data;
  const [edits, setEdits] = useState<Edits>({});
  const [undo, setUndo] = useState<Edits[]>([]);
  const [bad, setBad] = useState<Record<string, string>>({});
  const [status, setStatus] = useState(''); const [alert, setAlert] = useState('');
  const [cur, setCur] = useState<Pos>({ r: 0, c: 0 }); const [anchor, setAnchor] = useState<Pos>({ r: 0, c: 0 });
  const [editing, setEditing] = useState<string | null>(null);
  const [spreadTo, setSpreadTo] = useState('');
  const [received, setReceived] = useState<Received | null>(null);
  // milestone M1: a typed cell's history, read from its claims (who, when, which request)
  const [history, setHistory] = useState<{ cell: string; rows: { posted_by: string; committed_at: string; request: string | null; amount: string; kind: string }[] } | null>(null);
  const [adjOp, setAdjOp] = useState<'percent' | 'amount' | 'set'>('percent'); const [adjBy, setAdjBy] = useState('');
  // decision 163: the commit the buffer's edits were read at, sent with the save (never a later page's commit)
  const [base, setBase] = useState<number | null>(null);
  // decision 164: a refused save's conflicting cells, and what the person chose for each
  const [clash, setClash] = useState<{ now_at: number; items: Clash[] } | null>(null);
  const [choices, setChoices] = useState<Record<string, Choice>>({});
  const box = useRef<HTMLDivElement>(null);
  useEffect(() => { setEdits({}); setUndo([]); setBad({}); setBase(null); setClash(null); setCur({ r: 0, c: 0 }); setAnchor({ r: 0, c: 0 }); }, [grid]);

  // milestone M1: another person's saved change shows without a reload. The feed is asked every few seconds for a commit
  // newer than the page; the page is read again unless this person has changes of their own not yet saved
  const asOf = p?.as_of_tx ?? null, busy = Object.keys(edits).length > 0;
  useEffect(() => {
    if (asOf === null || busy) return;
    const id = setInterval(async () => {
      try {
        const r = await api.changes({ after: asOf, limit: 1 });
        if (r.rows.length) await qc.invalidateQueries({ queryKey: ['view', grid] });
      } catch { /* the next tick asks again */ }
    }, 3000);
    return () => clearInterval(id);
  }, [asOf, busy, grid, qc]);

  const rowDims = p?.axes.rows ?? [], colDims = p?.axes.columns ?? [];
  const nRows = p?.rows.length ?? 0, nCols = p?.columns.length ?? 0;
  const labelW = LABEL_W * Math.max(rowDims.length, 1) * 0.8;
  const rv = useVirtualizer({ count: nRows, getScrollElement: () => box.current, estimateSize: () => ROW_H, overscan: 12 });
  const cv = useVirtualizer({ horizontal: true, count: nCols, getScrollElement: () => box.current, estimateSize: () => COL_W, overscan: 4 });
  const pending = Object.keys(edits).length;
  const preview = useMemo(() => (p ? previewTotals(p, edits) : {}), [p, edits]);   // decision 156: totals before the save
  const sel = range(anchor, cur);

  const apply = (set: Edits) => {
    if (!Object.keys(set).length) return;
    if (!Object.keys(edits).length) setBase(p?.as_of_tx ?? null);   // the first edit of a buffer: the page it was typed on
    setUndo((u) => [...u, edits]); setEdits({ ...edits, ...set });
  };
  const scrollTo = (x: Pos) => { rv.scrollToIndex(x.r); cv.scrollToIndex(x.c); };

  const submit = async (buf: Edits = edits, readAt: number | null = base ?? p?.as_of_tx ?? null) => {
    if (!p) return;
    if (readAt === null) { setAlert('The page has no commit to save against; read it again.'); return; }
    const cells = cellsToSend(p, buf), sent = Object.keys(buf);
    setStatus('Saving…'); setAlert('');
    try {
      const r = await api.submitCells(grid, { request_id: crypto.randomUUID(), read_at: readAt, context: contextOf(p), cells });
      setEdits({}); setUndo([]); setBad({}); setBase(null); setClash(null); setStatus(`Saved at commit ${r.commit}`);
    } catch (e) {
      const x = e as api.GatewayError, n = x.problem?.line, found = x.status === 409 ? conflictsOf(sent, x.problem?.detail) : null;
      setStatus('');
      if (found) {
        // decision 164: nothing was saved; the person sees both numbers per cell and chooses, never an overwrite unseen
        setClash(found); setChoices({});
        setBad(Object.fromEntries(found.items.map((c) => [c.id, c.hidden ? 'Changed since you read it' : `Changed by ${c.changed_by ?? 'someone'} since you read it`])));
        setAlert(`${found.items.length} cell${found.items.length === 1 ? '' : 's'} changed since you read the page. Nothing was saved.`);
      } else {
        setAlert(x.message);
        if (n && sent[n - 1]) setBad({ [sent[n - 1]]: x.message });
      }
    }
    await qc.invalidateQueries({ queryKey: ['view', grid] });   // the edits stay; the page shows what is there now
  };

  // decision 164: Keep mine sends the edit again at the commit the dialog showed; Take now drops it
  const settle = async () => {
    if (!clash) return;
    const next = resolve(edits, clash.items, choices);
    if (!next) return;
    setEdits(next); setBase(clash.now_at); setClash(null); setBad({});
    if (Object.keys(next).length) await submit(next, clash.now_at);
    else { setBase(null); setStatus('Nothing left to save: every change was dropped'); setAlert(''); }
  };

  // decision 165 (WP1): a total typed on a parent is previewed by the database, which books nothing; the leaves' new
  // values land in the buffer and are saved through the one door with the page's read commit, so a leaf changed since
  // is a conflict at the save, never a silent rescale
  const spread = async () => {
    if (!p) return;
    const rk = p.rows[cur.r]?.key ?? {}, ck = p.columns[cur.c]?.key ?? {}, k = { ...contextOf(p), ...rk, ...ck } as Record<string, string | null>;
    const nodes = { ...p.rows[cur.r]?.nodes, ...p.columns[cur.c]?.nodes };
    const over = Object.keys(nodes).find((d) => d !== 'Account' && !nodes[d].leaf);
    const total = parse(spreadTo, scaleAt(p, cur.r, cur.c));
    if (!over || typeof total !== 'string') { setAlert('Choose a total of a parent member and type a number to spread.'); return; }
    const dims = Object.fromEntries(Object.entries(k).filter(([d, v]) => v !== null && !['Scenario', 'Period', 'Entity', 'Account', 'Unit'].includes(d)));
    try {
      const r = await api.spreadPreview(grid, { total, cell: {
        scenario: k.Scenario ?? p.scenarios?.[0], period: k.Period, entity: k.Entity, account: k.Account, dims, over } }) as
        { leaves: { member: string; now: string; new: string; kept: string | null }[] };
      const inRows = over in rk, set: Edits = {};
      for (const l of r.leaves) if (!l.kept && l.new !== l.now)
        set[JSON.stringify(inRows ? [{ ...rk, [over]: l.member }, ck] : [rk, { ...ck, [over]: l.member }])] = l.new;
      const kept = r.leaves.filter((l) => l.kept).map((l) => `${l.member} (${l.kept})`);
      apply(set); setSpreadTo('');
      setStatus(`Spread ready: ${Object.keys(set).length} cell(s) in your changes, not saved yet${kept.length ? `; kept ${kept.join(', ')}` : ''}`); setAlert('');
    } catch (e) { setAlert((e as Error).message); }
  };

  // decision 165 (WP1): adjust the open cells chosen by a percent, an amount or a set value; the database previews it
  // (half-even to the minor unit; a missing cell stays missing) and the values land in the buffer, saved through /cells
  const adjust = async () => {
    if (!p) return;
    const cells: Record<string, unknown>[] = [], ids: string[] = [];
    for (let r = sel.r0; r <= sel.r1; r++) for (let c = sel.c0; c <= sel.c1; c++) {
      if (!editable(p, r, c)) continue;
      const k = { ...contextOf(p), ...p.rows[r].key, ...p.columns[c].key } as Record<string, string | null>;
      const dims = Object.fromEntries(Object.entries(k).filter(([d, v]) => v !== null && !['Scenario', 'Period', 'Entity', 'Account', 'Unit'].includes(d)));
      cells.push({ scenario: k.Scenario ?? p.scenarios?.[0], period: k.Period, entity: k.Entity, account: k.Account, dims }); ids.push(cellId(p, r, c));
    }
    if (!cells.length) { setAlert('Choose open cells to adjust.'); return; }
    const value = adjOp === 'percent' ? adjBy.trim() : parse(adjBy, scaleAt(p, sel.r0, sel.c0));
    if (typeof value !== 'string' || !/^-?\d+(\.\d+)?$/.test(value)) { setAlert(`"${adjBy}" is not a number`); return; }
    try {
      const r = await api.adjustPreview(grid, { cells, op: adjOp, value }) as { cells: { cell: number; now: string | null; new: string | null; kept: string | null }[] };
      const set: Edits = {};
      for (const x of r.cells) if (!x.kept && x.new !== x.now) set[ids[x.cell]] = x.new;
      const kept = r.cells.filter((x) => x.kept).length;
      apply(set); setAdjBy('');
      setStatus(`Adjustment ready: ${Object.keys(set).length} cell(s) in your changes, not saved yet${kept ? `; ${kept} kept (empty or held)` : ''}`); setAlert('');
    } catch (e) { setAlert((e as Error).message); }
  };

  const commitEdit = (text: string) => {
    if (!p || editing === null) return;
    const v = parse(text, scaleAt(p, cur.r, cur.c));
    setEditing(null);
    if (v === undefined) { setAlert(`"${text}" is not a number in this unit`); return; }
    const id = cellId(p, cur.r, cur.c), was = p.values[cur.r]?.[cur.c] ?? null;
    if (v === was) { const { [id]: _, ...rest } = edits; setEdits(rest); return; }
    apply({ [id]: v });
  };

  const onKey = (e: KeyboardEvent) => {
    if (!p || editing !== null) return;
    const ctrl = e.ctrlKey || e.metaKey;
    if (ctrl && e.key.toLowerCase() === 'z') { e.preventDefault(); const u = undo.pop(); if (u) { setUndo([...undo]); setEdits(u); } return; }
    if (ctrl && e.key.toLowerCase() === 'd') { e.preventDefault(); apply(fillDown(p, edits, anchor, cur)); return; }
    if (e.key === 'F2' || (e.key === 'Enter' && e.altKey)) { if (editable(p, cur.r, cur.c)) { e.preventDefault(); setEditing(format(valueAt(cur.r, cur.c), scaleAt(p, cur.r, cur.c))); } return; }
    if (e.key === 'Delete' || e.key === 'Backspace') {
      e.preventDefault(); const set: Edits = {};
      for (let r = sel.r0; r <= sel.r1; r++) for (let c = sel.c0; c <= sel.c1; c++) if (editable(p, r, c)) set[cellId(p, r, c)] = null;
      apply(set); return;
    }
    if (e.key.length === 1 && !ctrl && /[-\d.,]/.test(e.key) && editable(p, cur.r, cur.c)) { e.preventDefault(); setEditing(e.key); return; }
    const nx = move(cur, e.key, nRows, nCols, { ctrl, shift: e.shiftKey });
    if (nx !== cur) { e.preventDefault(); setCur(nx); if (!(e.shiftKey && e.key.startsWith('Arrow'))) setAnchor(nx); scrollTo(nx); }
  };
  const onCopy = (e: ClipboardEvent) => { if (!p || editing !== null) return; e.preventDefault(); e.clipboardData.setData('text/plain', copyText(p, edits, anchor, cur)); };
  const onPaste = (e: ClipboardEvent) => {
    if (!p || editing !== null) return; e.preventDefault();
    const { set, skipped } = planPaste(p, { r: sel.r0, c: sel.c0 }, e.clipboardData.getData('text/plain'), sel);
    apply(set); setStatus(skipped ? `Pasted ${Object.keys(set).length} cells; ${skipped} skipped (not open for input or not a number)` : `Pasted ${Object.keys(set).length} cells`);
  };

  const valueAt = (r: number, c: number) => { const id = cellId(p!, r, c); return id in edits ? edits[id] : p!.values[r]?.[c] ?? null; };
  const toggle = (dim: string, code: string) => {
    const open = new Set(view.expanded[dim] ?? []);
    open.has(code) ? open.delete(code) : open.add(code);
    setView({ ...view, expanded: { ...view.expanded, [dim]: [...open] } });
  };
  const moveDim = (d: string, to: 'rows' | 'columns' | 'context') => {
    if (!p) return;
    const rows = p.axes.rows.filter((x) => x !== d), columns = p.axes.columns.filter((x) => x !== d);
    if (to === 'rows') rows.push(d); if (to === 'columns') columns.push(d);
    let context = view.context;
    if (to === 'context' && !p.context.some((c) => c.dim === d)) {
      const first = p.rows.concat(p.columns).map((h) => h.key[d]).find((x) => x);
      if (first) context = { ...context, [d]: first };
    }
    setView({ ...view, context, rows, columns: columns.length ? columns : ['Scenario'], page: 1 });
  };

  if (!p) return <p role="status">{q.error ? (q.error as Error).message : 'Loading…'}</p>;
  const active = `cell-${cur.r}-${cur.c}`;
  const st = p.states[cur.r]?.[cur.c];
  const why = (() => { const s = st; return s?.editable ? 'Open for input' : WHY[s?.why ?? ''] ?? (s?.via === 'rollup' ? 'A total' : s?.via === 'contract' ? 'Received from another model, read-only' : s?.via ?? ''); })();
  // milestone M1.6: a received cell explained by the contracts that move into it and the source cells behind them
  const explainReceived = async () => {
    const k = { ...contextOf(p), ...p.rows[cur.r]?.key, ...p.columns[cur.c]?.key } as Record<string, string | null>;
    const cell = Object.fromEntries(Object.entries(k).filter(([d, v]) => v !== null && !['Scenario', 'Period', 'Unit'].includes(d))) as Record<string, string>;
    try {
      setReceived(await api.explainReceived({ scenario: k.Scenario ?? p.scenarios?.[0] ?? '', period: k.Period ?? '', cell: JSON.stringify(cell) }) as Received);
    } catch (e) { setAlert((e as Error).message); }
  };
  const cellHistory = async () => {
    const k = { ...contextOf(p), ...p.rows[cur.r]?.key, ...p.columns[cur.c]?.key } as Record<string, string | null>;
    const cell = Object.fromEntries(Object.entries(k).filter(([d, v]) => v !== null && !['Scenario', 'Period', 'Unit'].includes(d))) as Record<string, string>;
    try {
      const r = await api.explain({ scenario: k.Scenario ?? p.scenarios?.[0] ?? '', period: k.Period ?? '', cell: JSON.stringify(cell) });
      const rows = (r.rows as unknown as { posted_by: string; committed_at: string; request: string | null; amount: string; kind: string; tx: number }[])
        .sort((a, b) => b.tx - a.tx);
      setHistory({ cell: [k.Account, k.Period].filter(Boolean).join(', '), rows });
    } catch (e) { setAlert((e as Error).message); }
  };
  return (
    <section className="grid-screen">
      <header className="toolbar">
        <h2>{p.title ?? p.grid}</h2>
        {p.context.map((c) => <Context key={c.dim} dim={c.dim} member={c.member} scenarios={p.scenarios}
          onPick={(m) => setView({ ...view, context: { ...view.context, [c.dim]: m }, page: 1 })} />)}
        <Layout p={p} onMove={moveDim} />
        <label className="structure">Structure{' '}
          {/* decision 175: which tree the totals roll up through */}
          <select aria-label="Structure" value={p.structure?.basis ?? 'as_of'}
            onChange={(e) => setView({ ...view, structure: e.target.value as View['structure'], page: 1 })}>
            <option value="as_was">as booked (each month's tree)</option>
            <option value="as_of">as of the last period</option>
            <option value="as_is">as the tree is today</option>
          </select>
        </label>
        <Lens value={(view.lens ?? view.compare)?.with[0] ?? ''} onPick={(cs) => setView({ ...view, lens: cs && !view.compare ? { with: [cs] } : undefined,
          compare: cs && view.compare ? { with: [cs] } : undefined, structure: cs && view.structure === 'as_was' ? 'as_of' : view.structure, page: 1 })} />
        {(view.lens || view.compare) && <label><input type="checkbox" aria-label="Compare with today" checked={!!view.compare}
          onChange={(e) => { const cs = (view.lens ?? view.compare)!.with; setView({ ...view, lens: e.target.checked ? undefined : { with: cs }, compare: e.target.checked ? { with: cs } : undefined, page: 1 }); }} />
          {' '}Compare with today</label>}
      </header>
      <div className="meta" aria-live="polite">
        As of commit {p.as_of_tx ?? '—'}
        {p.structure ? (p.structure.basis === 'as_was' ? ` · totals as booked${p.structure.trees > 1 ? `, through ${p.structure.trees} trees` : ''}`
          : ` · totals through the tree of ${p.structure.date}`) : ''}
        {p.structure?.with?.length ? ` · with ${p.structure.with.map((w) => `${w.title} (${w.status})`).join(', ')}` : ''}
        {p.compare ? ` · today against ${p.compare.with.map((w) => `${w.title} (${w.status})`).join(', ')}: ${p.compare.cells_changed} cell(s) change` : ''}{p.hidden_as_of && Object.values(p.hidden_as_of).some((v) => v === null) ? ' · detail you are not cleared for is left out until it is approved' : ''}
        {' · '}rows {(p.page - 1) * p.page_size + 1}–{(p.page - 1) * p.page_size + nRows} of {p.total_rows}
        {p.empty_rows === 'capped' ? ' · too many combinations to list every empty row: open fewer members' : ''}
        {p.page > 1 && <button onClick={() => setView({ ...view, page: view.page - 1 })}>Previous</button>}
        {p.page * p.page_size < p.total_rows && <button onClick={() => setView({ ...view, page: view.page + 1 })}>Next</button>}
        <span className="why"> · {why}</span>
        {st?.via === 'contract' && <button onClick={explainReceived}>Explain</button>}
        {st?.state === 'value' && st?.via !== 'contract' && st?.via !== 'rollup' && st?.via !== 'variance' && <button onClick={cellHistory}>History</button>}
      </div>
      {history && (
        <aside aria-label="Cell history" className="panel">
          <button onClick={() => setHistory(null)}>Close</button>
          <p><b>{history.cell}</b></p>
          {history.rows.length === 0 ? <p>Nothing has been saved in this cell.</p> :
            // each save is a claim of its own: the first sets the number, each later one adds or takes off
            <ul>{history.rows.map((h, i) => <li key={i}>{i < history.rows.length - 1 && !String(h.amount).startsWith('-') ? '+' : ''}
              {format(String(h.amount), scaleAt(p, cur.r, cur.c))} by {h.posted_by} on {new Date(h.committed_at).toLocaleString()}
              {h.request ? `, request ${h.request.slice(0, 8)}` : ''}{h.kind !== 'input' ? ` (${h.kind})` : ''}</li>)}</ul>}
        </aside>
      )}
      {received && (
        <aside aria-label="Received through" className="panel">
          <button onClick={() => setReceived(null)}>Close</button>
          {received.received_through.length === 0 ? <p>No contract moves into {received.account}.</p> :
            received.received_through.map((c) => (
              <div key={c.contract}>
                <p><b>{c.contract}</b> {c.title} · from {c.from_model}, {c.timing.replace('_', ' ')}</p>
                <ul>{c.sources.map((x, i) => <li key={i}>{x.hidden ? `${x.members} source member(s) you are not cleared to see, ${x.period}` :
                  `${x.member} ${x.account} ${x.period}: ${x.amount}${x.link_weight ? ` × ${x.link_weight}` : ''}${x.timing_share !== '1/1' ? ` × ${x.timing_share}` : ''}`}</li>)}</ul>
              </div>))}
        </aside>
      )}
      <div ref={box} className="scroller" role="grid" aria-label={p.title ?? p.grid} aria-rowcount={nRows + 1} aria-colcount={nCols + rowDims.length}
        tabIndex={0} aria-activedescendant={active} onKeyDown={onKey} onCopy={onCopy} onPaste={onPaste}
        style={{ height: 520, overflow: 'auto', position: 'relative' }}>
        <div style={{ height: HEAD_H + rv.getTotalSize(), width: labelW + cv.getTotalSize(), position: 'relative' }}>
          <div role="row" aria-rowindex={1} className="head" style={{ position: 'sticky', top: 0, height: HEAD_H, zIndex: 3, width: labelW + cv.getTotalSize() }}>
            <div role="columnheader" className="corner" style={{ position: 'sticky', left: 0, width: labelW, zIndex: 4 }}>{rowDims.join(' / ')}</div>
            {cv.getVirtualItems().map((c) => {
              const h = p.columns[c.index], n = Object.entries(h.nodes).find(([, x]) => x.children);
              return <div role="columnheader" key={c.key} aria-colindex={c.index + rowDims.length + 1} className="col"
                style={{ position: 'absolute', left: labelW + c.start, width: c.size, top: 0 }}>
                {n && <button className="twisty" aria-label={(n[1].expanded ? 'Close ' : 'Open ') + h.key[n[0]]} onClick={() => toggle(n[0], h.key[n[0]] as string)}>{n[1].expanded ? '▾' : '▸'}</button>}
                {colDims.map((d) => h.key[d]).concat(h.key.Variance ? [h.key.Variance] : []).filter(Boolean).join(' | ')}
              </div>;
            })}
          </div>
          {rv.getVirtualItems().map((r) => {
            const h = p.rows[r.index], total = Object.values(h.nodes).some((x) => !x.leaf);
            return <div role="row" key={r.key} aria-rowindex={r.index + 2} className={total ? 'row total' : 'row'}
              style={{ position: 'absolute', top: HEAD_H + r.start, height: r.size, width: labelW + cv.getTotalSize() }}>
              <div role="rowheader" className="label" style={{ position: 'sticky', left: 0, width: labelW, zIndex: 2 }}>
                {rowDims.map((d) => {
                  const n = h.nodes[d];
                  return <span key={d} className="part" style={{ paddingLeft: (n?.depth ?? 0) * 12 }}>
                    {n?.children && <button className="twisty" aria-label={(n.expanded ? 'Close ' : 'Open ') + h.key[d]} onClick={() => toggle(d, h.key[d] as string)}>{n.expanded ? '▾' : '▸'}</button>}
                    {h.key[d] ?? '—'}</span>;
                })}
                {h.key.Unit && <span className="unit"> {h.key.Unit}</span>}
              </div>
              {cv.getVirtualItems().map((c) => {
                const st = p.states[r.index]?.[c.index], id = cellId(p, r.index, c.index), dirty = id in edits;
                const on = cur.r === r.index && cur.c === c.index, pv = preview[`${r.index}|${c.index}`];
                const inSel = r.index >= sel.r0 && r.index <= sel.r1 && c.index >= sel.c0 && c.index <= sel.c1;
                // decision 208: a cell the request changes is marked, with its after value and change in its title
                const after = p.compare?.after[r.index]?.[c.index], chg = p.compare?.change[r.index]?.[c.index];
                const differs = !!p.compare && after !== p.values[r.index]?.[c.index];
                const cls = ['cell', st?.editable ? 'open' : 'closed', dirty ? 'dirty' : '', pv !== undefined ? 'preview' : '', bad[id] ? 'bad' : '', inSel ? 'sel' : '', on ? 'on' : '', st?.hidden ? 'hidden' : '', differs ? 'changed' : ''].join(' ');
                return <div role="gridcell" key={c.key} id={`cell-${r.index}-${c.index}`} aria-colindex={c.index + rowDims.length + 1}
                  aria-readonly={st?.editable ? undefined : true} aria-selected={inSel} aria-invalid={bad[id] ? true : undefined}
                  title={bad[id] || (pv !== undefined ? 'Includes changes you have not saved' : '')
                    || (differs ? `After: ${after === null || after === undefined ? 'missing' : format(after, scaleAt(p, r.index, c.index))}${chg ? `, change ${format(chg, scaleAt(p, r.index, c.index))}` : ''}` : '')
                    || (st?.editable ? '' : WHY[st?.why ?? ''] ?? '')}
                  className={cls} data-cell={`${r.index}|${c.index}`} data-preview={pv !== undefined ? '1' : undefined}
                  style={{ position: 'absolute', top: 0, left: labelW + c.start, width: c.size, height: r.size }}
                  onMouseDown={(e) => { const x = { r: r.index, c: c.index }; setCur(x); if (!e.shiftKey) setAnchor(x); box.current?.focus(); }}
                  onDoubleClick={() => { if (st?.editable) setEditing(format(valueAt(r.index, c.index), scaleAt(p, r.index, c.index))); }}>
                  {on && editing !== null
                    ? <input autoFocus aria-label="Cell value" defaultValue={editing}
                        onKeyDown={(e) => {
                          if (e.key === 'Escape') { setEditing(null); box.current?.focus(); }
                          if (e.key === 'Enter' || e.key === 'Tab') { e.preventDefault(); commitEdit(e.currentTarget.value); const nx = move(cur, e.key, nRows, nCols, { shift: e.shiftKey }); setCur(nx); setAnchor(nx); box.current?.focus(); }
                        }}
                        onBlur={(e) => { if (editing !== null) commitEdit(e.currentTarget.value); }} />
                    : <>{dirty && <span className="mark" aria-label="changed">●</span>}{pv !== undefined && <span className="mark" aria-label="total before saving">○</span>}{st?.hidden && <span className="mark" aria-label="includes detail you are not cleared for">◐</span>}{format(pv ?? valueAt(r.index, c.index), scaleAt(p, r.index, c.index))}</>}
                </div>;
              })}
            </div>;
          })}
        </div>
      </div>
      <footer className="actions">
        <button disabled={!pending || !!clash} onClick={() => submit()}>Submit {pending} change{pending === 1 ? '' : 's'}</button>
        <button disabled={!pending} onClick={() => { setUndo([...undo, edits]); setEdits({}); setBad({}); setBase(null); setClash(null); }}>Discard</button>
        {p.writable && <span className="spread">
          <label>Spread a total <input aria-label="Total to spread" value={spreadTo} onChange={(e) => setSpreadTo(e.target.value)} size={12} /></label>
          <button onClick={spread} disabled={!spreadTo}>Spread to children</button></span>}
        {p.writable && <span className="spread">
          <label>Adjust <select aria-label="Adjust by" value={adjOp} onChange={(e) => setAdjOp(e.target.value as 'percent' | 'amount' | 'set')}>
            <option value="percent">percent</option><option value="amount">amount</option><option value="set">set to</option></select></label>
          <input aria-label="Adjustment" value={adjBy} onChange={(e) => setAdjBy(e.target.value)} size={10} />
          <button onClick={adjust} disabled={!adjBy}>Adjust chosen cells</button></span>}
        <span role="status">{status}</span>
        {alert && <p role="alert">{alert}</p>}
      </footer>
      {clash && <ConflictDialog p={p} items={clash.items} choices={choices} onChoose={setChoices} onSave={settle}
        onCancel={() => setClash(null)} />}
    </section>
  );
}

// Decision 164: the cells someone changed since the page was read. Each shows what you read, what is there now and who
// changed it, and yours; you keep yours or take theirs, cell by cell or all at once. Nothing is sent until every cell has
// a choice. Cancel keeps your edits and sends nothing; the next Submit, still against the page you read, asks again.
function ConflictDialog({ p, items, choices, onChoose, onSave, onCancel }: {
  p: Page; items: Clash[]; choices: Record<string, Choice>; onChoose: (c: Record<string, Choice>) => void; onSave: () => void; onCancel: () => void;
}) {
  const scale = (c: Clash) => { const u = c.row?.Unit ?? c.column?.Unit; return (u ? p.units[u]?.scale : undefined) ?? 2; };
  const all = (v: Choice) => onChoose(Object.fromEntries(items.map((c) => [c.id, v])));
  const ready = items.every((c) => choices[c.id]);
  return <div role="dialog" aria-modal="true" aria-labelledby="conflict-title" className="conflict">
    <h3 id="conflict-title">Changed since you read it</h3>
    <p>Nothing was saved. Choose for each cell: keep your number, or take the one there now.</p>
    <table>
      <thead><tr><th>Cell</th><th>You read</th><th>Now</th><th>Yours</th><th>Changed by</th><th>Choose</th></tr></thead>
      <tbody>{items.map((c) => <tr key={c.id} aria-label={placeOf(c)}>
        <td>{placeOf(c)}</td>
        {c.hidden
          ? <td colSpan={2}>changed, detail you're not cleared for</td>
          : <><td>{format(c.read, scale(c)) || 'empty'}</td><td>{format(c.now, scale(c)) || 'empty'}</td></>}
        <td>{format(c.yours ?? null, scale(c)) || 'empty'}</td>
        <td>{c.hidden ? '' : c.changed_by ?? ''} (commit {c.commit})</td>
        <td>
          <button aria-pressed={choices[c.id] === 'mine'} onClick={() => onChoose({ ...choices, [c.id]: 'mine' })}>Keep mine</button>
          <button aria-pressed={choices[c.id] === 'now'} onClick={() => onChoose({ ...choices, [c.id]: 'now' })}>Take now</button>
        </td>
      </tr>)}</tbody>
    </table>
    <footer>
      <button onClick={() => all('mine')}>Keep all mine</button>
      <button onClick={() => all('now')}>Take all now</button>
      <button disabled={!ready} onClick={onSave}>Save my choices</button>
      <button onClick={onCancel}>Cancel</button>
    </footer>
  </div>;
}

// A context picker: the members of the dimension's hierarchy, read from the gateway (a scenario from the grid's list)
function Context({ dim, member, scenarios, onPick }: { dim: string; member: string | null; scenarios: string[]; onPick: (m: string) => void }) {
  const q = useQuery({ queryKey: ['members', dim], enabled: dim !== 'Scenario', queryFn: () => walk(dim) });
  const opts = dim === 'Scenario' ? scenarios.map((s) => ({ code: s, depth: 0 })) : q.data ?? (member ? [{ code: member, depth: 0 }] : []);
  return <label className="context">{dim}{' '}
    <select aria-label={dim} value={member ?? ''} onChange={(e) => onPick(e.target.value)}>
      {opts.map((o) => <option key={o.code} value={o.code}>{'\u00a0'.repeat(o.depth * 2) + o.code + ('label' in o && o.label ? ` ${o.label}` : '')}</option>)}
    </select></label>;
}

async function walk(dim: string, parent?: string, depth = 0, out: { code: string; depth: number; label?: string }[] = []) {
  // decision 184: each member with its name, when its dimension keeps one
  const r = await api.members(parent ? { dimension: dim, parent, labels: 'name' } : { dimension: dim, labels: 'name' });
  for (const m of r.rows as { code: string; has_children: boolean; label?: string | null }[]) {
    if (out.length > 400) break;
    out.push({ code: m.code, depth, label: m.label ?? undefined });
    if (m.has_children && depth < 6) await walk(dim, m.code, depth + 1, out);
  }
  return out;
}

// Where each of the grid's dimensions sits, and a way to move it (a pivot at run time, server-side)
function Layout({ p, onMove }: { p: Page; onMove: (d: string, to: 'rows' | 'columns' | 'context') => void }) {
  const place = (d: string) => (p.axes.rows.includes(d) ? 'rows' : p.axes.columns.includes(d) ? 'columns' : 'context');
  const dims = [...new Set([...p.axes.rows, ...p.axes.columns, ...p.axes.movable])].filter((d) => d !== 'Unit');
  return <details className="layout"><summary>Layout</summary>
    {dims.map((d) => <div key={d}>{d}: <select aria-label={`Place of ${d}`} value={place(d)} onChange={(e) => onMove(d, e.target.value as 'rows' | 'columns' | 'context')}>
      <option value="rows">rows</option><option value="columns">columns</option><option value="context">context</option></select></div>)}
  </details>;
}

// Decision 207: read the grid through an open structure request, nothing copied and nothing applied
function Lens({ value, onPick }: { value: string; onPick: (cs: string) => void }) {
  const list = useQuery({ queryKey: ['tray'], queryFn: () => api.csList() });
  const sets = (list.data?.rows ?? []).filter((r) => ['structure', 'reorg', 'acquisition', 'disposal', 'merger'].includes(String(r.kind)));
  if (sets.length === 0 && !value) return null;
  return (
    <label>Lens{' '}
      <select aria-label="Lens" value={value} onChange={(e) => onPick(e.target.value)}>
        <option value="">none (the structure as it is)</option>
        {sets.map((r) => <option key={String(r.change_set)} value={String(r.change_set)}>{String(r.title)} ({String(r.status)})</option>)}
      </select>
    </label>
  );
}
