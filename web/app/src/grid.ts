// The grid's own logic, kept apart from React so it can be read and tested (tests/grid_unit.ts). It computes no number
// of record (platform-v3.md section 19.0): the gateway returns every amount, total and state. This file only turns
// typed text into minor units and back for display, moves the cursor, plans a paste, and lists what to send. A save
// sends the value the person typed; the database works the change (decision 149); an empty cell is sent as null and
// the database empties it (decision 154). The one number worked here is a preview: what a total on the page will be
// once the edits are saved (decision 156), shown as unsaved and never sent; after the save the page is read again.

// ------------------------------------------------------------------ the page the gateway returns (ledger.grid_view)
// up: the visible ancestors of this member, each with the weight it adds into it (an account's sign; 1 elsewhere)
export type Node = { depth: number; leaf: boolean; children: boolean; expanded: boolean; up?: Record<string, number> };
export type Header = { key: Record<string, string | null>; nodes: Record<string, Node> };
export type CellState = { state: 'value' | 'missing'; editable?: boolean; why?: string; via?: string; hidden?: boolean };
export type Page = {
  grid: string; version: number; title?: string | null; model?: string | null; source: string; writable: boolean;
  as_of_tx?: number | null; hidden_as_of?: Record<string, unknown> | null; read_from?: string | null;
  structure?: { basis: 'as_was' | 'as_of' | 'as_is'; date: string | null; trees: number; with?: { change_set: string; title: string; status: string }[] } | null;   // decisions 175, 207
  compare?: { with: { title: string; status: string }[]; after: (string | null)[][]; change: (string | null)[][]; cells_changed: number } | null;   // decision 208
  context: { dim: string; member: string | null; set?: unknown }[];
  axes: { rows: string[]; columns: string[]; movable: string[] };
  page: number; page_size: number; total_rows: number; scenarios: string[];
  rows: Header[]; columns: Header[]; values: (string | null)[][]; states: CellState[][];
  units: Record<string, { scale: number; kind: string }>;
  empty_rows?: 'shown' | 'capped' | 'not_shown';                     // decision 155: a form's rows a person could fill
};

// ------------------------------------------------------------------ amounts: text of minor units, exact (BigInt)
export function format(minor: string | null | undefined, scale: number): string {
  if (minor === null || minor === undefined) return '';            // missing is blank, never 0
  const neg = minor.startsWith('-'), a = (neg ? minor.slice(1) : minor).padStart(scale + 1, '0');
  const whole = a.slice(0, a.length - scale).replace(/\B(?=(\d{3})+(?!\d))/g, ',');
  return (neg ? '-' : '') + whole + (scale ? '.' + a.slice(a.length - scale) : '');
}

// Typed text to minor units as text: "1,234.5" -> "123450" at scale 2. undefined when it is not a number; null when empty
export function parse(text: string, scale: number): string | null | undefined {
  const t = text.replace(/,/g, '').trim();
  if (t === '') return null;
  const m = /^(-)?(\d*)(?:\.(\d*))?$/.exec(t);
  if (!m || (!m[2] && !m[3])) return undefined;
  const frac = m[3] || '';
  if (frac.length > scale) return undefined;                       // more places than the unit has: refused, not rounded
  const v = BigInt((m[2] || '0') + frac.padEnd(scale, '0'));
  return (m[1] && v !== 0n ? '-' : '') + v.toString();
}

// The scale of the cell at (row, column): the row's unit, else the column's, else 2
export function scaleAt(p: Page, r: number, c: number): number {
  const u = p.rows[r]?.key.Unit ?? p.columns[c]?.key.Unit;
  return (u ? p.units[u]?.scale : undefined) ?? 2;
}

// ------------------------------------------------------------------ the edit buffer
export const cellId = (p: Page, r: number, c: number) => JSON.stringify([p.rows[r].key, p.columns[c].key]);
export type Edits = Record<string, string | null>;                  // cell id -> new value (minor units) or null (empty)

