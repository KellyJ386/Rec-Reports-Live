import { beforeEach, describe, expect, it, vi } from 'vitest';

type RpcCall = { name: string; args: Record<string, unknown> };
const calls: RpcCall[] = [];
const filters: [string, unknown][] = [];
let rpcResult: { data: unknown; error: unknown } = { data: null, error: null };
let rows: unknown[] = [];

vi.mock('@/lib/supabase/server', () => ({
  createClient: async () => ({
    rpc: async (name: string, args: Record<string, unknown>) => {
      calls.push({ name, args });
      return rpcResult;
    },
    from: (table: string) => ({
      select: (columns: string) => {
        filters.push(['from', [table, columns]]);
        const chain: Record<string, unknown> = {};
        for (const m of ['eq', 'is', 'lt', 'gt', 'order']) {
          chain[m] = (...a: unknown[]) => {
            filters.push([m, a]);
            return chain;
          };
        }
        chain.range = async () => ({ data: rows, error: null });
        chain.maybeSingle = async () => ({ data: rows[0] ?? null, error: null });
        return chain;
      },
    }),
  }),
}));

import {
  archiveBookingTaskTemplate,
  archiveCoverageRule,
  cancelBooking,
  cancelBookingSeries,
  coverageGaps,
  createBooking,
  createBookingSeries,
  findFreeSpaces,
  getBooking,
  getBookingContact,
  listBookings,
  listBookingTaskTemplates,
  listCoverageRules,
  saveBookingTaskTemplate,
  saveCoverageRule,
  updateBooking,
} from './service';

const ID = '11111111-1111-4111-8111-111111111111';
const ID2 = '22222222-2222-4222-8222-222222222222';

beforeEach(() => {
  calls.length = 0;
  filters.length = 0;
  rows = [];
  rpcResult = { data: null, error: null };
});

describe('scheduling service: bookings', () => {
  it('create_booking passes every argument, trims text and blanks an empty contact', async () => {
    rpcResult = { data: ID2, error: null };
    const res = await createBooking({
      location_id: ID,
      space_id: ID,
      title: '  Youth practice ',
      kind: 'practice',
      start_at: '2026-12-12T23:00:00.000Z',
      end_at: '2026-12-13T00:00:00.000Z',
      client_submission_id: ID2,
      setup_minutes: 10,
      cleanup_minutes: 15,
      contact_name: '   ',
      contact_note: ' Call first ',
    });
    expect(res).toEqual({ ok: true, data: ID2 });
    expect(calls[0]).toEqual({
      name: 'create_booking',
      args: {
        p_location_id: ID,
        p_space_id: ID,
        p_title: 'Youth practice',
        p_kind: 'practice',
        p_start_at: '2026-12-12T23:00:00.000Z',
        p_end_at: '2026-12-13T00:00:00.000Z',
        p_client_submission_id: ID2,
        p_setup_minutes: 10,
        p_cleanup_minutes: 15,
        p_contact_name: null,
        p_contact_note: 'Call first',
        p_override: false,
      },
    });
  });

  it('shows a clash in the database words', async () => {
    rpcResult = {
      data: null,
      error: { code: '23P01', message: 'Court A is already booked Fri Dec 11, 6:00 PM to 7:00 PM' },
    };
    const res = await createBooking({
      location_id: ID,
      space_id: ID,
      title: 'x',
      kind: 'game',
      start_at: '2026-12-12T23:00:00.000Z',
      end_at: '2026-12-13T00:00:00.000Z',
      client_submission_id: ID2,
      setup_minutes: 0,
      cleanup_minutes: 0,
    });
    expect(res).toEqual({
      ok: false,
      message: 'Court A is already booked Fri Dec 11, 6:00 PM to 7:00 PM',
    });
  });

  it('update_booking is a full replace and cancel_booking takes the id', async () => {
    await updateBooking({
      booking_id: ID,
      space_id: ID2,
      title: 'Moved',
      start_at: '2026-12-12T23:00:00.000Z',
      end_at: '2026-12-13T00:00:00.000Z',
      setup_minutes: 0,
      cleanup_minutes: 0,
      override: true,
    });
    expect(calls[0]).toEqual({
      name: 'update_booking',
      args: {
        p_booking_id: ID,
        p_space_id: ID2,
        p_title: 'Moved',
        p_start_at: '2026-12-12T23:00:00.000Z',
        p_end_at: '2026-12-13T00:00:00.000Z',
        p_setup_minutes: 0,
        p_cleanup_minutes: 0,
        p_contact_name: null,
        p_contact_note: null,
        p_override: true,
      },
    });
    expect(await cancelBooking(ID)).toEqual({ ok: true, data: null });
    expect(calls[1]).toEqual({ name: 'cancel_booking', args: { p_booking_id: ID } });
  });

  it('create_booking_series returns the series answer, nothing written included', async () => {
    rpcResult = {
      data: [
        {
          series_id: null,
          booking_count: 0,
          clash_dates: ['2026-12-14'],
          closed_dates: null,
          dst_dates: ['2027-03-14'],
        },
      ],
      error: null,
    };
    const res = await createBookingSeries({
      location_id: ID,
      space_id: ID,
      title: 'Swim',
      kind: 'practice',
      days_of_week: [1],
      start_time: '18:00:00',
      duration_minutes: 60,
      starts_on: '2026-12-14',
      ends_on: '2027-01-31',
      client_submission_id: ID2,
      setup_minutes: 0,
      cleanup_minutes: 0,
      skip_conflicts: true,
    });
    expect(res).toEqual({
      ok: true,
      data: {
        series_id: null,
        booking_count: 0,
        clash_dates: ['2026-12-14'],
        closed_dates: [],
        dst_dates: ['2027-03-14'],
      },
    });
    expect(calls[0]?.args).toMatchObject({
      p_days_of_week: [1],
      p_start_time: '18:00:00',
      p_skip_conflicts: true,
      p_override: false,
    });
  });

  it('cancel_booking_series returns how many were cancelled', async () => {
    rpcResult = { data: 7, error: null };
    expect(await cancelBookingSeries({ series_id: ID, from: '2026-12-14' })).toEqual({
      ok: true,
      data: 7,
    });
    expect(calls[0]).toEqual({
      name: 'cancel_booking_series',
      args: { p_series_id: ID, p_from: '2026-12-14' },
    });
  });

  it('find_free_spaces and coverage_gaps pass the window', async () => {
    rpcResult = { data: [{ space_id: ID, space_name: 'Gym' }], error: null };
    const free = await findFreeSpaces({
      location_id: ID,
      start_at: '2026-12-12T23:00:00.000Z',
      end_at: '2026-12-13T00:00:00.000Z',
    });
    expect(free.ok && free.data).toHaveLength(1);
    expect(calls[0]?.args).toMatchObject({ p_setup_minutes: 0, p_cleanup_minutes: 0 });
    rpcResult = { data: null, error: null };
    const gaps = await coverageGaps(ID, { from: 'a', to: 'b' });
    expect(gaps).toEqual({ ok: true, data: [] });
    expect(calls[1]).toEqual({
      name: 'coverage_gaps',
      args: { p_location_id: ID, p_from: 'a', p_to: 'b' },
    });
  });
});

