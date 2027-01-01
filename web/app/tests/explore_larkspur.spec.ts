import { expect, test } from '@playwright/test';
import { amount, cell, dragDim, openExplore, readMs, typeInto, readLimitMs } from './explore_helpers';

// Phase G1 on Larkspur Software, a software company built from an empty organisation (engine/tests/orgs/larkspur_software.json):
// Explore opens the application with every dimension in the point of view; Department dragged to rows shows pay by
// department beside cash, which doesn't carry Department (·); Engineering's March headcount 20 -> 21 moves Opex salaries,
// benefits and cash payroll on the next read. Every number is PostgreSQL's.
test('G1 Larkspur Software: open the application, pivot by department, a headcount change reaches opex and cash', async ({ page }) => {
  await openExplore(page, 'Larkspur Software · Planner');
  for (const d of ['Entity', 'Department', 'Product', 'Scenario', 'Model'])
    await expect(page.getByRole('list', { name: 'Point of view' }).getByRole('listitem', { name: `Dimension ${d}` })).toBeVisible();
  await expect(page.getByRole('list', { name: 'Rows' }).getByRole('listitem', { name: 'Dimension Account' })).toBeVisible();
  await expect(page.getByRole('list', { name: 'Columns' }).getByRole('listitem', { name: 'Dimension Period' })).toBeVisible();
  // the whole company, every model: pay 542,500.00 in March, subscription revenue 420 x 1,200.00 + 130 x 300.00
  await expect(cell(page, 'Salaries', 'FY2027 P03')).toHaveText(amount('542,500.00'));
  await expect(cell(page, 'Subscription_Revenue', 'FY2027 P03')).toHaveText(amount('543,000.00'));
  await expect(cell(page, 'CF_Payroll_Paid', 'FY2027 P03')).toHaveText(amount('-648,960.00'));

  await dragDim(page, 'Department', 'Rows');
  await page.getByRole('combobox', { name: 'Entity', exact: true }).selectOption('Larkspur_Inc');
  await page.getByRole('button', { name: 'Open Product_Development' }).first().click();
  await expect(cell(page, 'Salaries/Engineering', 'FY2027 P03')).toHaveText(amount('220,000.00'));
  await expect(cell(page, 'CF_Payroll_Paid/Engineering', 'FY2027 P03')).toHaveText('·');
  await expect(cell(page, 'CF_Payroll_Paid/All_Departments', 'FY2027 P03')).toHaveText(amount('-528,600.00'));

  await typeInto(page, 'Headcount/Engineering', 'FY2027 P03', '21');
  await page.getByRole('button', { name: 'Submit 1 change' }).click();
  await expect(page.getByRole('status').filter({ hasText: 'Saved at commit' })).toBeVisible();
  await expect(cell(page, 'Salaries/Engineering', 'FY2027 P03')).toHaveText(amount('231,000.00'), { timeout: 15_000 });
  await expect(cell(page, 'Benefits/Engineering', 'FY2027 P03')).toHaveText(amount('46,200.00'));
  await expect(cell(page, 'CF_Payroll_Paid/All_Departments', 'FY2027 P03')).toHaveText(amount('-541,800.00'));

  // three trees open (Account, Department, Period), one pass
  expect(await readMs(page, { rows: ['Department', 'Account'], columns: ['Period'], pov: { Entity: 'Larkspur_Inc' },
                              expanded: { Department: 'all', Account: 'all', Period: 'all' } })).toBeLessThan(readLimitMs);
});
