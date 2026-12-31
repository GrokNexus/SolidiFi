import { useQuery } from '@tanstack/react-query';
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
