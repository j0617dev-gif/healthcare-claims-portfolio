import { Component, ElementRef, afterRenderEffect, computed, input, output, viewChild } from '@angular/core';
import { Problem } from '../core/problem';
import { focusById } from '../core/page';

/** A claim status as text in a coloured pill. The text carries the meaning; the colour only helps. */
@Component({
  selector: 'app-status-badge',
  template: `<span class="status-badge" [class]="'status-' + code()">{{ name() }}</span>`,
})
export class StatusBadge {
  readonly code = input.required<string>();
  readonly name = input.required<string>();
}

/** Previous / next paging with the position in words: "Page 2 of 40". */
@Component({
  selector: 'app-pager',
  template: `
    @if (pageCount() > 1) {
      <nav [attr.aria-label]="label()" class="d-flex flex-wrap align-items-center gap-2 my-3">
        <button type="button" class="btn btn-outline-primary" [disabled]="page() <= 1" (click)="pageChange.emit(page() - 1)">
          Previous<span class="visually-hidden"> page</span>
        </button>
        <span>Page {{ page() }} of {{ pageCount() }}</span>
        <button type="button" class="btn btn-outline-primary" [disabled]="page() >= pageCount()" (click)="pageChange.emit(page() + 1)">
          Next<span class="visually-hidden"> page</span>
        </button>
      </nav>
    }
  `,
})
export class Pager {
  readonly page = input.required<number>();
  readonly pageSize = input.required<number>();
  readonly totalCount = input.required<number>();
  readonly label = input('Pages');
  readonly pageChange = output<number>();

  readonly pageCount = computed(() => Math.max(1, Math.ceil(this.totalCount() / this.pageSize())));
}

/**
 * A sortable column header: <th appSortHeader="ClaimNumber" ...>Claim</th>.
 * The header text becomes a button, and aria-sort tells screen readers which
 * column the table is sorted by and in which direction.
 */
@Component({
  selector: 'th[appSortHeader]',
  host: { '[attr.aria-sort]': 'ariaSort()', scope: 'col' },
  template: `
    <button type="button" class="sort-button" (click)="toggle()">
      <ng-content />
      <span aria-hidden="true">{{ arrow() }}</span>
    </button>
  `,
})
export class SortHeader {
  readonly column = input.required<string>({ alias: 'appSortHeader' });
  readonly sortColumn = input.required<string>();
  readonly sortDirection = input.required<'asc' | 'desc'>();
  readonly sortChange = output<{ column: string; direction: 'asc' | 'desc' }>();

  readonly active = computed(() => this.sortColumn() === this.column());
  readonly ariaSort = computed(() =>
    this.active() ? (this.sortDirection() === 'asc' ? 'ascending' : 'descending') : null,
  );
  readonly arrow = computed(() => (this.active() ? (this.sortDirection() === 'asc' ? '▲' : '▼') : ''));

  toggle(): void {
    const direction = this.active() && this.sortDirection() === 'asc' ? 'desc' : 'asc';
    this.sortChange.emit({ column: this.column(), direction });
  }
}

export interface FieldMessage {
  /** id of the input the message is about */
  fieldId: string;
  message: string;
}

/**
 * The list of problems shown at the top of a form after a failed submit. It takes
 * focus when it appears, so screen reader users hear it, and each entry links to
 * its field.
 */
@Component({
  selector: 'app-error-summary',
  template: `
    @if (errors().length > 0) {
      <div #box role="group" class="alert alert-danger" tabindex="-1" [attr.aria-labelledby]="titleId">
        <h2 [id]="titleId" class="h5">There is a problem</h2>
        <ul class="mb-0">
          @for (error of errors(); track error.fieldId + error.message) {
            <li><a [href]="'#' + error.fieldId" (click)="go($event, error.fieldId)">{{ error.message }}</a></li>
          }
        </ul>
      </div>
    }
  `,
})
export class ErrorSummary {
  private static count = 0;
  readonly errors = input.required<FieldMessage[]>();
  /** Unique per summary: a page can have more than one form. */
  protected readonly titleId = `error-summary-title-${++ErrorSummary.count}`;
  private readonly box = viewChild<ElementRef<HTMLElement>>('box');

  constructor() {
    // Focus the summary after it renders, each time the parent sets a new list
    // (parents set it on submit only, never while the user types).
    afterRenderEffect(() => {
      if (this.errors().length > 0) this.box()?.nativeElement.focus();
    });
  }

  go(event: Event, fieldId: string): void {
    event.preventDefault();   // a plain #fragment link would make the router leave the page
    focusById(fieldId);
  }
}

/** A failed request, announced immediately (role="alert"). */
@Component({
  selector: 'app-problem-alert',
  template: `
    @if (problem(); as p) {
      <div class="alert alert-danger" role="alert">{{ p.message }}</div>
    }
  `,
})
export class ProblemAlert {
  readonly problem = input<Problem | null>(null);
}
