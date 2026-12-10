import { DecimalPipe } from '@angular/common';
import { Component, input, model } from '@angular/core';
import { RouterLink, RouterLinkActive } from '@angular/router';
import { Payer } from '../../core/models';

/** Links between the three reports; the current one is marked with aria-current. */
@Component({
  selector: 'app-report-nav',
  imports: [RouterLink, RouterLinkActive],
  template: `
    <nav aria-label="Reports">
      <ul class="sub-nav">
        <li><a routerLink="/reports/aging" routerLinkActive="active" ariaCurrentWhenActive="page">Claim aging</a></li>
        <li><a routerLink="/reports/revenue" routerLinkActive="active" ariaCurrentWhenActive="page">Monthly revenue</a></li>
        <li><a routerLink="/reports/denials" routerLinkActive="active" ariaCurrentWhenActive="page">Denial analysis</a></li>
      </ul>
    </nav>
  `,
})
export class ReportNav {}

/**
 * A percentage from the API (0-100, one decimal), or "n/a" when there was nothing
 * to divide by. Screen readers hear "not applicable" rather than "n slash a".
 */
@Component({
  selector: 'app-pct',
  imports: [DecimalPipe],
  template: `
    @if (value() !== null && value() !== undefined) {
      {{ value() | number: '1.1-1' }}%
    } @else {
      <span aria-hidden="true">n/a</span><span class="visually-hidden">not applicable</span>
    }
  `,
})
export class Pct {
  readonly value = input<number | null | undefined>(null);
}

/** Payer filter as a group of checkboxes. None checked means all payers. */
@Component({
  selector: 'app-payer-picker',
  template: `
    <fieldset class="group mb-0">
      <legend>Payers</legend>
      <p class="form-hint mt-0">Leave all unchecked to include every payer.</p>
      <div class="payer-grid">
        @for (payer of payers(); track payer.payerId) {
          <div class="form-check">
            <input class="form-check-input" type="checkbox" [id]="'payer-' + payer.payerId"
              [checked]="selected().includes(payer.payerId)" (change)="toggle(payer.payerId)" />
            <label class="form-check-label" [for]="'payer-' + payer.payerId">{{ payer.payerName }}</label>
          </div>
        }
      </div>
      @if (selected().length > 0) {
        <button type="button" class="btn btn-link px-0" (click)="selected.set([])">
          Clear the {{ selected().length }} checked payer{{ selected().length === 1 ? '' : 's' }}
        </button>
      }
    </fieldset>
  `,
  styles: `
    .payer-grid {
      display: grid;
      grid-template-columns: repeat(auto-fill, minmax(16rem, 1fr));
      gap: 0.25rem 1rem;
    }
  `,
})
export class PayerPicker {
  readonly payers = input.required<Payer[]>();
  readonly selected = model<number[]>([]);

  toggle(payerId: number): void {
    const current = this.selected();
    this.selected.set(current.includes(payerId) ? current.filter((id) => id !== payerId) : [...current, payerId]);
  }
}

/** "All payers" or the checked payer names, for table captions. */
export function payerScope(payers: Payer[] | undefined, selected: number[]): string {
  if (!payers || selected.length === 0) return 'all payers';
  const names = payers.filter((p) => selected.includes(p.payerId)).map((p) => p.payerName);
  return names.length <= 3 ? names.join(', ') : `${names.length} payers`;
}

/** A ratio as a percentage with one decimal, or null when the denominator is zero (as the procedures do). */
export function percent(numerator: number, denominator: number): number | null {
  return denominator === 0 ? null : Math.round((1000 * numerator) / denominator) / 10;
}
