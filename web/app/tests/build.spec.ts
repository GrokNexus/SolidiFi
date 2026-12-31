import { expect, test, type Page } from '@playwright/test';

// Decision 205 (catalogue step C5): in the Build workspace a person pastes three measures into a model, the change
// tray previews the items, the author submits; another person approves the preview they read and applies it, and the
// model shows the new measures.
const signIn = async (page: Page, who: string) => {
  await page.goto('/?mode=build');
  await page.getByRole('button', { name: who, exact: true }).click();
};

test('paste measures, preview, submit, approve as another person, apply', async ({ page }) => {
  const tag = String(Date.now() % 100000);
  const codes = ['Opex_A' + tag, 'Opex_B' + tag, 'Opex_C' + tag];
  await signIn(page, 'Planner');
  await expect(page.getByRole('region', { name: 'Explorer' })).toBeVisible();
  await expect(page.getByRole('table', { name: 'Measures of the model' })).toContainText('Rent');
  await page.getByLabel('Paste measures').fill(codes.map((c) => `${c}\tmoney\tsum`).join('\n'));
  await page.getByRole('button', { name: 'Stage changes' }).click();
  await expect(page.getByRole('region', { name: 'Editor' }).getByRole('status')).toContainText('Staged 6 change item(s)');
  await expect(page.getByRole('list', { name: 'Change items' }).getByRole('listitem')).toHaveCount(6);
  await page.getByRole('button', { name: 'Submit' }).click();
  await expect(page.getByRole('region', { name: 'Change tray' }).getByRole('status')).toContainText('Submitted');
  // the author cannot approve their own: no approve right on this login, refused by the database
  await page.getByRole('button', { name: 'Approve this preview' }).click();
  await expect(page.getByRole('region', { name: 'Change tray' }).getByRole('status')).toContainText('allowed to approve');
  await page.getByRole('button', { name: 'Sign out' }).click();

  await signIn(page, 'Approver');
  await page.getByRole('list', { name: 'Open change sets' }).getByRole('button', { name: /Opex: 3 measure/ }).first().click();
  await page.getByRole('button', { name: 'Approve this preview' }).click();
  await expect(page.getByRole('region', { name: 'Change tray' }).getByRole('status')).toContainText('Approved');
  await page.getByRole('button', { name: 'Apply' }).click();
  await expect(page.getByRole('region', { name: 'Change tray' }).getByRole('status')).toContainText('Applied at commit');
  for (const c of codes) await expect(page.getByRole('table', { name: 'Measures of the model' })).toContainText(c);
});

test('search finds a measure by its synonym', async ({ page }) => {
  await signIn(page, 'Planner');
  await page.getByLabel('Search the catalogue').fill('debtors');
  await expect(page.getByRole('list', { name: 'Results' })).toContainText('Receivables');
});
