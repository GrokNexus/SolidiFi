import { useState } from 'react';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import * as api from './api.gen';
import { Tray } from './Build';

// Dimensions step DH5 (section 19.17): the Structure workspace. The dimension list with each tree's coverage
// (decisions 179, 182); a tree read as of a date, with a slider over the period ends and a compare of two dates
// (175); a member's page with its labels, dated attributes and placements (184); a tree file pasted in becomes one
// change request (185); and the request inbox, where requests are previewed, submitted, approved and applied (181).
type Tree = { code: string; derived: boolean; coverage: string; members: number; outside: number };
type Dim = { code: string; role: string; members: number; label_sets: string[]; trees: Tree[] };
type Node = { member: string; parent: string | null; depth: number; label: string | null };
type Page = { dimension: string; code: string; date: string; state: string; labels: Record<string, string>;
  attributes: { attribute: string; value: unknown; from: string | null; to: string | null; in_force: boolean }[];
  trees: { tree: string; derived: boolean; parent: string | null; children: number; placements: { parent: string; from: string | null; to: string | null }[] }[];
  requests: { change_set: string; title: string; status: string }[] };

const msg = (e: unknown) => (e instanceof Error ? e.message : String(e));
const today = () => new Date().toISOString().slice(0, 10);

export function Structure({ initial = null }: { initial?: string | null } = {}) {
  const dims = useQuery({ queryKey: ['structure-dims'], queryFn: () => api.structureDimensions() as Promise<unknown> as Promise<Dim[]> });
  const periods = useQuery({ queryKey: ['model'], queryFn: () => api.model() as Promise<{ periods: { label: string; grain: string; ends: string }[] }> });
  const [dim, setDim] = useState<string | null>(initial);
  const [tree, setTree] = useState<string | null>(null);
  const [member, setMember] = useState<string | null>(null);
  const [date, setDate] = useState(today());
  const [open, setOpen] = useState<string | null>(null);
  const d = (dims.data ?? []).find((x) => x.code === dim);
  const ends = [...new Set((periods.data?.periods ?? []).filter((p) => p.grain === 'month').map((p) => p.ends))].sort();
  return (
    <div className="build">
      <section aria-label="Dimensions" className="panel">
        <h2>Dimensions</h2>
        {dims.error && <p role="alert">{msg(dims.error)}</p>}
        <ul aria-label="Dimension list">{(dims.data ?? []).map((x) =>
          <li key={x.code}><button aria-pressed={x.code === dim} onClick={() => { setDim(x.code); setTree(x.trees[0]?.code ?? null); setMember(null); }}>{x.code}</button>{' '}
            <span className="meta">{x.role} · {x.members} member(s){x.label_sets.length ? ` · labels ${x.label_sets.join(', ')}` : ''}</span></li>)}</ul>
        {d && <Select dim={d.code} tree={tree} date={date} onPick={setMember} onStaged={setOpen} />}
        {d && <table aria-label="Trees of the dimension"><tbody>{d.trees.map((t) =>
          <tr key={t.code}><td><button aria-pressed={t.code === tree} onClick={() => setTree(t.code)}>{t.code}</button></td>
            <td className="meta">{t.derived ? 'derived · ' : ''}{t.coverage} · {t.members} in · {t.outside} outside</td></tr>)}</tbody></table>}
      </section>
      <section aria-label="Tree" className="panel">
        {tree ? <TreeView tree={tree} labels={d?.label_sets[0] ?? null} date={date} setDate={setDate} ends={ends} onPick={setMember} /> : <p className="meta">Pick a dimension and a tree.</p>}
        {tree && <Import tree={tree} date={date} onStaged={setOpen} />}
      </section>
      <section aria-label="Member" className="panel">
        {dim && member ? <MemberPage dim={dim} code={member} date={date} onOpen={setOpen} /> : <p className="meta">Pick a member in the tree.</p>}
        <Tray open={open} setOpen={setOpen} kind="structure" title="Requests" />
      </section>
    </div>
  );
}

