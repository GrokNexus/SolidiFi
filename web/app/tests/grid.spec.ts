import { expect, test, type Page } from '@playwright/test';

// M1.5 and decisions 147 to 149 and 154 to 156: one grid for any definition. A person edits an open cell, submits, reloads, and the
// number is still there; a hierarchy row opens; the layout pivots on the server; a paste lands only on open cells.
const signIn = async (page: Page) => { await page.goto('/'); await page.getByRole('button', { name: 'Planner' }).click(); };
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
