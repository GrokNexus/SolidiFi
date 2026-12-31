import { expect, test, request as playwrightRequest, type Page } from '@playwright/test';

// M1.5 and decisions 147 to 149 and 154 to 156: one grid for any definition. A person edits an open cell, submits, reloads, and the
// number is still there; a hierarchy row opens; the layout pivots on the server; a paste lands only on open cells.
const signIn = async (page: Page) => {
  await page.goto('/'); await page.getByRole('button', { name: 'Planner', exact: true }).click();
  await expect(page.getByRole('button', { name: 'Sign out' })).toBeVisible();   // signed in before any request of its own
};
const openCell = (page: Page) => page.locator('[role=gridcell]:not([aria-readonly])').first();

test('edit, submit, reload, persisted', async ({ page }) => {
  await signIn(page);
  await expect(page.getByRole('grid')).toBeVisible();
  const cell = openCell(page);
  const where = await cell.getAttribute('data-cell');
  await cell.click();
  await page.keyboard.type('4321');
  await page.keyboard.press('Enter');
  await expect(page.getByRole('button', { name: 'Submit 1 change' })).toBeEnabled();
  await page.getByRole('button', { name: 'Submit 1 change' }).click();
  await expect(page.getByRole('status').last()).toContainText('Saved at commit');
  await page.reload();
  await expect(page.locator(`[data-cell="${where}"]`)).toHaveText('4,321.00');
  await expect(page.getByRole('button', { name: 'Submit 0 changes' })).toBeDisabled();
});

test('the structure the totals roll up through is chosen and named', async ({ page }) => {
  // decision 175: as booked reads each month under its own tree; the page says which it read
  await signIn(page);
  await page.getByRole('combobox', { name: 'Grid' }).selectOption('opex_tree');
  await expect(page.getByText('totals through the tree of')).toBeVisible();
  await page.getByRole('combobox', { name: 'Structure' }).selectOption('as_was');
  await expect(page.getByText('totals as booked')).toBeVisible();
});

test('a cell that is not open for input is read-only', async ({ page }) => {
  await signIn(page);
  await expect(page.locator('[role=gridcell][aria-readonly="true"]').first()).toBeVisible();
});

test('a hierarchy row opens, and the layout pivots on the server', async ({ page }) => {
  await signIn(page);
  await page.getByRole('combobox', { name: 'Grid' }).selectOption('opex_tree');
  await expect(page.getByRole('rowheader').filter({ hasText: 'CCG_OpsUS' }).first()).toBeVisible();
  await expect(page.getByRole('rowheader').filter({ hasText: 'CC_OpsUS_00' })).toHaveCount(0);
  await page.getByRole('button', { name: 'Open CCG_OpsUS' }).first().click();
  await expect(page.getByRole('rowheader').filter({ hasText: 'CC_OpsUS_00' }).first()).toBeVisible();
  await page.getByText('Layout').click();
  await page.getByRole('combobox', { name: 'Place of CostCentre' }).selectOption('columns');
  await expect(page.getByRole('columnheader').filter({ hasText: 'CC_OpsUS_00' }).first()).toBeVisible();
  await expect(page.getByRole('rowheader').filter({ hasText: 'CC_OpsUS_00' })).toHaveCount(0);
});

test('a paste lands on open cells and counts the rest', async ({ page }) => {
  await signIn(page);
  await openCell(page).click();
  await page.getByRole('grid').evaluate((g) => {
    const dt = new DataTransfer(); dt.setData('text/plain', '1\t2\n3\t4');
    g.dispatchEvent(new ClipboardEvent('paste', { clipboardData: dt, bubbles: true, cancelable: true }));
  });
  await expect(page.getByRole('status').last()).toContainText('Pasted');
});

// decision 156: a total shows what it will be before the save, marked as not saved yet
test('a total previews an edit before the save', async ({ page }) => {
  await signIn(page);
  await page.getByRole('combobox', { name: 'Grid' }).selectOption('opex_tree');
  await page.getByRole('button', { name: 'Open CCG_OpsUS' }).first().click();
  await openCell(page).click();
  await page.keyboard.type('1');
  await page.keyboard.press('Enter');
  await expect(page.locator('[data-preview="1"]').first()).toBeVisible();
});

// decision 154: a cell emptied and saved reads empty, never 0; decision 155 keeps its row on the page
test('an emptied cell saves empty', async ({ page }) => {
  await signIn(page);
  await page.getByRole('combobox', { name: 'Grid' }).selectOption('opex_tree');
  await page.getByRole('button', { name: 'Open CCG_OpsUS' }).first().click();
  const cell = openCell(page);
  const where = await cell.getAttribute('data-cell');
  await cell.click();
  await page.keyboard.press('Delete');
  await page.getByRole('button', { name: 'Submit 1 change' }).click();
  await expect(page.getByRole('status').last()).toContainText('Saved at commit');
  await expect(page.locator(`[data-cell="${where}"]`)).toHaveText('');
  await expect(page.locator(`[data-cell="${where}"]`)).not.toHaveAttribute('aria-readonly', 'true');
});

