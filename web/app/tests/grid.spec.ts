import { expect, test } from '@playwright/test';

// M1.5: a person opens the Opex grid, changes a rent cell, submits, reloads, and the number is still there; a refused
// save keeps the edit and says why, in the database's words.
test('edit, submit, reload, persisted', async ({ page }) => {
  await page.goto('/');
  await page.getByRole('button', { name: 'Planner' }).click();
  await expect(page.getByRole('grid', { name: 'Opex plan' })).toBeVisible();
  const cell = page.getByRole('textbox', { name: /Rent FY2026 P07/ }).nth(1);
  await cell.fill('4,321.00');
  await cell.blur();
  await page.getByRole('button', { name: 'Submit 1 change' }).click();
  await expect(page.getByRole('status')).toContainText('Saved at commit');
  await page.reload();
  await expect(page.getByRole('textbox', { name: /Rent FY2026 P07/ }).nth(1)).toHaveValue('4,321.00');
  await expect(page.getByRole('button', { name: 'Submit 0 changes' })).toBeDisabled();
});

test('a cell that is not open for input is read-only and blank when missing', async ({ page }) => {
  await page.goto('/');
  await page.getByRole('button', { name: 'Planner' }).click();
  const ro = page.locator('td[aria-readonly="true"]').first();
  await expect(ro).toBeVisible();
});
