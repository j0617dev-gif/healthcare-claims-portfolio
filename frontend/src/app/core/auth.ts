import { HttpClient, HttpErrorResponse, HttpInterceptorFn } from '@angular/common/http';
import { Injectable, computed, inject, signal } from '@angular/core';
import { CanActivateFn, Router } from '@angular/router';
import { Observable, catchError, map, throwError } from 'rxjs';
import { Role } from './models';

interface Session {
  accessToken: string;
  expiresAtUtc: string;
  userName: string;
  role: Role;
  /** The name as typed at sign-in (the API returns it with a "demo:" prefix), used to renew. */
  signInName: string;
}

const storageKey = 'healthcare-claims.session';

/**
 * The signed-in user. The demo API issues a token for a chosen role
 * (POST /api/demo-auth/token, Development only). A real deployment would sign in
 * through an identity provider instead; the rest of the app would not change,
 * because it only needs a bearer token and the role.
 *
 * The token is kept in sessionStorage: it survives a page reload but not closing
 * the tab, and it is not sent automatically like a cookie (so no CSRF exposure).
 * Script injection could still read it, which is one reason the app never renders
 * raw HTML.
 */
@Injectable({ providedIn: 'root' })
export class Auth {
  private readonly http = inject(HttpClient);
  private readonly session = signal<Session | null>(readSession());

  readonly userName = computed(() => this.session()?.userName ?? null);
  readonly role = computed(() => this.session()?.role ?? null);
  readonly canWrite = computed(() => this.session()?.role === 'ClaimsBiller');
  readonly isSignedIn = computed(() => this.session() !== null);
  readonly expiresAt = computed(() => {
    const session = this.session();
    return session ? new Date(session.expiresAtUtc) : null;
  });

  /** The token, or null when there is none or it has expired. */
  token(): string | null {
    const session = this.session();
    if (!session) return null;
    if (new Date(session.expiresAtUtc).getTime() <= Date.now()) {
      this.signOut();
      return null;
    }
    return session.accessToken;
  }

  signIn(userName: string, role: Role): Observable<void> {
    return this.http.post<Omit<Session, 'signInName'>>('/api/demo-auth/token', { userName, role }).pipe(
      map((response) => {
        const session: Session = { ...response, signInName: userName };
        sessionStorage.setItem(storageKey, JSON.stringify(session));
        this.session.set(session);
      }),
    );
  }

  /**
   * A new token for the same user and role, so people can extend their session
   * (WCAG 2.2.1). With an identity provider this would be a token refresh.
   */
  renew(): Observable<void> {
    const session = this.session();
    return session ? this.signIn(session.signInName, session.role) : throwError(() => new Error('Not signed in.'));
  }

  signOut(): void {
    sessionStorage.removeItem(storageKey);
    this.session.set(null);
  }
}

function readSession(): Session | null {
  try {
    const stored = sessionStorage.getItem(storageKey);
    return stored ? (JSON.parse(stored) as Session) : null;
  } catch {
    return null;
  }
}

/** Adds the bearer token to API calls. A 401 means the session ended: sign out and go to sign-in. */
export const authInterceptor: HttpInterceptorFn = (request, next) => {
  const auth = inject(Auth);
  const router = inject(Router);
  const isSignInCall = request.url.startsWith('/api/demo-auth/');
  const token = isSignInCall ? null : auth.token();

  const authorized = token ? request.clone({ setHeaders: { Authorization: `Bearer ${token}` } }) : request;

  return next(authorized).pipe(
    catchError((error: unknown) => {
      if (error instanceof HttpErrorResponse && error.status === 401 && !isSignInCall) {
        auth.signOut();
        void router.navigate(['/sign-in'], { queryParams: { returnUrl: router.url, reason: 'expired' } });
      }
      return throwError(() => error);
    }),
  );
};

/** Pages that need a signed-in user. */
export const signedInGuard: CanActivateFn = (_route, state) => {
  const auth = inject(Auth);
  return auth.token() ? true : inject(Router).createUrlTree(['/sign-in'], { queryParams: { returnUrl: state.url } });
};

/** Pages that change data: billers only. The API enforces the same rule. */
export const billerGuard: CanActivateFn = () => {
  const auth = inject(Auth);
  return auth.canWrite() ? true : inject(Router).createUrlTree(['/not-allowed']);
};
