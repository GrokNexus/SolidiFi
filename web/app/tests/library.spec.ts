import { expect, test, type Page } from '@playwright/test';
import { cell, typeInto } from './explore_helpers';

// Shared dimensions (decisions 237, 238): the Library page. Larkspur Software's dimensions sit in the organisation's
// library; Larkspur Workforce, a second application, uses Entity, Account and Department from it (Department in another
// claim column); Region sits in the library with no application yet; the organisation has USD and EUR. The tests in
// this file run in order, on one database.
const signIn = async (page: Page, who: string) => {
  await page.goto('/?mode=library');
  await page.getByRole('button', { name: who }).click();
};
const row = (page: Page, code: string) => page.getByRole('table', { name: 'Organisation dimensions' }).getByRole('row')
  .filter({ has: page.getByRole('cell', { name: code, exact: true }) });
const usedBy = (page: Page, code: string) => row(page, code).getByRole('cell').nth(4);

test('the library lists every dimension, its owner and the applications that use it', async ({ page }) => {
  await signIn(page, 'Larkspur Software · Planner');
  await expect(row(page, 'Department').getByRole('cell').nth(2)).toHaveText('Library');
  await expect(usedBy(page, 'Department')).toHaveText('Larkspur Software (column d1) · Larkspur Workforce (column d3)');
  await expect(usedBy(page, 'Entity')).toHaveText('Larkspur Software · Larkspur Workforce');
  await expect(usedBy(page, 'Product')).not.toContainText('Larkspur Workforce');
  await expect(usedBy(page, 'Region')).toHaveText('no application yet');
  await expect(page.getByText('2 application(s)')).toBeVisible();
  await page.reload();
  await expect(usedBy(page, 'Region')).toHaveText('no application yet');
  await row(page, 'Department').getByRole('button', { name: 'Open in Structure' }).click();
  await expect(page.getByRole('button', { name: 'Structure' })).toHaveAttribute('aria-pressed', 'true');
  await expect(page.getByRole('list', { name: 'Dimension list' }).getByRole('button', { name: 'Department' })).toHaveAttribute('aria-pressed', 'true');
});

// Decision 238: an administrator creates Larkspur Sales on the Library page: EUR as its currency, a first plan model
// named Pipeline, and Product from the library. Entity, Account, Flow and Origin come with it.
test('an administrator creates an application with its currency, first model and dimensions', async ({ page }) => {
  await signIn(page, 'Larkspur Software · Admin');
  await page.getByRole('button', { name: 'New application' }).click();
  const form = page.getByRole('form', { name: 'New application' });
  await form.getByLabel('Application name').fill('Larkspur Sales');
  await form.getByLabel('Application code').fill('sales');
  await form.getByLabel('Currency').selectOption('EUR');
  await form.getByLabel('First model').fill('Pipeline');
  await expect(form.getByRole('checkbox', { name: 'Entity' })).toBeChecked();
  await expect(form.getByRole('checkbox', { name: 'Entity' })).toBeDisabled();
  await form.getByRole('checkbox', { name: 'Product' }).check();
  await expect(form).toContainText('column d1');
  await form.getByRole('button', { name: 'Create' }).click();
  await expect(page.getByRole('status')).toContainText('Created Larkspur Sales');
  await expect(usedBy(page, 'Product')).toContainText('Larkspur Sales (column d1)');
  await expect(usedBy(page, 'Entity')).toContainText('Larkspur Sales');
  await expect(usedBy(page, 'Department')).not.toContainText('Larkspur Sales');
  await page.reload();
  const apps = page.getByRole('table', { name: 'Applications' });
  await expect(apps.getByRole('row').filter({ hasText: 'Larkspur Sales' })).toContainText('EUR');
  await expect(apps.getByRole('row').filter({ hasText: 'Larkspur Sales' })).toContainText('Pipeline (plan)');
  await expect(usedBy(page, 'Product')).toContainText('Larkspur Sales (column d1)');
  await expect(page.getByText('3 application(s)')).toBeVisible();
});

