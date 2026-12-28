// The grid's own logic, checked without a browser: node --experimental-strip-types tests/grid_unit.ts
import { format, parse, move, planPaste, cellsToSend, copyText, fillDown, scaleAt, contextOf, previewTotals, conflictsOf, resolve, placeOf, type Page } from '../src/grid.ts';

// a small page as ledger.grid_view returns it: a group row and two cost centres, two months; cell [0][*] is a total
const page: Page = {
  grid: 'g', version: 1, source: 'ledger', writable: true, as_of_tx: 9, context: [{ dim: 'Entity', member: 'OpsUS' }, { dim: 'Scenario', member: 'Plan' }],
  axes: { rows: ['CostCentre', 'Account'], columns: ['Period'], movable: [] }, page: 1, page_size: 200, total_rows: 3, scenarios: ['Plan'],
  rows: [{ key: { CostCentre: 'CCG', Account: 'Rent', Unit: 'USD' }, nodes: { CostCentre: { depth: 0, leaf: false, children: true, expanded: true } } },
         { key: { CostCentre: 'CC1', Account: 'Rent', Unit: 'USD' }, nodes: { CostCentre: { depth: 1, leaf: true, children: false, expanded: false, up: { CCG: 1 } } } },
         { key: { CostCentre: 'CC2', Account: 'Rent', Unit: 'JPY' }, nodes: { CostCentre: { depth: 1, leaf: true, children: false, expanded: false, up: { CCG: 1 } } } }],
  columns: [{ key: { Period: 'P01' }, nodes: {} }, { key: { Period: 'P02' }, nodes: {} }],
  values: [['300', '400'], ['100', null], ['200', '400']],
  states: [[{ state: 'value', editable: false, why: 'not_at_write_grain' }, { state: 'value', editable: false }],
           [{ state: 'value', editable: true }, { state: 'missing', editable: true }],
           [{ state: 'value', editable: true }, { state: 'value', editable: false, why: 'locked' }]],
  units: { USD: { scale: 2, kind: 'currency' }, JPY: { scale: 0, kind: 'currency' } },
};
const id = (r: number, c: number) => JSON.stringify([page.rows[r].key, page.columns[c].key]);
// a contra account: it takes away from its parent (weight -1 in the hierarchy)
const contra: Page = { ...page, rows: [
  { key: { CostCentre: 'CC1', Account: 'Net', Unit: 'USD' }, nodes: { Account: { depth: 0, leaf: false, children: true, expanded: true } } },
  { key: { CostCentre: 'CC1', Account: 'Refunds', Unit: 'USD' }, nodes: { Account: { depth: 1, leaf: true, children: false, expanded: false, up: { Net: -1 } } } },
  { key: { CostCentre: 'CC1', Account: 'Frac', Unit: 'USD' }, nodes: { Account: { depth: 1, leaf: true, children: false, expanded: false, up: { Net: 0.5 } } } }],
  values: [['1000', null], ['100', null], ['10', null]] };
