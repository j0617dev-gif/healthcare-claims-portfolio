import { HttpErrorResponse } from '@angular/common/http';
import { describe, expect, it } from 'vitest';
import { toProblem } from './problem';

const httpError = (status: number, body: unknown = null) => new HttpErrorResponse({ status, error: body });

describe('toProblem', () => {
  it('shows the message a stored procedure wrote for the user', () => {
    const problem = toProblem(httpError(409, { title: 'Conflict', detail: 'The claim was changed by someone else.' }));
    expect(problem).toEqual({ status: 409, message: 'The claim was changed by someone else.', fieldErrors: {} });
  });

  it('keeps the field errors of a validation response', () => {
    const errors = { PaymentReference: ['PaymentReference is required.'] };
    const problem = toProblem(httpError(400, { title: 'One or more validation errors occurred.', errors }));
    expect(problem.message).toBe('Some of the information is not valid. Check the fields listed and try again.');
    expect(problem.fieldErrors).toEqual(errors);
  });

  it('never shows the details of a server error', () => {
    const problem = toProblem(httpError(500, { detail: 'SqlException: Invalid object name' }));
    expect(problem.message).toBe('Something went wrong on the server. Try again later.');
  });

  it('explains a request that never reached the server', () => {
    expect(toProblem(httpError(0)).message).toContain('could not be reached');
  });

  it('explains a missing permission', () => {
    expect(toProblem(httpError(403)).message).toBe('Your role does not allow this action.');
  });

  it('falls back to the status code when the response has no text', () => {
    expect(toProblem(httpError(404)).message).toBe('The request failed (HTTP 404).');
  });

  it('handles errors that are not HTTP responses', () => {
    expect(toProblem(new Error('boom'))).toEqual({
      status: 0,
      message: 'Something went wrong in the browser. Reload the page and try again.',
      fieldErrors: {},
    });
  });
});
