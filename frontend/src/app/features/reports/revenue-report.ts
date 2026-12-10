import { CurrencyPipe, DecimalPipe } from '@angular/common';
import { Component, computed, inject, signal } from '@angular/core';
import { AbstractControl, FormControl, FormGroup, ReactiveFormsModule, ValidationErrors, Validators } from '@angular/forms';
import { Api } from '../../core/api';
import { Lookups, RevenueMonth } from '../../core/models';
import { Announcer } from '../../core/page';
import { Problem, toProblem } from '../../core/problem';
import { FormErrors } from '../../shared/forms';
import { ErrorSummary, ProblemAlert } from '../../shared/ui';
import { PayerPicker, Pct, ReportNav, payerScope, percent } from './report-parts';

/** yyyy-MM (the value of <input type="month">; browsers without it accept typed text). */
const monthPattern = /^\d{4}-(0[1-9]|1[0-2])$/;

function monthOrder(group: AbstractControl): ValidationErrors | null {
  const from = group.get('fromMonth')?.value as string;
  const to = group.get('toMonth')?.value as string;
  return monthPattern.test(from) && monthPattern.test(to) && from > to ? { order: true } : null;
}

/** The 12 full months before the current one, as yyyy-MM. */
function lastTwelveMonths(): { from: string; to: string } {
  const now = new Date();
  const to = new Date(now.getFullYear(), now.getMonth() - 1, 1);
  const from = new Date(now.getFullYear(), now.getMonth() - 12, 1);
  const format = (d: Date) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}`;
  return { from: format(from), to: format(to) };
}

/** Monthly charges, payments and net collection rate. Same procedure as the SSRS Monthly Revenue report. */
@Component({
  selector: 'app-revenue-report-page',
  imports: [CurrencyPipe, DecimalPipe, ReactiveFormsModule, ErrorSummary, PayerPicker, Pct, ProblemAlert, ReportNav],
  templateUrl: './revenue-report.html',
})
export class RevenueReportPage {
  private readonly api = inject(Api);
  private readonly announcer = inject(Announcer);

  protected readonly lookups = signal<Lookups | null>(null);
  protected readonly payerIds = signal<number[]>([]);
  protected readonly rows = signal<RevenueMonth[] | null>(null);
  protected readonly scope = signal('');
  protected readonly loading = signal(false);
  protected readonly problem = signal<Problem | null>(null);

  protected readonly form = new FormGroup(
    {
      fromMonth: new FormControl(lastTwelveMonths().from, { nonNullable: true, validators: [Validators.required, Validators.pattern(monthPattern)] }),
      toMonth: new FormControl(lastTwelveMonths().to, { nonNullable: true, validators: [Validators.required, Validators.pattern(monthPattern)] }),
    },
    { validators: monthOrder },
  );
  protected readonly errors = new FormErrors(this.form, {
    fromMonth: { required: 'Enter the first month', pattern: 'Enter the first month as year and month, like 2026-01' },
    toMonth: { required: 'Enter the last month', pattern: 'Enter the last month as year and month, like 2026-12' },
  });
  protected readonly orderError = signal(false);

  protected readonly totals = computed(() => {
    const rows = this.rows();
    if (!rows) return null;
    const sum = (pick: (r: RevenueMonth) => number) => rows.reduce((total, r) => total + pick(r), 0);
    const charges = sum((r) => r.grossCharges);
    const payments = sum((r) => r.payments);
    const contractual = sum((r) => r.contractualAdjustments);
    return {
      claimsSubmitted: sum((r) => r.claimsSubmitted),
      grossCharges: charges,
      payments,
      contractualAdjustments: contractual,
      patientResponsibility: sum((r) => r.patientResponsibility),
      // Same formula as the procedure, on the totals: payments / (charges - contractual adjustments).
      netCollectionRatePct: percent(payments, charges - contractual),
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
      this.errors.summary.set([...this.errors.summary(), { fieldId: 'toMonth', message: 'The last month must be the same as or after the first month' }]);
    }
    if (!fieldsValid || this.orderError()) return;

    const { fromMonth, toMonth } = this.form.getRawValue();
    const payerIds = this.payerIds();
    this.loading.set(true);
    this.api.revenue({ fromMonth: `${fromMonth}-01`, toMonth: `${toMonth}-01`, payerIds }).subscribe({
      next: (rows) => {
        this.rows.set(rows);
        this.scope.set(payerScope(this.lookups()?.payers, payerIds));
        this.loading.set(false);
        this.announcer.announce(`Report updated: ${rows.length} months.`);
      },
      error: (error: unknown) => {
        this.loading.set(false);
        this.problem.set(toProblem(error));
      },
    });
  }
}