const cid = (r: number, c: number) => JSON.stringify([contra.rows[r].key, contra.columns[c].key]);
const pasted = planPaste(page, { r: 0, c: 0 }, '1\t2\n3.5\t4\n5\t6\n');
const filled = planPaste(page, { r: 1, c: 0 }, '7', { r0: 1, r1: 2, c0: 0, c1: 1 });
const checks: Record<string, boolean> = {
  missing_is_blank: format(null, 2) === '' && format(undefined, 2) === '',
  zero_is_zero: format('0', 2) === '0.00',
  thousands: format('123456789', 2) === '1,234,567.89',
  negative: format('-5', 2) === '-0.05',
  no_places_at_scale_0: format('1234', 0) === '1,234',
  parse_exact_text: parse('1,234.5', 2) === '123450' && parse('-0.07', 2) === '-7' && parse('12', 2) === '1200',
  parse_beyond_2_53_exact: parse('123456789012345678.91', 2) === '12345678901234567891',
  parse_refuses_extra_places: parse('1.234', 2) === undefined && parse('1.5', 0) === undefined,
  parse_refuses_text: parse('abc', 2) === undefined && parse('.', 2) === undefined,
  empty_is_null: parse('  ', 2) === null,
  scale_from_the_server: scaleAt(page, 2, 0) === 0 && scaleAt(page, 1, 0) === 2,
  keys_move: JSON.stringify([move({ r: 0, c: 0 }, 'ArrowDown', 3, 2), move({ r: 2, c: 1 }, 'ArrowDown', 3, 2), move({ r: 0, c: 1 }, 'Tab', 3, 2),
                             move({ r: 1, c: 0 }, 'Tab', 3, 2, { shift: true }), move({ r: 1, c: 1 }, 'ArrowUp', 3, 2, { ctrl: true }), move({ r: 0, c: 0 }, 'End', 3, 2)])
    === JSON.stringify([{ r: 1, c: 0 }, { r: 2, c: 1 }, { r: 1, c: 0 }, { r: 0, c: 1 }, { r: 0, c: 1 }, { r: 0, c: 1 }]),
  // a paste lands only on open cells: the total row and the locked cell are skipped and counted; 3.5 at scale 2 is 350
  paste_skips_closed_cells: JSON.stringify(pasted.set) === JSON.stringify({ [id(1, 0)]: '350', [id(1, 1)]: '400', [id(2, 0)]: '5' }) && pasted.skipped === 3,
  one_value_fills_a_range: JSON.stringify(filled.set) === JSON.stringify({ [id(1, 0)]: '700', [id(1, 1)]: '700', [id(2, 0)]: '7' }) && filled.skipped === 1,
  paste_refuses_text: planPaste(page, { r: 1, c: 0 }, 'x').skipped === 1,
  copy_is_tab_separated_without_commas: copyText(page, {}, { r: 1, c: 0 }, { r: 2, c: 1 }) === '1.00\t\n200\t400',
  fill_down_open_cells_only: JSON.stringify(fillDown(page, { [id(1, 1)]: '9' }, { r: 1, c: 0 }, { r: 2, c: 1 })) === JSON.stringify({ [id(2, 0)]: '100' }),
  // a save sends the value typed and the keys, never a difference
  sends_the_value_typed: JSON.stringify(cellsToSend(page, { [id(1, 0)]: '150', [id(1, 1)]: null }))
    === JSON.stringify([{ row: { CostCentre: 'CC1', Account: 'Rent', Unit: 'USD' }, column: { Period: 'P01' }, value: '150' },
                        { row: { CostCentre: 'CC1', Account: 'Rent', Unit: 'USD' }, column: { Period: 'P02' }, value: null }]),
  context_members: JSON.stringify(contextOf(page)) === JSON.stringify({ Entity: 'OpsUS', Scenario: 'Plan' }),
  // decision 156: a total shows what it will be once the edits are saved
  preview_nothing_without_edits: JSON.stringify(previewTotals(page, {})) === '{}',
  preview_parent_moves_with_its_child: JSON.stringify(previewTotals(page, { [id(1, 0)]: '150' })) === JSON.stringify({ '0|0': '350' }),
  preview_an_emptied_cell_comes_out: JSON.stringify(previewTotals(page, { [id(1, 0)]: null })) === JSON.stringify({ '0|0': '200' }),
  preview_a_missing_total_starts_from_nothing: JSON.stringify(previewTotals({ ...page, values: [[null, null], [null, null], ['200', '400']] }, { [id(1, 1)]: '5' }))
    === JSON.stringify({ '0|1': '5' }),
  preview_units_never_add: JSON.stringify(previewTotals(page, { [id(2, 0)]: '999' })) === '{}',
  preview_a_contra_account_subtracts: JSON.stringify(previewTotals(contra, { [cid(1, 0)]: '300' })) === JSON.stringify({ '0|0': '800' }),
  preview_a_weight_that_is_not_whole_is_left_to_the_save: JSON.stringify(previewTotals(contra, { [cid(2, 0)]: '30' })) === '{}',
  preview_exact_beyond_2_53: previewTotals(page, { [id(1, 0)]: '90071992547409930' })['0|0'] === '90071992547410130',
};
// decisions 163 and 164: a refused save's conflicts map to the edits sent; Keep mine keeps an edit, Take now drops it
const sent = [id(1, 0), id(1, 1)];
const detail = { read_at: 9, now_at: 12, newest_tx: 11, cells: ['cell 2 (commit 11)'],
  conflicts: [{ cell: 2, row: { CostCentre: 'CC1', Account: 'Rent', Unit: 'USD' }, column: { Period: 'P02' }, yours: '500', read: null, now: '450', changed_by: 'Dana', commit: 11, hidden: false }] };
const found = conflictsOf(sent, detail);
const buf = { [id(1, 0)]: '150', [id(1, 1)]: '500' };
checks.conflict_names_the_edit_it_refused = !!found && found.now_at === 12 && found.items.length === 1 && found.items[0].id === id(1, 1);
checks.conflict_not_a_dialog_without_detail = conflictsOf(sent, null) === null && conflictsOf(sent, { message: 'x' }) === null
  && conflictsOf(['only one'], detail) === null;
checks.nothing_sent_until_every_cell_has_a_choice = resolve(buf, found!.items, {}) === undefined;
checks.keep_mine_keeps_the_edit = JSON.stringify(resolve(buf, found!.items, { [id(1, 1)]: 'mine' })) === JSON.stringify(buf);
checks.take_now_drops_the_edit = JSON.stringify(resolve(buf, found!.items, { [id(1, 1)]: 'now' })) === JSON.stringify({ [id(1, 0)]: '150' });
checks.take_now_leaves_the_buffer_unchanged_until_applied = JSON.stringify(buf) === JSON.stringify({ [id(1, 0)]: '150', [id(1, 1)]: '500' });
checks.place_names_members_not_units = placeOf(found!.items[0]) === 'CC1 · Rent · P02';
const failed = Object.entries(checks).filter(([, v]) => !v).map(([k]) => k);
console.log(JSON.stringify({ checks, failed }));
process.exit(failed.length ? 1 : 0);
