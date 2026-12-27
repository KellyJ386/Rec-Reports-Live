import { describe, expect, it } from 'vitest';
import { emptyAttention } from '@/domains/organizations';
import { allClear, attentionItems } from './attention';

const LOC = '11111111-1111-4111-8111-111111111111';

describe('attentionItems', () => {
  it('hides every null count', () => {
    expect(attentionItems(emptyAttention(), LOC)).toEqual([]);
    const items = attentionItems({ ...emptyAttention(), overdue_tasks: 2 }, LOC);
    expect(items.map((i) => i.key)).toEqual(['overdue_tasks']);
  });

  it('keeps a zero (the caller may see it) and links each count to its screen with the location', () => {
    const items = attentionItems(
      {
        overdue_tasks: 3,
        uncovered_shifts_48h: 1,
        missed_checklists_today: 0,
        open_checklists_now: 4,
        incidents_waiting: 2,
        accidents_waiting: 5,
        pending_time_off: 6,
        pending_swaps_and_claims: 7,
        handoffs_unread_by_me: 8,
        over_capacity_today: 9,
        coverage_gaps_48h: 10,
        open_urgent_requests: 11,
        overdue_work_orders: 12,
        no_shows_today: 13,
        open_punches_over_16h: 14,
        audit_destruction_pending: 1,
        qualifications_expiring_30d: 0,
        documents_expiring_30d: 2,
        overdue_invoices: 4,
        unpriced_bookings: 5,
        import_sources_failing: 15,
        out_of_range_readings_today: 15,
        missed_readings_today: 16,
        lost_items_past_hold: 31,
        checkouts_overdue: 32,
      },
      LOC,
    );
    expect(items).toHaveLength(25);
    const href = Object.fromEntries(items.map((i) => [i.key, i.href]));
    expect(href.overdue_tasks).toBe(`/app/admin/tasks?location=${LOC}`);
    expect(href.uncovered_shifts_48h).toBe(`/app/admin/schedule?location=${LOC}`);
    expect(href.missed_checklists_today).toBe(`/app/admin/checklists?location=${LOC}`);
    expect(href.open_checklists_now).toBe(`/app/admin/checklists?location=${LOC}`);
    expect(href.incidents_waiting).toBe(`/app/admin/incidents?status=submitted&location=${LOC}`);
    expect(href.accidents_waiting).toBe(`/app/admin/accidents?status=submitted&location=${LOC}`);
    expect(href.pending_time_off).toBe(`/app/admin/schedule/requests?location=${LOC}`);
    expect(href.pending_swaps_and_claims).toBe(`/app/admin/schedule/requests?location=${LOC}`);
    expect(href.handoffs_unread_by_me).toBe(`/app/log?location=${LOC}`);
    expect(href.over_capacity_today).toBe(`/app/headcounts?location=${LOC}`);
    expect(href.coverage_gaps_48h).toBe(`/app/admin/facility?location=${LOC}`);
    expect(href.import_sources_failing).toBe(`/app/admin/facility/imports?location=${LOC}`);
    expect(href.open_urgent_requests).toBe(`/app/admin/maintenance?location=${LOC}`);
    expect(href.overdue_work_orders).toBe(
      `/app/admin/maintenance?tab=orders&overdue=1&location=${LOC}`,
    );
    expect(href.no_shows_today).toBe(`/app/admin/time?location=${LOC}`);
    expect(href.open_punches_over_16h).toBe(`/app/admin/time?view=open&location=${LOC}`);
    expect(href.audit_destruction_pending).toBe(`/app/admin/retention?location=${LOC}`);
    expect(href.qualifications_expiring_30d).toBe(
      `/app/admin/qualifications?view=expiring&location=${LOC}`,
    );
    expect(href.documents_expiring_30d).toBe(`/app/admin/documents?view=expiring&location=${LOC}`);
    expect(href.overdue_invoices).toBe(`/app/admin/billing/aging?location=${LOC}`);
    expect(href.unpriced_bookings).toBe(`/app/admin/billing?location=${LOC}`);
    expect(href.out_of_range_readings_today).toBe(`/app/admin/readings?location=${LOC}`);
    expect(href.missed_readings_today).toBe(`/app/admin/readings?view=missed&location=${LOC}`);
    expect(href.lost_items_past_hold).toBe(`/app/lost-found?show=past&location=${LOC}`);
    expect(href.checkouts_overdue).toBe(`/app/checkout?location=${LOC}`);
    expect(items.find((i) => i.key === 'missed_checklists_today')?.count).toBe(0);
    expect(items.find((i) => i.key === 'qualifications_expiring_30d')?.count).toBe(0);
  });

  it('knows when everything the caller sees is zero', () => {
    expect(allClear([])).toBe(false);
    expect(allClear(attentionItems({ ...emptyAttention(), overdue_tasks: 0 }, LOC))).toBe(true);
    expect(allClear(attentionItems({ ...emptyAttention(), overdue_tasks: 1 }, LOC))).toBe(false);
  });
});
