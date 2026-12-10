import { describe, expect, it } from 'vitest';
import { ImportStatusPipe } from './imports';

describe('ImportStatusPipe', () => {
  const pipe = new ImportStatusPipe();

  it.each([
    ['Succeeded', 'Succeeded'],
    ['SucceededWithErrors', 'Succeeded with errors'],
    ['Running', 'Running'],
    ['Failed', 'Failed'],
    ['Skipped', 'Skipped'],
  ])('shows %s as %j', (status, label) => {
    expect(pipe.transform(status)).toBe(label);
  });
});
