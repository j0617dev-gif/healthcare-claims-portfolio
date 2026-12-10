import { CurrencyPipe, DatePipe, DecimalPipe } from '@angular/common';
import { Component, computed, inject, signal } from '@angular/core';
import { FormControl, FormGroup, ReactiveFormsModule, Validators } from '@angular/forms';
import { Api } from '../../core/api';
import { AgingRow, Lookups } from '../../core/models';
import { Announcer } from '../../core/page';
import { Problem, toProblem } from '../../core/problem';
import { FormErrors, todayIso } from '../../shared/forms';
import { ErrorSummary, ProblemAlert } from '../../shared/ui';
import { PayerPicker, Pct, ReportNav, payerScope, percent } from './report-parts';

interface AgingTotals {
  openClaims: number;
  days0To30: number;
  days31To60: number;
  days61To90: number;
  days91To120: number;
  over120: number;
  totalBalance: number;
  percentOver90: number | null;
}

/** Open balances by age bucket, by payer or provider. Same procedure as the SSRS Claim Aging report. */
@Component({
  selector: 'app-aging-report-page',
  imports: [CurrencyPipe, DatePipe, DecimalPipe, ReactiveFormsModule, ErrorSummary, PayerPicker, Pct, ProblemAlert, ReportNav],
  templateUrl: './aging-report.html',
})
export class AgingReportPage {
  private readonly api = inject(Api);
  private readonly announcer = inject(Announcer);

  protected readonly lookups = signal<Lookups | null>(null);
  protected readonly payerIds = signal<number[]>([]);
  protected readonly rows = signal<AgingRow[] | null>(null);
  /** The filter the shown rows were run with (the form may have changed since). */
  protected readonly ran = signal<{ asOfDate: string; agingBasis: string; detail: string; scope: string } | null>(null);
  protected readonly loading = signal(false);
  protected readonly problem = signal<Problem | null>(null);

  protected readonly form = new FormGroup({
    asOfDate: new FormControl(todayIso(), { nonNullable: true, validators: [Validators.required] }),
    agingBasis: new FormControl('Submitted', { nonNullable: true }),
    detail: new FormControl('Payer', { nonNullable: true }),
  });
  protected readonly errors = new FormErrors(this.form, { asOfDate: { required: 'Enter the as-of date' } });

  protected readonly totals = computed<AgingTotals | null>(() => {
    const rows = this.rows();
    if (!rows) return null;
    const sum = (pick: (r: AgingRow) => number) => rows.reduce((total, r) => total + pick(r), 0);
    const totalBalance = sum((r) => r.totalBalance);
    const over90 = sum((r) => r.days91To120 + r.over120);
    return {
      openClaims: sum((r) => r.openClaims),
      days0To30: sum((r) => r.days0To30),
      days31To60: sum((r) => r.days31To60),
      days61To90: sum((r) => r.days61To90),
      days91To120: sum((r) => r.days91To120),
      over120: sum((r) => r.over120),
      totalBalance,
      percentOver90: percent(over90, totalBalance),
    };
  });

  constructor() {
    this.api.lookups().subscribe({ next: (l) => this.lookups.set(l), error: (e: unknown) => this.problem.set(toProblem(e)) });
    this.run();
  }

  protected run(): void {
    this.problem.set(null);
    if (!this.errors.check()) return;
    const value = this.form.getRawValue();
    const payerIds = this.payerIds();
    this.loading.set(true);
    this.api.aging({ ...value, payerIds }).subscribe({
      next: (rows) => {
        this.rows.set(rows);
        this.ran.set({ ...value, scope: payerScope(this.lookups()?.payers, payerIds) });
        this.loading.set(false);
        this.announcer.announce(`Report updated: ${rows.length} ${value.detail === 'Provider' ? 'payer and provider' : 'payer'} rows.`);
      },
      error: (error: unknown) => {
        this.loading.set(false);
        this.problem.set(toProblem(error));
      },
    });
  }
}
