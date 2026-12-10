import { HttpErrorResponse } from '@angular/common/http';

/** What the UI shows for a failed request. */
export interface Problem {
  status: number;
  message: string;
  /** Field errors from a 400 validation response, keyed by the API's field name (for example "Lines[0].ProcedureCode"). */
  fieldErrors: Record<string, string[]>;
}

/**
 * Turns an HTTP error into a message for the user. The API answers with RFC 9457
 * problem details: business rule messages from the stored procedures arrive in
 * "detail" and are written for users, so they are shown as they are. Server
 * errors never carry details, so they get a generic message.
 */
export function toProblem(error: unknown): Problem {
  if (!(error instanceof HttpErrorResponse)) {
    return { status: 0, message: 'Something went wrong in the browser. Reload the page and try again.', fieldErrors: {} };
  }

  const body = (typeof error.error === 'object' && error.error !== null ? error.error : {}) as {
    detail?: string;
    title?: string;
    errors?: Record<string, string[]>;
  };
  const fieldErrors = body.errors ?? {};

  let message: string;
  switch (true) {
    case error.status === 0:
      message = 'The server could not be reached. Check your connection, or that the API is running, and try again.';
      break;
    case error.status === 400 && Object.keys(fieldErrors).length > 0:
      message = 'Some of the information is not valid. Check the fields listed and try again.';
      break;
    case error.status === 403:
      message = 'Your role does not allow this action.';
      break;
    case error.status >= 500:
      message = 'Something went wrong on the server. Try again later.';
      break;
    default:
      message = body.detail ?? body.title ?? `The request failed (HTTP ${error.status}).`;
  }
  return { status: error.status, message, fieldErrors };
}