export function editable(p: Page, r: number, c: number) { return p.states[r]?.[c]?.editable === true; }

// What a save sends: one cell per edit, the row and column keys and the value typed (never a difference)
export function cellsToSend(p: Page, edits: Edits) {
  const out: { row: Record<string, string>; column: Record<string, string>; value: string | null }[] = [];
  for (const [id, value] of Object.entries(edits)) {
    const [row, column] = JSON.parse(id) as [Record<string, string | null>, Record<string, string | null>];
    const clean = (o: Record<string, string | null>) => Object.fromEntries(Object.entries(o).filter(([, v]) => v !== null)) as Record<string, string>;
    out.push({ row: clean(row), column: clean(column), value });
  }
  return out;
}

// The page's context, as members the save names (Entity, Scenario and the rest the grid reads at)
export const contextOf = (p: Page) => Object.fromEntries(p.context.filter((c) => c.member).map((c) => [c.dim, c.member as string]));

// ------------------------------------------------------------------ the cursor
export type Pos = { r: number; c: number };
export function move(pos: Pos, key: string, rows: number, cols: number, opts: { ctrl?: boolean; shift?: boolean } = {}): Pos {
  const clamp = (x: number, n: number) => Math.max(0, Math.min(n - 1, x));
  switch (key) {
    case 'ArrowUp': return { r: opts.ctrl ? 0 : clamp(pos.r - 1, rows), c: pos.c };
    case 'ArrowDown': case 'Enter': return { r: opts.ctrl ? rows - 1 : clamp(pos.r + (opts.shift && key === 'Enter' ? -1 : 1), rows), c: pos.c };
    case 'ArrowLeft': return { r: pos.r, c: opts.ctrl ? 0 : clamp(pos.c - 1, cols) };
    case 'ArrowRight': return { r: pos.r, c: opts.ctrl ? cols - 1 : clamp(pos.c + 1, cols) };
    case 'Tab': {
      if (opts.shift) return pos.c > 0 ? { r: pos.r, c: pos.c - 1 } : { r: clamp(pos.r - 1, rows), c: pos.r > 0 ? cols - 1 : 0 };
      return pos.c < cols - 1 ? { r: pos.r, c: pos.c + 1 } : { r: clamp(pos.r + 1, rows), c: pos.r < rows - 1 ? 0 : pos.c };
    }
    case 'Home': return { r: opts.ctrl ? 0 : pos.r, c: 0 };
    case 'End': return { r: opts.ctrl ? rows - 1 : pos.r, c: cols - 1 };
    case 'PageDown': return { r: clamp(pos.r + 20, rows), c: pos.c };
    case 'PageUp': return { r: clamp(pos.r - 20, rows), c: pos.c };
  }
  return pos;
}

// A range from the anchor to the cursor, as inclusive bounds
export const range = (a: Pos, b: Pos) => ({ r0: Math.min(a.r, b.r), r1: Math.max(a.r, b.r), c0: Math.min(a.c, b.c), c1: Math.max(a.c, b.c) });

// ------------------------------------------------------------------ copy and paste (tab-separated, as Excel sends)
export function copyText(p: Page, edits: Edits, a: Pos, b: Pos): string {
  const { r0, r1, c0, c1 } = range(a, b), lines: string[] = [];
  for (let r = r0; r <= r1; r++) {
    const cells: string[] = [];
    for (let c = c0; c <= c1; c++) {
      const id = cellId(p, r, c), v = id in edits ? edits[id] : p.values[r]?.[c];
      cells.push(format(v ?? null, scaleAt(p, r, c)).replace(/,/g, ''));
    }
    lines.push(cells.join('\t'));
  }
  return lines.join('\n');
}

