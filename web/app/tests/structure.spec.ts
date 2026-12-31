import { expect, test, type Page } from '@playwright/test';

// Dimensions step DH5 (section 19.17): the Structure workspace. A person picks a dimension and a tree, reads it as of a
// date, opens a member's page, compares two dates, and pastes a tree file whose one difference becomes one request
// in the inbox.
const signIn = async (page: Page) => {
  await page.goto('/?mode=structure');
  await page.getByRole('button', { name: 'Planner', exact: true }).click();
};

test('dimension list, tree as of a date, member page, compare', async ({ page }) => {
  await signIn(page);
  await page.getByRole('list', { name: 'Dimension list' }).getByRole('button', { name: 'CostCentre' }).click();
  await expect(page.getByRole('table', { name: 'Trees of the dimension' })).toContainText('cc_rollup');
  await page.getByLabel('As of', { exact: true }).fill('2026-06-30');
  const tree = page.getByRole('list', { name: 'Tree members' });
  await expect(tree.getByRole('button', { name: 'CCG_OpsUS', exact: true })).toBeVisible();
  const rows = (await (await page.request.get('/v1/trees/cc_rollup/export?date=2026-06-30')).json()).rows as { member: string; parent: string | null }[];
  const leaf = rows.find((r) => r.parent === 'CCG_OpsUS')!;
  await tree.getByRole('button', { name: leaf.member, exact: true }).click();
  const member = page.getByLabel('Member page');
  await expect(member.getByRole('heading')).toContainText(leaf.member);
  await expect(member.getByRole('table', { name: 'Placements' })).toContainText('CCG_OpsUS');
  // decision 225: a selector picks the same members the tree shows under the group
  await page.getByLabel('Selector').fill('leaf and ancestor = CCG_OpsUS');
  await page.getByRole('button', { name: 'Find' }).click();
  await expect(page.getByRole('list', { name: 'Selected members' })).toContainText(leaf.member);
  await page.getByLabel('Compare with').fill('2026-01-01');
  await expect(page.getByRole('table', { name: 'Changes between the dates' })).toBeVisible();
});

test('a pasted tree file becomes one request in the inbox', async ({ page }) => {
  await signIn(page);
  await page.getByRole('list', { name: 'Dimension list' }).getByRole('button', { name: 'CostCentre' }).click();
  await page.getByLabel('As of', { exact: true }).fill('2026-07-01');
  const rows = (await (await page.request.get('/v1/trees/cc_rollup/export?date=2026-07-01')).json()).rows as { member: string; parent: string | null }[];
  const leaf = rows.find((r) => r.parent === 'CCG_OpsUS')!;
  const other = rows.find((r) => r.member.startsWith('CCG') && r.member !== 'CCG_OpsUS' && r.parent)!;
  await page.getByText('Import a file').click();
  await page.getByLabel('Tree file').fill(`member,parent\n${leaf.member},${other.member}`);
  await page.getByRole('button', { name: 'Stage the differences' }).click();
  await expect(page.getByRole('region', { name: 'Tree' }).getByRole('status')).toContainText('1 change(s) staged');
  await expect(page.getByRole('region', { name: 'Member' }).getByRole('list', { name: 'Open change sets' })).toContainText('cc_rollup: file of 2026-07-01');
  await expect(page.getByRole('list', { name: 'Staged links' })).toContainText(`${leaf.member} under ${other.member}`);
  await expect(page.getByRole('list', { name: 'Staged links' })).toContainText(`${leaf.member} leaves CCG_OpsUS`);
});

test('one operation moves every selected member under a parent', async ({ page }) => {
  // decisions 215 and 216: a selector and an action staged as one request; the inbox shows its staged links
  await signIn(page);
  await page.getByRole('list', { name: 'Dimension list' }).getByRole('button', { name: 'CostCentre' }).click();
  await page.getByLabel('As of', { exact: true }).fill('2026-09-01');
  const rows = (await (await page.request.get('/v1/trees/cc_rollup/export?date=2026-09-01')).json()).rows as { member: string; parent: string | null }[];
  const leaf = rows.filter((r) => r.parent === 'CCG_OpsUS').map((r) => r.member).sort()[0];
  const other = rows.find((r) => r.member.startsWith('CCG') && r.member !== 'CCG_OpsUS' && r.parent)!;
  await page.getByLabel('Selector').fill(`member(${leaf})`);
  await page.getByRole('button', { name: 'Find' }).click();
  await expect(page.getByRole('list', { name: 'Selected members' })).toContainText(leaf);
  await page.getByLabel('Move under').fill(other.member);
  await page.getByRole('button', { name: 'Stage the move' }).click();
  await expect(page.getByRole('region', { name: 'Dimensions' }).getByRole('status')).toContainText('1 member(s) staged to move');
  await expect(page.getByRole('list', { name: 'Staged links' })).toContainText(`${leaf} under ${other.member}`);
});
