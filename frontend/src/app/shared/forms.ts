import { signal } from '@angular/core';
import { AbstractControl, FormGroup } from '@angular/forms';
import { FieldMessage } from './ui';

/** Error messages for one control, by validator key ('required', 'pattern', ...). */
export type ControlMessages = Record<string, string>;

/** The message for a control's first failing validator, or null when it is valid. */
export function errorMessage(control: AbstractControl | null, messages: ControlMessages): string | null {
  if (!control?.errors) return null;
  for (const key of Object.keys(control.errors)) {
    if (messages[key]) return messages[key];
  }
  return messages['default'] ?? 'Check this value.';
}

/**
 * The error summary entries for a set of controls, in form order.
 * `fields` maps an input's id to its control and messages.
 */
export function summarize(fields: { id: string; control: AbstractControl | null; messages: ControlMessages }[]): FieldMessage[] {
  return fields
    .map((field) => ({ fieldId: field.id, message: errorMessage(field.control, field.messages) }))
    .filter((entry): entry is FieldMessage => entry.message !== null);
}

/** Today's date as yyyy-MM-dd in the user's time zone (the format of <input type="date">). */
export function todayIso(): string {
  const now = new Date();
  const pad = (n: number) => String(n).padStart(2, '0');
  return `${now.getFullYear()}-${pad(now.getMonth() + 1)}-${pad(now.getDate())}`;
}

/** A yyyy-MM-dd date moved by a number of days. */
export function addDays(isoDate: string, days: number): string {
  const [y, m, d] = isoDate.split('-').map(Number);
  const date = new Date(y, m - 1, d + days);
  const pad = (n: number) => String(n).padStart(2, '0');
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`;
}

/** Money as typed by a user ("1,250.50", "$80") to a number, or null when it is not a valid amount. */
export function parseMoney(text: string | null | undefined): number | null {
  if (text === null || text === undefined) return null;
  const cleaned = text.replace(/[$,\s]/g, '');
  if (!/^\d+(\.\d{1,2})?$/.test(cleaned)) return null;
  return Number(cleaned);
}

/** Validator-friendly pattern for money: digits, optional commas and up to 2 decimals. */
export const moneyPattern = /^\s*\$?\s*\d{1,3}(,?\d{3})*(\.\d{1,2})?\s*$/;

/**
 * Error display for one form, the same way everywhere:
 *  - nothing is flagged until the first submit (no errors while someone is still typing);
 *  - on submit, invalid fields get aria-invalid, a message linked by aria-describedby,
 *    and an entry in the error summary, which takes focus.
 */
export class FormErrors {
  readonly submitted = signal(false);
  readonly summary = signal<FieldMessage[]>([]);

  /**
   * @param form     the form
   * @param messages error messages per control name
   * @param ids      input ids that differ from the control name (for a radio group, its first radio)
   */
  constructor(
    private readonly form: FormGroup,
    private readonly messages: Record<string, ControlMessages>,
    private readonly ids: Record<string, string> = {},
  ) {}

  /** Call on submit. Returns true when the form is valid. */
  check(): boolean {
    this.submitted.set(true);
    this.form.markAllAsTouched();
    const entries = summarize(
      Object.keys(this.messages).map((name) => ({
        id: this.ids[name] ?? name,
        control: this.form.get(name),
        messages: this.messages[name],
      })),
    );
    this.summary.set(entries);
    return entries.length === 0;
  }

  /** Validation errors returned by the API (400), shown in the summary. */
  showServerErrors(fieldErrors: Record<string, string[]>): void {
    const entries = Object.entries(fieldErrors).flatMap(([field, messages]) => {
      const name = field.charAt(0).toLowerCase() + field.slice(1);
      return messages.map((message) => ({ fieldId: this.ids[name] ?? name, message }));
    });
    this.summary.set(entries);
  }

  reset(): void {
    this.submitted.set(false);
    this.summary.set([]);
  }

  invalid(name: string): boolean {
    return this.submitted() && !!this.form.get(name)?.invalid;
  }

  message(name: string): string | null {
    return errorMessage(this.form.get(name), this.messages[name] ?? {});
  }

  /** aria-describedby for a field: its hint (if it has one) and its error (when shown). */
  describedBy(name: string, hasHint = false): string | null {
    const ids = [hasHint ? `${name}-hint` : null, this.invalid(name) ? `${name}-error` : null].filter(Boolean);
    return ids.length ? ids.join(' ') : null;
  }
}
