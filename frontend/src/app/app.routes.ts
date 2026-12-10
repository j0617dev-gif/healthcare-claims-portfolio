import { Routes } from '@angular/router';
import { billerGuard, signedInGuard } from './core/auth';

// Each page is loaded when first visited. `title` becomes "<title> | Healthcare Claims (demo)".
export const routes: Routes = [
  { path: '', pathMatch: 'full', redirectTo: 'dashboard' },
  {
    path: 'sign-in',
    title: 'Sign in',
    loadComponent: () => import('./features/sign-in/sign-in').then((m) => m.SignInPage),
  },
  {
    path: '',
    canActivate: [signedInGuard],
    children: [
      {
        path: 'dashboard',
        title: 'Dashboard',
        loadComponent: () => import('./features/dashboard/dashboard').then((m) => m.DashboardPage),
      },
      {
        path: 'claims',
        title: 'Claims',
        loadComponent: () => import('./features/claims/claim-search').then((m) => m.ClaimSearchPage),
      },
      {
        path: 'claims/new',
        title: 'New claim',
        canActivate: [billerGuard],
        loadComponent: () => import('./features/claims/new-claim').then((m) => m.NewClaimPage),
      },
      {
        path: 'claims/:claimId',
        title: 'Claim',
        loadComponent: () => import('./features/claims/claim-detail').then((m) => m.ClaimDetailPage),
      },
      {
        path: 'denials',
        title: 'Denied claims',
        loadComponent: () => import('./features/denials/denials').then((m) => m.DenialsPage),
      },
      { path: 'reports', pathMatch: 'full', redirectTo: 'reports/aging' },
      {
        path: 'reports/aging',
        title: 'Claim aging report',
        loadComponent: () => import('./features/reports/aging-report').then((m) => m.AgingReportPage),
      },
      {
        path: 'reports/revenue',
        title: 'Monthly revenue report',
        loadComponent: () => import('./features/reports/revenue-report').then((m) => m.RevenueReportPage),
      },
      {
        path: 'reports/denials',
        title: 'Denial analysis report',
        loadComponent: () => import('./features/reports/denial-report').then((m) => m.DenialReportPage),
      },
      {
        path: 'imports',
        title: 'Import history',
        loadComponent: () => import('./features/imports/imports').then((m) => m.ImportsPage),
      },
      {
        path: 'imports/:importLogId',
        title: 'Import run',
        loadComponent: () => import('./features/imports/import-run').then((m) => m.ImportRunPage),
      },
      {
        path: 'not-allowed',
        title: 'Not allowed',
        loadComponent: () => import('./features/misc/pages').then((m) => m.NotAllowedPage),
      },
    ],
  },
  {
    path: '**',
    title: 'Page not found',
    loadComponent: () => import('./features/misc/pages').then((m) => m.NotFoundPage),
  },
];
