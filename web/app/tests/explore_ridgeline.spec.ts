import { expect, test } from '@playwright/test';
import { amount, cell, dragDim, openExplore, readMs, typeInto, readLimitMs } from './explore_helpers';

// Phase G1 on Ridgeline Components, a manufacturer built from an empty organisation (engine/tests/orgs/ridgeline_components.json):
// Plant dragged to rows shows wages and equipment depreciation by plant, cash shows · under each plant and its total on
// All_Plants; Toledo's March operators 40 -> 42 moves wages in Operations and payroll in cash on the next read.
test('G1 Ridgeline Components: pivot by plant, operators change reaches operations and cash', async ({ page }) => {
  await openExplore(page, 'Ridgeline Components · Planner');
  await dragDim(page, 'Plant', 'Rows');
  await page.getByRole('combobox', { name: 'Entity', exact: true }).selectOption('Ridgeline_Components_Inc');
  await page.getByRole('button', { name: 'Open Midwest' }).first().click();
  await expect(cell(page, 'Wages/Toledo_Plant', 'FY2027 P03')).toHaveText(amount('192,000.00'));
  await expect(cell(page, 'Depreciation/Toledo_Plant', 'FY2027 P04')).toHaveText(amount('6,000.00'));   // 360,000.00 over 60 months from April
  await expect(cell(page, 'CF_Payroll_Paid/Toledo_Plant', 'FY2027 P03')).toHaveText('·');
  await expect(cell(page, 'CF_Payroll_Paid/All_Plants', 'FY2027 P03')).toHaveText(amount('-439,000.00'));
  await expect(cell(page, 'Materials_Cost/Midwest', 'FY2027 Q1')).toHaveText(amount('558,000.00'));

  await typeInto(page, 'Operators/Toledo_Plant', 'FY2027 P03', '42');
  await page.getByRole('button', { name: 'Submit 1 change' }).click();
  await expect(page.getByRole('status').filter({ hasText: 'Saved at commit' })).toBeVisible();
  await expect(cell(page, 'Wages/Toledo_Plant', 'FY2027 P03')).toHaveText(amount('201,600.00'), { timeout: 15_000 });
  await expect(cell(page, 'CF_Payroll_Paid/All_Plants', 'FY2027 P03')).toHaveText(amount('-448,600.00'));

  expect(await readMs(page, { rows: ['Plant', 'Account'], columns: ['Period'], pov: { Entity: 'Ridgeline_Components_Inc' },
                              expanded: { Plant: 'all', Account: 'all', Period: 'all' } })).toBeLessThan(readLimitMs);
});
