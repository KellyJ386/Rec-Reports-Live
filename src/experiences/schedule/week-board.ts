// Pure layout of the admin week board (/app/admin/schedule): an "Open shifts" row first, then a
// row for every person at the location (those without shifts too, so you can see who is free),
// a cell per day, and each person's scheduled hours for the week. No server imports: unit tested.
import { teamWeek, type TeamShift } from './team-layout';

export type BoardShift = TeamShift & { status: string };

export type BoardRow<S> = {
  personId: string | null;
  name: string;
  days: S[][];
  /** Hours on shifts that are not cancelled, to one decimal. */
  hours: number;
};

export function shiftHours(s: { starts_at: string; ends_at: string }): number {
  const ms = Date.parse(s.ends_at) - Date.parse(s.starts_at);
  return ms > 0 ? ms / 3_600_000 : 0;
}

export function weekBoard<S extends BoardShift>(
  shifts: readonly S[],
  dates: readonly string[],
  timeZone: string,
  people: readonly { id: string; name: string }[],
): BoardRow<S>[] {
  const names = new Map(people.map((p) => [p.id, p.name]));
  const rows = teamWeek(shifts, dates, timeZone, (id) => names.get(id) ?? 'Someone');
  const byKey = new Map(rows.map((r) => [r.personId ?? '', r]));
  const hoursOf = (days: S[][]) =>
    Math.round(
      days.flat().reduce((n, s) => n + (s.status === 'cancelled' ? 0 : shiftHours(s)), 0) * 10,
    ) / 10;
  const open = byKey.get('');
  const out: BoardRow<S>[] = [
    {
      personId: null,
      name: 'Open shifts',
      days: open ? open.days : dates.map(() => []),
      hours: open ? hoursOf(open.days) : 0,
    },
  ];
  const seen = new Set<string>();
  const everyone = [
    ...people.map((p) => ({ id: p.id, name: p.name })),
    // Someone on a shift who is no longer listed at the location still shows.
    ...rows
      .filter((r) => r.personId && !names.has(r.personId))
      .map((r) => ({
        id: r.personId as string,
        name: r.name,
      })),
  ].sort((a, b) => a.name.localeCompare(b.name) || a.id.localeCompare(b.id));
  for (const p of everyone) {
    if (seen.has(p.id)) continue;
    seen.add(p.id);
    const r = byKey.get(p.id);
    out.push({
      personId: p.id,
      name: p.name,
      days: r ? r.days : dates.map(() => []),
      hours: r ? hoursOf(r.days) : 0,
    });
  }
  return out;
}

/** Counts for the tiles above the board. */
export function boardTotals(shifts: readonly BoardShift[]): {
  shifts: number;
  open: number;
  hours: number;
} {
  const live = shifts.filter((s) => s.status !== 'cancelled');
  return {
    shifts: live.length,
    open: live.filter((s) => !s.assigned_person_id).length,
    hours: Math.round(live.reduce((n, s) => n + shiftHours(s), 0) * 10) / 10,
  };
}

/** "9a", "5:30p": the short clock time of a shift chip, in the location's zone. */
export function chipClock(iso: string, timeZone: string): string {
  try {
    const parts = new Intl.DateTimeFormat('en-US', {
      timeZone,
      hour: 'numeric',
      minute: '2-digit',
      hour12: true,
    }).formatToParts(new Date(iso));
    const get = (t: string) => parts.find((p) => p.type === t)?.value ?? '';
    const min = get('minute');
    return `${get('hour')}${min === '00' ? '' : `:${min}`}${get('dayPeriod').toLowerCase().startsWith('p') ? 'p' : 'a'}`;
  } catch {
    return '';
  }
}

/** One of six colours for a position, the same every time for the same id. */
export function positionTone(positionId: string): number {
  let h = 0;
  for (const c of positionId) h = (h * 31 + c.charCodeAt(0)) >>> 0;
  return h % 6;
}
