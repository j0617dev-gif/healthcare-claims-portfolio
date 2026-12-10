import { expect, test, type Page } from '@playwright/test';
import { expectNoAxeViolations, expectNoHorizontalScroll, sessionEndsIn, signIn, type Role } from './helpers';

/*
 * Every page, checked with axe-core (WCAG 2.1 A/AA rules) once its data has
 * loaded, at desktop width and at 320 CSS pixels (WCAG 1.4.10 Reflow).
 */
interface PageCase {
  name: string;
  role: Role | null; // null: signed out
  open: (page: Page) => Promise<void>;
}

const h1 = (page: Page, name: string | RegExp) => page.getByRole('heading', { level: 1, name });

const cases: PageCase[] = [
  {
    name: 'sign in',
    role: null,
    open: async (page) => {
      await page.goto('/sign-in');
      await expect(h1(page, 'Sign in')).toBeVisible();
    },
  },
  {
    name: 'dashboard',
    role: 'Viewer',
    open: async (page) => {
      await page.goto('/dashboard');
      await expect(page.getByRole('heading', { name: 'Key figures' })).toBeVisible();
    },
  },
  {
    name: 'claim search',
    role: 'Viewer',
    open: async (page) => {
      await page.goto('/claims');
      await expect(page.getByRole('table').getByRole('link').first()).toBeVisible();
    },
  },
  {
    name: 'claim detail with biller actions',
    role: 'Biller',
    open: async (page) => {
      await page.goto('/claims?status=Submitted');
      await page.getByRole('table').getByRole('link').first().click();
      await expect(page.getByRole('heading', { name: 'Post a payment' })).toBeVisible();
    },
  },
  {
    name: 'new claim',
    role: 'Biller',
    open: async (page) => {
      await page.goto('/claims/new');
      await expect(page.getByRole('group', { name: 'Line 1' })).toBeVisible();
    },
  },
  {
    name: 'new claim with errors',
    role: 'Biller',
    open: async (page) => {
      await page.goto('/claims/new');
      await page.getByRole('button', { name: 'Create claim' }).click();
      await expect(page.getByRole('heading', { name: 'There is a problem' })).toBeVisible();
    },
  },
  {
    name: 'denied claims',
    role: 'Viewer',
    open: async (page) => {
      await page.goto('/denials');
      await expect(page.getByRole('table')).toBeVisible();
    },
  },
  {
    name: 'claim aging report',
    role: 'Viewer',
    open: async (page) => {
      await page.goto('/reports/aging');
      await expect(page.getByRole('table')).toBeVisible();
    },
  },
  {
    name: 'monthly revenue report',
    role: 'Viewer',
    open: async (page) => {
      await page.goto('/reports/revenue');
      await expect(page.getByRole('table')).toBeVisible();
    },
  },
  {
    name: 'denial analysis report',
    role: 'Viewer',
    open: async (page) => {
      await page.goto('/reports/denials');
      await expect(page.getByRole('heading', { name: 'Denial reasons for one payer' })).toBeVisible();
      await expect(page.getByRole('table')).toHaveCount(2);
    },
  },
  {
    name: 'import history',
    role: 'Viewer',
    open: async (page) => {
      await page.goto('/imports');
      await expect(page.getByRole('table')).toBeVisible();
    },
  },
  {
    name: 'import run',
    role: 'Viewer',
    open: async (page) => {
      await page.goto('/imports');
      await page.getByRole('table').getByRole('link').first().click();
      await expect(page.getByRole('heading', { name: 'Rejected rows' })).toBeVisible();
    },
  },
  {
    name: 'session ending warning',
    role: 'Viewer',
    open: async (page) => {
      await page.goto('/dashboard');
      await sessionEndsIn(page, 2 * 60_000);
      await expect(page.getByRole('button', { name: 'Stay signed in' })).toBeVisible();
      await expect(page.getByRole('heading', { name: 'Key figures' })).toBeVisible();
    },
  },
  {
    name: 'not allowed',
    role: 'Viewer',
    open: async (page) => {
      await page.goto('/claims/new');
      await expect(h1(page, 'You cannot do this with your role')).toBeVisible();
    },
  },
  {
    name: 'page not found',
    role: 'Viewer',
    open: async (page) => {
      await page.goto('/no-such-page');
      await expect(h1(page, 'Page not found')).toBeVisible();
    },
  },
];

for (const c of cases) {
  test.describe(c.name, () => {
    test.beforeEach(async ({ page }) => {
      if (c.role) await signIn(page, c.role);
    });

    test('has no axe violations', async ({ page }) => {
      await c.open(page);
      await expectNoAxeViolations(page);
    });

    test('reflows at 320 pixels wide', async ({ page }) => {
      await page.setViewportSize({ width: 320, height: 640 });
      await c.open(page);
      await expectNoHorizontalScroll(page);
      await expectNoAxeViolations(page);
    });
  });
}
