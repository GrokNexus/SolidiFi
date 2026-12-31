import { expect, type Page } from '@playwright/test';

// Phase G1: the Explore screen's cells are named by their row's codes and their column's codes ("Salaries/Engineering|FY2027 P03")
export const cell = (page: Page, row: string, column: string) => page.locator(`[data-cell="${row}|${column}"]`);

export async function openExplore(page: Page, person: string) {
  await page.goto('/');
  await page.getByRole('button', { name: person }).click();
  await expect(page.getByRole('button', { name: 'Explore' })).toHaveAttribute('aria-pressed', 'true');   // an organisation with no grids starts here
  await expect(page.getByRole('grid', { name: 'Explore' })).toBeVisible();
}

export async function typeInto(page: Page, row: string, column: string, text: string) {
  await cell(page, row, column).click();
  const box = page.getByLabel('Cell value');
  await box.fill(text);
  await box.press('Enter');
}

export async function readMs(page: Page, view: Record<string, unknown>) {
  const p = await (await page.request.post('/v1/apps/main/query', { data: view })).json();
  return p.read_ms as number;
}