// A tree as of a date: the slider steps through the period ends, the field takes any date; compare reads a second date
function TreeView({ tree, labels, date, setDate, ends, onPick }: { tree: string; labels: string | null; date: string; setDate: (d: string) => void; ends: string[]; onPick: (m: string) => void }) {
  const rows = useQuery({ queryKey: ['tree', tree, date, labels], queryFn: () => api.treeExport(tree, { date, labels }) as Promise<{ rows: Node[] }> });
  const [other, setOther] = useState('');
  const diff = useQuery({ queryKey: ['compare', tree, other, date], queryFn: () => api.treeCompare(tree, { from: other, to: date }), enabled: /^\d{4}-\d{2}-\d{2}$/.test(other) });
  const at = ends.findIndex((e) => e >= date);
  return (
    <>
      <h2>{tree}</h2>
      <div className="toolbar">
        <label>As of <input aria-label="As of" type="date" value={date} onChange={(e) => e.target.value && setDate(e.target.value)} /></label>
        {ends.length > 0 && <input aria-label="As of period end" type="range" min={0} max={ends.length - 1} value={at < 0 ? ends.length - 1 : at}
          onChange={(e) => setDate(ends[Number(e.target.value)])} />}
        <label>Compare with <input aria-label="Compare with" type="date" value={other} onChange={(e) => setOther(e.target.value)} /></label>
      </div>
      {rows.error && <p role="alert">{msg(rows.error)}</p>}
      {diff.data && (
        <table aria-label="Changes between the dates"><tbody>
          {diff.data.rows.length === 0 && <tr><td>No changes between {other} and {date}</td></tr>}
          {diff.data.rows.map((r) => <tr key={String(r.member)}><td>{String(r.member)}</td><td>{String(r.change)}</td>
            <td className="meta">{String(r.before ?? 'top')} to {String(r.after ?? 'top')}</td></tr>)}</tbody></table>
      )}
      <ul aria-label="Tree members" className="tree">{(rows.data?.rows ?? []).map((n, i) =>
        <li key={i} style={{ paddingLeft: n.depth * 14 }}><button className="link" onClick={() => onPick(n.member)}>{n.member}</button>
          {n.label ? <span className="meta"> {n.label}</span> : null}</li>)}</ul>
    </>
  );
}

function MemberPage({ dim, code, date, onOpen }: { dim: string; code: string; date: string; onOpen: (cs: string) => void }) {
  const p = useQuery({ queryKey: ['member', dim, code, date], queryFn: () => api.memberPage(dim, code, { date }) as Promise<unknown> as Promise<Page> });
  if (p.error) return <p role="alert">{msg(p.error)}</p>;
  const m = p.data;
  if (!m) return <p>Reading…</p>;
  return (
    <div aria-label="Member page">
      <h2>{m.code} <span className="meta">{m.state} on {m.date}</span></h2>
      {Object.keys(m.labels).length > 0 && <p aria-label="Labels">{Object.entries(m.labels).map(([k, v]) => `${k}: ${v}`).join(' · ')}</p>}
      <table aria-label="Placements"><tbody>{m.trees.map((t) =>
        <tr key={t.tree}><td>{t.tree}</td><td>{t.parent ?? (t.children ? 'top' : 'not in the tree')}</td>
          <td className="meta">{t.children} child(ren){t.placements.length > 1 ? ' · ' + t.placements.map((x) => `${x.parent} from ${x.from ?? 'the start'}`).join(', ') : ''}</td></tr>)}</tbody></table>
      {m.attributes.length > 0 && <table aria-label="Attributes"><tbody>{m.attributes.map((a, i) =>
        <tr key={i} className={a.in_force ? '' : 'meta'}><td>{a.attribute}</td><td>{JSON.stringify(a.value)}</td><td className="meta">{a.from ?? 'start'} to {a.to ?? 'open'}</td></tr>)}</tbody></table>}
      {m.requests.length > 0 && <ul aria-label="Open requests">{m.requests.map((r) =>
        <li key={r.change_set}><button onClick={() => onOpen(r.change_set)}>{r.title}</button> <span className="meta">{r.status}</span></li>)}</ul>}
    </div>
  );
}

