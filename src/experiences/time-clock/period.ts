import 'server-only';
// Which pay period a screen is about: the periods near today (from the database, which owns the
// pay period rule) and the one picked with ?period=<first day>, else the current one.
import { getPayPeriodsNear, localDateOf, type PayPeriod } from '@/domains/time-clock';
import { currentTimeMs } from '@/experiences/employee/clock';
import type { Result } from '@/lib/db-errors';

export type PeriodChoice = { periods: PayPeriod[]; selected: PayPeriod };

export async function choosePeriod(
  orgId: string,
  zone: string,
  asked: string | undefined,
): Promise<Result<PeriodChoice | null>> {
  const today = localDateOf(currentTimeMs(), zone);
  if (!today) return { ok: false, message: "Could not work out today's date. Try again." };
  const near = await getPayPeriodsNear(orgId, today);
  if (!near.ok) return near;
  const periods = near.data;
  const selected =
    periods.find((p) => p.starts_on === asked) ?? periods.find((p) => p.is_current) ?? periods[0];
  return { ok: true, data: selected ? { periods, selected } : null };
}
