import { expect, test } from '@playwright/test';
import { signIn } from './helpers';

/*
 * Keyboard and focus behaviour that axe cannot check: where focus goes, and
 * whether it can be seen.
 */

test('sign in with the keyboard alone', async ({ page }) => {
  await page.goto('/sign-in');
  await page.getByLabel('Your name').focus();
  await page.keyboard.type('Keyboard user');
  await page.keyboard.press('Tab');                // into the role radio group
  await page.keyboard.press('Space');              // choose the first role (Viewer)
  await expect(page.getByRole('radio', { name: /^Viewer/ })).toBeChecked();
  await page.keyboard.press('ArrowDown');          // arrow keys move within one radio group
  await expect(page.getByRole('radio', { name: /^Biller/ })).toBeChecked();
  await page.keyboard.press('Tab');                // one Tab stop per group: on to the button
  await expect(page.getByRole('button', { name: 'Sign in' })).toBeFocused();
  await page.keyboard.press('Enter');
  await expect(page.getByRole('heading', { level: 1, name: 'Dashboard' })).toBeVisible();
  await expect(page.getByText('(Biller)')).toBeVisible();
});

test('the skip link is the first stop and moves focus to the main content', async ({ page }) => {
  await signIn(page);
  await page.goto('/claims');
  await expect(page.getByRole('table')).toBeVisible();

  await page.keyboard.press('Tab');
  const skip = page.getByRole('link', { name: 'Skip to main content' });
  await expect(skip).toBeFocused();
  await expect(skip).toBeInViewport();             // hidden until focused, then shown

  await page.keyboard.press('Enter');
  await expect(page.locator('#main-content')).toBeFocused();
});

test('focus is visible on links, buttons and form fields', async ({ page }) => {
  await signIn(page);
  await page.goto('/dashboard');                   // a fresh load: Tab starts at the top
  await expect(page.getByRole('heading', { name: 'Key figures' })).toBeVisible();

  // The skip link, the site name, the Sign out button, then the main navigation.
  for (const name of ['Skip to main content', 'Healthcare Claims', 'Sign out', 'Dashboard']) {
    await page.keyboard.press('Tab');
    const focused = page.locator(':focus');
    await expect(focused).toHaveAccessibleName(name);
    const outline = await focused.evaluate((el) => {
      const style = getComputedStyle(el);
      return { style: style.outlineStyle, width: parseFloat(style.outlineWidth) };
    });
    expect(outline.style, `outline on "${name}"`).not.toBe('none');
    expect(outline.width, `outline width on "${name}"`).toBeGreaterThanOrEqual(2);
  }

  // Form controls too: Bootstrap's own focus style is only a faint glow.
  await page.goto('/claims');
  for (const label of ['Claim number', 'Payer']) {
    await page.getByLabel(label, { exact: true }).focus();
    const outline = await page.getByLabel(label, { exact: true }).evaluate((el) => getComputedStyle(el).outlineStyle);
    expect(outline, `outline on the "${label}" field`).not.toBe('none');
  }
});

test('moving to another page focuses its heading and updates the title', async ({ page }) => {
  await signIn(page);
  await page.getByRole('navigation', { name: 'Main' }).getByRole('link', { name: 'Denials' }).click();

  await expect(page.getByRole('heading', { level: 1, name: 'Denied claims' })).toBeFocused();
  await expect(page).toHaveTitle('Denied claims | Healthcare Claims (demo)');
  await expect(page.getByRole('link', { name: 'Denials' })).toHaveAttribute('aria-current', 'page');
});

test('the error summary takes focus and its links lead to the fields', async ({ page }) => {
  await signIn(page, 'Biller');
  await page.goto('/claims/new');
  await page.getByRole('button', { name: 'Create claim' }).click();

  const summary = page.getByRole('group', { name: 'There is a problem' });
  await expect(summary).toBeFocused();
  await summary.getByRole('link', { name: 'Choose the provider' }).click();
  await expect(page.getByLabel('Provider', { exact: true })).toBeFocused();
  await expect(page.getByLabel('Provider', { exact: true })).toHaveAttribute('aria-invalid', 'true');
});

test('sortable columns are buttons that report the sort order', async ({ page }) => {
  await signIn(page);
  await page.goto('/claims');
  const header = page.getByRole('columnheader', { name: 'Claim', exact: true });
  await expect(header).not.toHaveAttribute('aria-sort');

  await header.getByRole('button').click();
  await expect(header).toHaveAttribute('aria-sort', 'ascending');
  await expect(page).toHaveURL(/sort=ClaimNumber/);

  await header.getByRole('button').press('Enter');
  await expect(header).toHaveAttribute('aria-sort', 'descending');
});
