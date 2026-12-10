import { CurrencyPipe, DatePipe, DecimalPipe } from '@angular/common';
import { Component, computed, inject, signal } from '@angular/core';
import { RouterLink } from '@angular/router';
import { Api } from '../../core/api';
import { DashboardSummary } from '../../core/models';
import { Problem, toProblem } from '../../core/problem';
import { ProblemAlert, StatusBadge } from '../../shared/ui';

@Component({
  selector: 'app-dashboard-page',
  imports: [CurrencyPipe, DatePipe, DecimalPipe, RouterLink, ProblemAlert, StatusBadge],
  templateUrl: './dashboard.html',
})
export class DashboardPage {
  private readonly api = inject(Api);

  protected readonly data = signal<DashboardSummary | null>(null);
  protected readonly problem = signal<Problem | null>(null);
  protected readonly loading = signal(true);

  protected readonly totalClaims = computed(() => this.data()?.byStatus.reduce((sum, s) => sum + s.claimCount, 0) ?? 0);

  constructor() {
    this.api.dashboard().subscribe({
      next: (data) => {
        this.data.set(data);
        this.loading.set(false);
      },
      error: (error: unknown) => {
        this.problem.set(toProblem(error));
        this.loading.set(false);
      },
    });
  }
}
