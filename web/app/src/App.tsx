import { useEffect, useState } from 'react';
import * as api from './api.gen';
import { Edit, Row, format, lines, parse } from './grid';

const GRID = 'opex_form', SCENARIO = 'Plan';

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
  return <Grid person={me.person} onSignOut={() => api.signOut().then(() => api.me().then(setMe))} />;
}

function Grid({ person, onSignOut }: { person: string; onSignOut: () => void }) {
  const [rows, setRows] = useState<Row[] | null>(null);
  const [edits, setEdits] = useState<Record<string, Edit>>({});
  const [bad, setBad] = useState<Record<string, string>>({});
  const [status, setStatus] = useState<string>('');
  const [refused, setRefused] = useState<string>('');

  const read = () => api.readGrid(GRID).then((p) => setRows(p.rows as unknown as Row[])).catch((e) => setRefused(e.message));
  useEffect(() => { read(); }, []);
  if (!rows) return <p>{refused || 'Loading…'}</p>;
  const cols = [...new Set(rows.flatMap((r) => Object.keys(r.cell_states)))].sort();
  const pending = Object.values(edits);

  const submit = async () => {
    const list = pending, ls = lines(rows, list, SCENARIO);
    setStatus('Saving…'); setRefused('');
    try {
      const r = await api.submit(GRID, { request_id: crypto.randomUUID(), cells: ls, read_at: rows[0]?.as_of_tx });
      setEdits({}); setBad({}); setStatus(`Saved at commit ${r.commit}`);
      await read();
    } catch (e) {
      const x = e as api.GatewayError, n = x.problem?.line;
      setStatus(''); setRefused(x.message);
      if (n && list[n - 1]) setBad({ [`${list[n - 1].row}|${list[n - 1].col}`]: x.message });
      await read();                                    // keep the edits, show what is there now
    }
  };

  return (
    <main>
      <header>
        <span>Opex plan · {person}</span> <button onClick={onSignOut}>Sign out</button>
      </header>
      <table role="grid" aria-label="Opex plan">
        <thead><tr><th>Cost centre</th><th>Account</th>{cols.map((c) => <th key={c}>{c}</th>)}</tr></thead>
        <tbody>
          {rows.map((r, i) => (
            <tr key={i}>
              <td>{r.row_key.CostCentre}</td><td>{r.row_key.Account}</td>
              {cols.map((c) => {
                const st = r.cell_states[c], key = `${i}|${c}`, e = edits[key];
                const shown = e ? format(e.typed, r.row_key.Unit) : format(r.cells[c], r.row_key.Unit);
                if (!st?.editable)
                  return <td key={c} title={st?.why || st?.via || ''} data-cell={key} aria-readonly="true">{shown}</td>;
                return (
                  <td key={c} data-cell={key} aria-invalid={bad[key] ? 'true' : undefined} title={bad[key] || ''}>
                    <input aria-label={`${r.row_key.CostCentre} ${r.row_key.Account} ${c}`} defaultValue={shown}
                      key={`${key}:${r.cells[c] ?? ''}:${e ? 'e' : ''}`}
                      onBlur={(ev) => {
                        const v = parse(ev.currentTarget.value, r.row_key.Unit);
                        if (v === null || v === (r.cells[c] ?? null)) {
                          const { [key]: _, ...rest } = edits; setEdits(rest); return;
                        }
                        setEdits({ ...edits, [key]: { row: i, col: c, typed: v } });
                      }} />
                  </td>
                );
              })}
            </tr>
          ))}
        </tbody>
      </table>
      <footer>
        <button disabled={!pending.length} onClick={submit}>Submit {pending.length} change{pending.length === 1 ? '' : 's'}</button>
        <span role="status">{status}</span>
        {refused && <p role="alert">{refused}</p>}
      </footer>
    </main>
  );
}
