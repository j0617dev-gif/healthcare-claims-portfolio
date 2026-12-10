import { CurrencyPipe, DatePipe } from '@angular/common';
import { Component, inject, signal } from '@angular/core';
import { AbstractControl, FormArray, FormControl, FormGroup, ReactiveFormsModule, ValidationErrors, Validators } from '@angular/forms';
import { Router, RouterLink } from '@angular/router';
import { Api } from '../../core/api';
import { Lookups, PatientMatch } from '../../core/models';
import { Announcer, focusById } from '../../core/page';
import { Problem, toProblem } from '../../core/problem';
import { ControlMessages, FormErrors, errorMessage, moneyPattern, parseMoney, summarize, todayIso } from '../../shared/forms';
import { ErrorSummary, FieldMessage, ProblemAlert } from '../../shared/ui';

function notInFuture(control: AbstractControl): ValidationErrors | null {
  return control.value && (control.value as string) > todayIso() ? { future: true } : null;
}

function positiveMoney(control: AbstractControl): ValidationErrors | null {
  const value = parseMoney(control.value as string);
  return control.value && value !== null && value <= 0 ? { positive: true } : null;
}

const lineMessages: Record<string, ControlMessages> = {
  serviceDate: { required: 'enter the date of service', future: 'the date of service cannot be in the future', range: 'the date of service must be within the claim\'s service dates' },
  procedureCode: { required: 'enter the procedure code', pattern: 'the procedure code must be 5 letters or digits, like 99213' },
  modifier: { pattern: 'the modifier must be 2 letters or digits, like 25' },
  diagnosisCode: { required: 'enter the diagnosis code', pattern: 'the diagnosis code must be an ICD-10-CM code, like E11.9' },
  units: { required: 'enter the units', pattern: 'units must be a whole number from 1 to 999' },
  chargeAmount: { required: 'enter the charge', pattern: 'enter the charge as an amount, like 125 or 125.50', positive: 'the charge must be more than zero' },
};

const lineFieldNames = ['serviceDate', 'procedureCode', 'modifier', 'diagnosisCode', 'units', 'chargeAmount'] as const;

function newLine(serviceDate = ''): FormGroup {
  return new FormGroup({
    serviceDate: new FormControl(serviceDate, { nonNullable: true, validators: [Validators.required, notInFuture] }),
    procedureCode: new FormControl('', { nonNullable: true, validators: [Validators.required, Validators.pattern(/^[A-Za-z0-9]{5}$/)] }),
    modifier: new FormControl('', { nonNullable: true, validators: [Validators.pattern(/^[A-Za-z0-9]{2}$/)] }),
    diagnosisCode: new FormControl('', {
      nonNullable: true,
      validators: [Validators.required, Validators.pattern(/^[A-Za-z][0-9][0-9A-Za-z](\.[0-9A-Za-z]{1,4})?$/)],
    }),
    units: new FormControl('1', { nonNullable: true, validators: [Validators.required, Validators.pattern(/^([1-9]\d{0,2})$/)] }),
    chargeAmount: new FormControl('', { nonNullable: true, validators: [Validators.required, Validators.pattern(moneyPattern), positiveMoney] }),
  });
}

@Component({
  selector: 'app-new-claim-page',
  imports: [CurrencyPipe, DatePipe, ReactiveFormsModule, RouterLink, ErrorSummary, ProblemAlert],
  templateUrl: './new-claim.html',
})
export class NewClaimPage {
  private readonly api = inject(Api);
  private readonly router = inject(Router);
  private readonly announcer = inject(Announcer);

  protected readonly lookups = signal<Lookups | null>(null);
  protected readonly patients = signal<PatientMatch[] | null>(null);
  protected readonly patientSearchProblem = signal<string | null>(null);
  protected readonly problem = signal<Problem | null>(null);
  protected readonly busy = signal(false);
  protected readonly summary = signal<FieldMessage[]>([]);

