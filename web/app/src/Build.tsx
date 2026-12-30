import { useState } from 'react';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import * as api from './api.gen';

// Decision 205 (catalogue step C5): the Build workspace. Search the catalogue, see its health, edit a model's measures
// by pasting rows (decision 196: the change goes in as change items), and work the change tray: preview, submit,
// approve the fingerprint you read, apply. Every write is a change item in a change set (decision 198).
type Doc = { model: string; kind: string; dimensions: unknown[]; measures: Measure[] };
type Measure = { dim?: string; code: string; role?: string; type?: string; unit?: string; rollup?: string; meaning?: Record<string, unknown> };
type Preview = { change_set: string; title: string; status: string; fingerprint: string; created_by: string;
  items: { item: number; kind: string; op: string; key: Record<string, string>; after: unknown; outcome: string | null }[];
  links?: { op: string; type: string; member: string; parent: string | null; from: string | null }[];
  follow_ons?: { attribute: string; member: string; before: unknown; after: unknown; from_member: string | null }[];
  findings?: { item_no: number; check_code: string; member: string; message: string; severity: string; acknowledged_by: string | null }[] };

const msg = (e: unknown) => (e instanceof Error ? e.message : String(e));

export function Build() {
  const [open, setOpen] = useState<string | null>(null);
  return (
    <div className="build">
      <section aria-label="Explorer" className="panel"><Explorer /></section>
      <section aria-label="Editor" className="panel"><MeasureEditor onStaged={setOpen} /></section>
      <section aria-label="Change tray" className="panel tray"><Tray open={open} setOpen={setOpen} /></section>
    </div>
  );
}

function Explorer() {
  const [q, setQ] = useState('');
  const found = useQuery({ queryKey: ['search', q], queryFn: () => api.catalogueSearch({ q }), enabled: q.trim().length > 0 });
  const health = useQuery({ queryKey: ['health'], queryFn: () => api.catalogueHealth() });
  const errors = (health.data?.rows ?? []).filter((r) => r.severity === 'error').length;
  return (
    <>
      <h2>Catalogue</h2>
      <label>Search <input aria-label="Search the catalogue" value={q} onChange={(e) => setQ(e.target.value)} placeholder="code, synonym or meaning" /></label>
      <ul aria-label="Results">{(found.data?.rows ?? []).map((r, i) =>
        <li key={i}><b>{String(r.code ?? r.dimension)}</b> <span className="meta">{String(r.kind)} · {String(r.match)}</span> {r.description ? <span>{String(r.description)}</span> : null}</li>)}</ul>
      <h3>Health</h3>
      <p role="note">{health.isLoading ? 'Reading…' : `${errors} error(s), ${(health.data?.rows.length ?? 0) - errors} warning(s)`}</p>
    </>
  );
}

// Paste rows of "code<tab>type<tab>rollup" to add measures to a model, or to change ones it has
function MeasureEditor({ onStaged }: { onStaged: (cs: string) => void }) {
  const qc = useQueryClient();
  const [model, setModel] = useState('Opex');
  const [text, setText] = useState('');
  const [note, setNote] = useState('');
  const doc = useQuery({ queryKey: ['doc', model], queryFn: () => api.modelDocument(model) as Promise<{ document: Doc; hash: string }> });
  const stage = useMutation({
    mutationFn: async () => {
      const d = doc.data!; const next: Doc = JSON.parse(JSON.stringify(d.document));
      const rows = text.split(/\r?\n/).map((l) => l.split('\t').map((c) => c.trim())).filter((c) => c[0]);
      for (const [code, type, rollup] of rows) {
        const m = next.measures.find((x) => x.code === code);
        if (m) { if (type) m.type = type; if (rollup) m.rollup = rollup; }
        else next.measures.push({ dim: 'Account', code, role: 'input', type: type || 'money', rollup: rollup || 'sum' });
      }
      const { change_set } = await api.csOpen({ kind: 'model', title: `${model}: ${rows.length} measure(s)` });
      const { item } = await api.modelStage(change_set, { document: next as unknown as Record<string, unknown>, read_hash: d.hash });
      return { change_set, item };
    },
    onSuccess: ({ change_set, item }) => { setNote(`Staged ${item} change item(s)`); setText(''); onStaged(change_set); qc.invalidateQueries({ queryKey: ['tray'] }); },
    onError: (e) => setNote(msg(e)),
  });
  return (
    <>
      <h2>Measures</h2>
      <label>Model <input aria-label="Model" value={model} onChange={(e) => setModel(e.target.value)} /></label>
      <table aria-label="Measures of the model"><tbody>{(doc.data?.document.measures ?? []).map((m) =>
        <tr key={m.code}><td>{m.code}</td><td>{m.role}</td><td>{m.type}</td><td>{m.rollup}</td></tr>)}</tbody></table>
      <label>Paste measures (code, type, rollup)
        <textarea aria-label="Paste measures" rows={4} value={text} onChange={(e) => setText(e.target.value)} /></label>
      <button disabled={!doc.data || !text.trim() || stage.isPending} onClick={() => stage.mutate()}>Stage changes</button>
      <p role="status">{note}</p>
    </>
  );
}

