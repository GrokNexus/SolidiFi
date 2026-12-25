// The grid's own logic, kept apart from React so it can be read and tested. It computes no number of record: the
// gateway returns every amount; this file only turns typed text into minor units and back for display, and works out
// the difference to send, since a form line adds to what the cell holds (ledger.submit_form books input claims).

// Minor units per currency (ISO 4217). The grid page does not carry a unit's scale yet: an open item for ledger.pivot.
const MINOR: Record<string, number> = { JPY: 0, KRW: 0, BHD: 3, KWD: 3, OMR: 3, EA: 0, PCT: 4 };
export const scaleOf = (unit: string | undefined) => (unit && unit in MINOR ? MINOR[unit] : 2);

export function format(minor: number | null | undefined, unit?: string): string {
  if (minor === null || minor === undefined) return '';          // missing is blank, never 0
  const s = scaleOf(unit), neg = minor < 0, a = Math.abs(minor).toString().padStart(s + 1, '0');
  const whole = a.slice(0, a.length - s).replace(/\B(?=(\d{3})+(?!\d))/g, ',');
  return (neg ? '-' : '') + whole + (s ? '.' + a.slice(a.length - s) : '');
}

// Typed text to minor units, exactly (no float): "1,234.5" -> 123450 at scale 2. null when it is not a number.
export function parse(text: string, unit?: string): number | null {
  const t = text.replace(/,/g, '').trim();
  const m = /^(-)?(\d*)(?:\.(\d*))?$/.exec(t);
  if (!t || !m || (!m[2] && !m[3])) return null;
  const s = scaleOf(unit), frac = (m[3] || '');
  if (frac.length > s) return null;                                // more places than the unit has: refused, not rounded
  const v = Number(BigInt((m[2] || '0') + frac.padEnd(s, '0')));
  return m[1] ? -v : v;
}

export type Row = { row_key: Record<string, string>; cells: Record<string, number | null>; cell_states: Record<string, CellState>; as_of_tx: number };
export type CellState = { state: string; editable?: boolean; why?: string; via?: string; hidden?: boolean };

export type Edit = { row: number; col: string; typed: number };

// The form lines to send: one per edited cell, the difference from what was read. Returns the lines in the order the
// database will number them (cell 1, cell 2, ...), so a refusal naming "cell n" maps back to edits[n - 1].
export function lines(rows: Row[], edits: Edit[], scenario: string) {
  return edits.map((e) => {
    const k = rows[e.row].row_key, read = rows[e.row].cells[e.col] ?? 0;
    const dims: Record<string, string> = {};
    for (const [d, m] of Object.entries(k)) if (!['Entity', 'Account', 'Unit', 'Period', 'Scenario'].includes(d)) dims[d] = m;
    return { scenario, period: e.col, entity: k.Entity, account: k.Account, dims, amount: e.typed - read };
  });
}
