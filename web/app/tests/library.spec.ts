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

// Decision 238: the dimension picker. An administrator creates Larkspur Sales on the Library page and picks Product
// from the library; Entity, Account, Flow and Origin come with it. The Library then shows Product used by Larkspur Sales
// in its first claim column, and it stays after a reload. (Runs after the test above: tests in one file run in order.)
test('an administrator creates an application and picks its dimensions from the library', async ({ page }) => {
  await page.goto('/?mode=library');
  await page.getByRole('button', { name: 'Larkspur Software · Admin' }).click();
  await page.getByRole('button', { name: 'New application' }).click();
  const form = page.getByRole('form', { name: 'New application' });
  await form.getByLabel('Application name').fill('Larkspur Sales');
  await form.getByLabel('Application code').fill('sales');
  await expect(form.getByRole('checkbox', { name: 'Entity' })).toBeChecked();
  await expect(form.getByRole('checkbox', { name: 'Entity' })).toBeDisabled();
  await form.getByRole('checkbox', { name: 'Product' }).check();
  await expect(form).toContainText('column d1');
  await form.getByRole('button', { name: 'Create' }).click();
  await expect(page.getByRole('status')).toContainText('Created Larkspur Sales');
  const table = page.getByRole('table', { name: 'Organisation dimensions' });
  const row = (code: string) => table.getByRole('row').filter({ has: page.getByRole('cell', { name: code, exact: true }) });
  await expect(row('Product')).toContainText('Larkspur Sales (column d1)');
  await expect(row('Entity')).toContainText('Larkspur Sales');
  await expect(row('Department')).not.toContainText('Larkspur Sales');
  await page.reload();
  await expect(row('Product')).toContainText('Larkspur Sales (column d1)');
  await expect(page.getByText('3 application(s)')).toBeVisible();
});
