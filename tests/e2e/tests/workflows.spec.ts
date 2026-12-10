import { expect, test } from '@playwright/test';
import { isoDate, sessionEndsIn, signIn } from './helpers';

/*
 * The main user journeys, end to end: browser, API, stored procedures and the
 * throwaway database. Tests that write create their own claim.
 */

test('a deep link while signed out returns to the page after sign-in', async ({ page }) => {
  await page.goto('/denials');
  await expect(page).toHaveURL(/\/sign-in\?returnUrl=%2Fdenials/);

  await page.getByLabel('Your name').fill('Deep linker');
  await page.getByRole('radio', { name: /^Viewer/ }).check();
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('heading', { level: 1, name: 'Denied claims' })).toBeVisible();
});

test('an expired or rejected token sends the user back to sign in', async ({ page }) => {
  await signIn(page);
  // Keep the stored session but spoil its token, as if the API stopped accepting
  // it, then reload so the app reads the stored session again.
  await page.evaluate(() => {
    const key = 'healthcare-claims.session';
    const session = JSON.parse(sessionStorage.getItem(key)!);
    sessionStorage.setItem(key, JSON.stringify({ ...session, accessToken: 'not-a-valid-token' }));
  });
  await page.reload();

  await expect(page).toHaveURL(/\/sign-in\?.*reason=expired/);
  await expect(page.getByText('Your session has ended. Sign in again to continue.')).toBeVisible();
});

test('a viewer can read claims but not change them', async ({ page }) => {
  await signIn(page, 'Viewer');
  await page.goto('/claims');
  await expect(page.getByRole('link', { name: 'New claim' })).toHaveCount(0);

  await page.getByRole('table').getByRole('link').first().click();
  await expect(page.getByText('You are signed in as a viewer.')).toBeVisible();
  await expect(page.getByRole('button', { name: 'Post payment' })).toHaveCount(0);

  await page.goto('/claims/new');
  await expect(page.getByRole('heading', { level: 1, name: 'You cannot do this with your role' })).toBeVisible();
});

test('the dashboard status links open the matching claim search', async ({ page }) => {
  await signIn(page);
  await page.getByRole('link', { name: /^Denied\s*: list these claims$/ }).click();

  await expect(page).toHaveURL(/\/claims\?.*status=Denied/);
  const statuses = page.getByRole('table').locator('tbody tr .status-badge');
  await expect(statuses.first()).toBeVisible();
  for (const text of await statuses.allInnerTexts()) expect(text.trim()).toBe('Denied');
});

