import { expect, test, type Page } from '@playwright/test';
import path from 'node:path';
import { sessionEndsIn, signIn } from './helpers';

/*
 * Captures the README screenshots into /screenshots. Not a test: it runs only when
 * CAPTURE_SCREENSHOTS=1, and always against the throwaway e2e database, so the
 * pictures show synthetic data only.
 *
 *   $env:CAPTURE_SCREENSHOTS = '1'; .\tests\e2e\Run-E2eTests.ps1 -PlaywrightArgs 'tests/screenshots.spec.ts'
 */
test.skip(process.env['CAPTURE_SCREENSHOTS'] !== '1', 'Set CAPTURE_SCREENSHOTS=1 to capture the README screenshots.');

const folder = path.resolve(__dirname, '..', '..', '..', 'screenshots');
const shot = (page: Page, name: string) => page.screenshot({ path: path.join(folder, `web-${name}.png`), fullPage: true });

test.use({ viewport: { width: 1280, height: 800 } });

test('capture the web app', async ({ page }) => {
  await signIn(page, 'Biller', 'Demo Biller');
  await expect(page.getByRole('heading', { name: 'Key figures' })).toBeVisible();
  await shot(page, 'dashboard');

  await page.goto('/claims?status=Denied');
  await expect(page.getByRole('table').getByRole('link').first()).toBeVisible();
  await shot(page, 'claim-search');

  await page.getByRole('table').getByRole('link').first().click();
  await expect(page.getByRole('heading', { name: 'Post a payment' })).toBeVisible();
  await shot(page, 'claim-detail');

  await page.goto('/claims/new');
  await page.getByRole('button', { name: 'Create claim' }).click();
  await expect(page.getByRole('heading', { name: 'There is a problem' })).toBeVisible();
  await shot(page, 'new-claim-errors');

  await page.goto('/reports/aging');
  await expect(page.getByRole('table')).toBeVisible();
  await shot(page, 'aging-report');

  await page.goto('/reports/denials');
  await expect(page.getByRole('table')).toHaveCount(2);
  await shot(page, 'denial-report');

  await page.goto('/imports');
  await page.getByRole('table').getByRole('link').first().click();
  await expect(page.getByRole('heading', { name: 'Rejected rows' })).toBeVisible();
  await shot(page, 'import-run');

  await page.setViewportSize({ width: 390, height: 844 });
  await page.goto('/claims');
  await expect(page.getByRole('table')).toBeVisible();
  await page.screenshot({ path: path.join(folder, 'web-claim-search-phone.png') });

  // Last, so the warning cannot appear in the other pictures.
  await page.setViewportSize({ width: 1280, height: 800 });
  await page.goto('/dashboard');
  await sessionEndsIn(page, 4 * 60_000);
  await expect(page.getByRole('button', { name: 'Stay signed in' })).toBeVisible();
  await expect(page.getByRole('heading', { name: 'Key figures' })).toBeVisible();
  await page.screenshot({ path: path.join(folder, 'web-session-warning.png') });
});
