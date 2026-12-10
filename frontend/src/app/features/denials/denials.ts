import { CurrencyPipe, DatePipe, DecimalPipe } from '@angular/common';
import { Component, computed, inject, signal } from '@angular/core';
import { takeUntilDestroyed } from '@angular/core/rxjs-interop';
import { FormControl, FormGroup, ReactiveFormsModule } from '@angular/forms';
import { ActivatedRoute, Router, RouterLink } from '@angular/router';
import { Subscription } from 'rxjs';
import { Api } from '../../core/api';
import { DeniedClaim, DeniedSearch, Lookups, PagedResult } from '../../core/models';
import { Announcer } from '../../core/page';
import { Problem, toProblem } from '../../core/problem';
import { Pager, ProblemAlert } from '../../shared/ui';

const pageSize = 25;

/** The denial work queue: claims in Denied status, highest balance first. */
@Component({
  selector: 'app-denials-page',
  imports: [CurrencyPipe, DatePipe, DecimalPipe, ReactiveFormsModule, RouterLink, Pager, ProblemAlert],
  templateUrl: './denials.html',
})
export class DenialsPage {
  private readonly api = inject(Api);
  private readonly route = inject(ActivatedRoute);
  private readonly router = inject(Router);
  private readonly announcer = inject(Announcer);

  protected readonly lookups = signal<Lookups | null>(null);
  protected readonly search = signal<DeniedSearch>({ page: 1, pageSize });
  protected readonly result = signal<PagedResult<DeniedClaim> | null>(null);
  protected readonly loading = signal(false);
  protected readonly problem = signal<Problem | null>(null);
  private request?: Subscription;

  protected readonly denialReasons = computed(() => this.lookups()?.adjustmentReasons.filter((r) => r.isDenial) ?? []);

  protected readonly form = new FormGroup({
    payerId: new FormControl('', { nonNullable: true }),
    denialReasonCode: new FormControl('', { nonNullable: true }),
    deniedFrom: new FormControl('', { nonNullable: true }),
    deniedTo: new FormControl('', { nonNullable: true }),
  });

  constructor() {
    this.api.lookups().subscribe({ next: (l) => this.lookups.set(l), error: (e: unknown) => this.problem.set(toProblem(e)) });

    this.route.queryParamMap.pipe(takeUntilDestroyed()).subscribe((params) => {
      const payerId = Number(params.get('payerId'));
      const page = Number(params.get('page'));
      const search: DeniedSearch = {
        payerId: params.has('payerId') && Number.isFinite(payerId) ? payerId : undefined,
        denialReasonCode: params.get('denialReasonCode') || undefined,
        deniedFrom: params.get('deniedFrom') || undefined,
        deniedTo: params.get('deniedTo') || undefined,
        page: Number.isFinite(page) && page > 0 ? page : 1,
        pageSize,
      };
      this.search.set(search);
      this.form.reset(
        {
          payerId: search.payerId?.toString() ?? '',
          denialReasonCode: search.denialReasonCode ?? '',
          deniedFrom: search.deniedFrom ?? '',
          deniedTo: search.deniedTo ?? '',
        },
        { emitEvent: false },
      );
      this.load(search);
    });
  }

  protected submit(): void {
    const value = this.form.getRawValue();
    this.navigate({
      payerId: value.payerId ? Number(value.payerId) : undefined,
      denialReasonCode: value.denialReasonCode || undefined,
      deniedFrom: value.deniedFrom || undefined,
      deniedTo: value.deniedTo || undefined,
      page: 1,
      pageSize,
    });
  }

  protected clear(): void {
    void this.router.navigate([], { relativeTo: this.route });
  }

  protected goToPage(page: number): void {
    this.navigate({ ...this.search(), page });
  }

  private navigate(search: DeniedSearch): void {
    void this.router.navigate([], { relativeTo: this.route, queryParams: { ...search, pageSize: undefined } });
  }

  private load(search: DeniedSearch): void {
    this.request?.unsubscribe();
    this.loading.set(true);
    this.problem.set(null);
    this.request = this.api.deniedClaims(search).subscribe({
      next: (result) => {
        this.result.set(result);
        this.loading.set(false);
        this.announcer.announce(
          result.totalCount === 0 ? 'No denied claims match these filters.' : `${result.totalCount.toLocaleString()} denied claims. Page ${result.page}.`,
        );
      },
      error: (error: unknown) => {
        this.loading.set(false);
        this.result.set(null);
        this.problem.set(toProblem(error));
      },
    });
  }
}
