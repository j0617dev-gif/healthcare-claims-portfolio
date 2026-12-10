import { CurrencyPipe, DatePipe } from '@angular/common';
import { Component, computed, inject, signal } from '@angular/core';
import { takeUntilDestroyed } from '@angular/core/rxjs-interop';
import { FormControl, FormGroup, ReactiveFormsModule, Validators } from '@angular/forms';
import { ActivatedRoute, ParamMap, Router, RouterLink } from '@angular/router';
import { Subscription } from 'rxjs';
import { Api } from '../../core/api';
import { Auth } from '../../core/auth';
import { ClaimSearch, ClaimSortColumn, ClaimSummary, Lookups, PagedResult, SortDirection } from '../../core/models';
import { Announcer } from '../../core/page';
import { Problem, toProblem } from '../../core/problem';
import { FormErrors, moneyPattern, parseMoney } from '../../shared/forms';
import { ErrorSummary, Pager, ProblemAlert, SortHeader, StatusBadge } from '../../shared/ui';

const sortLabels: Record<ClaimSortColumn, string> = {
  ClaimNumber: 'claim number',
  PatientName: 'patient',
  PayerName: 'payer',
  ServiceFromDate: 'service date',
  SubmittedDate: 'submitted date',
  StatusCode: 'status',
  TotalCharge: 'charge',
  BalanceAmount: 'balance',
};

const pageSize = 25;

@Component({
  selector: 'app-claim-search-page',
  imports: [CurrencyPipe, DatePipe, ReactiveFormsModule, RouterLink, ErrorSummary, Pager, ProblemAlert, SortHeader, StatusBadge],
  templateUrl: './claim-search.html',
})
export class ClaimSearchPage {
  private readonly api = inject(Api);
  private readonly route = inject(ActivatedRoute);
  private readonly router = inject(Router);
  private readonly announcer = inject(Announcer);
  protected readonly auth = inject(Auth);

  protected readonly lookups = signal<Lookups | null>(null);
  protected readonly search = signal<ClaimSearch | null>(null);
  protected readonly result = signal<PagedResult<ClaimSummary> | null>(null);
  protected readonly loading = signal(false);
  protected readonly problem = signal<Problem | null>(null);
  private request?: Subscription;

  protected readonly form = new FormGroup({
    claimNumber: new FormControl('', { nonNullable: true, validators: [Validators.maxLength(20)] }),
    patient: new FormControl('', { nonNullable: true, validators: [Validators.minLength(2), Validators.maxLength(50)] }),
    payerId: new FormControl('', { nonNullable: true }),
    providerId: new FormControl('', { nonNullable: true }),
    status: new FormControl('', { nonNullable: true }),
    serviceFrom: new FormControl('', { nonNullable: true }),
    serviceTo: new FormControl('', { nonNullable: true }),
    minBalance: new FormControl('', { nonNullable: true, validators: [Validators.pattern(moneyPattern)] }),
  });

  protected readonly errors = new FormErrors(this.form, {
    claimNumber: { maxlength: 'The claim number must be 20 characters or fewer' },
    patient: { minlength: 'Enter at least 2 characters of the MRN or last name', maxlength: 'Enter 50 characters or fewer' },
    minBalance: { pattern: 'Enter the minimum balance as an amount, like 250 or 250.00' },
  });

  protected readonly caption = computed(() => {
    const search = this.search();
    if (!search) return '';
    const order = search.direction === 'asc' ? 'ascending' : 'descending';
    return `Claims, sorted by ${sortLabels[search.sort]}, ${order}`;
  });

  protected readonly range = computed(() => {
    const result = this.result();
    if (!result || result.totalCount === 0) return '';
    const first = (result.page - 1) * result.pageSize + 1;
    const last = Math.min(result.page * result.pageSize, result.totalCount);
    return `${first.toLocaleString()} to ${last.toLocaleString()} of ${result.totalCount.toLocaleString()}`;
  });

