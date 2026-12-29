// Pure helpers for recurring reminders: labels and the plain words for when one repeats.
import { formatClock, weekdayLabel } from '@/lib/time';
import type { Audience, Screen } from './schemas';

export const AUDIENCE_LABELS: Record<Audience, string> = {
  everyone: 'Everyone who works here',
  on_shift: 'Whoever is on shift then',
  job_title: 'People with one job title',
};

export const SCREEN_LABELS: Record<Screen, string> = {
  checklists: 'Checklists',
  readings: 'Readings',
  headcounts: 'Headcounts',
  log: 'Log',
  report: 'Report',
  maintenance: 'Maintenance',
  schedule: 'Schedule',
  time: 'My time',
  documents: 'Documents',
  'my-work': 'My work',
};

export type RepeatFields = {
  repeats: string;
  days_of_week: number[] | null;
  day_of_month: number | null;
  at_time: string;
};

/** "Every day at 9:00 AM", "Mon, Wed at 9:00 AM", "Day 31 of the month (or the last day) at ...". */
export function repeatText(r: RepeatFields): string {
  const at = formatClock(r.at_time);
  if (r.repeats === 'monthly') {
    const day = r.day_of_month ?? 1;
    return `Day ${day} of the month${day > 28 ? ' (or the last day)' : ''} at ${at}`;
  }
  const days = [...new Set(r.days_of_week ?? [])].sort((a, b) => a - b);
  if (days.length === 7) return `Every day at ${at}`;
  if (days.join() === '1,2,3,4,5') return `Monday to Friday at ${at}`;
  return `${days.map((d) => weekdayLabel(d).slice(0, 3)).join(', ')} at ${at}`;
}

/** The app path a reminder's notification opens. */
export function screenPath(screen: string | null): string {
  return screen !== null && Object.hasOwn(SCREEN_LABELS, screen) ? `/app/${screen}` : '/app';
}