// A paste lands from the cursor down and right. A single value pasted over a selected range fills it. Cells not open for
// input, beyond the page, or whose text is not a number are skipped and counted, never guessed
export function planPaste(p: Page, at: Pos, text: string, sel?: { r0: number; r1: number; c0: number; c1: number }) {
  const grid = text.replace(/\r/g, '').replace(/\n$/, '').split('\n').map((l) => l.split('\t'));
  const set: Edits = {}; let skipped = 0;
  const fill = grid.length === 1 && grid[0].length === 1 && sel && (sel.r1 > sel.r0 || sel.c1 > sel.c0);
  const rows = fill ? sel!.r1 - sel!.r0 + 1 : grid.length, r00 = fill ? sel!.r0 : at.r, c00 = fill ? sel!.c0 : at.c;
  for (let i = 0; i < rows; i++) {
    const cols = fill ? sel!.c1 - sel!.c0 + 1 : grid[i].length;
    for (let j = 0; j < cols; j++) {
      const r = r00 + i, c = c00 + j, t = fill ? grid[0][0] : grid[i][j];
      if (r >= p.rows.length || c >= p.columns.length || !editable(p, r, c)) { skipped++; continue; }
      const v = parse(t, scaleAt(p, r, c));
      if (v === undefined) { skipped++; continue; }
      set[cellId(p, r, c)] = v;
    }
  }
  return { set, skipped };
}

// Fill down: the top row of the range copied into the rows below it, cell by cell
export function fillDown(p: Page, edits: Edits, a: Pos, b: Pos): Edits {
  const { r0, r1, c0, c1 } = range(a, b), set: Edits = {};
  for (let c = c0; c <= c1; c++) {
    const top = cellId(p, r0, c), v = top in edits ? edits[top] : p.values[r0]?.[c] ?? null;
    for (let r = r0 + 1; r <= r1; r++) if (editable(p, r, c)) set[cellId(p, r, c)] = v;
  }
  return set;
}

// ------------------------------------------------------------------ decision 156: totals before the save
// For each total on the page that an edit adds into: the total's value plus every edit's change times its weight. An
// edit adds into a total when, in every dimension, the total names the same member or one of the edited member's
// ancestors, and both are in the same unit (units never add). A weight that is not whole, a variance column and a total
// whose accounts do not simply add are left to the save. Keys "row|column"; values text in minor units.
export function previewTotals(p: Page, edits: Edits): Record<string, string> {
  const out: Record<string, string> = {};
  const rowIx = new Map(p.rows.map((h, i) => [JSON.stringify(h.key), i])), colIx = new Map(p.columns.map((h, i) => [JSON.stringify(h.key), i]));
  const moves: { r: number; c: number; delta: bigint }[] = [];
  for (const [id, v] of Object.entries(edits)) {
    const [rk, ck] = JSON.parse(id) as [unknown, unknown];
    const r = rowIx.get(JSON.stringify(rk)), c = colIx.get(JSON.stringify(ck));
    if (r === undefined || c === undefined) continue;
    const delta = BigInt(v ?? '0') - BigInt(p.values[r]?.[c] ?? '0');   // an emptied cell takes its value out
    if (delta !== 0n) moves.push({ r, c, delta });
  }
  if (!moves.length) return out;
  const isTotal = (r: number, c: number) => Object.values({ ...p.rows[r].nodes, ...p.columns[c].nodes }).some((n) => !n.leaf) || p.states[r]?.[c]?.via === 'rollup';
  const weight = (m: { r: number; c: number }, r: number, c: number): bigint | null => {
    const T = { ...p.rows[r].key, ...p.columns[c].key }, L = { ...p.rows[m.r].key, ...p.columns[m.c].key };
    const N = { ...p.rows[m.r].nodes, ...p.columns[m.c].nodes };
    if ((T.Unit ?? null) !== (L.Unit ?? null)) return null;
    let w = 1n;
    for (const d of new Set([...Object.keys(T), ...Object.keys(L)])) {
      if (d === 'Unit' || T[d] === L[d]) continue;
      const up = N[d]?.up, t = T[d];
      if (!up || t == null || !(t in up) || !Number.isInteger(up[t])) return null;
      w *= BigInt(up[t]);
    }
    return w;
  };
  for (let r = 0; r < p.rows.length; r++) for (let c = 0; c < p.columns.length; c++) {
    if (!isTotal(r, c) || p.columns[c].key.Variance || p.states[r]?.[c]?.why === 'accounts_do_not_add') continue;
    let sum = 0n, hit = false;
    for (const m of moves) { if (m.r === r && m.c === c) continue; const w = weight(m, r, c); if (w === null) continue; hit = true; sum += m.delta * w; }
    if (hit) out[`${r}|${c}`] = (BigInt(p.values[r]?.[c] ?? '0') + sum).toString();
  }
  return out;
}

