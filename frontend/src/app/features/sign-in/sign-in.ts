import { Component, inject, input, signal } from '@angular/core';
import { FormControl, FormGroup, ReactiveFormsModule, Validators } from '@angular/forms';
import { Router } from '@angular/router';
import { Auth } from '../../core/auth';
import { Role } from '../../core/models';
import { Announcer } from '../../core/page';
import { Problem, toProblem } from '../../core/problem';
import { FormErrors } from '../../shared/forms';
import { ErrorSummary, ProblemAlert } from '../../shared/ui';

@Component({
  selector: 'app-sign-in-page',
  imports: [ReactiveFormsModule, ErrorSummary, ProblemAlert],
  templateUrl: './sign-in.html',
})
export class SignInPage {
  private readonly auth = inject(Auth);
  private readonly router = inject(Router);
  private readonly announcer = inject(Announcer);

  /** Query parameters (bound by the router). */
  readonly returnUrl = input<string>();
  readonly reason = input<string>();

  protected readonly form = new FormGroup({
    userName: new FormControl('', {
      nonNullable: true,
      validators: [Validators.required, Validators.minLength(2), Validators.maxLength(50), Validators.pattern(/^[A-Za-z0-9._ -]+$/)],
    }),
    role: new FormControl<Role | ''>('', { nonNullable: true, validators: [Validators.required] }),
  });

  protected readonly errors = new FormErrors(
    this.form,
    {
      userName: {
        required: 'Enter your name',
        minlength: 'Your name must be at least 2 characters',
        maxlength: 'Your name must be 50 characters or fewer',
        pattern: 'Your name can only contain letters, numbers, spaces, dots, dashes and underscores',
      },
      role: { required: 'Choose a role' },
    },
    { role: 'role-viewer' },
  );

  protected readonly busy = signal(false);
  protected readonly problem = signal<Problem | null>(null);

  protected submit(): void {
    if (this.busy()) return;
    this.problem.set(null);
    if (!this.errors.check()) return;

    const { userName, role } = this.form.getRawValue();
    this.busy.set(true);
    this.auth.signIn(userName.trim(), role as Role).subscribe({
      next: () => {
        this.announcer.announce(`Signed in as ${role === 'ClaimsBiller' ? 'a biller' : 'a viewer'}.`);
        void this.router.navigateByUrl(this.safeReturnUrl());
      },
      error: (error: unknown) => {
        this.busy.set(false);
        const problem = toProblem(error);
        if (problem.status === 404) {
          problem.message = 'Demo sign-in is not available. It works only when the API runs in the Development environment.';
        }
        this.problem.set(problem);
      },
    });
  }

  /** Only paths inside this app, so a link cannot send a user elsewhere after signing in. */
  private safeReturnUrl(): string {
    const url = this.returnUrl();
    return url && url.startsWith('/') && !url.startsWith('//') && !url.startsWith('/sign-in') ? url : '/dashboard';
  }
}
