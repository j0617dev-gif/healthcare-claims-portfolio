import { CurrencyPipe, DatePipe, DecimalPipe } from '@angular/common';
import { Component, computed, inject, signal } from '@angular/core';
import { AbstractControl, FormControl, FormGroup, ReactiveFormsModule, ValidationErrors, Validators } from '@angular/forms';
import { forkJoin } from 'rxjs';
import { Api } from '../../core/api';
import { DenialsByPayer, DenialsByReason, Lookups } from '../../core/models';
import { Announcer } from '../../core/page';
import { Problem, toProblem } from '../../core/problem';
import { FormErrors, todayIso } from '../../shared/forms';
import { ErrorSummary, ProblemAlert } from '../../shared/ui';
import { PayerPicker, Pct, ReportNav, payerScope, percent } from './report-parts';

function dateOrder(group: AbstractControl): ValidationErrors | null {
  const from = group.get('fromDate')?.value as string;
  const to = group.get('toDate')?.value as string;
  return from && to && from > to ? { order: true } : null;
}

/** Denial, appeal overturn and recovery rates by payer, and denial reasons. Same procedure as the SSRS Denial Analysis report. */
@Component({
  selector: 'app-denial-report-page',
  imports: [CurrencyPipe, DatePipe, DecimalPipe, ReactiveFormsModule, ErrorSummary, PayerPicker, Pct, ProblemAlert, ReportNav],
  templateUrl: './denial-report.html',
})
export class DenialReportPage {
  private readonly api = inject(Api);
  private readonly announcer = inject(Announcer);

  protected readonly lookups = signal<Lookups | null>(null);
  protected readonly payerIds = signal<number[]>([]);
  protected readonly byPayer = signal<DenialsByPayer[] | null>(null);
  protected readonly byReason = signal<DenialsByReason[]>([]);
  protected readonly ran = signal<{ fromDate: string; toDate: string; scope: string } | null>(null);
  protected readonly loading = signal(false);
  protected readonly problem = signal<Problem | null>(null);
  protected readonly orderError = signal(false);

  /** The payer whose denial reasons are shown. */
  protected readonly reasonPayerId = signal<number | null>(null);
  protected readonly reasons = computed(() =>
    this.byReason()
      .filter((r) => r.payerId === this.reasonPayerId())
      .sort((a, b) => a.reasonRankForPayer - b.reasonRankForPayer),
  );
  protected readonly reasonPayerName = computed(() => this.byPayer()?.find((p) => p.payerId === this.reasonPayerId())?.payerName ?? '');

  protected readonly form = new FormGroup(
    {
      fromDate: new FormControl(`${new Date().getFullYear()}-01-01`, { nonNullable: true, validators: [Validators.required] }),
      toDate: new FormControl(todayIso(), { nonNullable: true, validators: [Validators.required] }),
    },
    { validators: dateOrder },
  );
  protected readonly errors = new FormErrors(this.form, {
    fromDate: { required: 'Enter the first submitted date' },
    toDate: { required: 'Enter the last submitted date' },
  });

  protected readonly totals = computed(() => {
    const rows = this.byPayer();
    if (!rows) return null;
    const sum = (pick: (r: DenialsByPayer) => number) => rows.reduce((total, r) => total + pick(r), 0);
    const submitted = sum((r) => r.claimsSubmitted);
    const denied = sum((r) => r.claimsDenied);
    const appealed = sum((r) => r.claimsAppealed);
    const overturned = sum((r) => r.appealsOverturned);
    const recovered = sum((r) => r.claimsRecovered);
    // Ratios are recomputed from the totals, never averaged across payers.
    return {
      claimsSubmitted: submitted,
      claimsDenied: denied,
      denialRatePct: percent(denied, submitted),
      deniedCharges: sum((r) => r.deniedCharges),
      claimsAppealed: appealed,
      appealsOverturned: overturned,
      appealOverturnRatePct: percent(overturned, appealed),
      claimsRecovered: recovered,
      denialRecoveryRatePct: percent(recovered, denied),
      stillDenied: sum((r) => r.stillDenied),
      stillDeniedBalance: sum((r) => r.stillDeniedBalance),
    };
  });

  constructor() {
    this.api.lookups().subscribe({ next: (l) => this.lookups.set(l), error: (e: unknown) => this.problem.set(toProblem(e)) });
    this.run();
  }

  protected run(): void {
    this.problem.set(null);
    const fieldsValid = this.errors.check();
    this.orderError.set(!!this.form.errors?.['order']);
    if (this.orderError()) {
      this.errors.summary.set([...this.errors.summary(), { fieldId: 'toDate', message: 'The last date must be the same as or after the first date' }]);
    }
    if (!fieldsValid || this.orderError()) return;

    const { fromDate, toDate } = this.form.getRawValue();
    const filter = { fromDate, toDate, payerIds: this.payerIds() };
    this.loading.set(true);
    forkJoin({ payers: this.api.denialsByPayer(filter), reasons: this.api.denialsByReason(filter) }).subscribe({
      next: ({ payers, reasons }) => {
        // Highest denial rate first, the order the procedure ranks them in.
        const sorted = [...payers].sort((a, b) => a.denialRateRank - b.denialRateRank);
        this.byPayer.set(sorted);
        this.byReason.set(reasons);
        this.reasonPayerId.set(sorted[0]?.payerId ?? null);
        this.ran.set({ fromDate, toDate, scope: payerScope(this.lookups()?.payers, filter.payerIds) });
        this.loading.set(false);
        this.announcer.announce(`Report updated: ${payers.length} payers.`);
      },
      error: (error: unknown) => {
        this.loading.set(false);
        this.problem.set(toProblem(error));
      },
    });
  }

  protected chooseReasonPayer(value: string): void {
    this.reasonPayerId.set(Number(value));
    const count = this.reasons().length;
    this.announcer.announce(`${count} denial reason${count === 1 ? '' : 's'} for ${this.reasonPayerName()}.`);
  }
}
