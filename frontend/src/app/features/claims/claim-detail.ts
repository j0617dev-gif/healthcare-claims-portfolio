import { CurrencyPipe, DatePipe } from '@angular/common';
import { Component, ElementRef, OnInit, afterRenderEffect, computed, inject, input, numberAttribute, signal, viewChild } from '@angular/core';
import { takeUntilDestroyed } from '@angular/core/rxjs-interop';
import { AbstractControl, FormControl, FormGroup, ReactiveFormsModule, ValidationErrors, Validators } from '@angular/forms';
import { Title } from '@angular/platform-browser';
import { RouterLink } from '@angular/router';
import { Api } from '../../core/api';
import { Auth } from '../../core/auth';
import { ClaimDetail, Lookups } from '../../core/models';
import { siteName } from '../../core/page';
import { Problem, toProblem } from '../../core/problem';
import { FormErrors, moneyPattern, parseMoney, todayIso } from '../../shared/forms';
import { ErrorSummary, ProblemAlert, StatusBadge } from '../../shared/ui';

/** Money greater than zero. */
function positiveMoney(control: AbstractControl): ValidationErrors | null {
  const value = parseMoney(control.value as string);
  return control.value && value !== null && value <= 0 ? { positive: true } : null;
}

/** A yyyy-MM-dd date that is not after today. */
function notInFuture(control: AbstractControl): ValidationErrors | null {
  return control.value && (control.value as string) > todayIso() ? { future: true } : null;
}

@Component({
  selector: 'app-claim-detail-page',
  imports: [CurrencyPipe, DatePipe, ReactiveFormsModule, RouterLink, ErrorSummary, ProblemAlert, StatusBadge],
  templateUrl: './claim-detail.html',
})
export class ClaimDetailPage implements OnInit {
  private readonly api = inject(Api);
  private readonly title = inject(Title);
  protected readonly auth = inject(Auth);

  /** Route parameter and query parameter (bound by the router). */
  readonly claimId = input.required({ transform: numberAttribute });
  readonly created = input<string>();

  protected readonly detail = signal<ClaimDetail | null>(null);
  protected readonly lookups = signal<Lookups | null>(null);
  protected readonly loadProblem = signal<Problem | null>(null);

  /** The last action's outcome, shown at the top of the actions section and focused. */
  protected readonly outcome = signal<string | null>(null);
  private readonly outcomeBox = viewChild<ElementRef<HTMLElement>>('outcomeBox');

  protected readonly claim = computed(() => this.detail()?.claim ?? null);
  protected readonly lineTotal = computed(() => this.detail()?.lines.reduce((sum, l) => sum + l.chargeAmount, 0) ?? 0);
  protected readonly history = computed(() =>
    [...(this.detail()?.statusHistory ?? [])].sort((a, b) => a.claimStatusHistoryId - b.claimStatusHistoryId),
  );

  /** Status changes allowed by hand from the current status (from the database's transition table). */
  protected readonly allowedStatuses = computed(() => {
    const claim = this.claim();
    return this.lookups()?.statusTransitions.filter((t) => t.fromStatusCode === claim?.statusCode) ?? [];
  });
  protected readonly denialReasons = computed(() => this.lookups()?.adjustmentReasons.filter((r) => r.isDenial) ?? []);
  protected readonly adjustmentReasons = computed(() => this.lookups()?.adjustmentReasons.filter((r) => !r.isDenial) ?? []);
  protected readonly canPostPayment = computed(() => {
    const claim = this.claim();
    return !!claim && claim.isOpen && claim.balanceAmount > 0;
  });

  // ---- Change status ---------------------------------------------------------
  protected readonly statusForm = new FormGroup({
    newStatusCode: new FormControl('', { nonNullable: true, validators: [Validators.required] }),
    denialReasonCode: new FormControl('', { nonNullable: true }),
    note: new FormControl('', { nonNullable: true, validators: [Validators.maxLength(500)] }),
  });
  protected readonly statusErrors = new FormErrors(this.statusForm, {
    newStatusCode: { required: 'Choose the new status' },
    denialReasonCode: { required: 'Choose the denial reason' },
    note: { maxlength: 'The note must be 500 characters or fewer' },
  });
  protected readonly statusProblem = signal<Problem | null>(null);
  protected readonly statusBusy = signal(false);

  // ---- Post payment ---------------------------------------------------------
  protected readonly paymentForm = new FormGroup({
    paymentReference: new FormControl('', { nonNullable: true, validators: [Validators.required, Validators.maxLength(30)] }),
    paymentDate: new FormControl(todayIso(), { nonNullable: true, validators: [Validators.required, notInFuture] }),
    amount: new FormControl('', { nonNullable: true, validators: [Validators.required, Validators.pattern(moneyPattern), positiveMoney] }),
    paymentMethod: new FormControl('', { nonNullable: true, validators: [Validators.required] }),
    paymentSource: new FormControl('Payer', { nonNullable: true }),
    adjustmentAmount: new FormControl('', { nonNullable: true, validators: [Validators.pattern(moneyPattern)] }),
    adjustmentReasonCode: new FormControl('', { nonNullable: true }),
  });
  protected readonly paymentErrors = new FormErrors(
    this.paymentForm,
    {
      paymentReference: { required: 'Enter the payment reference', maxlength: 'The payment reference must be 30 characters or fewer' },
      paymentDate: { required: 'Enter the payment date', future: 'The payment date cannot be in the future' },
      amount: {
        required: 'Enter the payment amount',
        pattern: 'Enter the payment amount as a number, like 125 or 125.50',
        positive: 'The payment amount must be more than zero',
      },
      paymentMethod: { required: 'Choose the payment method' },
      adjustmentAmount: { pattern: 'Enter the adjustment as a number, like 20 or 20.00' },
      adjustmentReasonCode: { required: 'Choose the adjustment reason, or clear the adjustment amount' },
    },
    { paymentSource: 'paymentSource-payer' },
  );
  protected readonly paymentProblem = signal<Problem | null>(null);
  protected readonly paymentBusy = signal(false);

