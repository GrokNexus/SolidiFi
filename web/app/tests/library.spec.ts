import { expect, test } from '@playwright/test';

// Shared dimensions (decision 237): the Library page. Larkspur Software's dimensions sit in the organisation's library;
// Larkspur Workforce, a second application, uses Entity, Account and Department from it (Department in another claim
// column); Region sits in the library with no application yet. The page lists all of it, reads the same after a
// reload, and opens a dimension the signed-in application uses in Structure.
test('the library lists every dimension, its owner and the applications that use it', async ({ page }) => {
  await page.goto('/?mode=library');
  await page.getByRole('button', { name: 'Larkspur Software · Planner' }).click();
  const table = page.getByRole('table', { name: 'Organisation dimensions' });
  const row = (code: string) => table.getByRole('row').filter({ has: page.getByRole('cell', { name: code, exact: true }) });
  await expect(row('Department')).toContainText('Library');
  await expect(row('Department')).toContainText('Larkspur Software (column d1) · Larkspur Workforce (column d3)');
  await expect(row('Entity')).toContainText('Larkspur Software · Larkspur Workforce');
  await expect(row('Product')).not.toContainText('Larkspur Workforce');
  await expect(row('Region')).toContainText('no application yet');
  await expect(page.getByText('2 application(s)')).toBeVisible();
  await page.reload();
  await expect(row('Region')).toContainText('no application yet');
  await row('Department').getByRole('button', { name: 'Open in Structure' }).click();
  await expect(page.getByRole('button', { name: 'Structure' })).toHaveAttribute('aria-pressed', 'true');
  await expect(page.getByRole('list', { name: 'Dimension list' }).getByRole('button', { name: 'Department' })).toHaveAttribute('aria-pressed', 'true');
  await expect(row('Region')).toHaveCount(0);
});