describe('scheduling service: configuration', () => {
  it('saves and archives booking task templates and coverage rules through their RPCs', async () => {
    rpcResult = { data: ID2, error: null };
    await saveBookingTaskTemplate({
      location_id: ID,
      booking_kind: 'event',
      task_template_id: ID2,
      anchor: 'before_start',
      offset_minutes: 60,
    });
    await archiveBookingTaskTemplate(ID, false);
    await saveCoverageRule({
      location_id: ID,
      position_id: ID2,
      min_staff: 2,
      booking_kind: 'game',
    });
    await archiveCoverageRule(ID, true);
    expect(calls.map((c) => c.name)).toEqual([
      'save_booking_task_template',
      'archive_booking_task_template',
      'save_coverage_rule',
      'archive_coverage_rule',
    ]);
    expect(calls[0]?.args).toMatchObject({
      p_booking_task_template_id: null,
      p_offset_minutes: 60,
    });
    expect(calls[1]?.args).toEqual({ p_booking_task_template_id: ID, p_archived: false });
    expect(calls[2]?.args).toEqual({
      p_location_id: ID,
      p_position_id: ID2,
      p_min_staff: 2,
      p_booking_kind: 'game',
      p_space_id: null,
      p_space_kind_id: null,
      p_rule_id: null,
    });
    expect(calls[3]?.args).toEqual({ p_rule_id: ID, p_archived: true });
  });

  it('maps a refusal to a plain sentence, not the database text', async () => {
    rpcResult = {
      data: null,
      error: { code: '42501', message: 'not allowed' },
    };
    expect(await saveCoverageRule({ location_id: ID, position_id: ID2, min_staff: 1 })).toEqual({
      ok: false,
      message: 'You are not allowed to do that.',
    });
  });
});

describe('scheduling service: reads', () => {
  it('lists the confirmed bookings of a location in a window widened by the longest buffer', async () => {
    rows = [{ id: ID }];
    const res = await listBookings(ID2, ID, {
      start: '2026-12-11T05:00:00.000Z',
      end: '2026-12-12T05:00:00.000Z',
    });
    expect(res).toEqual({ ok: true, data: [{ id: ID }] });
    expect(filters).toContainEqual(['eq', ['organization_id', ID2]]);
    expect(filters).toContainEqual(['eq', ['location_id', ID]]);
    expect(filters).toContainEqual(['eq', ['status', 'confirmed']]);
    expect(filters).toContainEqual(['lt', ['start_at', '2026-12-12T09:00:00.000Z']]);
    expect(filters).toContainEqual(['gt', ['end_at', '2026-12-11T01:00:00.000Z']]);
  });

  it('never selects the contact columns (or *); the contact comes from booking_contact', async () => {
    rows = [{ id: ID }];
    await getBooking(ID2, ID);
    await listBookings(ID2, ID, {
      start: '2026-12-11T05:00:00.000Z',
      end: '2026-12-12T05:00:00.000Z',
    });
    const selects = filters
      .filter((f) => f[0] === 'from')
      .map((f) => String((f[1] as string[])[1]));
    expect(selects).toHaveLength(2);
    for (const columns of selects) {
      expect(columns).not.toContain('contact');
      expect(columns).not.toContain('*');
    }
    rpcResult = { data: [{ contact_name: 'Pat', contact_note: null }], error: null };
    expect(await getBookingContact(ID)).toEqual({
      ok: true,
      data: { contact_name: 'Pat', contact_note: null },
    });
    expect(calls.at(-1)).toEqual({ name: 'booking_contact', args: { p_booking_id: ID } });
    rpcResult = { data: null, error: { code: '42501', message: 'not allowed' } };
    expect((await getBookingContact(ID)).ok).toBe(false);
  });

  it('hides archived templates and rules unless asked', async () => {
    await listBookingTaskTemplates(ID2, ID);
    await listCoverageRules(ID2, ID);
    expect(filters.filter((f) => f[0] === 'is')).toHaveLength(2);
    filters.length = 0;
    await listBookingTaskTemplates(ID2, ID, true);
    expect(filters.filter((f) => f[0] === 'is')).toHaveLength(0);
  });
});
