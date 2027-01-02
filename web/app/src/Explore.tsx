import { useEffect, useMemo, useState } from 'react';
import * as api from './api.gen';
import { format, parse } from './grid';

// Phase G1, decisions 233 to 236: Explore opens the application itself, with no grid chosen. Every dimension starts in
// the point of view at its top; drag any of them to rows or columns (or use its Place menu). Every model's measures read
// together, each from its one source; a cell whose measure doesn't carry a dimension it stands below shows ·. Values
// typed at an input cell are saved through the one door; numbers other models make from them move on the next read
// (the page says Calculating while the calculation catches up). The screen computes no number: every value, total and
// state comes from the database (ledger.explore).

type Member = { code: string; parent?: string | null; depth: number; leaf?: boolean; grain?: string; year?: number; class?: string };
type DimInfo = { dim: string; role: string; kind: string; top?: string; members: Member[] };
type Catalogue = { application: { code: string; name: string }; dims: DimInfo[]; defaults: { scenario: string; from: string; to: string };
  view: { rows: string[]; columns: string[]; pov: Record<string, string>; from: string; to: string; expanded: Record<string, string[] | string> } };
type PreviewLine = { row: number; account: string; entity: string; period: string; scenario: string; dims?: Record<string, string>;
  unit: string; scale: number; amount: string };
type Preview = { file: string; rows: number; claims: number; dropped: number; lines: PreviewLine[]; left_out: { row: number; period?: string | null; reason: string }[];
  unmapped?: { dimension: string; code: string; rows: number[] }[] };
type Load = { load: string; file: string; tx: number; at: string; by: string | null; numbers: number; undone: boolean };
type View = { rows: string[]; columns: string[]; pov: Record<string, string>; from: string; to: string; expanded: Record<string, string[] | string>;
  suppress?: 'missing' | 'none' };
type Node = { depth: number; leaf: boolean; children: boolean; expanded: boolean; top: boolean };
type Header = { key: Record<string, string>; nodes: Record<string, Node> };
type State = { source: string; editable?: boolean; why?: string; via?: string; unit?: string; hidden?: boolean; mixed_units?: boolean };
type Page = Omit<api.ExplorePage, 'rows' | 'columns' | 'states' | 'pov'> & { rows: Header[]; columns: Header[]; states: State[];
  pov: { dim: string; member: string; top: boolean }[] };

const MARK: Record<string, string> = { received: '⇠', rule: 'ƒ', 'n/a': '·' };
const WHY: Record<string, string> = {
  not_in_shape: 'This measure does not carry this dimension', not_at_write_grain: 'A total: open it to the leaves to type',
  received_by_contract: 'Received from another model through a contract', calculated: 'Calculated by a rule',
  not_an_input: 'Not typed into any model', actual_scenario: 'Actuals come from the ledger', not_typed: 'Loaded, not typed' };
const year = (period: string) => parseInt(period.replace(/^\D*/, ''), 10);
const label = (code: string | undefined) => code == null ? '' : code === '*' ? 'All' : code.replace(/_/g, ' ');