// Decision 237: an administrator adds Channel to the library, then links it, and Region, to Larkspur Sales.
test('an administrator adds a dimension to the library and links dimensions to an application', async ({ page }) => {
  await signIn(page, 'Larkspur Software · Admin');
  await page.getByRole('form', { name: 'New dimension' }).getByLabel('Dimension code').fill('Channel');
  await page.getByRole('button', { name: 'Add to library' }).click();
  await expect(usedBy(page, 'Channel')).toHaveText('no application yet');
  await row(page, 'Channel').getByLabel('Link Channel to').selectOption({ label: 'Larkspur Sales' });
  await row(page, 'Channel').getByRole('button', { name: 'Link' }).click();
  await expect(usedBy(page, 'Channel')).toHaveText('Larkspur Sales (column d2)');
  await row(page, 'Region').getByLabel('Link Region to').selectOption({ label: 'Larkspur Sales' });
  await row(page, 'Region').getByRole('button', { name: 'Link' }).click();
  await expect(usedBy(page, 'Region')).toHaveText('Larkspur Sales (column d3)');
  await page.reload();
  await expect(usedBy(page, 'Channel')).toHaveText('Larkspur Sales (column d2)');
});

// Decision 238: switching between applications. The administrator switches into Larkspur Sales (created above), sees
// its own dimensions in Structure, opens Explore on its first scenario, and the Library says so; the choice stays after a reload; switching back works. A
// Planner may use only their own application, so they get no switcher.
test('an administrator switches into the new application and back; a planner has no switcher', async ({ page }) => {
  await signIn(page, 'Larkspur Software · Admin');
  const picker = page.getByRole('combobox', { name: 'Application' });
  await expect(picker).toHaveValue('main');
  await picker.selectOption({ label: 'Larkspur Sales' });
  await expect(picker).toHaveValue('sales');
  await page.getByRole('button', { name: 'Structure', exact: true }).click();
  const dims = page.getByRole('list', { name: 'Dimension list' });
  await expect(dims.getByRole('button', { name: 'Product' })).toBeVisible();
  await expect(dims.getByRole('button', { name: 'Channel' })).toBeVisible();
  await expect(dims.getByRole('button', { name: 'Department' })).toHaveCount(0);
  // its first scenario, Plan, lets Explore open it: an empty grid, no made-up numbers
  await page.getByRole('button', { name: 'Explore', exact: true }).click();
  await expect(page.getByRole('grid', { name: 'Explore' })).toBeVisible();
  await expect(page.getByRole('combobox', { name: 'Scenario', exact: true })).toHaveValue('Plan');
  await expect(page.getByRole('grid', { name: 'Explore' })).toContainText('FY2027 P01');
  await expect(page.getByRole('alert')).toHaveCount(0);
  await page.getByRole('button', { name: 'Library', exact: true }).click();
  await expect(page.getByText('you are in Larkspur Sales')).toBeVisible();
  await page.reload();
  await expect(page.getByRole('combobox', { name: 'Application' })).toHaveValue('sales');
  await page.getByRole('combobox', { name: 'Application' }).selectOption({ label: 'Larkspur Software' });
  await page.getByRole('button', { name: 'Structure', exact: true }).click();
  await expect(page.getByRole('list', { name: 'Dimension list' }).getByRole('button', { name: 'Department' })).toBeVisible();
  await page.getByRole('button', { name: 'Sign out' }).click();
  await page.getByRole('button', { name: 'Larkspur Software · Planner' }).click();
  await expect(page.getByLabel('Application', { exact: true })).toHaveText('Larkspur Software');
  await expect(page.getByRole('combobox', { name: 'Application' })).toHaveCount(0);
});

test('an administrator types a number into the new application and it stays there', async ({ page }) => {
  await signIn(page, 'Larkspur Software · Admin');
  await page.getByRole('combobox', { name: 'Application' }).selectOption({ label: 'Larkspur Sales' });
  await page.getByRole('button', { name: 'Explore', exact: true }).click();
  await expect(page.getByText('Nothing is in this view yet')).toBeVisible();
  // every line, at one company: Salaries for January takes a number
  await page.getByRole('checkbox', { name: 'Empty rows' }).check();
  await page.getByRole('combobox', { name: 'Entity', exact: true }).selectOption('Larkspur_Inc');
  await typeInto(page, 'Salaries', 'FY2027 P01', '1250');
  await page.getByRole('button', { name: 'Submit 1 change' }).click();
  await expect(page.getByRole('status').filter({ hasText: 'Saved at commit' })).toBeVisible();
  await page.reload();
  await page.getByRole('button', { name: 'Explore', exact: true }).click();
  await expect(page.getByRole('combobox', { name: 'Application' })).toHaveValue('sales');
  await expect(cell(page, 'Salaries', 'FY2027 P01')).toContainText('1,250');
  await expect(page.getByText('Nothing is in this view yet')).toHaveCount(0);
  await page.getByRole('combobox', { name: 'Application' }).selectOption({ label: 'Larkspur Software' });
  await expect(page.getByRole('combobox', { name: 'Application' })).toHaveValue('main');
});

