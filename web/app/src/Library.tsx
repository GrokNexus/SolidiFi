import { useState } from 'react';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import * as api from './api.gen';

// Shared dimensions (decisions 237, 238): the organisation's library on one page. Every dimension the person is cleared
// for, whose it is (the library or one application's own), how many members it has, and every application that uses
// it with the claim column it fills there. A dimension the signed-in application uses opens in Structure. An
// administrator adds a dimension to the library, links one to an application, and creates an application from here.
type Binding = { application: string; slot: number | null };
type LibDim = { code: string; role: string; owner: string; members: number; bound_in: Binding[] };
type App = { code: string; name: string; calendar: string; currency: string; models: { code: string; kind: string }[] };
type Library = { application: string; applications: App[]; dimensions: LibDim[];
  calendars: { code: string; pattern: string; fy_start_month: number }[]; currencies: string[] };

const msg = (e: unknown) => (e instanceof Error ? e.message : String(e));

export function Library({ onOpen }: { onOpen: (dim: string) => void }) {
  const q = useQuery({ queryKey: ['library'], queryFn: () => api.library() as Promise<unknown> as Promise<Library> });
  const lib = q.data;
  const name = (code: string) => lib?.applications.find((a) => a.code === code)?.name ?? code;
  return (
    <div className="build">
      <section aria-label="Library" className="panel">
        <h2>Library</h2>
        {q.error && <p role="alert">{msg(q.error)}</p>}
        {lib && <p className="meta">{lib.dimensions.length} dimension(s) in the organisation · {lib.applications.length} application(s) · you are in {name(lib.application)}</p>}
        {lib && <NewApplication lib={lib} />}
        {lib && <NewDimension />}
        {lib && <table aria-label="Organisation dimensions">
          <thead><tr><th>Dimension</th><th>Role</th><th>Owner</th><th>Members</th><th>Used by</th><th></th><th></th></tr></thead>
          <tbody>{lib.dimensions.map((d) => {
            const here = d.bound_in.some((b) => b.application === lib.application);
            return (
              <tr key={d.code}>
                <td>{d.code}</td>
                <td>{d.role}</td>
                <td>{d.owner === 'library' ? 'Library' : name(d.owner)}</td>
                <td>{d.members}</td>
                <td>{d.bound_in.length === 0 ? <span className="meta">no application yet</span>
                  : d.bound_in.map((b) => `${name(b.application)}${b.slot ? ` (column d${b.slot})` : ''}`).join(' · ')}</td>
                <td>{here && <button onClick={() => onOpen(d.code)}>Open in Structure</button>}</td>
                <td>{d.owner === 'library' && <Link lib={lib} dim={d} />}</td>
              </tr>);
          })}</tbody>
        </table>}
        {lib && <table aria-label="Applications">
          <thead><tr><th>Application</th><th>Code</th><th>Calendar</th><th>Currency</th><th>Models</th></tr></thead>
          <tbody>{lib.applications.map((a) => (
            <tr key={a.code}><td>{a.name}</td><td>{a.code}</td><td>{a.calendar}</td><td>{a.currency}</td>
              <td>{a.models.length === 0 ? <span className="meta">none</span> : a.models.map((m) => `${m.code} (${m.kind})`).join(', ')}</td></tr>))}</tbody>
        </table>}
      </section>
      <FileMappingList />
    </div>
  );
}

