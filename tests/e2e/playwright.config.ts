import { defineConfig, devices } from '@playwright/test';
import { randomBytes } from 'node:crypto';
import path from 'node:path';

/*
 * Browser tests: page checks with axe-core, keyboard behaviour, and the biller
 * workflows. Playwright starts its own API and Angular dev server on ports of
 * their own, against the throwaway database named in E2E_CONNECTION
 * (Run-E2eTests.ps1 creates it), so the tests never write to the development
 * database and never reuse a server that might point at it.
 */
const repo = path.resolve(__dirname, '..', '..');
const apiUrl = 'http://localhost:5199';
const webUrl = 'http://localhost:4299';

const connection = process.env['E2E_CONNECTION'] ?? '';
const database = /(?:^|;)\s*(?:Database|Initial Catalog)\s*=\s*([^;]+)/i.exec(connection)?.[1]?.trim() ?? '';
if (!database.includes('Test')) {
  throw new Error(
    'E2E_CONNECTION must be a connection string for a database whose name contains "Test". ' +
      'tests/e2e/Run-E2eTests.ps1 creates one and sets it.',
  );
}

export default defineConfig({
  testDir: './tests',
  forbidOnly: !!process.env['CI'],
  retries: 0,
  workers: 2,
  timeout: 60_000,
  expect: { timeout: 10_000 },
  reporter: process.env['CI']
    ? [['list'], ['junit', { outputFile: 'results/junit.xml' }], ['html', { open: 'never' }]]
    : [['list'], ['html', { open: 'never' }]],
  use: {
    baseURL: webUrl,
    trace: 'retain-on-failure',
    screenshot: 'only-on-failure',
  },
  projects: [{ name: 'chromium', use: { ...devices['Desktop Chrome'] } }],
  webServer: [
    {
      // The API in its Development environment (demo sign-in on), with a signing
      // key made up for this run only.
      command: `"${process.env['DOTNET'] ?? 'dotnet'}" run --no-launch-profile --urls ${apiUrl}`,
      cwd: path.join(repo, 'backend', 'HealthcareClaims.Api'),
      url: `${apiUrl}/health`,
      env: {
        ...process.env,
        ASPNETCORE_ENVIRONMENT: 'Development',
        ConnectionStrings__HealthcareClaims: connection,
        Jwt__SigningKey: randomBytes(48).toString('base64'),
        DOTNET_NOLOGO: '1',
      } as Record<string, string>,
      reuseExistingServer: false,
      timeout: 180_000,
    },
    {
      command: `npx ng serve --port 4299`,
      cwd: path.join(repo, 'frontend'),
      url: webUrl,
      env: { ...process.env, API_PROXY_TARGET: apiUrl, NG_CLI_ANALYTICS: 'false' } as Record<string, string>,
      reuseExistingServer: false,
      timeout: 180_000,
    },
  ],
});