// The change tray; the Structure workspace shows it as the request inbox, its structure requests only (DH5)
export function Tray({ open, setOpen, kind, title = 'Change tray' }: { open: string | null; setOpen: (cs: string | null) => void; kind?: string; title?: string }) {
  const qc = useQueryClient();
  const list = useQuery({ queryKey: ['tray'], queryFn: () => api.csList() });
  const pv = useQuery({ queryKey: ['cs', open], queryFn: () => api.csPreview(open!) as Promise<Preview>, enabled: !!open });
  const [note, setNote] = useState('');
  const act = useMutation({
    mutationFn: async (what: 'submit' | 'approve' | 'apply' | { ack: number; check: string }) => {
      if (typeof what === 'object') { await api.csAcknowledge(open!, what.ack, what.check); return 'Acknowledged'; }
      if (what === 'submit') await api.csSubmit(open!);
      if (what === 'approve') await api.csApprove(open!, { fingerprint: pv.data!.fingerprint });
      if (what === 'apply') { const { commit } = await api.csApply(open!); return `Applied at commit ${commit}`; }
      return what === 'submit' ? 'Submitted' : 'Approved';
    },
    onSuccess: (m) => { setNote(m); qc.invalidateQueries(); },
    onError: (e) => setNote(msg(e)),
  });
  const p = pv.data;
  return (
    <>
      <h2>{title}</h2>
      <ul aria-label="Open change sets">{(list.data?.rows ?? []).filter((r) => !kind || r.kind === kind).map((r) =>
        <li key={String(r.change_set)}><button onClick={() => { setOpen(String(r.change_set)); setNote(''); }}>
          {String(r.title)}</button> <span className="meta">{String(r.status)} · {String(r.items)} item(s) · {String(r.author)}</span></li>)}</ul>
      {p && (
        <div aria-label="Preview">
          <h3>{p.title} <span className="meta">({p.status})</span></h3>
          <ol aria-label="Change items">{p.items.map((i) =>
            <li key={i.item}>{i.kind} {i.op} {i.key.code ?? i.key.dim ?? ''}{i.outcome ? ` · ${i.outcome}` : ''}</li>)}</ol>
          {(p.links ?? []).length > 0 && <ol aria-label="Staged links">{p.links!.map((l, i) =>
            <li key={i}>{l.op === 'end' ? `${l.member} leaves ${l.parent}` : `${l.member} under ${l.parent}`} <span className="meta">{l.type} from {l.from ?? 'the start'}</span></li>)}</ol>}
          {(p.findings ?? []).length > 0 && <ul aria-label="Findings">{p.findings!.map((f) =>
            <li key={`${f.item_no}-${f.check_code}`} className={f.severity}>{f.severity === 'error' ? 'Error' : 'Warning'}: {f.message}
              {f.acknowledged_by ? <span className="meta"> acknowledged by {f.acknowledged_by}</span>
                : f.severity === 'warn' && <button onClick={() => act.mutate({ ack: f.item_no, check: f.check_code })}>Acknowledge</button>}</li>)}</ul>}
          {(p.follow_ons ?? []).length > 0 && <ol aria-label="Follow-on values">{p.follow_ons!.map((f, i) =>
            <li key={i}>{f.member} {f.attribute}: {JSON.stringify(f.before)} to {JSON.stringify(f.after)} <span className="meta">inherited{f.from_member ? ` from ${f.from_member}` : ''}</span></li>)}</ol>}
          <p className="meta">Fingerprint {p.fingerprint.slice(0, 12)}…</p>
          <div className="actions">
            {p.status === 'draft' && <button onClick={() => act.mutate('submit')}>Submit</button>}
            {p.status === 'submitted' && <button onClick={() => act.mutate('approve')}>Approve this preview</button>}
            {p.status === 'approved' && <button onClick={() => act.mutate('apply')}>Apply</button>}
          </div>
        </div>
      )}
      <p role="status">{note}</p>
    </>
  );
}