// Decision 79 (Pentatope's "Add mapping list first"): the codes other systems' files use, mapped to members, as they stand.
// An administrator changes a mapping's member or removes it; a file loaded later reads the list as it is then.
type FileMap = { dimension: string; code: string; member: string; since: number; at: string; by: string | null };
type FileMaps = { mappings: FileMap[]; members: Record<string, string[]>; may_change: boolean };
function FileMappingList() {
  const qc = useQueryClient();
  const q = useQuery({ queryKey: ['file-mappings'], queryFn: () => api.fileMappings() as Promise<unknown> as Promise<FileMaps> });
  const [edit, setEdit] = useState<Record<string, string>>({});
  const [err, setErr] = useState<string | null>(null);
  const done = (r: unknown) => { setErr(null); setEdit({}); qc.setQueryData(['file-mappings'], r); qc.invalidateQueries({ queryKey: ['file-mappings'] }); };
  const change = useMutation({
    mutationFn: (m: FileMap) => api.changeFileMappings({ mappings: [{ dimension: m.dimension, code: m.code, member: edit[`${m.dimension}|${m.code}`] }] }),
    onSuccess: () => { setErr(null); setEdit({}); qc.invalidateQueries({ queryKey: ['file-mappings'] }); }, onError: (e) => setErr(msg(e)) });
  const end = useMutation({
    mutationFn: (m: FileMap) => api.endFileMapping({ dimension: m.dimension, code: m.code }),
    onSuccess: done, onError: (e) => setErr(msg(e)) });
  const d = q.data;
  return (
    <section aria-label="File mappings" className="panel">
      <h2>File mappings</h2>
      {(q.error || err) && <p role="alert">{err ?? msg(q.error)}</p>}
      {d && d.mappings.length === 0 && <p className="meta">No codes from other systems are mapped yet. A file's preview asks for them when it needs them.</p>}
      {d && d.mappings.length > 0 && <table aria-label="Mapped codes">
        <thead><tr><th>Dimension</th><th>File code</th><th>Member</th><th>Saved</th><th></th></tr></thead>
        <tbody>{d.mappings.map((m) => {
          const k = `${m.dimension}|${m.code}`;
          const v = edit[k] ?? m.member;
          return (
            <tr key={k}>
              <td>{m.dimension}</td>
              <td>{m.code}</td>
              <td>{d.may_change
                ? <select aria-label={`Member for ${m.dimension} ${m.code}`} value={v} onChange={(e) => setEdit({ ...edit, [k]: e.target.value })}>
                    {(d.members[m.dimension] ?? [m.member]).map((c) => <option key={c} value={c}>{c}</option>)}</select>
                : m.member}</td>
              <td className="meta">{`${new Date(m.at).toLocaleString()}${m.by ? ` by ${m.by}` : ''}`}</td>
              <td>{d.may_change && <>
                <button disabled={v === m.member || change.isPending} onClick={() => change.mutate(m)}>{`Save ${m.code}`}</button>{' '}
                <button disabled={end.isPending} onClick={() => end.mutate(m)}>{`Remove ${m.code}`}</button></>}</td>
            </tr>);
        })}</tbody>
      </table>}
    </section>
  );
}

// Decision 238: link a library dimension to an application that doesn't use it yet (administrators; a custom one takes
// that application's next free claim column)
function Link({ lib, dim }: { lib: Library; dim: LibDim }) {
  const qc = useQueryClient();
  const free = lib.applications.filter((a) => !dim.bound_in.some((b) => b.application === a.code));
  const [app, setApp] = useState('');
  const link = useMutation({
    mutationFn: () => api.linkDimension({ application: app, dimension: dim.code }) as Promise<unknown> as Promise<Library>,
    onSuccess: (l) => { qc.setQueryData(['library'], l); setApp(''); },
  });
  if (free.length === 0) return null;
  return (
    <span>
      <select aria-label={`Link ${dim.code} to`} value={app} onChange={(e) => setApp(e.target.value)}>
        <option value="">Link to…</option>
        {free.map((a) => <option key={a.code} value={a.code}>{a.name}</option>)}
      </select>{' '}
      <button disabled={!app || link.isPending} onClick={() => link.mutate()}>Link</button>
      {link.error && <span role="alert"> {msg(link.error)}</span>}
    </span>);
}

// Decision 237: an administrator adds a dimension to the library; no application uses it until one is linked
function NewDimension() {
  const qc = useQueryClient();
  const [code, setCode] = useState('');
  const add = useMutation({
    mutationFn: () => api.createDimension({ code }) as Promise<unknown> as Promise<Library>,
    onSuccess: (l) => { qc.setQueryData(['library'], l); setCode(''); },
  });
  return (
    <form aria-label="New dimension" onSubmit={(e) => { e.preventDefault(); add.mutate(); }}>
      <label>New dimension <input aria-label="Dimension code" value={code} onChange={(e) => setCode(e.target.value)} /></label>{' '}
      <button type="submit" disabled={!code || add.isPending}>Add to library</button>
      {add.error && <span role="alert"> {msg(add.error)}</span>}
    </form>);
}

// Decision 238: the new-application form. An administrator names the application, picks its calendar and reporting
// currency, names its first model and ticks the library dimensions it uses; entity, account, flow and origin are always
// part of it, and a first scenario (Plan unless changed) so Explore opens it. Each ticked custom dimension takes the next claim column (d1, d2, ...) in the order ticked, and the first
// model carries every dimension the application uses.
const ALWAYS = ['entity', 'account', 'flow', 'origin'];

function NewApplication({ lib }: { lib: Library }) {
  const qc = useQueryClient();
  const here = lib.applications.find((a) => a.code === lib.application);
  const [open, setOpen] = useState(false);
  const [code, setCode] = useState('');
  const [name, setName] = useState('');
  const [calendar, setCalendar] = useState(here?.calendar ?? lib.calendars[0]?.code ?? '');
  const [currency, setCurrency] = useState(here?.currency ?? lib.currencies[0] ?? '');
  const [model, setModel] = useState('');
  const [kind, setKind] = useState('plan');
  const [scenario, setScenario] = useState('Plan');
  const [sclass, setSclass] = useState('plan');
  const [picked, setPicked] = useState<string[]>([]);
  const [created, setCreated] = useState<string | null>(null);
  const create = useMutation({
    mutationFn: () => api.createApplication({ code, name, dimensions: picked, calendar, currency, model, model_kind: kind, scenario, scenario_class: sclass }) as Promise<unknown> as Promise<Library>,
    onSuccess: (l) => { qc.setQueryData(['library'], l); setCreated(name); setOpen(false); setCode(''); setName(''); setModel(''); setPicked([]); },
  });
  const pickable = lib.dimensions.filter((d) => d.owner === 'library' && d.role !== 'derived');
  const toggle = (c: string) => setPicked((p) => (p.includes(c) ? p.filter((x) => x !== c) : [...p, c]));
  if (!open) return (<p>
    <button onClick={() => setOpen(true)}>New application</button>
    {created && <span role="status" className="meta"> Created {created}.</span>}</p>);
  return (
    <form aria-label="New application" className="panel" onSubmit={(e) => { e.preventDefault(); create.mutate(); }}>
      <h3>New application</h3>
      <label>Name <input aria-label="Application name" value={name} onChange={(e) => setName(e.target.value)} /></label>{' '}
      <label>Code <input aria-label="Application code" value={code} onChange={(e) => setCode(e.target.value)} /></label>
      <p>
        <label>Calendar <select aria-label="Calendar" value={calendar} onChange={(e) => setCalendar(e.target.value)}>
          {lib.calendars.map((c) => <option key={c.code} value={c.code}>{c.code} ({c.pattern}, year starts in month {c.fy_start_month})</option>)}</select></label>{' '}
        <label>Currency <select aria-label="Currency" value={currency} onChange={(e) => setCurrency(e.target.value)}>
          {lib.currencies.map((c) => <option key={c} value={c}>{c}</option>)}</select></label>
      </p>
      <p>
        <label>First model <input aria-label="First model" value={model} onChange={(e) => setModel(e.target.value)} /></label>{' '}
        <label>Kind <select aria-label="Model kind" value={kind} onChange={(e) => setKind(e.target.value)}>
          <option value="plan">plan</option><option value="close">close</option><option value="report">report</option></select></label>
      </p>
      <p>
        <label>First scenario <input aria-label="First scenario" value={scenario} onChange={(e) => setScenario(e.target.value)} /></label>{' '}
        <label>Class <select aria-label="Scenario class" value={sclass} onChange={(e) => setSclass(e.target.value)}>
          <option value="plan">plan</option><option value="forecast">forecast</option><option value="actual">actual</option></select></label>
      </p>
      <fieldset aria-label="Dimensions from the library">
        <legend>Dimensions from the library</legend>
        {pickable.map((d) => {
          const always = ALWAYS.includes(d.role);
          const slot = d.role === 'custom' && picked.includes(d.code) ? picked.filter((c) => pickable.find((x) => x.code === c)?.role === 'custom').indexOf(d.code) + 1 : 0;
          return (<label key={d.code} style={{ display: 'block' }}>
            <input type="checkbox" aria-label={d.code} checked={always || picked.includes(d.code)} disabled={always} onChange={() => toggle(d.code)} />
            {' '}{d.code} <span className="meta">{d.role} · {d.members} member(s){always ? ' · always included' : ''}{slot ? ` · column d${slot}` : ''}</span></label>);
        })}
      </fieldset>
      {create.error && <p role="alert">{msg(create.error)}</p>}
      <button type="submit" disabled={create.isPending}>Create</button>{' '}
      <button type="button" onClick={() => setOpen(false)}>Cancel</button>
    </form>);
}
