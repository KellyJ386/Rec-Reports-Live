import type { ChecklistPort } from './types';

export interface ChecklistSweepResult {
  generated: number;
  missed: number;
}

/**
 * One run of the checklist job: make the runs due in the next `horizonHours`, then mark the
 * ones that ran out of time as missed. The second step runs even when the first fails, so a
 * generation problem never leaves overdue runs open; the first error is then thrown. Both steps
 * are idempotent, so a repeat (or a second worker) changes nothing.
 */
export async function runChecklistSweep(
  port: ChecklistPort,
  horizonHours: number,
): Promise<ChecklistSweepResult> {
  let generated = 0;
  let missed = 0;
  let failure: unknown = null;
  let failed = false;
  try {
    generated = await port.generateRuns(horizonHours);
  } catch (error) {
    failed = true;
    failure = error;
  }
  try {
    missed = await port.markMissed();
  } catch (error) {
    if (!failed) {
      failed = true;
      failure = error;
    }
  }
  if (failed) throw failure;
  return { generated, missed };
}