test('the new application reads the library account tree, so its totals add up', async ({ page }) => {
  await signIn(page, 'Larkspur Software · Admin');
  await page.getByRole('combobox', { name: 'Application' }).selectOption({ label: 'Larkspur Sales' });
  await page.getByRole('button', { name: 'Explore', exact: true }).click();
  await page.getByRole('checkbox', { name: 'Empty rows' }).check();
  await page.getByRole('combobox', { name: 'Entity', exact: true }).selectOption('Larkspur_Inc');
  // Personnel and Revenue are totals, not lines to type; Benefits sits under Personnel beside Salaries
  await expect(cell(page, 'Benefits', 'FY2027 P01')).toHaveClass(/\bedit\b/);
  await expect(cell(page, 'Personnel', 'FY2027 P01')).not.toHaveClass(/\bedit\b/);
  await expect(cell(page, 'Revenue', 'FY2027 P01')).not.toHaveClass(/\bedit\b/);
  await typeInto(page, 'Benefits', 'FY2027 P01', '250');
  await page.getByRole('button', { name: 'Submit 1 change' }).click();
  await expect(page.getByRole('status').filter({ hasText: 'Saved at commit' })).toBeVisible();
  await expect(cell(page, 'Personnel', 'FY2027 P01')).toContainText('1,500');
  await expect(cell(page, 'Operating_Expense', 'FY2027 P01')).toContainText('1,500');
  await page.getByRole('combobox', { name: 'Application' }).selectOption({ label: 'Larkspur Software' });
  await expect(page.getByRole('combobox', { name: 'Application' })).toHaveValue('main');
});

test('an administrator loads a plan file into the new application', async ({ page }) => {
  await signIn(page, 'Larkspur Software · Admin');
  await page.getByRole('combobox', { name: 'Application' }).selectOption({ label: 'Larkspur Sales' });
  await page.getByRole('button', { name: 'Explore', exact: true }).click();
  await page.getByRole('combobox', { name: 'Entity', exact: true }).selectOption('Larkspur_Inc');
  const file = (name: string, text: string) => ({ name, mimeType: 'text/csv', buffer: Buffer.from(text) });
  await page.getByLabel('Plan file').setInputFiles(file('february.csv',
    'Account,Entity,Period,Amount\nOffice_Rent,Larkspur_Inc,FY2027 P02,"1,000.00"\nSoftware_Tools,Larkspur_Inc,FY2027 P02,500\n'));
  // the preview shows what would post; nothing is kept until Post
  const preview = page.getByRole('region', { name: 'File preview' });
  await expect(preview).toContainText('february.csv: 2 numbers to post');
  await expect(preview.getByRole('table', { name: 'Lines to post' })).toContainText('1,000.00 USD');
  await expect(cell(page, 'Office_Rent', 'FY2027 P02')).toHaveCount(0);
  await preview.getByRole('button', { name: 'Post 2 numbers' }).click();
  await expect(page.getByRole('status').filter({ hasText: 'Loaded february.csv: 2 numbers' })).toBeVisible();
  await expect(preview).toHaveCount(0);
  await expect(cell(page, 'Office_Rent', 'FY2027 P02')).toContainText('1,000');
  await expect(cell(page, 'Programs_And_Tools', 'FY2027 P02')).toContainText('1,500');
  // a file with one wrong row is refused whole, naming the row
  await page.getByLabel('Plan file').setInputFiles(file('typo.csv',
    'Account,Entity,Period,Amount\nOffice_Rent,Larkspur_Inc,FY2027 P03,10\nSalries,Larkspur_Inc,FY2027 P03,10\n'));
  await expect(preview).toContainText('1 code in typo.csv has no match in this application');
  await expect(preview.getByRole('list', { name: 'Codes to map' })).toContainText('Account Salries (row 2)');
  await expect(preview.getByRole('button', { name: /^Post/ })).toHaveCount(0);
  await preview.getByRole('button', { name: 'Cancel' }).click();
  await expect(preview).toHaveCount(0);
  await expect(cell(page, 'Office_Rent', 'FY2027 P03')).not.toContainText('10');
  // a previewed file that is cancelled posts nothing
  await page.getByLabel('Plan file').setInputFiles(file('april.csv', 'Account,Entity,Period,Amount\nOffice_Rent,Larkspur_Inc,FY2027 P04,77\n'));
  await expect(preview).toContainText('april.csv: 1 number to post');
  await preview.getByRole('button', { name: 'Cancel' }).click();
  await expect(preview).toHaveCount(0);
  await expect(cell(page, 'Office_Rent', 'FY2027 P04')).not.toContainText('77');
  await page.getByRole('combobox', { name: 'Application' }).selectOption({ label: 'Larkspur Software' });
  await expect(page.getByRole('combobox', { name: 'Application' })).toHaveValue('main');
});

