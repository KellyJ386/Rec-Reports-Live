// Pure helpers for the checklists domain: which runs are open, upcoming or past, and the
// conversion of a filled-in form (text from the browser) into typed answers.
import type { FormField } from '@/domains/forms';

export type RunTiming = 'upcoming' | 'open' | 'late' | 'past_due' | 'done' | 'missed';

/**
 * Minutes after its due time a scheduled run can still be sent (it is then saved as late).
 * Mirrors private.checklist_late_minutes() in 20261208000200.
 */
export const LATE_MINUTES = 60;

/**
 * Where a run stands now. A run past its due time can still be sent for LATE_MINUTES ("late").
 * After that, until the sweep marks it missed, it is "past_due": it cannot be started any more
 * (the database says "this checklist is closed").
 */
export function runTiming(
  run: { status: string; opens_at: string | null; due_at: string | null },
  now: Date,
): RunTiming {
  if (run.status === 'completed') return 'done';
  if (run.status === 'missed') return 'missed';
  const t = now.getTime();
  if (run.opens_at && Date.parse(run.opens_at) > t) return 'upcoming';
  if (run.due_at) {
    const due = Date.parse(run.due_at);
    if (due + LATE_MINUTES * 60_000 < t) return 'past_due';
    if (due < t) return 'late';
  }
  return 'open';
}

/** Can the run be filled in now (open, or within the late window)? */
export function canFillIn(timing: RunTiming): boolean {
  return timing === 'open' || timing === 'late';
}

export const TIMING_LABELS: Record<RunTiming, string> = {
  upcoming: 'Not open yet',
  open: 'Open now',
  late: 'Late',
  past_due: 'Past due',
  done: 'Done',
  missed: 'Missed',
};

/** The form field name used for an answer in the fill-in form. */
export function answerName(key: string): string {
  return `a_${key}`;
}

type RawFields = {
  get(name: string): FormDataEntryValue | null;
  getAll(name: string): FormDataEntryValue[];
};

function text(value: FormDataEntryValue | null): string {
  return typeof value === 'string' ? value : '';
}

/**
 * Typed answers (not yet validated) from the fill-in form. Numbers that are not numbers stay as
 * the typed text so validation names the field. Nothing is trimmed or fixed up here: the
 * answers schema decides what is valid.
 */
export function answersFromForm(
  fields: readonly FormField[],
  data: RawFields,
): Record<string, unknown> {
  const answers: Record<string, unknown> = {};
  for (const f of fields) {
    const name = answerName(f.key);
    switch (f.type) {
      case 'multi_choice':
        answers[f.key] = data.getAll(name).filter((v): v is string => typeof v === 'string');
        break;
      case 'number': {
        const raw = text(data.get(name)).trim();
        answers[f.key] = raw === '' ? null : /^-?\d+(\.\d+)?$/.test(raw) ? Number(raw) : raw;
        break;
      }
      case 'yes_no': {
        const raw = text(data.get(name));
        answers[f.key] = raw === 'yes' ? true : raw === 'no' ? false : null;
        break;
      }
      default:
        answers[f.key] = text(data.get(name));
    }
  }
  return answers;
}

/** A field's label by key, for listing failed items. */
export function failedItemLabels(
  fields: readonly FormField[],
  failed: readonly string[],
): string[] {
  const label = new Map(fields.map((f) => [f.key, f.label]));
  return failed.map((k) => label.get(k) ?? k);
}

/** "Mon 9:00 AM" in the location's time zone (a run's time is always shown in its own zone). */
export function formatRunTime(iso: string | null, timeZone: string): string {
  if (!iso) return '';
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) return '';
  try {
    return new Intl.DateTimeFormat('en-US', {
      weekday: 'short',
      hour: 'numeric',
      minute: '2-digit',
      timeZone,
    }).format(date);
  } catch {
    return '';
  }
}