  protected readonly patientSearch = new FormControl('', { nonNullable: true });

  protected readonly form = new FormGroup({
    patientId: new FormControl('', { nonNullable: true, validators: [Validators.required] }),
    providerId: new FormControl('', { nonNullable: true, validators: [Validators.required] }),
    payerId: new FormControl('', { nonNullable: true, validators: [Validators.required] }),
    serviceFromDate: new FormControl('', { nonNullable: true, validators: [Validators.required, notInFuture] }),
    serviceToDate: new FormControl('', { nonNullable: true, validators: [Validators.required, notInFuture] }),
    lines: new FormArray([newLine()]),
  });

  protected readonly errors = new FormErrors(
    this.form,
    {
      patientId: { required: 'Find and choose the patient' },
      providerId: { required: 'Choose the provider' },
      payerId: { required: 'Choose the payer' },
      serviceFromDate: { required: 'Enter the first date of service', future: 'The first date of service cannot be in the future' },
      serviceToDate: {
        required: 'Enter the last date of service',
        future: 'The last date of service cannot be in the future',
        before: 'The last date of service must be on or after the first',
      },
    },
    { patientId: 'patientSearch' },
  );

  protected get lines(): FormArray<FormGroup> {
    return this.form.controls.lines as FormArray<FormGroup>;
  }

  constructor() {
    this.api.lookups().subscribe({ next: (l) => this.lookups.set(l), error: (e: unknown) => this.problem.set(toProblem(e)) });
  }

  // ---- Patient search ----------------------------------------------------------

  protected findPatients(event?: Event): void {
    event?.preventDefault();   // Enter in the search box searches; it does not submit the claim
    const text = this.patientSearch.value.trim();
    this.patientSearchProblem.set(null);
    if (text.length < 2) {
      this.patientSearchProblem.set('Enter at least 2 characters of the MRN or last name.');
      return;
    }
    this.api.searchPatients(text).subscribe({
      next: (matches) => {
        this.patients.set(matches);
        this.form.controls.patientId.setValue('');
        this.announcer.announce(
          matches.length === 0 ? 'No patients found.' : `${matches.length} patient${matches.length === 1 ? '' : 's'} found. Choose one below.`,
        );
      },
      error: (error: unknown) => this.patientSearchProblem.set(toProblem(error).message),
    });
  }

  /** Choosing a patient also suggests their primary payer. */
  protected patientChosen(patient: PatientMatch): void {
    if (patient.primaryPayerId && !this.form.controls.payerId.value) {
      this.form.controls.payerId.setValue(String(patient.primaryPayerId));
    }
  }

  protected patientLabel(): string {
    const id = Number(this.form.controls.patientId.value);
    const patient = this.patients()?.find((p) => p.patientId === id);
    return patient ? `${patient.lastName}, ${patient.firstName} (${patient.mrn})` : '';
  }

  // ---- Lines --------------------------------------------------------------------

  protected addLine(): void {
    if (this.lines.length >= 50) return;
    this.lines.push(newLine(this.form.controls.serviceFromDate.value));
    const index = this.lines.length - 1;
    this.announcer.announce(`Line ${index + 1} added.`);
    setTimeout(() => focusById(`line-${index}-procedureCode`));
  }

  protected removeLine(index: number): void {
    if (this.lines.length <= 1) return;
    this.lines.removeAt(index);
    this.announcer.announce(`Line ${index + 1} removed. The claim now has ${this.lines.length} line${this.lines.length === 1 ? '' : 's'}.`);
    setTimeout(() => focusById('add-line'));
  }

  protected total(): number {
    return this.lines.controls.reduce((sum, line) => sum + (parseMoney(line.controls['chargeAmount'].value as string) ?? 0), 0);
  }

  protected lineInvalid(index: number, field: string): boolean {
    return this.errors.submitted() && !!this.lines.at(index).get(field)?.invalid;
  }