// decisions 163 and 164: the cell changes on a second screen after the page was read. The save is refused as a whole;
// the dialog shows what you read, what is there now and who changed it; Keep mine saves yours only after you chose it,
// Take now drops your edit and leaves the other number. The second screen signs in as the same Planner, so its page has
// the same rows (another person may see other rows, and the cell would be another one).
const changeOnAnotherScreen = async (page: Page, where: string, value: string) => {
  const grid = await page.getByRole('combobox', { name: 'Grid' }).inputValue();
  const other = await playwrightRequest.newContext({ baseURL: 'http://127.0.0.1:8766' });
  await other.post('/v1/dev/sign-in', { data: { person: 'Planner' } });
  const v = await (await other.post(`/v1/grids/${grid}/view`, { data: { context: {}, expanded: {}, page: 1, page_size: 200 } })).json();
  const [r, c] = where.split('|').map(Number);
  const clean = (o: Record<string, string | null>) => Object.fromEntries(Object.entries(o).filter(([, x]) => x !== null));
  const context = Object.fromEntries(v.context.filter((x: { member: string | null }) => x.member).map((x: { dim: string; member: string }) => [x.dim, x.member]));
  const res = await other.post(`/v1/grids/${grid}/cells`, { data: { request_id: crypto.randomUUID(), read_at: v.as_of_tx, context,
    cells: [{ row: clean(v.rows[r].key), column: clean(v.columns[c].key), value }] } });
  expect(res.status()).toBe(200);
  await other.dispose();
};

// each run types its own number: the second run's cell already holds the first run's 1,234.00, and typing a value a
// cell already holds is no edit
for (const [choice, typed] of [['Keep mine', '1234'], ['Take now', '5678']] as const) {
  test(`a cell changed since it was read asks before it saves: ${choice}`, async ({ page }) => {
    await signIn(page);
    const cell = openCell(page);
    const where = (await cell.getAttribute('data-cell')) as string;
    await cell.click();
    await page.keyboard.type(typed);
    await page.keyboard.press('Enter');
    await changeOnAnotherScreen(page, where, '777');
    await page.getByRole('button', { name: 'Submit 1 change' }).click();
    const dialog = page.getByRole('dialog', { name: 'Changed since you read it' });
    await expect(dialog).toBeVisible();
    await expect(dialog).toContainText('Planner');
    await expect(dialog).toContainText('7.77');
    await expect(dialog.getByRole('button', { name: 'Save my choices' })).toBeDisabled();
    await dialog.getByRole('button', { name: choice }).click();
    await dialog.getByRole('button', { name: 'Save my choices' }).click();
    await expect(dialog).toHaveCount(0);
    await expect(page.getByRole('status').last()).toContainText(choice === 'Keep mine' ? 'Saved at commit' : 'Nothing left to save');
    await page.reload();
    await expect(page.locator(`[data-cell="${where}"]`)).toHaveText(choice === 'Keep mine' ? '1,234.00' : '7.77');
  });
}

test('a grid read through an open structure request says so', async ({ page }) => {
  // decision 207: the lens reads the same facts through an unapplied change set; nothing is applied
  await signIn(page);
  const rows = (await (await page.request.get('/v1/trees/cc_rollup/export?date=2026-06-30')).json()).rows as { member: string; parent: string | null }[];
  const leaf = rows.find((r) => r.parent === 'CCG_OpsUS')!;
  const other = rows.find((r) => r.member.startsWith('CCG') && r.member !== 'CCG_OpsUS' && r.parent)!;
  const cs = (await (await page.request.post('/v1/change-sets', { data: { kind: 'structure', title: 'Lens test move', effective: '2026-01-01' } })).json()).change_set;
  await page.request.post(`/v1/change-sets/${cs}/operations`, { data: { dimension: 'CostCentre', selector: `member(${leaf.member})`, action: { move_under: { parent: other.member, tree: 'cc_rollup' } } } });
  await page.reload();
  await page.getByRole('combobox', { name: 'Grid' }).selectOption('opex_tree');
  await page.getByRole('combobox', { name: 'Lens' }).selectOption({ label: 'Lens test move (draft)' });
  await expect(page.getByText('with Lens test move (draft)')).toBeVisible();
  // decision 208: today against the request, the changed cells marked
  await page.getByLabel('Compare with today').check();
  await expect(page.getByText(/today against Lens test move \(draft\): \d+ cell\(s\) change/)).toBeVisible();
});
