import { useState } from 'react';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import * as api from './api.gen';

// Shared dimensions (decision 237): the organisation's library on one page. Every dimension the person is cleared
// for, whose it is (the library or one application's own), how many members it has, and every application that uses
// it with the claim column it fills there. A dimension the signed-in application uses opens in Structure.
type Binding = { application: string; slot: number | null };
type LibDim = { code: string; role: string; owner: string; members: number; bound_in: Binding[] };
type Library = { application: string; applications: { code: string; name: string }[]; dimensions: LibDim[] };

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
        {lib && <table aria-label="Organisation dimensions">
          <thead><tr><th>Dimension</th><th>Role</th><th>Owner</th><th>Members</th><th>Used by</th><th></th></tr></thead>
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
              </tr>);
          })}</tbody>
        </table>}
      </section>
    </div>
  );
}

// Decision 238: the dimension picker. An administrator names a new application and ticks the library dimensions it
// uses; entity, account, flow and origin are always part of it. Each ticked custom dimension takes the next claim
// column (d1, d2, ...) in the order ticked. The new application takes this one's calendar and reporting currency.
const ALWAYS = ['entity', 'account', 'flow', 'origin'];

function NewApplication({ lib }: { lib: Library }) {
  const qc = useQueryClient();
  const [open, setOpen] = useState(false);
  const [code, setCode] = useState('');
  const [name, setName] = useState('');
  const [picked, setPicked] = useState<string[]>([]);
  const [created, setCreated] = useState<string | null>(null);
  const create = useMutation({
    mutationFn: () => api.createApplication({ code, name, dimensions: picked }) as Promise<unknown> as Promise<Library>,
    onSuccess: (l) => { qc.setQueryData(['library'], l); setCreated(name); setOpen(false); setCode(''); setName(''); setPicked([]); },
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
      <p className="meta">Uses the calendar and reporting currency of {lib.applications.find((a) => a.code === lib.application)?.name ?? lib.application}.</p>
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
