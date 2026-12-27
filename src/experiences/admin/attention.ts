// The "Needs attention" counts: which to show, their labels and where each one links. Shared by
// the admin home, "All my locations" (/app/admin/attention) and its CSV, so they stay in step.
// Pure (no server imports) so it is unit tested. The database decides which counts the caller may
// see (admin_attention returns null for the rest); a null count is left out here, never shown
// as zero. Counts only: nothing here holds report text.
import { buildHref } from '@/lib/paging';
import type { AdminAttention } from '@/domains/organizations';

export type AttentionItem = {
  key: keyof AdminAttention;
  label: string;
  count: number;
  href: string;
};

type Spec = {
  key: keyof AdminAttention;
  label: string;
  path: string;
  params?: Record<string, string>;
};

// Order: what is most urgent for a manager first.
const SPECS: readonly Spec[] = [
  {
    key: 'accidents_waiting',
    label: 'Accident reports waiting for review',
    path: '/app/admin/accidents',
    params: { status: 'submitted' },
  },
  {
    key: 'incidents_waiting',
    label: 'Incident reports waiting for review',
    path: '/app/admin/incidents',
    params: { status: 'submitted' },
  },
  { key: 'over_capacity_today', label: 'Counts over capacity today', path: '/app/headcounts' },
  {
    key: 'coverage_gaps_48h',
    label: 'Bookings short of staff in the next 48 hours',
    path: '/app/admin/facility',
  },
  {
    key: 'import_sources_failing',
    label: 'Schedule imports that need attention',
    path: '/app/admin/facility/imports',
  },
  {
    key: 'open_urgent_requests',
    label: 'Urgent problem reports waiting',
    path: '/app/admin/maintenance',
  },
  {
    key: 'overdue_work_orders',
    label: 'Overdue work orders',
    path: '/app/admin/maintenance',
    params: { tab: 'orders', overdue: '1' },
  },
  {
    key: 'out_of_range_readings_today',
    label: 'Readings out of range today',
    path: '/app/admin/readings',
  },
  {
    key: 'missed_readings_today',
    label: 'Missed readings today',
    path: '/app/admin/readings',
    params: { view: 'missed' },
  },
  { key: 'no_shows_today', label: 'No-shows today', path: '/app/admin/time' },
  {
    key: 'open_punches_over_16h',
    label: 'People clocked in for over 16 hours',
    path: '/app/admin/time',
    params: { view: 'open' },
  },
  {
    key: 'qualifications_expiring_30d',
    label: 'Qualifications running out in 30 days',
    path: '/app/admin/qualifications',
    params: { view: 'expiring' },
  },
  {
    key: 'documents_expiring_30d',
    label: 'Documents running out in 30 days',
    path: '/app/admin/documents',
    params: { view: 'expiring' },
  },
  {
    key: 'audit_destruction_pending',
    label: 'Audit log deletions waiting for approval',
    path: '/app/admin/retention',
  },
  { key: 'overdue_invoices', label: 'Invoices past due', path: '/app/admin/billing/aging' },
  {
    key: 'unpriced_bookings',
    label: 'Bookings with no price yet',
    path: '/app/admin/billing',
  },
  {
    key: 'checkouts_overdue',
    label: 'Equipment not back on time',
    path: '/app/checkout',
  },
  {
    key: 'lost_items_past_hold',
    label: 'Found items past their holding time',
    path: '/app/lost-found',
    params: { show: 'past' },
  },
  { key: 'overdue_tasks', label: 'Overdue tasks', path: '/app/admin/tasks' },
  {
    key: 'uncovered_shifts_48h',
    label: 'Open shifts in the next 48 hours',
    path: '/app/admin/schedule',
  },
  {
    key: 'missed_checklists_today',
    label: 'Missed checklists today',
    path: '/app/admin/checklists',
  },
  { key: 'open_checklists_now', label: 'Checklists open now', path: '/app/admin/checklists' },
  {
    key: 'pending_time_off',
    label: 'Time off requests waiting',
    path: '/app/admin/schedule/requests',
  },
  {
    key: 'pending_swaps_and_claims',
    label: 'Swaps, drops and shift claims waiting',
    path: '/app/admin/schedule/requests',
  },
  { key: 'handoffs_unread_by_me', label: 'Handoffs you have not read', path: '/app/log' },
];

export type AttentionField = { key: keyof AdminAttention; label: string };

/** Every count, in the order the screens show them, with its label (no links). */
export const ATTENTION_FIELDS: readonly AttentionField[] = SPECS.map(({ key, label }) => ({
  key,
  label,
}));

/** The screen a count links to, at one location. */
export function attentionHref(key: keyof AdminAttention, locationId: string): string {
  const spec = SPECS.find((s) => s.key === key);
  if (!spec) return buildHref('/app/admin', { location: locationId });
  return buildHref(spec.path, { ...spec.params, location: locationId });
}

/** The counts the caller may see, in order, each with its link (the location is passed on). */
export function attentionItems(attention: AdminAttention, locationId: string): AttentionItem[] {
  const items: AttentionItem[] = [];
  for (const spec of SPECS) {
    const count = attention[spec.key];
    if (count === null || count === undefined) continue;
    items.push({
      key: spec.key,
      label: spec.label,
      count,
      href: attentionHref(spec.key, locationId),
    });
  }
  return items;
}

/**
 * The counts to show as columns when several locations sit side by side: those the caller may see
 * at one location at least. A count null everywhere (no permission anywhere) has no column.
 */
export function visibleFields(rows: readonly (AdminAttention | null)[]): AttentionField[] {
  return ATTENTION_FIELDS.filter((f) =>
    rows.some((r) => r !== null && r[f.key] !== null && r[f.key] !== undefined),
  );
}

/** True when every count the caller may see is zero (and there is at least one). */
export function allClear(items: readonly AttentionItem[]): boolean {
  return items.length > 0 && items.every((i) => i.count === 0);
}
