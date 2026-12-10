import { DatePipe, DecimalPipe } from '@angular/common';
import { Component, Pipe, PipeTransform, inject, signal } from '@angular/core';
import { RouterLink } from '@angular/router';
import { Api } from '../../core/api';
import { ImportRun, PagedResult } from '../../core/models';
import { Announcer } from '../../core/page';
import { Problem, toProblem } from '../../core/problem';
import { Pager, ProblemAlert } from '../../shared/ui';

/** Import status codes as words: "SucceededWithErrors" becomes "Succeeded with errors". */
@Pipe({ name: 'importStatus' })
export class ImportStatusPipe implements PipeTransform {
  transform(status: string): string {
    const words = status.replace(/([a-z])([A-Z])/g, '$1 $2').toLowerCase();
    return words.charAt(0).toUpperCase() + words.slice(1);
  }
}

/** SSIS import runs (claims and payment files), newest first. */
@Component({
  selector: 'app-imports-page',
  imports: [DatePipe, DecimalPipe, ImportStatusPipe, RouterLink, Pager, ProblemAlert],
  template: `
    <h1 tabindex="-1">Import history</h1>
    <p>
      Each time an SSIS package loads a claims or payments file, the run is logged with its row counts.
      Rejected rows keep the reason they were rejected.
    </p>

    <app-problem-alert [problem]="problem()" />
    @if (!result() && !problem()) {
      <p role="status">Loading import runs…</p>
    }

    @if (result(); as r) {
      @if (r.totalCount === 0) {
        <p>No files have been imported yet.</p>
      } @else {
        <div class="table-scroll" role="region" aria-labelledby="imports-caption" tabindex="0">
          <table class="table table-striped bg-white">
            <caption id="imports-caption">{{ r.totalCount | number }} import runs, newest first. Times are UTC.</caption>
            <thead>
              <tr>
                <th scope="col">Run</th>
                <th scope="col">Package</th>
                <th scope="col">File</th>
                <th scope="col">Status</th>
                <th scope="col">Started (UTC)</th>
                <th scope="col" class="num">Read</th>
                <th scope="col" class="num">Loaded</th>
                <th scope="col" class="num">Rejected</th>
                <th scope="col" class="num">Skipped</th>
              </tr>
            </thead>
            <tbody>
              @for (run of r.items; track run.importLogId) {
                <tr>
                  <th scope="row"><a [routerLink]="['/imports', run.importLogId]">Run {{ run.importLogId }}</a></th>
                  <td>{{ run.packageName }}</td>
                  <td class="text-break">{{ run.sourceFileName }}</td>
                  <td>{{ run.status | importStatus }}</td>
                  <td class="text-nowrap">{{ run.startedAt | date: 'MMM d, y, HH:mm' : 'UTC' }}</td>
                  <td class="num">{{ run.rowsRead ?? '' }}</td>
                  <td class="num">{{ run.rowsLoaded ?? '' }}</td>
                  <td class="num">{{ run.rowsRejected ?? '' }}</td>
                  <td class="num">{{ run.rowsSkipped ?? '' }}</td>
                </tr>
              }
            </tbody>
          </table>
        </div>
        <app-pager label="Import run pages" [page]="r.page" [pageSize]="r.pageSize" [totalCount]="r.totalCount" (pageChange)="load($event)" />
      }
    }
  `,
})
export class ImportsPage {
  private readonly api = inject(Api);
  private readonly announcer = inject(Announcer);

  protected readonly result = signal<PagedResult<ImportRun> | null>(null);
  protected readonly problem = signal<Problem | null>(null);

  constructor() {
    this.load(1);
  }

  protected load(page: number): void {
    this.problem.set(null);
    this.api.imports(page, 25).subscribe({
      next: (result) => {
        const isPageChange = this.result() !== null;
        this.result.set(result);
        if (isPageChange) this.announcer.announce(`Page ${result.page} of import runs.`);
      },
      error: (error: unknown) => this.problem.set(toProblem(error)),
    });
  }
}
