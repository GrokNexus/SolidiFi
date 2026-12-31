import { expect, test, request as playwrightRequest, type Page } from '@playwright/test';

// Milestone M1, done means (ROADMAP.md): a person opens the Opex grid, changes March rent, submits, comes back later and
// sees the new value, with the H1 total and the variance against budget moved with it; the cell says who saved it,
// when and in which request; and a second person's change appears without a reload. Every number is PostgreSQL's
// (the demo company of engine/tests/demo_opex.py, whose typed figures equal the canvas's).
type View = { rows: { key: Record<string, string | null> }[]; columns: { key: Record<string, string | null> }[]; as_of_tx: number;
  context: { dim: string; member: string | null }[] };
const read = async (page: Page, grid: string) =>
  (await (await page.request.post(`/v1/grids/${grid}/view`, { data: { context: {}, expanded: {}, page: 1, page_size: 200 } })).json()) as View;
const at = (v: View, account: string, column: string) =>
  `${v.rows.findIndex((x) => x.key.Account === account)}|${v.columns.findIndex((x) => Object.values(x.key).includes(column))}`;

test('M1: March rent changed, kept, totalled against budget, explained, and another person’s change seen live', async ({ page }) => {
  await page.goto('/');
  await page.getByRole('button', { name: 'Planner', exact: true }).click();
  await page.getByRole('combobox', { name: 'Grid' }).selectOption('plan_opex');
  await expect(page.getByRole('grid', { name: 'Operating expenses' })).toBeVisible();
  const v = await read(page, 'plan_opex');
  const rent = at(v, 'Rent', 'FY2027 P03'), travel = at(v, 'Travel_Expense', 'FY2027 P03');
  await expect(page.locator(`[data-cell="${rent}"]`)).toHaveText('18,000.00');

  // change March rent and submit
  await page.locator(`[data-cell="${rent}"]`).click();
  await page.keyboard.type('19500');
  await page.keyboard.press('Enter');
  await page.getByRole('button', { name: 'Submit 1 change' }).click();
  await expect(page.getByRole('status').last()).toContainText('Saved at commit');

  // come back: the value is kept
  await page.reload();
  await page.getByRole('combobox', { name: 'Grid' }).selectOption('plan_opex');
  await expect(page.locator(`[data-cell="${rent}"]`)).toHaveText('19,500.00');

  // the H1 total and the variance against budget moved with it (108,000 budgeted, 109,500 now)
  await page.getByRole('combobox', { name: 'Grid' }).selectOption('plan_opex_h1');
  const h = await read(page, 'plan_opex_h1');
  await expect(page.locator(`[data-cell="${at(h, 'Rent', 'Forecast')}"]`)).toHaveText('109,500.00');
  await expect(page.locator(`[data-cell="${at(h, 'Rent', 'Budget')}"]`)).toHaveText('108,000.00');
  await expect(page.locator(`[data-cell="${at(h, 'Rent', 'delta')}"]`)).toHaveText('1,500.00');

  // the cell says who saved it, when, and in which request
  await page.getByRole('combobox', { name: 'Grid' }).selectOption('plan_opex');
  await page.locator(`[data-cell="${rent}"]`).click();
  await page.getByRole('button', { name: 'History' }).click();
  const history = page.getByRole('complementary', { name: 'Cell history' });
  await expect(history).toContainText('+1,500.00 by Planner');      // the save, on top of the 18,000.00 loaded
  await expect(history).toContainText('18,000.00 by Admin');
  await expect(history).toContainText('request ');

  // a second person saves March travel; this screen shows it without a reload
  const other = await playwrightRequest.newContext({ baseURL: 'http://127.0.0.1:8766' });
  await other.post('/v1/dev/sign-in', { data: { person: 'Approver' } });
  const o = (await (await other.post('/v1/grids/plan_opex/view', { data: { context: {}, expanded: {}, page: 1, page_size: 200 } })).json()) as View;
  const [r, c] = travel.split('|').map(Number);
  const clean = (x: Record<string, string | null>) => Object.fromEntries(Object.entries(x).filter(([, y]) => y !== null));
  const context = Object.fromEntries(o.context.filter((x) => x.member).map((x) => [x.dim, x.member]));
  const res = await other.post('/v1/grids/plan_opex/cells', { data: { request_id: crypto.randomUUID(), read_at: o.as_of_tx, context,
    cells: [{ row: clean(o.rows[r].key), column: clean(o.columns[c].key), value: '770000' }] } });
  expect(res.status()).toBe(200);
  await other.dispose();
  await expect(page.locator(`[data-cell="${travel}"]`)).toHaveText('7,700.00', { timeout: 15_000 });
});
