// Pure logic for the maintenance domain: plain labels, dates, the overdue test, the history lines
// of a work order and the warning text for a booking. No database access and no server imports,
// so it is unit tested directly. Dates of a work order or a plan are local calendar dates of its
// location (no time zone shift): compared and shown as written.
import {
  ASSET_STATUSES,
  PRIORITIES,
  URGENCIES,
  WORKING_STATUSES,
  WORK_ORDER_STATUSES,
  type IntervalUnit,
} from './schemas';

const ASSET_STATUS_LABELS: Readonly<Record<string, string>> = {
  in_service: 'In service',
  out_of_service: 'Out of service',
  retired: 'Retired',
};
const URGENCY_LABELS: Readonly<Record<string, string>> = {
  low: 'Low',
  normal: 'Normal',
  urgent: 'Urgent',
};
const PRIORITY_LABELS: Readonly<Record<string, string>> = {
  low: 'Low',
  normal: 'Normal',
  high: 'High',
  urgent: 'Urgent',
};
const WORK_ORDER_STATUS_LABELS: Readonly<Record<string, string>> = {
  open: 'Open',
  in_progress: 'In progress',
  on_hold: 'On hold',
  done: 'Done',
  cancelled: 'Cancelled',
};
const REQUEST_STATUS_LABELS: Readonly<Record<string, string>> = {
  new: 'Waiting',
  accepted: 'Accepted',
  declined: 'Declined',
};
const SOURCE_LABELS: Readonly<Record<string, string>> = {
  request: 'Problem report',
  checklist: 'Failed checklist item',
  preventive: 'Preventive plan',
  manual: 'Made by hand',
  rink_alert: 'Rink alert',
};

const label = (map: Readonly<Record<string, string>>, value: string) => map[value] ?? value;

export const ASSET_STATUS_OPTIONS = ASSET_STATUSES.map((value) => ({
  value,
  label: ASSET_STATUS_LABELS[value] ?? value,
}));
export const URGENCY_OPTIONS = URGENCIES.map((value) => ({
  value,
  label: URGENCY_LABELS[value] ?? value,
}));
export const PRIORITY_OPTIONS = PRIORITIES.map((value) => ({
  value,
  label: PRIORITY_LABELS[value] ?? value,
}));
/** open / in progress / on hold / done: what a person may move a work order to. */
export const WORKING_STATUS_OPTIONS = WORKING_STATUSES.map((value) => ({
  value,
  label: WORK_ORDER_STATUS_LABELS[value] ?? value,
}));
export const WORK_ORDER_STATUS_OPTIONS = WORK_ORDER_STATUSES.map((value) => ({
  value,
  label: WORK_ORDER_STATUS_LABELS[value] ?? value,
}));

export const assetStatusLabel = (v: string) => label(ASSET_STATUS_LABELS, v);
export const urgencyLabel = (v: string) => label(URGENCY_LABELS, v);
export const priorityLabel = (v: string) => label(PRIORITY_LABELS, v);
export const workOrderStatusLabel = (v: string) => label(WORK_ORDER_STATUS_LABELS, v);
export const requestStatusLabel = (v: string) => label(REQUEST_STATUS_LABELS, v);
export const sourceLabel = (v: string) => label(SOURCE_LABELS, v);

/** A work order that is still being worked on (not done, not cancelled). */
export function isWorking(status: string): boolean {
  return status === 'open' || status === 'in_progress' || status === 'on_hold';
}

/** Open, in progress or on hold and due before `today` (both YYYY-MM-DD, the location's date). */
export function isOverdue(wo: { status: string; due_on: string | null }, today: string): boolean {
  return isWorking(wo.status) && wo.due_on !== null && wo.due_on < today;
}

const DATE_ONLY = /^\d{4}-\d{2}-\d{2}$/;

/** A YYYY-MM-DD search param that is a real calendar date, else null. */
export function parseDateOnly(value: string | undefined): string | null {
  if (!value || !DATE_ONLY.test(value)) return null;
  const ms = Date.parse(`${value}T00:00:00Z`);
  return !Number.isNaN(ms) && new Date(ms).toISOString().slice(0, 10) === value ? value : null;
}

/** The local calendar date (YYYY-MM-DD) of an instant in a time zone. */
export function localDate(ms: number, timeZone: string): string {
  try {
    const parts = new Intl.DateTimeFormat('en-US', {
      timeZone,
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
    }).formatToParts(new Date(ms));
    const get = (type: string) => parts.find((p) => p.type === type)?.value ?? '';
    return `${get('year')}-${get('month')}-${get('day')}`;
  } catch {
    return new Date(ms).toISOString().slice(0, 10);
  }
}

/** "Fri Dec 11, 2026" for a calendar date; the date itself when it is not valid. */
export function formatDateOnly(date: string | null | undefined): string {
  const ok = parseDateOnly(date ?? undefined);
  if (!ok) return date ?? '';
  return new Intl.DateTimeFormat('en-US', {
    timeZone: 'UTC',
    weekday: 'short',
    month: 'short',
    day: 'numeric',
    year: 'numeric',
  }).format(new Date(`${ok}T00:00:00Z`));
}

/** "Every 3 months", "Every week", "Every 14 days". */
export function describeInterval(count: number, unit: string): string {
  const name = unit === 'month' ? 'month' : unit === 'week' ? 'week' : 'day';
  return count === 1 ? `Every ${name}` : `Every ${count} ${name}s`;
}

export const INTERVAL_UNIT_OPTIONS: readonly { value: IntervalUnit; label: string }[] = [
  { value: 'day', label: 'days' },
  { value: 'week', label: 'weeks' },
  { value: 'month', label: 'months' },
];

/** One line of a work order's history, in plain words (the author is named by the caller). */
export function describeUpdate(u: {
  kind: string;
  from_status: string | null;
  to_status: string | null;
  assigned_person_id: string | null;
}): string {
  if (u.kind === 'created') return 'Work order made';
  if (u.kind === 'assigned') return u.assigned_person_id ? 'Owner changed' : 'Owner removed';
  if (u.to_status) {
    return u.from_status
      ? `Status: ${workOrderStatusLabel(u.from_status)} to ${workOrderStatusLabel(u.to_status)}`
      : `Status: ${workOrderStatusLabel(u.to_status)}`;
  }
  return 'Note';
}

/** The warning line on a booking: "Out of service: Dehumidifier 2". */
export function outOfServiceWarning(assetName: string): string {
  return `Out of service: ${assetName.trim() === '' ? 'An asset' : assetName.trim()}`;
}

/** A dropdown label for an asset: its name, then its tag. */
export function assetOptionLabel(a: { name: string; tag: string | null }): string {
  return a.tag ? `${a.name} (${a.tag})` : a.name;
}

/** Text on one line, cut to `max` characters with an ellipsis (a title suggested from a summary). */
export function clipText(text: string, max: number): string {
  const flat = text.replace(/\s+/g, ' ').trim();
  return flat.length <= max ? flat : `${flat.slice(0, Math.max(0, max - 1)).trimEnd()}…`;
}