test("an administrator maps another system's codes once, and its files load", async ({ page }) => {
  await signIn(page, 'Larkspur Software · Admin');
  await page.getByRole('combobox', { name: 'Application' }).selectOption({ label: 'Larkspur Sales' });
  await page.getByRole('button', { name: 'Explore', exact: true }).click();
  await page.getByRole('combobox', { name: 'Entity', exact: true }).selectOption('Larkspur_Inc');
  const file = (name: string, text: string) => ({ name, mimeType: 'text/csv', buffer: Buffer.from(text) });
  await page.getByLabel('Plan file').setInputFiles(file('erp_june.csv',
    'Account,Entity,Period,Amount\n6100,US01,FY2027 P06,1000\n6200,US01,FY2027 P06,500\n'));
  const preview = page.getByRole('region', { name: 'File preview' });
  await expect(preview).toContainText('3 codes in erp_june.csv have no match in this application');
  const save = preview.getByRole('button', { name: 'Save mappings and preview again' });
  await expect(save).toBeDisabled();
  await preview.getByRole('combobox', { name: 'Map Account 6100' }).selectOption('Office_Rent');
  await preview.getByRole('combobox', { name: 'Map Account 6200' }).selectOption('Software_Tools');
  await preview.getByRole('combobox', { name: 'Map Entity US01' }).selectOption('Larkspur_Inc');
  await save.click();
  await expect(preview).toContainText('erp_june.csv: 2 numbers to post');
  await expect(preview.getByRole('table', { name: 'Lines to post' })).toContainText('Office_Rent');
  await preview.getByRole('button', { name: 'Post 2 numbers' }).click();
  await expect(page.getByRole('status').filter({ hasText: 'Loaded erp_june.csv: 2 numbers' })).toBeVisible();
  await expect(cell(page, 'Programs_And_Tools', 'FY2027 P06')).toContainText('1,500');
  // the next file from that system needs no mapping
  await page.getByLabel('Plan file').setInputFiles(file('erp_july.csv', 'Account,Entity,Period,Amount\n6100,US01,FY2027 P07,1100\n'));
  await expect(preview).toContainText('erp_july.csv: 1 number to post');
  await preview.getByRole('button', { name: 'Cancel' }).click();
  await page.getByRole('combobox', { name: 'Application' }).selectOption({ label: 'Larkspur Software' });
  await expect(page.getByRole('combobox', { name: 'Application' })).toHaveValue('main');
});

test('the Library lists the saved file mappings; an administrator changes or removes one', async ({ page }) => {
  await signIn(page, 'Larkspur Software · Admin');
  const list = page.getByRole('table', { name: 'Mapped codes' });
  const row = (code: string) => list.getByRole('row').filter({ has: page.getByRole('cell', { name: code, exact: true }) });
  await expect(row('6100')).toContainText('Account');
  await expect(list.getByRole('combobox', { name: 'Member for Account 6100' })).toHaveValue('Office_Rent');
  // 6200 now means Marketing Programs
  await list.getByRole('combobox', { name: 'Member for Account 6200' }).selectOption('Marketing_Programs');
  await list.getByRole('button', { name: 'Save 6200' }).click();
  await page.reload();
  await expect(page.getByRole('table', { name: 'Mapped codes' }).getByRole('combobox', { name: 'Member for Account 6200' })).toHaveValue('Marketing_Programs');
  // 6100 is removed, so the next file that uses it asks again
  await page.getByRole('table', { name: 'Mapped codes' }).getByRole('button', { name: 'Remove 6100' }).click();
  await expect(row('6100')).toHaveCount(0);
  await page.getByRole('combobox', { name: 'Application' }).selectOption({ label: 'Larkspur Sales' });
  await page.getByRole('button', { name: 'Explore', exact: true }).click();
  await page.getByLabel('Plan file').setInputFiles({ name: 'erp_aug.csv', mimeType: 'text/csv',
    buffer: Buffer.from('Account,Entity,Period,Amount\n6100,US01,FY2027 P08,10\n6200,US01,FY2027 P08,20\n') });
  const preview = page.getByRole('region', { name: 'File preview' });
  await expect(preview).toContainText('1 code in erp_aug.csv has no match in this application');
  await expect(preview.getByRole('list', { name: 'Codes to map' })).toContainText('Account 6100 (row 1)');
  await preview.getByRole('button', { name: 'Cancel' }).click();
  await page.getByRole('combobox', { name: 'Application' }).selectOption({ label: 'Larkspur Software' });
  await expect(page.getByRole('combobox', { name: 'Application' })).toHaveValue('main');
  // a planner sees the list and changes nothing
  await page.getByRole('button', { name: 'Sign out' }).click();
  await page.getByRole('button', { name: 'Larkspur Software · Planner' }).click();
  await page.getByRole('button', { name: 'Library', exact: true }).click();
  await expect(page.getByRole('table', { name: 'Mapped codes' })).toContainText('Marketing_Programs');
  await expect(page.getByRole('table', { name: 'Mapped codes' }).getByRole('button')).toHaveCount(0);
});

