import { FormControl, FormGroup, Validators } from '@angular/forms';
import { describe, expect, it } from 'vitest';
import { FormErrors, addDays, errorMessage, moneyPattern, parseMoney } from './forms';

describe('parseMoney', () => {
  it.each([
    ['125', 125],
    ['125.50', 125.5],
    ['$1,250.50', 1250.5],
    [' 80 ', 80],
  ])('reads %j as %d', (text, expected) => {
    expect(parseMoney(text)).toBe(expected);
  });

  it.each(['', 'abc', '12.345', '-5', '1.2.3'])('rejects %j', (text) => {
    expect(parseMoney(text)).toBeNull();
  });

  it('treats a missing value as no amount', () => {
    expect(parseMoney(null)).toBeNull();
    expect(parseMoney(undefined)).toBeNull();
  });
});

describe('moneyPattern', () => {
  it.each(['125', '125.5', '125.50', '$1,250.50', '1250', ' 80 '])('accepts %j', (text) => {
    expect(moneyPattern.test(text)).toBe(true);
  });

  it.each(['12.345', '1,2', 'abc', '-5', '$'])('rejects %j', (text) => {
    expect(moneyPattern.test(text)).toBe(false);
  });
});

describe('addDays', () => {
  it('crosses month and year ends', () => {
    expect(addDays('2026-02-28', 1)).toBe('2026-03-01');
    expect(addDays('2026-12-31', 1)).toBe('2027-01-01');
    expect(addDays('2026-03-01', -1)).toBe('2026-02-28');
  });

  it('handles a leap day', () => {
    expect(addDays('2028-02-28', 1)).toBe('2028-02-29');
  });
});

describe('errorMessage', () => {
  const messages = { required: 'Enter your name', maxlength: 'Use 50 characters or fewer' };

  it('is null for a valid control', () => {
    expect(errorMessage(new FormControl('Ana', Validators.required), messages)).toBeNull();
  });

  it('gives the message for the failing validator', () => {
    expect(errorMessage(new FormControl('', Validators.required), messages)).toBe('Enter your name');
  });

  it('has a fallback for a validator without a message', () => {
    expect(errorMessage(new FormControl('x', Validators.minLength(2)), messages)).toBe('Check this value.');
  });
});

describe('FormErrors', () => {
  const makeForm = () =>
    new FormGroup({
      userName: new FormControl('', Validators.required),
      role: new FormControl('', Validators.required),
    });
  const messages = { userName: { required: 'Enter your name' }, role: { required: 'Choose a role' } };

  it('flags nothing until the form is submitted', () => {
    const errors = new FormErrors(makeForm(), messages);
    expect(errors.invalid('userName')).toBe(false);
    expect(errors.describedBy('userName', true)).toBe('userName-hint');
  });

  it('lists every invalid field in form order on submit, linked to its input', () => {
    const errors = new FormErrors(makeForm(), messages, { role: 'role-viewer' });
    expect(errors.check()).toBe(false);
    expect(errors.summary()).toEqual([
      { fieldId: 'userName', message: 'Enter your name' },
      { fieldId: 'role-viewer', message: 'Choose a role' },
    ]);
    expect(errors.invalid('userName')).toBe(true);
    expect(errors.describedBy('userName', true)).toBe('userName-hint userName-error');
  });

  it('passes once the fields are valid', () => {
    const form = makeForm();
    const errors = new FormErrors(form, messages);
    form.setValue({ userName: 'Ana', role: 'ClaimsViewer' });
    expect(errors.check()).toBe(true);
    expect(errors.summary()).toEqual([]);
  });

  it('maps the API field names of a 400 response to input ids', () => {
    const errors = new FormErrors(makeForm(), messages);
    errors.showServerErrors({ UserName: ['UserName is too long.'] });
    expect(errors.summary()).toEqual([{ fieldId: 'userName', message: 'UserName is too long.' }]);
  });

  it('clears everything on reset', () => {
    const errors = new FormErrors(makeForm(), messages);
    errors.check();
    errors.reset();
    expect(errors.submitted()).toBe(false);
    expect(errors.summary()).toEqual([]);
  });
});
