// Reading the times of a punch form: the local wall-clock times typed (datetime-local) in the
// location's zone, turned into instants. Pure, so it is unit tested. A blank clock-out means the
// punch stays open.
import { zonedLocalToUtc } from '@/lib/time';

export type PunchTimes =
  { ok: true; clockInAt: string; clockOutAt: string | null } | { ok: false; message: string };

export function readPunchTimes(inText: string, outText: string, timeZone: string): PunchTimes {
  const inLocal = inText.trim();
  const outLocal = outText.trim();
  if (inLocal === '') return { ok: false, message: 'Enter the clock-in time.' };
  const clockInAt = zonedLocalToUtc(inLocal, timeZone);
  if (!clockInAt) return { ok: false, message: 'The clock-in time is not valid.' };
  if (outLocal === '') return { ok: true, clockInAt, clockOutAt: null };
  const clockOutAt = zonedLocalToUtc(outLocal, timeZone);
  if (!clockOutAt) return { ok: false, message: 'The clock-out time is not valid.' };
  return { ok: true, clockInAt, clockOutAt };
}