test('ranges and prefixes map codes, a row holds months across, and a load can be undone', async ({ page }) => {
  await signIn(page, 'Larkspur Software · Admin');
  const form = page.getByRole('form', { name: 'New mapping' });
  // 8100 to 8199 mean Office Rent; every code starting 82 means Software Tools
  await form.getByLabel('Mapping dimension').selectOption('Account');
  await form.getByLabel('Mapping match').selectOption('range');
  await form.getByLabel('Mapping code').fill('8100');
  await form.getByLabel('Mapping to').fill('8199');
  await form.getByLabel('Mapping member').selectOption('Office_Rent');
  await form.getByRole('button', { name: 'Add mapping' }).click();
  await expect(page.getByRole('table', { name: 'Mapped codes' })).toContainText('8100 to 8199');
  await form.getByLabel('Mapping match').selectOption('prefix');
  await form.getByLabel('Mapping code').fill('82');
  await form.getByLabel('Mapping member').selectOption('Software_Tools');
  await form.getByRole('button', { name: 'Add mapping' }).click();
  await expect(page.getByRole('table', { name: 'Mapped codes' })).toContainText('82*');
  await page.getByLabel('Search mappings').fill('8100');
  await expect(page.getByRole('table', { name: 'Mapped codes' }).getByRole('row')).toHaveCount(2);   // the header and 8100 to 8199
  // one row per account, a column per month
  await page.getByRole('combobox', { name: 'Application' }).selectOption({ label: 'Larkspur Sales' });
  await page.getByRole('button', { name: 'Explore', exact: true }).click();
  await page.getByRole('combobox', { name: 'Entity', exact: true }).selectOption('Larkspur_Inc');
  await page.getByLabel('Plan file').setInputFiles({ name: 'wide_oct.csv', mimeType: 'text/csv',
    buffer: Buffer.from('Account,Entity,FY2027 P10,FY2027 P11\n8150,US01,100,200\n8250,US01,50,\n') });
  const preview = page.getByRole('region', { name: 'File preview' });
  await expect(preview).toContainText('wide_oct.csv: 3 numbers to post');
  await preview.getByRole('button', { name: 'Post 3 numbers' }).click();
  await expect(page.getByRole('status').filter({ hasText: 'Loaded wide_oct.csv: 3 numbers' })).toBeVisible();
  await expect(cell(page, 'Programs_And_Tools', 'FY2027 P10')).toContainText('150');
  await expect(cell(page, 'Office_Rent', 'FY2027 P11')).toContainText('200');
  // undo takes back what the file added
  const loads = page.getByRole('region', { name: 'Recent loads' });
  await loads.getByRole('button', { name: 'Undo wide_oct.csv' }).click();
  await expect(page.getByRole('status').filter({ hasText: 'Undid the load of wide_oct.csv: 3 numbers taken back' })).toBeVisible();
  await expect(loads).toContainText('undone');
  await expect(cell(page, 'Office_Rent', 'FY2027 P11')).not.toContainText('200');
  await page.getByRole('combobox', { name: 'Application' }).selectOption({ label: 'Larkspur Software' });
  await expect(page.getByRole('combobox', { name: 'Application' })).toHaveValue('main');
});
