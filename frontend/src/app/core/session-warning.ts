import { DatePipe } from '@angular/common';
import { Component, DestroyRef, computed, inject, signal } from '@angular/core';
import { Router } from '@angular/router';
import { Auth } from './auth';
import { Announcer } from './page';

/** How long before the session ends the warning appears. */
export const warnBeforeMs = 5 * 60_000;
const tickMs = 5_000;

/**
 * Warns before the sign-in session ends and lets the user extend it with one
 * button (WCAG 2.2.1 Timing Adjustable). It sits at the top of the main content,
 * so it is the first Tab stop after the skip link, and stays in view while the page
 * scrolls (sticky-top). role="alert" reads it out once when it appears. When the time runs out the user is signed out and sent to
 * the sign-in page, which explains what happened and returns them afterwards.
 */
@Component({
  selector: 'app-session-warning',
  imports: [DatePipe],
  template: `
    @if (endsAt(); as endsAt) {
      <div role="alert" class="alert alert-warning sticky-top d-flex flex-wrap align-items-center gap-3">
        <span>
          Your session ends at {{ endsAt | date: 'shortTime' }}. Changes you have not saved will be lost.
        </span>
        <button type="button" class="btn btn-sm btn-dark" (click)="stay()" [disabled]="busy()">Stay signed in</button>
      </div>
    }
    @if (failed()) {
      <div role="alert" class="alert alert-danger">
        Your session could not be extended. Save your work if you can, then sign in again.
      </div>
    }
  `,
})
export class SessionWarning {
  private readonly auth = inject(Auth);
  private readonly router = inject(Router);
  private readonly announcer = inject(Announcer);
  private readonly now = signal(Date.now());

  protected readonly busy = signal(false);
  protected readonly failed = signal(false);

  /** The end time while the warning should show, otherwise null. */
  protected readonly endsAt = computed(() => {
    const expiresAt = this.auth.expiresAt();
    if (!expiresAt) return null;
    const left = expiresAt.getTime() - this.now();
    return left > 0 && left <= warnBeforeMs ? expiresAt : null;
  });

  constructor() {
    const timer = setInterval(() => {
      this.now.set(Date.now());
      const expiresAt = this.auth.expiresAt();
      if (expiresAt && expiresAt.getTime() <= Date.now()) {
        this.auth.signOut();
        void this.router.navigate(['/sign-in'], { queryParams: { returnUrl: this.router.url, reason: 'expired' } });
      }
    }, tickMs);
    inject(DestroyRef).onDestroy(() => clearInterval(timer));
  }

  protected stay(): void {
    this.busy.set(true);
    this.failed.set(false);
    this.auth.renew().subscribe({
      next: () => {
        this.busy.set(false);
        // The button disappears with the warning: put focus somewhere sensible.
        document.getElementById('main-content')?.focus();
        const until = this.auth.expiresAt()?.toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
        this.announcer.announce(`You are signed in until ${until}.`);
      },
      error: () => {
        this.busy.set(false);
        this.failed.set(true);
      },
    });
  }
}