// Paste a tree file (CSV, member and parent columns, codes or labels) to stage its differences as one request
function Import({ tree, date, onStaged }: { tree: string; date: string; onStaged: (cs: string) => void }) {
  const qc = useQueryClient();
  const [text, setText] = useState('');
  const [note, setNote] = useState('');
  const go = useMutation({
    mutationFn: () => api.treeImport(tree, { csv: text, date, title: `${tree}: file of ${date}` }) as Promise<{ change_set: string; changes: number }>,
    onSuccess: (r) => { setNote(`${r.changes} change(s) staged`); setText(''); if (r.changes) onStaged(r.change_set); qc.invalidateQueries({ queryKey: ['tray'] }); },
    onError: (e) => setNote(msg(e)),
  });
  return (
    <details className="layout">
      <summary>Import a file</summary>
      <label>Tree file (member,parent)<textarea aria-label="Tree file" rows={4} value={text} onChange={(e) => setText(e.target.value)} /></label>
      <button disabled={!text.trim() || go.isPending} onClick={() => go.mutate()}>Stage the differences</button>
      <p role="status">{note}</p>
    </details>
  );
}

// Decision 225: pick members with a selector (member fields, properties and the set functions) on the tree's date
function Select({ dim, tree, date, onPick, onStaged }: { dim: string; tree: string | null; date: string; onPick: (m: string) => void; onStaged: (cs: string) => void }) {
  const qc = useQueryClient();
  const [text, setText] = useState('');
  const [expr, setExpr] = useState('');
  const [parent, setParent] = useState('');
  const [note, setNote] = useState('');
  const r = useQuery({ queryKey: ['select', dim, expr, date, tree], queryFn: () => api.memberSelect({ dimension: dim, expr, date, hierarchy: tree }), enabled: !!expr });
  // decision 215 and 216: one operation moves every selected member under a parent, as one request from the tree's date
  const move = useMutation({
    mutationFn: async () => {
      const { change_set } = await api.csOpen({ kind: 'structure', title: `Move ${expr} under ${parent}`, effective: date });
      const res = await api.csStageOp(change_set, { dimension: dim, selector: expr, action: { move_under: { parent, tree } } }) as { matched: number };
      return { change_set, matched: res.matched };
    },
    onSuccess: ({ change_set, matched }) => { setNote(`${matched} member(s) staged to move`); onStaged(change_set); qc.invalidateQueries({ queryKey: ['tray'] }); },
    onError: (e) => setNote(msg(e)),
  });
  return (
    <form onSubmit={(e) => { e.preventDefault(); setExpr(text.trim()); }}>
      <label>Select <input aria-label="Selector" value={text} onChange={(e) => setText(e.target.value)} placeholder='leaf and region = "EMEA"' /></label>
      <button type="submit" disabled={!text.trim()}>Find</button>
      {r.error && <p role="alert">{msg(r.error)}</p>}
      {r.data && <ul aria-label="Selected members">{r.data.rows.length === 0 && <li className="meta">No member matches</li>}
        {r.data.rows.map((m) => <li key={String(m.member)}><button type="button" className="link" onClick={() => onPick(String(m.member))}>{String(m.member)}</button></li>)}</ul>}
      {r.data && r.data.rows.length > 0 && tree && <div className="toolbar">
        <label>Move under <input aria-label="Move under" value={parent} onChange={(e) => setParent(e.target.value)} /></label>
        <button type="button" disabled={!parent.trim() || move.isPending} onClick={() => move.mutate()}>Stage the move</button></div>}
      <p role="status">{note}</p>
    </form>
  );
}