  constructor() {
    this.api.lookups().subscribe({ next: (l) => this.lookups.set(l), error: (e: unknown) => this.loadProblem.set(toProblem(e)) });

    // Conditional rules: a denial needs a reason; an adjustment amount needs a reason code.
    this.statusForm.controls.newStatusCode.valueChanges.pipe(takeUntilDestroyed()).subscribe((status) => {
      const reason = this.statusForm.controls.denialReasonCode;
      reason.setValidators(status === 'Denied' ? [Validators.required] : []);
      if (status !== 'Denied') reason.setValue('');
      reason.updateValueAndValidity();
    });
    this.paymentForm.controls.adjustmentAmount.valueChanges.pipe(takeUntilDestroyed()).subscribe((amount) => {
      const reason = this.paymentForm.controls.adjustmentReasonCode;
      reason.setValidators(amount.trim() ? [Validators.required] : []);
      reason.updateValueAndValidity();
    });

    // Move focus to a new outcome message so it is read out.
    afterRenderEffect(() => {
      if (this.outcome()) this.outcomeBox()?.nativeElement.focus();
    });
  }

  // Inputs are set by now. (The app never links from one claim straight to another,
  // so the page does not need to react to claimId changing while it is shown.)
  ngOnInit(): void {
    if (this.created()) this.outcome.set('The claim was created.');
    this.load();
  }

  protected load(): void {
    this.loadProblem.set(null);
    this.api.getClaim(this.claimId()).subscribe({
      next: (detail) => {
        this.detail.set(detail);
        this.title.setTitle(`Claim ${detail.claim.claimNumber} | ${siteName}`);
      },
      error: (error: unknown) => this.loadProblem.set(toProblem(error)),
    });
  }

  protected changeStatus(): void {
    const claim = this.claim();
    if (!claim || this.statusBusy()) return;
    this.statusProblem.set(null);
    if (!this.statusErrors.check()) return;

    const value = this.statusForm.getRawValue();
    const statusName = this.allowedStatuses().find((s) => s.toStatusCode === value.newStatusCode)?.toStatusName ?? value.newStatusCode;
    this.statusBusy.set(true);
    this.api
      .updateStatus(claim.claimId, {
        newStatusCode: value.newStatusCode,
        denialReasonCode: value.newStatusCode === 'Denied' ? value.denialReasonCode : null,
        note: value.note.trim() || null,
        rowVersion: claim.rowVersion,
      })
      .subscribe({
        next: () => {
          this.statusBusy.set(false);
          this.statusForm.reset();
          this.statusErrors.reset();
          this.outcome.set(`The status was changed to ${statusName}.`);
          this.load();
        },
        error: (error: unknown) => {
          this.statusBusy.set(false);
          const problem = toProblem(error);
          this.statusProblem.set(problem);
          if (problem.status === 400) this.statusErrors.showServerErrors(problem.fieldErrors);
        },
      });
  }

  protected postPayment(): void {
    const claim = this.claim();
    if (!claim || this.paymentBusy()) return;
    this.paymentProblem.set(null);
    if (!this.paymentErrors.check()) return;

    const value = this.paymentForm.getRawValue();
    const amount = parseMoney(value.amount)!;
    this.paymentBusy.set(true);
    this.api
      .postPayment(claim.claimId, {
        paymentReference: value.paymentReference.trim(),
        paymentDate: value.paymentDate,
        amount,
        paymentMethod: value.paymentMethod,
        paymentSource: value.paymentSource,
        adjustmentAmount: parseMoney(value.adjustmentAmount),
        adjustmentReasonCode: value.adjustmentReasonCode || null,
      })
      .subscribe({
        next: (result) => {
          this.paymentBusy.set(false);
          this.paymentForm.reset();
          this.paymentErrors.reset();
          const status = this.lookups()?.statuses.find((s) => s.statusCode === result.newStatusCode)?.displayName ?? result.newStatusCode;
          const money = new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD' });
          this.outcome.set(
            `A payment of ${money.format(amount)} was posted. The balance is now ${money.format(result.newBalance)} and the status is ${status}.`,
          );
          this.load();
        },
        error: (error: unknown) => {
          this.paymentBusy.set(false);
          const problem = toProblem(error);
          this.paymentProblem.set(problem);
          if (problem.status === 400) this.paymentErrors.showServerErrors(problem.fieldErrors);
        },
      });
  }
}
