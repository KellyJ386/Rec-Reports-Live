// Pure helpers for the retention and legal hold screens: keep-period choices and words, sizes,
// statuses and the one-line summary of a hold. No I/O.

/** Keep-period choices on the settings screen (0 = forever). */
export const KEEP_PRESETS: ReadonlyArray<{ days: number; label: string }> = [
  { days: 30, label: '30 days' },
  { days: 90, label: '90 days' },
  { days: 180, label: '6 months' },
  { days: 365, label: '1 year' },
  { days: 730, label: '2 years' },
  { days: 1095, label: '3 years' },
  { days: 1825, label: '5 years' },
  { days: 2555, label: '7 years' },
  { days: 3650, label: '10 years' },
  { days: 0, label: 'Forever' },
];

/** The choices at or above a floor, plus the current value when it is not a preset. */
export function keepChoices(
  floorDays: number,
  current: number,
): ReadonlyArray<{ days: number; label: string }> {
  const choices = KEEP_PRESETS.filter((p) => p.days === 0 || p.days >= floorDays);
  if (current !== 0 && !choices.some((c) => c.days === current)) {
    return [...choices, { days: current, label: keepLabel(current) }].sort(
      (a, b) => (a.days === 0 ? Infinity : a.days) - (b.days === 0 ? Infinity : b.days),
    );
  }
  return choices;
}

/** "Forever", a preset's words ("7 years") or "45 days". */
export function keepLabel(days: number): string {
  if (days === 0) return 'Forever';
  const preset = KEEP_PRESETS.find((p) => p.days === days);
  if (preset) return preset.label;
  return days === 1 ? '1 day' : `${days.toLocaleString('en-US')} days`;
}

/** "512 B", "3.4 KB", "1.2 MB". */
export function formatBytes(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes < 0) return '';
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

/**
 * Kinds of record a hold can name, in the screen's order. audit_log is held by range only. The
 * database has the same list (private.retention_registry, archivable rows) and refuses others.
 */
export const HOLD_RECORD_TYPES: ReadonlyArray<{ key: string; label: string; byRecord: boolean }> = [
  { key: 'incidents', label: 'Incidents', byRecord: true },
  { key: 'accidents', label: 'Accidents', byRecord: true },
  { key: 'work_orders', label: 'Work orders', byRecord: true },
  { key: 'maintenance_requests', label: 'Declined problem reports', byRecord: true },
  { key: 'checklist_runs', label: 'Checklists', byRecord: true },
  { key: 'daily_log', label: 'Daily log', byRecord: true },
  { key: 'headcounts', label: 'Headcounts', byRecord: true },
  { key: 'tasks', label: 'Tasks', byRecord: true },
  { key: 'notices', label: 'Notices', byRecord: true },
  { key: 'bookings', label: 'Bookings', byRecord: true },
  { key: 'time_punches', label: 'Time punches', byRecord: true },
  { key: 'lost_items', label: 'Lost and found', byRecord: true },
  { key: 'asset_checkouts', label: 'Equipment loans', byRecord: true },
  { key: 'audit_log', label: 'Audit log', byRecord: false },
];

export function recordTypeLabel(key: string | null): string {
  if (key === null) return 'Every kind of record';
  return HOLD_RECORD_TYPES.find((t) => t.key === key)?.label ?? key;
}

export type DestructionStatus = 'pending' | 'destroyed' | 'cancelled';

export function destructionStatusLabel(status: string): string {
  switch (status) {
    case 'pending':
      return 'Waiting for approval';
    case 'destroyed':
      return 'Deleted';
    case 'cancelled':
      return 'Cancelled';
    default:
      return status;
  }
}

/** How many approvals a pending destruction still needs (two different admins). */
export function approvalsNeeded(d: {
  first_approved_by_person_id: string | null;
  second_approved_by_person_id: string | null;
}): number {
  if (d.first_approved_by_person_id === null) return 2;
  if (d.second_approved_by_person_id === null) return 1;
  return 0;
}

/** The second approval opens this long after the first (approve_audit_destruction, 20261222000700). */
export const SECOND_APPROVAL_WAIT_HOURS = 24;

/** When a different admin may give the second approval (null before the first approval). */
export function secondApprovalOpensAt(firstApprovedAt: string | null): Date | null {
  if (firstApprovedAt === null) return null;
  const t = Date.parse(firstApprovedAt);
  if (Number.isNaN(t)) return null;
  return new Date(t + SECOND_APPROVAL_WAIT_HOURS * 3600 * 1000);
}

/**
 * May a person release this hold: an organization-scope audit_log admin releases every hold; a
 * location admin only holds placed at location scope (release_legal_hold, 20261222000700).
 */
export function canReleaseHold(placedScope: string, isOrgAdmin: boolean): boolean {
  return isOrgAdmin || placedScope === 'location';
}

export type HoldLike = {
  scope: string;
  record_type: string | null;
  record_id: string | null;
  from_date: string | null;
  until_date: string | null;
};

/** "Incidents from 2026-01-01 to 2026-03-31" or "One work order (1a2b3c4d)". */
export function holdSummary(h: HoldLike): string {
  if (h.scope === 'record') {
    return `One record: ${recordTypeLabel(h.record_type)} (${(h.record_id ?? '').slice(0, 8)})`;
  }
  return `${recordTypeLabel(h.record_type)} from ${h.from_date ?? '?'} to ${h.until_date ?? '?'}`;
}

/** Who may download an archive the caller cannot (download_retention_archive decides). */
export function archiveAccessLabel(access: string): string {
  return access === 'restricted'
    ? 'Only accidents admins can download it'
    : "Only that module's admins there can download it";
}
