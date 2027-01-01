import { expect, test } from '@playwright/test';
import { amount, cell, dragDim, openExplore, readMs, typeInto, readLimitMs } from './explore_helpers';

// Phase G1 on Harbor Analytics, an organisation that picked the default model as its template (engine/tests/orgs/harbor_analytics.json):
// CostCentre dragged to rows shows Workforce pay received in Opex by cost centre, cash and depreciation (which carry no
// cost centre) as · under each and their totals on All_Cost_Centres; Platform Engineering's March headcount 12 -> 13
// makes Opex salaries 109,200.00 and benefits 24,024.00, and cash payroll moves by 10,248.00, on the next read.
test('G1 Harbor Analytics: the default model picked, pivot by cost centre, headcount reaches opex and cash', async ({ page }) => {
  await openExplore(page, 'Harbor Analytics · Planner');
  await dragDim(page, 'CostCentre', 'Rows');
  await page.getByRole('combobox', { name: 'Entity', exact: true }).selectOption('Harbor_US');
  await expect(cell(page, 'Salaries/Platform_Engineering', 'FY2027 P03')).toHaveText(amount('100,800.00'));
  await expect(cell(page, 'CF_Payroll_Paid/Platform_Engineering', 'FY2027 P03')).toHaveText('·');
  await expect(cell(page, 'Depreciation/Platform_Engineering', 'FY2027 P03')).toHaveText('·');
  await expect(cell(page, 'Depreciation/All_Cost_Centres', 'FY2027 P03')).toHaveText(amount('4,150.00'));
  await expect(cell(page, 'CF_Payroll_Paid/All_Cost_Centres', 'FY2027 P03')).toHaveText(amount('-163,236.00'));

  // headcount is typed by position: pick the engineers' position, type 13 for March, then back to every position
  await page.getByRole('combobox', { name: 'Position', exact: true }).selectOption('POS_Platform_Engineers');
  await typeInto(page, 'Headcount/Platform_Engineering', 'FY2027 P03', '13');
  await page.getByRole('button', { name: 'Submit 1 change' }).click();
  await expect(page.getByRole('status').filter({ hasText: 'Saved at commit' })).toBeVisible();
  await page.getByRole('combobox', { name: 'Position', exact: true }).selectOption('*');
  await expect(cell(page, 'Salaries/Platform_Engineering', 'FY2027 P03')).toHaveText(amount('109,200.00'), { timeout: 15_000 });
  await expect(cell(page, 'Benefits/Platform_Engineering', 'FY2027 P03')).toHaveText(amount('24,024.00'));
  await expect(cell(page, 'CF_Payroll_Paid/All_Cost_Centres', 'FY2027 P03')).toHaveText(amount('-173,484.00'));

  expect(await readMs(page, { rows: ['CostCentre', 'Account'], columns: ['Period'], pov: { Entity: 'Harbor_US' },
                              expanded: { CostCentre: 'all', Account: 'all', Period: 'all' }, from: 'FY2027 P01', to: 'FY2027 P06' })).toBeLessThan(readLimitMs);
});
