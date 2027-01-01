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
  await expect(cell(page, row, column)).toHaveClass(/\bedit\b/);   // the page that makes it typeable has arrived
  await cell(page, row, column).click();
  const box = page.getByLabel('Cell value');
  await box.fill(text);
  await box.press('Enter');
}

// Decision 235's read limit: 300 ms locally; 500 ms on GitHub's shared runners, which missed 300 ms twice on 2026-12-31
// with no code change (Pentatope's "Raise it for CI").
export const readLimitMs = process.env.CI ? 500 : 300;

export async function readMs(page: Page, view: Record<string, unknown>) {
  const p = await (await page.request.post('/v1/apps/main/query', { data: view })).json();
  return p.read_ms as number;
}

// Drag a dimension by its name (the chip's middle holds its member list, where a press opens the list instead of dragging)
// onto the zone's title, then wait until the chip sits in that zone.
export async function dragDim(page: Page, dim: string, zone: 'Rows' | 'Columns' | 'Point of view') {
  const target = page.getByRole('list', { name: zone });
  await page.evaluate(() => {
    const w = window as unknown as { __ev: string[] }; w.__ev = [];
    for (const t of ['pointerdown', 'pointermove', 'pointerup', 'pointercancel', 'mousedown', 'mouseup', 'dragstart'])
      window.addEventListener(t, (e) => { const p = e as PointerEvent; if (t !== 'pointermove' || w.__ev.length < 40) w.__ev.push(`${t} ${Math.round(p.clientX)},${Math.round(p.clientY)} ${(e.target as HTMLElement)?.className ?? ''}`); }, true);
  });
  await page.getByRole('listitem', { name: `Dimension ${dim}` }).locator('.chip-name').dragTo(target.locator('.zone-title'));
  try {
    await expect(target.getByRole('listitem', { name: `Dimension ${dim}` })).toBeVisible({ timeout: 3000 });
  } catch (e) {
    // what the browser saw, for the CI log
    console.log('dragDim events', await page.evaluate(() => (window as unknown as { __ev: string[] }).__ev.join(' | ')));
    console.log('dragDim zones', await page.locator('.zones').evaluate((z) => z.outerHTML.slice(0, 3000)));
    const s = await page.getByRole('listitem', { name: `Dimension ${dim}` }).locator('.chip-name').boundingBox();
    const t = await target.locator('.zone-title').boundingBox();
    console.log('dragDim boxes', JSON.stringify({ s, t }));
    throw e;
  }
}

// A cell's text is its number, after the mark of where it came from (⇠ received, ƒ rule) when it has one
export const amount = (n: string) => new RegExp('(?:^|[^0-9,.\\-])' + n.replace(/[.\-]/g, '\\$&') + '$');
