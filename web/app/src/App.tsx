import { useEffect, useState } from 'react';
import { QueryClient, QueryClientProvider, useQuery, useQueryClient } from '@tanstack/react-query';
import * as api from './api.gen';
import { Grid } from './Grid';
import { Build } from './Build';
import { Structure } from './Structure';
import { Explore } from './Explore';
import { Library } from './Library';
import './grid.css';

const qc = new QueryClient({ defaultOptions: { queries: { retry: false, refetchOnWindowFocus: true } } });

export function App() {
  const [me, setMe] = useState<api.Person | null>(null);
  useEffect(() => { api.me().then(setMe); }, []);
  if (!me) return <p>Loading…</p>;
  if (!me.person)
    return (
      <main>
        <h1>Sign in (development)</h1>
        {me.people.length === 0 ? <p>Sign-in is not set up on this gateway.</p> :
          me.people.map((p) => <button key={p} onClick={() => api.devSignIn({ person: p }).then(setMe)}>{p}</button>)}
      </main>
    );
  return <QueryClientProvider client={qc}><Shell person={me.person} onSignOut={() => api.signOut().then(() => { qc.clear(); api.me().then(setMe); })} /></QueryClientProvider>;
}

// The grids this application has (definitions of kind grid): one screen opens any of them
function Shell({ person, onSignOut }: { person: string; onSignOut: () => void }) {
  const qc = useQueryClient();
  // decision 238: the application the person is in, and the ones they may switch to (administrators: all of them)
  const apps = useQuery({ queryKey: ['my-apps'], queryFn: () => api.myApplications() as Promise<unknown> as Promise<{ current: string; applications: { code: string; name: string }[] }> });
  const [switchErr, setSwitchErr] = useState<string | null>(null);
  const m = useQuery({ queryKey: ['model'], queryFn: () => api.model() as Promise<{ grids: { code: string; title: string; form: boolean }[] }> });
  const grids = m.data?.grids ?? [];
  const [grid, setGrid] = useState<string | null>(null);
  const open = grid ?? (new URLSearchParams(location.search).get('grid') || grids.find((g) => g.form)?.code || grids[0]?.code || null);
  // decision 205: Build mode holds the Build workspace; Plan mode the grids
  const q = new URLSearchParams(location.search).get('mode');
  // phase G1: Explore opens the application itself; it is where an organisation with no grids starts
  const [chosen, setMode] = useState<'explore' | 'plan' | 'build' | 'structure' | 'library' | null>(q === 'build' || q === 'structure' || q === 'explore' || q === 'plan' || q === 'library' ? q : null);
  const [pick, setPick] = useState<string | null>(null);   // a dimension opened from the Library
  const mode = chosen ?? (m.isSuccess && grids.length === 0 ? 'explore' : 'plan');
  return (
    <main>
      <header className="top">
        <span>SolidiFi · {person}</span>
        {apps.data && (apps.data.applications.length > 1
          ? <label>Application <select aria-label="Application" value={apps.data.current} onChange={(e) => {
              setSwitchErr(null);
              api.switchApplication(e.target.value).then(() => { setGrid(null); qc.resetQueries(); }).catch((x) => setSwitchErr((x as Error).message));
            }}>{apps.data.applications.map((a) => <option key={a.code} value={a.code}>{a.name}</option>)}</select></label>
          : <span aria-label="Application">{apps.data.applications[0]?.name}</span>)}
        <button aria-pressed={mode === 'explore'} onClick={() => setMode('explore')}>Explore</button>
        <button aria-pressed={mode === 'plan'} onClick={() => setMode('plan')}>Plan</button>
        <button aria-pressed={mode === 'build'} onClick={() => setMode('build')}>Build</button>
        <button aria-pressed={mode === 'structure'} onClick={() => setMode('structure')}>Structure</button>
        <button aria-pressed={mode === 'library'} onClick={() => setMode('library')}>Library</button>
        {mode === 'plan' && <label>Grid <select aria-label="Grid" value={open ?? ''} onChange={(e) => setGrid(e.target.value)}>
          {grids.map((g) => <option key={g.code} value={g.code}>{g.title}{g.form ? ' (form)' : ''}</option>)}</select></label>}
        <button onClick={onSignOut}>Sign out</button>
      </header>
      {switchErr && <p role="alert">{switchErr}</p>}
      {m.error && <p role="alert">{(m.error as Error).message}</p>}
      {mode === 'explore' && apps.data && <Explore key={apps.data.current} appCode={apps.data.current} />}
      {mode === 'plan' && open && <Grid key={`${apps.data?.current ?? ''}/${open}`} grid={open} />}
      {mode === 'build' && <Build />}
      {mode === 'structure' && <Structure key={`${apps.data?.current ?? ''}/${pick ?? ''}`} initial={pick} />}
      {mode === 'library' && <Library onOpen={(d) => { setPick(d); setMode('structure'); }} />}
    </main>
  );
}