  protected lineMessage(index: number, field: string): string | null {
    // The inline message sits inside the "Line N" fieldset, so it drops the prefix
    // the error summary needs.
    const message = errorMessage(this.lines.at(index).get(field), lineMessages[field]);
    return message ? message.charAt(0).toUpperCase() + message.slice(1) : null;
  }

  protected lineDescribedBy(index: number, field: string, hint = false): string | null {
    const ids = [hint ? `line-${index}-${field}-hint` : null, this.lineInvalid(index, field) ? `line-${index}-${field}-error` : null].filter(Boolean);
    return ids.length ? ids.join(' ') : null;
  }

  // ---- Submit -------------------------------------------------------------------

  protected submit(): void {
    if (this.busy()) return;
    this.problem.set(null);
    this.applyDateRules();
    this.errors.check();

    const lineEntries = this.lines.controls.flatMap((_, index) =>
      summarize(
        lineFieldNames.map((field) => ({
          id: `line-${index}-${field}`,
          control: this.lines.at(index).get(field),
          messages: Object.fromEntries(Object.entries(lineMessages[field]).map(([k, m]) => [k, `Line ${index + 1}: ${m}`])),
        })),
      ),
    );
    this.summary.set([...this.errors.summary(), ...lineEntries]);
    if (this.form.invalid) return;

    const value = this.form.getRawValue();
    this.busy.set(true);
    this.api
      .createClaim({
        patientId: Number(value.patientId),
        providerId: Number(value.providerId),
        payerId: Number(value.payerId),
        serviceFromDate: value.serviceFromDate,
        serviceToDate: value.serviceToDate,
        lines: this.lines.controls.map((line) => {
          const v = line.getRawValue() as Record<(typeof lineFieldNames)[number], string>;
          return {
            serviceDate: v.serviceDate,
            procedureCode: v.procedureCode.trim().toUpperCase(),
            modifier: v.modifier.trim().toUpperCase() || null,
            diagnosisCode: v.diagnosisCode.trim().toUpperCase(),
            units: Number(v.units),
            chargeAmount: parseMoney(v.chargeAmount)!,
          };
        }),
      })
      .subscribe({
        next: (created) => {
          this.announcer.announce(`Claim ${created.claimNumber} created.`);
          void this.router.navigate(['/claims', created.claimId], { queryParams: { created: 1 } });
        },
        error: (error: unknown) => {
          this.busy.set(false);
          const problem = toProblem(error);
          this.problem.set(problem);
          if (problem.status === 400 && Object.keys(problem.fieldErrors).length > 0) {
            this.summary.set(this.serverEntries(problem.fieldErrors));
          }
        },
      });
  }

  /** Cross-field date rules: to >= from, and each line within the claim's dates. */
  private applyDateRules(): void {
    const from = this.form.controls.serviceFromDate;
    const to = this.form.controls.serviceToDate;
    to.updateValueAndValidity();   // clears an earlier 'before'
    if (from.value && to.value && to.value < from.value) to.setErrors({ ...to.errors, before: true });

    for (const line of this.lines.controls) {
      const date = line.controls['serviceDate'];
      date.updateValueAndValidity();
      const value = date.value as string;
      if (value && from.value && to.value && (value < from.value || value > to.value)) {
        date.setErrors({ ...date.errors, range: true });
      }
    }
  }

  /** Maps API field names (for example "Lines[0].ProcedureCode") to input ids. */
  private serverEntries(fieldErrors: Record<string, string[]>): FieldMessage[] {
    return Object.entries(fieldErrors).flatMap(([field, messages]) => {
      const line = /^Lines\[(\d+)\]\.(\w+)$/.exec(field);
      const id = line
        ? `line-${line[1]}-${line[2].charAt(0).toLowerCase()}${line[2].slice(1)}`
        : field.charAt(0).toLowerCase() + field.slice(1);
      return messages.map((message) => ({ fieldId: id, message }));
    });
  }
}