test('a biller creates a claim, denies it, appeals it and posts a payment', async ({ page }) => {
  await signIn(page, 'Biller', 'E2E biller');

  // A patient to bill: take one from the claim list.
  await page.goto('/claims');
  const mrn = (await page.getByRole('table').locator('tbody tr').first().locator('.form-hint').innerText()).trim();

  // ---- Create ------------------------------------------------------------------
  await page.getByRole('link', { name: 'New claim' }).click();
  await page.getByLabel('Find the patient').fill(mrn);
  await page.getByRole('button', { name: 'Find patient' }).click();
  await page.getByRole('group', { name: /Choose the patient/ }).getByRole('radio').first().check();

  await page.getByLabel('Provider', { exact: true }).selectOption({ index: 1 });
  const payer = page.getByLabel('Payer', { exact: true });
  if ((await payer.inputValue()) === '') await payer.selectOption({ index: 1 });   // self-pay patients have no primary payer
  await page.getByLabel('First date of service').fill(isoDate(-10));
  await page.getByLabel('Last date of service').fill(isoDate(-10));

  const line = page.getByRole('group', { name: 'Line 1' });
  await line.getByLabel('Date of service').fill(isoDate(-10));
  await line.getByLabel('Procedure code').fill('99213');
  await line.getByLabel('Diagnosis code').fill('E11.9');
  await line.getByLabel('Charge (US$)').fill('150.00');
  await page.getByRole('button', { name: 'Create claim' }).click();

  await expect(page).toHaveURL(/\/claims\/\d+/);
  await expect(page.getByText('The claim was created.')).toBeFocused();
  await expect(page.getByRole('heading', { level: 1, name: /^Claim CLM\d+/ })).toBeVisible();
  await expect(page.locator('.status-badge').first()).toHaveText('Submitted');

  // ---- Deny: the reason is required ---------------------------------------------
  const statusCard = page.locator('.card', { has: page.getByRole('heading', { name: 'Change status' }) });
  await statusCard.getByLabel('New status').selectOption('Denied');
  await statusCard.getByRole('button', { name: 'Change status' }).click();
  await expect(statusCard.getByRole('group', { name: 'There is a problem' })).toBeFocused();

  await statusCard.getByLabel('Denial reason').selectOption({ index: 1 });
  await statusCard.getByRole('button', { name: 'Change status' }).click();
  await expect(page.getByText('The status was changed to Denied.')).toBeFocused();
  await expect(page.locator('.status-badge').first()).toHaveText('Denied');

  // ---- Appeal ------------------------------------------------------------------
  await statusCard.getByLabel('New status').selectOption('Appealed');
  await statusCard.getByLabel('Note (optional)').fill('Medical records attached.');
  await statusCard.getByRole('button', { name: 'Change status' }).click();
  await expect(page.getByText('The status was changed to Appealed.')).toBeFocused();

  // ---- Pay part of it ------------------------------------------------------------
  const paymentCard = page.locator('.card', { has: page.getByRole('heading', { name: 'Post a payment' }) });
  await paymentCard.getByLabel('Payment reference').fill(`E2E-${Date.now()}`);
  await paymentCard.getByLabel('Amount (US$)').fill('100.00');
  await paymentCard.getByLabel('Method').selectOption('EFT');
  await paymentCard.getByRole('button', { name: 'Post payment' }).click();

  await expect(page.locator('.alert-success')).toBeFocused();
  await expect(page.locator('.status-badge').first()).toHaveText('Partially Paid');
  const amounts = page.getByRole('region', { name: 'Amounts' });
  await expect(amounts).toContainText('$100.00');
  await expect(amounts).toContainText('$50.00');

  // The history records every step, oldest first.
  const history = page.getByRole('table', { name: /^Status changes for claim/ });
  await expect(history.locator('tbody tr')).toHaveCount(4);
});

test('a session about to end can be extended from the keyboard', async ({ page }) => {
  await signIn(page, 'Viewer', 'Slow reader');
  await sessionEndsIn(page, 2 * 60_000);

  const warning = page.getByRole('alert').filter({ hasText: 'Your session ends at' });
  await expect(warning).toBeVisible();

  // It stays in view when the page is scrolled to the bottom (once the data has made it long).
  await expect(page.getByRole('heading', { name: 'Claims by status' })).toBeVisible();
  await page.evaluate(() => window.scrollTo(0, document.body.scrollHeight));
  expect(await page.evaluate(() => window.scrollY)).toBeGreaterThan(0);
  await expect(warning).toBeInViewport();
  await page.evaluate(() => window.scrollTo(0, 0));

  // The skip link, then the warning's button: the first stop in the main content.
  await page.keyboard.press('Tab');
  await page.keyboard.press('Enter');
  await page.keyboard.press('Tab');
  await expect(page.getByRole('button', { name: 'Stay signed in' })).toBeFocused();
  await page.keyboard.press('Enter');

  await expect(warning).toHaveCount(0);
  await expect(page.locator('#main-content')).toBeFocused();
  const expiresAt = await page.evaluate(() => JSON.parse(sessionStorage.getItem('healthcare-claims.session')!).expiresAtUtc);
  expect(new Date(expiresAt).getTime() - Date.now()).toBeGreaterThan(50 * 60_000);
  await expect(page.getByText('demo:Slow reader')).toBeVisible();
});

test('when the session runs out the user is sent to sign in', async ({ page }) => {
  await signIn(page);
  await sessionEndsIn(page, 3_000);

  await expect(page).toHaveURL(/\/sign-in\?.*reason=expired/, { timeout: 20_000 });
  await expect(page.getByText('Your session has ended. Sign in again to continue.')).toBeVisible();
});
