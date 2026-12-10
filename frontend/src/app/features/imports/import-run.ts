import { DatePipe, DecimalPipe } from '@angular/common';
import { Component, OnInit, inject, input, numberAttribute, signal } from '@angular/core';
import { Title } from '@angular/platform-browser';
import { RouterLink } from '@angular/router';
import { Api } from '../../core/api';
import { ImportRunDetail } from '../../core/models';
import { Announcer, siteName } from '../../core/page';
import { Problem, toProblem } from '../../core/problem';
import { Pager, ProblemAlert } from '../../shared/ui';
import { ImportStatusPipe } from './imports';

/** One import run: counts, errors by code, and the rejected rows. */
@Component({
  selector: 'app-import-run-page',
  imports: [DatePipe, DecimalPipe, ImportStatusPipe, RouterLink, Pager, ProblemAlert],
  template: `
    <p><a routerLink="/imports"><span aria-hidden="true">←</span> Back to import history</a></p>
    <h1 tabindex="-1">Import run {{ importLogId() }}</h1>
    <app-problem-alert [problem]="problem()" />
    @if (!detail() && !problem()) {
      <p role="status">Loading the import run…</p>
    }

    @if (detail(); as d) {
      <div class="card card-body mb-4">
        <dl class="details-list">
          <dt>Package</dt><dd>{{ d.run.packageName }}</dd>
          <dt>File</dt><dd class="text-break">{{ d.run.sourceFileName }}</dd>
          <dt>Status</dt><dd>{{ d.run.status | importStatus }}</dd>
          <dt>Started (UTC)</dt><dd>{{ d.run.startedAt | date: 'MMM d, y, HH:mm:ss' : 'UTC' }}</dd>
          @if (d.run.durationMs !== null) {
            <dt>Duration</dt><dd>{{ d.run.durationMs / 1000 | number: '1.1-1' }} seconds</dd>
          }
          <dt>Rows</dt>
          <dd>{{ d.run.rowsRead ?? 0 }} read, {{ d.run.rowsLoaded ?? 0 }} loaded, {{ d.run.rowsRejected ?? 0 }} rejected, {{ d.run.rowsSkipped ?? 0 }} skipped</dd>
          @if (d.run.errorMessage) {
            <dt>Message</dt><dd>{{ d.run.errorMessage }}</dd>
          }
          @if (d.run.executedBy) {
            <dt>Run by</dt><dd>{{ d.run.executedBy }}</dd>
          }
        </dl>
      </div>

      @if (d.errorSummary.length > 0) {
        <section aria-labelledby="error-codes-heading">
          <h2 id="error-codes-heading" class="h4">Errors by code</h2>
          <div class="table-scroll" role="region" aria-labelledby="error-codes-heading" tabindex="0">
            <table class="table table-striped bg-white w-auto">
              <caption class="visually-hidden">Number of errors by code and where they were found</caption>
              <thead>
                <tr>
                  <th scope="col">Code</th>
                  <th scope="col">Found by</th>
                  <th scope="col" class="num">Rows</th>
                </tr>
              </thead>
              <tbody>
                @for (row of d.errorSummary; track row.errorCode + row.errorSource) {
                  <tr>
                    <th scope="row">{{ row.errorCode }}</th>
                    <td>{{ row.errorSource }}</td>
                    <td class="num">{{ row.errorCount | number }}</td>
                  </tr>
                }
              </tbody>
            </table>
          </div>
        </section>

        <section aria-labelledby="rejected-heading">
          <h2 id="rejected-heading" class="h4">Rejected rows</h2>
          <div class="table-scroll" role="region" aria-labelledby="rejected-heading" tabindex="0">
            <table class="table table-striped bg-white">
              <caption class="visually-hidden">Rejected rows with the reason for each</caption>
              <thead>
                <tr>
                  <th scope="col">Record</th>
                  <th scope="col">Code</th>
                  <th scope="col">Column</th>
                  <th scope="col">Reason</th>
                </tr>
              </thead>
              <tbody>
                @for (error of d.errors.items; track error.importErrorId) {
                  <tr>
                    <th scope="row" class="fw-normal">
                      @if (error.recordKey) { {{ error.recordKey }} }
                      @else if (error.stagingRowId !== null) { Staging row {{ error.stagingRowId }} }
                      @else { <span class="form-hint mt-0">No key; rejected before staging</span> }
                    </th>
                    <td>{{ error.errorCode }}</td>
                    <td>{{ error.errorColumn ?? '' }}</td>
                    <td>{{ error.errorMessage }}</td>
                  </tr>
                }
              </tbody>
            </table>
          </div>
          <app-pager label="Rejected row pages" [page]="d.errors.page" [pageSize]="d.errors.pageSize" [totalCount]="d.errors.totalCount" (pageChange)="load($event)" />
        </section>
      } @else {
        <p>No rows were rejected.</p>
      }
    }
  `,
})
export class ImportRunPage implements OnInit {
  private readonly api = inject(Api);
  private readonly title = inject(Title);
  private readonly announcer = inject(Announcer);

  readonly importLogId = input.required({ transform: numberAttribute });

  protected readonly detail = signal<ImportRunDetail | null>(null);
  protected readonly problem = signal<Problem | null>(null);

  ngOnInit(): void {
    this.title.setTitle(`Import run ${this.importLogId()} | ${siteName}`);
    this.load(1);
  }

  protected load(page: number): void {
    this.problem.set(null);
    this.api.importRun(this.importLogId(), page).subscribe({
      next: (detail) => {
        const isPageChange = this.detail() !== null;
        this.detail.set(detail);
        if (isPageChange) this.announcer.announce(`Page ${page} of rejected rows.`);
      },
      error: (error: unknown) => this.problem.set(toProblem(error)),
    });
  }
}