export function Explore({ appCode }: { appCode: string }) {
  const [cat, setCat] = useState<Catalogue | null>(null);
  const [view, setView] = useState<View | null>(null);
  const [page, setPage] = useState<Page | null>(null);
  const [err, setErr] = useState<string | null>(null);
  const [edits, setEdits] = useState<Record<string, { row: Record<string, string>; column: Record<string, string>; value: string | null }>>({});
  const [editing, setEditing] = useState<string | null>(null);
  const [status, setStatus] = useState<string | null>(null);
  const [drag, setDrag] = useState<string | null>(null);
  const [pending, setPending] = useState<{ name: string; csv: string; p: Preview } | null>(null);
  const [maps, setMaps] = useState<Record<string, string>>({});
  const app = cat?.application.code;

  useEffect(() => {
    api.exploreCatalogue(appCode).then((c) => { const k = c as unknown as Catalogue; setCat(k); setView({ ...k.view }); })
      .catch((e) => setErr((e as Error).message));
  }, [appCode]);

  // read the page; while the calculation catches up, read again (decision 236)
  useEffect(() => {
    if (!view || !app) return;
    let live = true, tries = 0;
    const read = () => api.exploreQuery(app, { rows: view.rows, columns: view.columns, pov: view.pov, expanded: view.expanded, from: view.from, to: view.to, suppress: view.suppress })
      .then((p) => {
        if (!live) return;
        setPage(p as unknown as Page); setErr(null);
        if (p.calculating && tries++ < 40) setTimeout(read, 500);
      })
      .catch((e) => live && setErr((e as Error).message));
    read();
    return () => { live = false; };
  }, [view, app]);

  const dims = useMemo(() => cat?.dims.map((d) => d.dim) ?? [], [cat]);
  const [loads, setLoads] = useState<Load[]>([]);
  const readLoads = () => { if (app) api.recentLoads(app).then((l) => setLoads((l as unknown as Load[]).slice(0, 5))).catch(() => setLoads([])); };
  useEffect(readLoads, [app]);   // eslint-disable-line react-hooks/exhaustive-deps
  if (err && !page) return <p role="alert">{err}</p>;
  if (!cat || !view) return <p>Opening the application…</p>;

  const place = (d: string) => view.rows.includes(d) ? 'rows' : view.columns.includes(d) ? 'columns' : 'pov';
  const move = (d: string, to: 'rows' | 'columns' | 'pov') => {
    if (place(d) === to) return;
    const rows = view.rows.filter((x) => x !== d), columns = view.columns.filter((x) => x !== d);
    if (to === 'rows') rows.push(d);
    if (to === 'columns') columns.push(d);
    const pov = { ...view.pov };
    if (to !== 'pov' && d !== 'Scenario') delete pov[d];
    setEdits({}); setView({ ...view, rows, columns, pov });
  };
  const pick = (d: string, member: string) => {
    const pov = { ...view.pov };
    const info = cat.dims.find((x) => x.dim === d);
    const top = info?.top ?? page?.pov.find((p) => p.dim === d && p.top)?.member;
    if (!member || member === top) delete pov[d]; else pov[d] = member;
    setEdits({}); setView({ ...view, pov });
  };
  const toggle = (d: string, code: string, open: boolean) => {
    const cur = view.expanded[d];
    const all = (cat.dims.find((x) => x.dim === d)?.members ?? []).filter((m) => m.leaf === false || m.grain === 'quarter' || m.grain === 'year').map((m) => m.code);
    const list: string[] = cur === 'all' ? all : Array.isArray(cur) ? cur : (d === 'Period' ? [] : [cat.dims.find((x) => x.dim === d)?.top ?? '*']);
    const next = open ? [...list.filter((x) => x !== code), code] : list.filter((x) => x !== code);
    setView({ ...view, expanded: { ...view.expanded, [d]: next } });
  };
  const months = (cat.dims.find((x) => x.dim === 'Period')?.members ?? []).filter((m) => m.grain === 'period');
  const keyText = (h: Header, axis: string[]) => axis.map((d) => h.key[d]).join('/');
  const nChanges = Object.keys(edits).length;

  // decision 79: a plan file (Account, Entity, Period, Amount and other dimensions as columns) loads into this application;
  // it is previewed first (every check runs, nothing is kept) and posts only when the person says so
  const previewText = async (name: string, csv: string) => {
    if (!app) return;
    try {
      const p = await api.loadFile(app, { file_name: name, csv, preview: true }) as unknown as Preview;
      setStatus(null); setMaps({}); setPending({ name, csv, p });
    } catch (e) { setPending(null); setStatus((e as Error).message); }
  };
  const previewPlan = async (f: File) => previewText(f.name, await f.text());
  // a code from another system (account 6100, entity US01) is mapped to a member once and kept for later files
  const saveMaps = async () => {
    if (!app || !pending?.p.unmapped) return;
    try {
      await api.saveFileMappings(app, { mappings: pending.p.unmapped.map((u) => ({ dimension: u.dimension, code: u.code, member: maps[`${u.dimension}|${u.code}`] })) });
      await previewText(pending.name, pending.csv);
    } catch (e) { setStatus((e as Error).message); }
  };
  // the files loaded into this application; undoing one takes back every number it posted (Pentatope's "Fill the load gaps")
  const undo = async (l: Load) => {
    if (!app || !view) return;
    try {
      const r = await api.undoLoad(app, l.load) as { undone: number };
      setEdits({}); setStatus(`Undid the load of ${l.file}: ${r.undone} number${r.undone === 1 ? '' : 's'} taken back`);
      setView({ ...view }); readLoads();
    } catch (e) { setStatus((e as Error).message); }
  };
  const postPlan = async () => {
    if (!app || !view || !pending) return;
    try {
      const r = await api.loadFile(app, { file_name: pending.name, csv: pending.csv }) as { claims: number; dropped: number; tx: number };
      setEdits({}); setPending(null);
      setStatus(`Loaded ${pending.name}: ${r.claims} number${r.claims === 1 ? '' : 's'} at commit ${r.tx}` +
        (r.dropped ? `; ${r.dropped} row${r.dropped === 1 ? '' : 's'} with no amount left out` : ''));
      setView({ ...view }); readLoads();
    } catch (e) { setPending(null); setStatus((e as Error).message); }
  };

  const submit = async () => {
    if (!page || !app) return;
    const context: Record<string, string> = {};
    for (const p of page.pov) if (!p.top || p.dim === 'Scenario') context[p.dim] = p.member;
    delete context.Period;
    try {
      const r = await api.exploreCells(app, { request_id: crypto.randomUUID(), read_at: page.as_of_tx, context, cells: Object.values(edits) });
      setEdits({}); setStatus(`Saved at commit ${r.commit}`); setView({ ...view });
    } catch (e) { setStatus((e as Error).message); }
  };

  return (
    <section className="explore">
      <header className="toolbar">
        <strong>{cat.application.name}</strong>
        <label>From <select aria-label="From" value={view.from} onChange={(e) => setView({ ...view, from: e.target.value })}>
          {months.map((m) => <option key={m.code}>{m.code}</option>)}</select></label>
        <label>To <select aria-label="To" value={view.to} onChange={(e) => setView({ ...view, to: e.target.value })}>
          {months.map((m) => <option key={m.code}>{m.code}</option>)}</select></label>
        <label><input type="checkbox" aria-label="Empty rows" checked={view.suppress === 'none'}
          onChange={(e) => setView({ ...view, suppress: e.target.checked ? 'none' : undefined })} /> Empty rows</label>
        {page?.calculating && <span role="status" className="calculating">Calculating…</span>}
      </header>
      {page && page.total_rows === 0 && view.suppress !== 'none' &&
        <p className="hint">Nothing is in this view yet. Tick Empty rows to see every line and type into it, or load a plan file.</p>}
      <div className="zones">
        {(['pov', 'rows', 'columns'] as const).map((z) => (
          <div key={z} className={drag ? 'zone dropping' : 'zone'} data-zone={z} aria-label={z === 'pov' ? 'Point of view' : z === 'rows' ? 'Rows' : 'Columns'} role="list">
            <span className="zone-title">{z === 'pov' ? 'Point of view' : z === 'rows' ? 'Rows' : 'Columns'}</span>
            {(z === 'pov' ? dims.filter((d) => place(d) === 'pov') : z === 'rows' ? view.rows : view.columns).map((d) => {
              const info = cat.dims.find((x) => x.dim === d)!;
              const member = page?.pov.find((p) => p.dim === d)?.member ?? view.pov[d] ?? info.top ?? '';
              // dragged with pointer events (mouse, pen and touch alike): press the name, let go over a zone
              return <span key={d} role="listitem" className={drag === d ? 'chip dragged' : 'chip'} aria-label={`Dimension ${d}`}>
                <span className="chip-name"
                      onPointerDown={(e) => { if (e.button !== 0) return; e.preventDefault(); e.currentTarget.setPointerCapture(e.pointerId); setDrag(d); }}
                      onPointerUp={(e) => {
                        const zone = (document.elementFromPoint(e.clientX, e.clientY)?.closest('[data-zone]') as HTMLElement | null)?.dataset.zone;
                        if (zone === 'rows' || zone === 'columns' || zone === 'pov') move(d, zone);
                        setDrag(null);
                      }}
                      onPointerCancel={() => setDrag(null)}>{d}</span>
                {z === 'pov' && <select aria-label={d} value={member} onChange={(e) => pick(d, e.target.value)}>
                  {d === 'Period' && page && <option value={page.pov.find((p) => p.dim === 'Period' && p.top)?.member ?? ''}>{`${view.from} to ${view.to}`}</option>}
                  {(d === 'Period' ? info.members.filter((m) => (m.year ?? 0) >= year(view.from) && (m.year ?? 0) <= year(view.to)) : info.members)
                    .map((m) => <option key={m.code} value={m.code}>{'  '.repeat(m.depth)}{label(m.code)}</option>)}
                </select>}
                <select aria-label={`Place of ${d}`} value={z} onChange={(e) => move(d, e.target.value as 'rows' | 'columns' | 'pov')}>
                  <option value="pov">point of view</option><option value="rows">rows</option><option value="columns">columns</option>
                </select>
              </span>;
            })}
          </div>
        ))}
      </div>
      {err && <p role="alert">{err}</p>}
      {page && <div className="scroller">
        <table role="grid" aria-label="Explore" className="xgrid">
          <thead><tr>
            <th className="corner">{page.axes.rows.join(' / ')}</th>
            {page.columns.map((c, j) => <th key={String(j)} scope="col" data-col={keyText(c, page.axes.columns)}>
              {page.axes.columns.map((d) => { const n = c.nodes?.[d]; return <span key={d} className="part" style={{ paddingLeft: (n?.depth ?? 0) * 6 }}>
                {n?.children && <button className="twisty" aria-label={(n.expanded ? 'Close ' : 'Open ') + c.key[d]} onClick={() => toggle(d, c.key[d], !n.expanded)}>{n.expanded ? '▾' : '▸'}</button>}
                {label(c.key[d])}</span>; })}
            </th>)}
          </tr></thead>
          <tbody>{page.rows.map((r, i) => {
            const rk = keyText(r, page.axes.rows);
            const total = page.axes.rows.some((d) => r.nodes?.[d] && !r.nodes[d].leaf);
            return <tr key={rk} className={total ? 'total' : undefined}>
              <th scope="row" className="label" data-row={rk}>{page.axes.rows.map((d) => { const n = r.nodes?.[d]; return <span key={d} className="part" style={{ paddingLeft: (n?.depth ?? 0) * 12 }}>
                {n?.children && <button className="twisty" aria-label={(n.expanded ? 'Close ' : 'Open ') + r.key[d]} onClick={() => toggle(d, r.key[d], !n.expanded)}>{n.expanded ? '▾' : '▸'}</button>}
                {label(r.key[d])}</span>; })}</th>
              {page.columns.map((c, j) => {
                const st = page.states[page.cells[i][j]] ?? { source: 'missing' };
                const id = `${rk}|${keyText(c, page.axes.columns)}`;
                const scale = Number((st.unit ? page.units[st.unit]?.scale : undefined) ?? 2);
                const ed = edits[id];
                const shown = st.source === 'n/a' ? '·' : format(ed ? ed.value : page.values[i][j], scale);
                const title = st.why ? WHY[st.why] ?? st.why : st.via ? `Received through ${st.via}` : undefined;
                return <td key={String(j)} data-cell={id} data-source={st.source} title={title}
                           className={[st.source === 'total' ? 'tot' : '', st.editable ? 'edit' : '', ed ? 'dirty' : '', st.source === 'n/a' ? 'na' : ''].join(' ')}
                           onClick={() => st.editable && setEditing(id)}>
                  {editing === id
                    ? <input autoFocus aria-label="Cell value" defaultValue={shown}
                             onKeyDown={(e) => {
                               if (e.key === 'Escape') setEditing(null);
                               if (e.key === 'Enter') {
                                 const v = parse((e.target as HTMLInputElement).value, scale);
                                 if (v === undefined) { setStatus('Not a number for this cell'); return; }
                                 setEdits({ ...edits, [id]: { row: r.key, column: c.key, value: v } }); setEditing(null);
                               }
                             }} />
                    : <>{ed && <span className="mark" aria-label="changed">●</span>}{st.source !== 'n/a' && MARK[st.source] && <span className="mark" aria-hidden>{MARK[st.source]}</span>}{shown}</>}
                </td>;
              })}
            </tr>;
          })}</tbody>
        </table>
      </div>}
      {pending && (pending.p.unmapped?.length ?? 0) > 0 && <section className="preview" aria-label="File preview">
        <p>{`${pending.p.unmapped!.length} code${pending.p.unmapped!.length === 1 ? '' : 's'} in ${pending.name} ${pending.p.unmapped!.length === 1 ? 'has' : 'have'} no match in this application. ` +
          'Map each to a member; the mapping is kept for later files. Nothing is kept from the file yet.'}</p>
        <ul aria-label="Codes to map">{pending.p.unmapped!.map((u) => {
          const k = `${u.dimension}|${u.code}`;
          const leaves = (cat.dims.find((x) => x.dim === u.dimension)?.members ?? []).filter((m) => m.leaf);
          return <li key={k}><label>{`${u.dimension} ${u.code} (row${u.rows.length === 1 ? '' : 's'} ${u.rows.join(', ')})`}{' '}
            <select aria-label={`Map ${u.dimension} ${u.code}`} value={maps[k] ?? ''} onChange={(e) => setMaps({ ...maps, [k]: e.target.value })}>
              <option value="">choose a member</option>{leaves.map((m) => <option key={m.code} value={m.code}>{label(m.code)}</option>)}
            </select></label></li>;
        })}</ul>
        <button disabled={pending.p.unmapped!.some((u) => !maps[`${u.dimension}|${u.code}`])} onClick={saveMaps}>Save mappings and preview again</button>
        <button onClick={() => setPending(null)}>Cancel</button>
      </section>}
      {pending && !(pending.p.unmapped?.length) && <section className="preview" aria-label="File preview">
        <p>{`${pending.name}: ${pending.p.claims} number${pending.p.claims === 1 ? '' : 's'} to post`}
          {pending.p.left_out.length > 0 && `, ${pending.p.left_out.length} row${pending.p.left_out.length === 1 ? '' : 's'} left out (` +
            pending.p.left_out.map((x) => `row ${x.row}${x.period ? ` ${x.period}` : ''}: ${x.reason}`).join('; ') + ')'}. Nothing is kept until you post.</p>
        <table aria-label="Lines to post"><thead><tr><th>Row</th><th>Scenario</th><th>Entity</th><th>Account</th><th>Period</th><th>Other</th><th>Amount</th></tr></thead>
          <tbody>{pending.p.lines.slice(0, 50).map((l) => <tr key={l.row}><td>{l.row}</td><td>{l.scenario}</td><td>{l.entity}</td><td>{l.account}</td>
            <td>{l.period}</td><td>{Object.entries(l.dims ?? {}).map(([d, m]) => `${d} ${m}`).join(', ')}</td>
            <td className="num">{`${format(l.amount, l.scale)} ${l.unit}`}</td></tr>)}</tbody></table>
        {pending.p.lines.length > 50 && <p>{`and ${pending.p.lines.length - 50} more lines`}</p>}
        <button onClick={postPlan}>{`Post ${pending.p.claims} number${pending.p.claims === 1 ? '' : 's'}`}</button>
        <button onClick={() => setPending(null)}>Cancel</button>
      </section>}
      {loads.length > 0 && <section aria-label="Recent loads" className="loads">
        <span className="zone-title">Recent loads</span>
        <ul>{loads.map((l) => <li key={l.load}>{`${l.file}: ${l.numbers} number${l.numbers === 1 ? '' : 's'}, ${new Date(l.at).toLocaleString()}${l.by ? ` by ${l.by}` : ''}`}{' '}
          {l.undone ? <span className="meta">undone</span> : <button onClick={() => undo(l)}>{`Undo ${l.file}`}</button>}</li>)}</ul>
      </section>}
      <footer className="actions">
        <button disabled={nChanges === 0} onClick={submit}>{`Submit ${nChanges} change${nChanges === 1 ? '' : 's'}`}</button>
        <label className="load">Load a plan file <input type="file" accept=".csv,text/csv" aria-label="Plan file"
          onChange={(e) => { const f = e.target.files?.[0]; e.target.value = ''; if (f) previewPlan(f); }} /></label>
        {status && <span role="status">{status}</span>}
        {page && <span className="meta">At commit {page.as_of_tx} · {page.total_rows} rows · read in {page.read_ms} ms</span>}
      </footer>
    </section>
  );
}
