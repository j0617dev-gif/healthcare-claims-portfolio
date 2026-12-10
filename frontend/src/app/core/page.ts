import { Injectable, inject, signal } from '@angular/core';
import { Title } from '@angular/platform-browser';
import { RouterStateSnapshot, TitleStrategy } from '@angular/router';

export const siteName = 'Healthcare Claims (demo)';

/** Every page title names the page first, then the site (WCAG 2.4.2). */
@Injectable({ providedIn: 'root' })
export class PageTitleStrategy extends TitleStrategy {
  private readonly title = inject(Title);

  override updateTitle(snapshot: RouterStateSnapshot): void {
    const page = this.buildTitle(snapshot);
    this.title.setTitle(page ? `${page} | ${siteName}` : siteName);
  }
}

/**
 * Messages for screen reader users about changes they cannot see happen, such
 * as "25 claims found" after a search. The app shell renders `message` in a
 * polite live region that is present from the start (regions added later are
 * often not announced).
 */
@Injectable({ providedIn: 'root' })
export class Announcer {
  readonly message = signal('');

  announce(text: string): void {
    // Clear first, so the same text twice in a row is announced again.
    this.message.set('');
    setTimeout(() => this.message.set(text), 100);
  }
}

/** Moves keyboard focus to an element by id, for links in error summaries. */
export function focusById(id: string): void {
  const element = document.getElementById(id);
  if (element) {
    element.focus();
    element.scrollIntoView({ block: 'center' });
  }
}
