// The grid's own logic, checked without a browser: node --experimental-strip-types tests/grid_unit.ts
import { format, parse, lines } from '../src/grid.ts';
const checks: Record<string, boolean> = {
  missing_is_blank: format(null) === '' && format(undefined) === '',
  zero_is_zero: format(0, 'USD') === '0.00',
  thousands: format(123456789, 'USD') === '1,234,567.89',
  negative: format(-5, 'USD') === '-0.05',
  yen_has_no_places: format(1234, 'JPY') === '1,234',
  parse_exact: parse('1,234.5', 'USD') === 123450 && parse('-0.07', 'USD') === -7 && parse('12', 'EUR') === 1200,
  parse_refuses_extra_places: parse('1.234', 'USD') === null && parse('1.5', 'JPY') === null,
  parse_refuses_text: parse('abc') === null && parse('') === null && parse('.') === null,
  big_numbers_exact: parse('90071992547409.91', 'USD') === 9007199254740991,
  lines_send_the_difference: JSON.stringify(lines([{ row_key: { Entity: 'OpsUS', CostCentre: 'CC_1', Account: 'Rent', Unit: 'USD' },
    cells: { 'FY2026 P07': 1000 }, cell_states: {}, as_of_tx: 9 }], [{ row: 0, col: 'FY2026 P07', typed: 1500 }], 'Plan'))
    === JSON.stringify([{ scenario: 'Plan', period: 'FY2026 P07', entity: 'OpsUS', account: 'Rent', dims: { CostCentre: 'CC_1' }, amount: 500 }]),
  lines_from_a_missing_cell: lines([{ row_key: { Entity: 'E', Account: 'A' }, cells: {}, cell_states: {}, as_of_tx: 1 }],
    [{ row: 0, col: 'P', typed: 300 }], 'Plan')[0].amount === 300,
};
const failed = Object.entries(checks).filter(([, v]) => !v).map(([k]) => k);
console.log(JSON.stringify({ checks, failed }));
process.exit(failed.length ? 1 : 0);