// ------------------------------------------------------------------ decisions 163 and 164: a save names its read; a conflict shows both numbers
// A save sends the commit its edits were read at: the page's commit when the first edit was made, not the commit of a page
// read again later, so a cell someone else changed meanwhile is always a conflict and never overwritten unseen. A refused
// save (409) lists each conflicting cell: what the person read, what is there now, who changed it and what they typed.
// Keep mine sends the edit again at now_at, the commit the dialog showed; Take now drops it from the buffer.
export type Conflict = {
  cell: number; row?: Record<string, string>; column?: Record<string, string>; yours?: string | null;
  read: string | null; now: string | null; changed_by: string | null; commit: number; hidden?: boolean;
};
export type ConflictDetail = { read_at: number; now_at: number; newest_tx: number; conflicts: Conflict[] };
export type Choice = 'mine' | 'now';
export type Clash = Conflict & { id: string };

// The conflicts of a refused save, each with the id of the edit it names (the n-th cell sent is the n-th id sent); null
// when the refusal is not a conflict the dialog can show
export function conflictsOf(sent: string[], detail: unknown): { now_at: number; items: Clash[] } | null {
  const d = detail as Partial<ConflictDetail> | null | undefined;
  if (!d || !Array.isArray(d.conflicts) || typeof d.now_at !== 'number') return null;
  const items: Clash[] = [];
  for (const c of d.conflicts) {
    const id = sent[c.cell - 1];
    if (id === undefined) return null;
    items.push({ ...c, id });
  }
  return items.length ? { now_at: d.now_at, items } : null;
}

// The buffer after the person chose for every conflicting cell: Keep mine keeps the edit, Take now drops it. undefined
// while a cell has no choice yet (nothing is sent until every cell has one)
export function resolve(edits: Edits, items: Clash[], choices: Record<string, Choice>): Edits | undefined {
  if (items.some((c) => !choices[c.id])) return undefined;
  const out: Edits = { ...edits };
  for (const c of items) if (choices[c.id] === 'now') delete out[c.id];
  return out;
}

// The words for one conflicting cell's place: its row and column members
export const placeOf = (c: Conflict) => [...Object.entries(c.row ?? {}), ...Object.entries(c.column ?? {})].filter(([d]) => d !== 'Unit').map(([, m]) => m).join(' · ');

// The words shown for why a cell is closed (ledger.pivot's and ledger.grid_view's reasons)
export const WHY: Record<string, string> = {
  not_at_write_grain: 'A total: type it on a member below, or spread it',
  account_not_writable: 'This form does not take this account',
  received_by_contract: 'Received from another model',
  calculated: 'Worked by a rule',
  not_held_by_model: 'The model does not hold this account',
  scenario_not_in_form: 'This scenario is not open in the form',
  hidden_detail: 'Holds detail you are not cleared for',
  locked: 'Locked for input',
  accounts_do_not_add: 'Its accounts do not simply add up',
};

// A row's label for one dimension: the member, indented by depth
export const label = (h: Header, d: string) => h.key[d] ?? '';
