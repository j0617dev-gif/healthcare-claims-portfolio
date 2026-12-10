import { Component, inject } from '@angular/core';
import { takeUntilDestroyed } from '@angular/core/rxjs-interop';
import { NavigationEnd, Router, RouterLink, RouterLinkActive, RouterOutlet } from '@angular/router';
import { filter } from 'rxjs';
import { Api } from './core/api';
import { Auth } from './core/auth';
import { Announcer } from './core/page';
import { SessionWarning } from './core/session-warning';

@Component({
  selector: 'app-root',
  imports: [RouterOutlet, RouterLink, RouterLinkActive, SessionWarning],
  templateUrl: './app.html',
})
export class App {
  protected readonly auth = inject(Auth);
  protected readonly announcer = inject(Announcer);
  private readonly router = inject(Router);
  private readonly api = inject(Api);

  protected readonly navItems = [
    { path: '/dashboard', label: 'Dashboard' },
    { path: '/claims', label: 'Claims' },
    { path: '/denials', label: 'Denials' },
    { path: '/reports', label: 'Reports' },
    { path: '/imports', label: 'Imports' },
  ];

  constructor() {
    // In a single-page app the browser does not announce a new page. After each
    // navigation to a different page (not just new query parameters, such as the
    // next page of results), move focus to the page's h1 so screen readers read
    // it and keyboard users start from the top of the new content.
    let previousPath: string | null = null;   // null until the first page has loaded
    this.router.events
      .pipe(
        filter((event): event is NavigationEnd => event instanceof NavigationEnd),
        takeUntilDestroyed(),
      )
      .subscribe((event) => {
        const path = this.path(event.urlAfterRedirects);
        if (path === previousPath) return;
        const isFirstPage = previousPath === null;
        previousPath = path;
        // On the first page the browser starts at the top already, so the skip
        // link stays the first Tab stop.
        if (isFirstPage) return;
        setTimeout(() => {
          const target = document.querySelector<HTMLElement>('main h1') ?? document.getElementById('main-content');
          target?.focus();
        });
      });
  }

  protected signOut(): void {
    this.auth.signOut();
    this.api.clearCache();
    this.announcer.announce('Signed out.');
    void this.router.navigate(['/sign-in']);
  }

  protected skipToMain(event: Event): void {
    event.preventDefault();   // a #fragment link would make the router navigate
    document.getElementById('main-content')?.focus();
  }

  private path(url: string): string {
    return url.split(/[?#]/)[0];
  }
}
