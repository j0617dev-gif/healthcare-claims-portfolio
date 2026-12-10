import AxeBuilder from '@axe-core/playwright';
import { expect, type Page } from '@playwright/test';

export type Role = 'Viewer' | 'Biller';

/** Signs in through the sign-in page, the way a user does. */
export async function signIn(page: Page, role: Role = 'Viewer', name = 'E2E tester'): Promise<void> {
  await page.goto('/sign-in');
  await page.getByLabel('Your name').fill(name);
  await page.getByRole('radio', { name: new RegExp(`^${role}`) }).check();
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('heading', { level: 1, name: 'Dashboard' })).toBeVisible();
}

/** The axe-core rule tags for WCAG 2.0 and 2.1, levels A and AA. */
export const wcagTags = ['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa'];

/**
 * Fails the test if axe-core finds any WCAG 2.1 A/AA violation on the page as it
 * is now. axe finds only some kinds of problem; see docs/ACCESSIBILITY.md for the
 * manual checks that cover the rest.
 */
export async function expectNoAxeViolations(page: Page): Promise<void> {
  const { violations } = await new AxeBuilder({ page }).withTags(wcagTags).analyze();
  const found = violations.map(
    (v) => `${v.id} (${v.impact}): ${v.help}\n    ${v.nodes.map((n) => n.target.join(' ')).join('\n    ')}`,
  );
  expect(found, 'axe-core WCAG 2.1 A/AA violations').toEqual([]);
}

/**
 * WCAG 1.4.10 Reflow: at 320 CSS pixels wide the page must not scroll sideways.
 * Data tables may scroll inside their own region, which the rule allows.
 */
export async function expectNoHorizontalScroll(page: Page): Promise<void> {
  const widths = await page.evaluate(() => ({
    page: document.documentElement.scrollWidth,
    viewport: document.documentElement.clientWidth,
  }));
  expect(widths.page, 'page width at this viewport').toBeLessThanOrEqual(widths.viewport);
}

/** A date as yyyy-mm-dd, days from today (local time, as the date inputs use). */
export function isoDate(daysFromToday = 0): string {
  const d = new Date();
  d.setDate(d.getDate() + daysFromToday);
  const pad = (n: number) => String(n).padStart(2, '0');
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
}

/** Makes the stored session look as if it ends soon, then reloads. The token itself stays valid. */
export async function sessionEndsIn(page: Page, ms: number): Promise<void> {
  await page.evaluate((ms) => {
    const key = 'healthcare-claims.session';
    const session = JSON.parse(sessionStorage.getItem(key)!);
    sessionStorage.setItem(key, JSON.stringify({ ...session, expiresAtUtc: new Date(Date.now() + ms).toISOString() }));
  }, ms);
  await page.reload();
}