  constructor() {
    this.api.lookups().subscribe({ next: (lookups) => this.lookups.set(lookups), error: (e: unknown) => this.problem.set(toProblem(e)) });

    // The URL is the source of truth: filters, sort and page are query parameters,
    // so searches can be bookmarked and the Back button works.
    this.route.queryParamMap.pipe(takeUntilDestroyed()).subscribe((params) => {
      const search = this.fromParams(params);
      this.search.set(search);
      this.form.reset(
        {
          claimNumber: search.claimNumber ?? '',
          patient: search.patient ?? '',
          payerId: search.payerId?.toString() ?? '',
          providerId: search.providerId?.toString() ?? '',
          status: search.status ?? '',
          serviceFrom: search.serviceFrom ?? '',
          serviceTo: search.serviceTo ?? '',
          minBalance: search.minBalance?.toString() ?? '',
        },
        { emitEvent: false },
      );
      this.load(search);
    });
  }

  protected submit(): void {
    if (!this.errors.check()) return;
    const value = this.form.getRawValue();
    const current = this.search();
    this.navigate({
      claimNumber: value.claimNumber.trim() || undefined,
      patient: value.patient.trim() || undefined,
      payerId: value.payerId ? Number(value.payerId) : undefined,
      providerId: value.providerId ? Number(value.providerId) : undefined,
      status: value.status || undefined,
      serviceFrom: value.serviceFrom || undefined,
      serviceTo: value.serviceTo || undefined,
      minBalance: parseMoney(value.minBalance) ?? undefined,
      sort: current?.sort ?? 'ServiceFromDate',
      direction: current?.direction ?? 'desc',
      page: 1,
      pageSize,
    });
  }

  protected clear(): void {
    this.errors.reset();
    void this.router.navigate([], { relativeTo: this.route });
  }

  protected sortBy(change: { column: string; direction: SortDirection }): void {
    const current = this.search();
    if (current) this.navigate({ ...current, sort: change.column as ClaimSortColumn, direction: change.direction, page: 1 });
  }

  protected goToPage(page: number): void {
    const current = this.search();
    if (current) this.navigate({ ...current, page });
  }

  private navigate(search: ClaimSearch): void {
    void this.router.navigate([], { relativeTo: this.route, queryParams: { ...search, pageSize: undefined } });
  }

  private load(search: ClaimSearch): void {
    this.request?.unsubscribe();   // a newer search replaces one still running
    this.loading.set(true);
    this.problem.set(null);
    this.request = this.api.searchClaims(search).subscribe({
      next: (result) => {
        this.result.set(result);
        this.loading.set(false);
        this.announcer.announce(
          result.totalCount === 0
            ? 'No claims match these filters.'
            : `${result.totalCount.toLocaleString()} claims found. Showing ${this.range()}.`,
        );
      },
      error: (error: unknown) => {
        this.loading.set(false);
        this.result.set(null);
        this.problem.set(toProblem(error));
      },
    });
  }

  private fromParams(params: ParamMap): ClaimSearch {
    const text = (name: string) => params.get(name)?.trim() || undefined;
    const number = (name: string) => {
      const value = Number(params.get(name));
      return params.has(name) && Number.isFinite(value) ? value : undefined;
    };
    const sort = params.get('sort') as ClaimSortColumn | null;
    return {
      claimNumber: text('claimNumber'),
      patient: text('patient'),
      payerId: number('payerId'),
      providerId: number('providerId'),
      status: text('status'),
      serviceFrom: text('serviceFrom'),
      serviceTo: text('serviceTo'),
      minBalance: number('minBalance'),
      sort: sort && sort in sortLabels ? sort : 'ServiceFromDate',
      direction: params.get('direction') === 'asc' ? 'asc' : 'desc',
      page: Math.max(1, number('page') ?? 1),
      pageSize,
    };
  }
}
