import { randomUUID } from 'node:crypto';

/**
 * A fresh id for one filled-in form. It goes in a hidden field, so pressing Submit twice (or a
 * retry) is recognised by the database and writes one run, not two.
 */
export function newSubmissionId(): string {
  return randomUUID();
}
