import { describe, expect, it } from 'vitest';
import {
  bookingCreateSchema,
  bookingUpdateSchema,
  coverageGapsSchema,
  coverageRuleSaveSchema,
  daysBetween,
  freeSpacesSchema,
  looksLikeCardNumber,
  seriesCancelSchema,
  seriesCreateSchema,
  taskTemplateSaveSchema,
} from './schemas';

const ID = '11111111-1111-4111-8111-111111111111';
const ID2 = '22222222-2222-4222-8222-222222222222';

const booking = {
  location_id: ID,
  space_id: ID2,
  title: 'Youth practice',
  kind: 'practice',
  start_at: '2026-12-12T23:00:00.000Z',
  end_at: '2026-12-13T00:00:00.000Z',
  client_submission_id: ID2,
  setup_minutes: 0,
  cleanup_minutes: 15,
};

const series = {
  location_id: ID,
  space_id: ID2,
  title: 'Swim team',
  kind: 'practice',
  days_of_week: [1, 3],
  start_time: '18:00:00',
  duration_minutes: 60,
  starts_on: '2026-12-14',
  ends_on: '2027-02-28',
  client_submission_id: ID2,
  setup_minutes: 0,
  cleanup_minutes: 0,
};

function firstMessage(r: { success: boolean; error?: { issues: { message: string }[] } }) {
  return r.error?.issues[0]?.message;
}

describe('bookingCreateSchema', () => {
  it('accepts a good booking, with or without contact details', () => {
    expect(bookingCreateSchema.safeParse(booking).success).toBe(true);
    expect(
      bookingCreateSchema.safeParse({
        ...booking,
        contact_name: 'Pat',
        contact_note: 'Call before 5',
        override: true,
      }).success,
    ).toBe(true);
    expect(bookingCreateSchema.safeParse({ ...booking, contact_name: null }).success).toBe(true);
  });

  it('refuses a bad title, kind, buffer and time range in plain words', () => {
    const msg = (patch: object) =>
      firstMessage(bookingCreateSchema.safeParse({ ...booking, ...patch }));
    expect(msg({ title: '   ' })).toBe('A title needs 1 to 200 characters');
    expect(msg({ title: 'x'.repeat(201) })).toBe('A title needs 1 to 200 characters');
    expect(msg({ kind: 'party' })).toBe('Choose a kind of booking');
    expect(msg({ setup_minutes: 241 })).toBe('Setup and cleanup are 0 to 240 minutes');
    expect(msg({ cleanup_minutes: Number.NaN })).toBe('Setup and cleanup are 0 to 240 minutes');
    expect(msg({ end_at: booking.start_at })).toBe('A booking ends after it starts');
    expect(msg({ end_at: '2026-12-14T00:00:01.000Z' })).toBe('A booking lasts at most 24 hours');
    expect(msg({ start_at: 'soon' })).toBe('That time is not valid');
    expect(msg({ client_submission_id: 'x' })).toBe('Reload the page and try again');
  });

  it('refuses card and account numbers without repeating them', () => {
    const r = bookingCreateSchema.safeParse({
      ...booking,
      contact_note: 'card 4111 1111 1111 1111',
    });
    expect(r.success).toBe(false);
    expect(firstMessage(r)).toBe('Do not enter card or account numbers');
    expect(JSON.stringify(r.error?.issues)).not.toMatch(/4111/);
    expect(
      bookingCreateSchema.safeParse({ ...booking, contact_name: '4111-1111-1111-1111' }).success,
    ).toBe(false);
    expect(looksLikeCardNumber('call 555-1234 after 5')).toBe(false);
    expect(looksLikeCardNumber('1234567890123')).toBe(true);
    expect(looksLikeCardNumber('123456789012')).toBe(false);
  });

  it('limits the contact name and note', () => {
    expect(
      firstMessage(bookingCreateSchema.safeParse({ ...booking, contact_name: 'x'.repeat(201) })),
    ).toBe('A contact name has at most 200 characters');
    expect(
      firstMessage(bookingCreateSchema.safeParse({ ...booking, contact_note: 'x'.repeat(501) })),
    ).toBe('A contact note has at most 500 characters');
  });

  it('rejects unknown keys', () => {
    expect(bookingCreateSchema.safeParse({ ...booking, organization_id: ID }).success).toBe(false);
  });
});

describe('bookingUpdateSchema', () => {
  it('is a full replace with no kind and no submission id', () => {
    const update = {
      booking_id: ID,
      space_id: ID2,
      title: 'Moved',
      start_at: booking.start_at,
      end_at: booking.end_at,
      setup_minutes: 0,
      cleanup_minutes: 0,
      contact_name: null,
      contact_note: null,
    };
    expect(bookingUpdateSchema.safeParse(update).success).toBe(true);
    expect(bookingUpdateSchema.safeParse({ ...update, kind: 'game' }).success).toBe(false);
    expect(bookingUpdateSchema.safeParse({ ...update, end_at: update.start_at }).success).toBe(
      false,
    );
  });
});

describe('seriesCreateSchema', () => {
  it('accepts a weekly pattern of at most 52 weeks', () => {
    expect(seriesCreateSchema.safeParse(series).success).toBe(true);
    expect(seriesCreateSchema.safeParse({ ...series, skip_conflicts: true }).success).toBe(true);
    expect(daysBetween('2026-12-14', '2027-12-12')).toBe(363);
    expect(seriesCreateSchema.safeParse({ ...series, ends_on: '2027-12-12' }).success).toBe(true);
  });

  it('refuses a bad day list, time, length and dates', () => {
    const msg = (patch: object) =>
      firstMessage(seriesCreateSchema.safeParse({ ...series, ...patch }));
    expect(msg({ days_of_week: [] })).toBe('Choose days of the week');
    expect(msg({ days_of_week: [1, 1] })).toBe('Choose days of the week');
    expect(msg({ days_of_week: [8] })).toBeDefined();
    expect(msg({ start_time: '25:00' })).toBe('Choose a start time');
    expect(msg({ duration_minutes: 0 })).toBe('A booking lasts 1 to 1440 minutes');
    expect(msg({ duration_minutes: 1441 })).toBe('A booking lasts 1 to 1440 minutes');
    expect(msg({ duration_minutes: Number.NaN })).toBe('A booking lasts 1 to 1440 minutes');
    expect(msg({ starts_on: '2026-02-30' })).toBe('That date is not valid');
    expect(msg({ ends_on: '2026-12-13' })).toBe('A series ends on or after its first day');
    expect(msg({ ends_on: '2027-12-13' })).toBe('A series spans at most 52 weeks');
  });
});

describe('the other schemas', () => {
  it('seriesCancelSchema needs a local date', () => {
    expect(seriesCancelSchema.safeParse({ series_id: ID, from: '2026-12-14' }).success).toBe(true);
    expect(seriesCancelSchema.safeParse({ series_id: ID, from: '14/12/2026' }).success).toBe(false);
  });

  it('freeSpacesSchema checks the range', () => {
    const q = { location_id: ID, start_at: booking.start_at, end_at: booking.end_at };
    expect(freeSpacesSchema.safeParse(q).success).toBe(true);
    expect(freeSpacesSchema.safeParse({ ...q, end_at: q.start_at }).success).toBe(false);
    expect(freeSpacesSchema.safeParse({ ...q, setup_minutes: 300 }).success).toBe(false);
  });

  it('taskTemplateSaveSchema checks the anchor and the offset', () => {
    const t = {
      location_id: ID,
      booking_kind: 'event',
      task_template_id: ID2,
      anchor: 'before_start',
      offset_minutes: 60,
    };
    expect(taskTemplateSaveSchema.safeParse(t).success).toBe(true);
    expect(taskTemplateSaveSchema.safeParse({ ...t, anchor: 'during' }).success).toBe(false);
    expect(taskTemplateSaveSchema.safeParse({ ...t, offset_minutes: 1441 }).success).toBe(false);
    expect(taskTemplateSaveSchema.safeParse({ ...t, offset_minutes: Number.NaN }).success).toBe(
      false,
    );
    expect(taskTemplateSaveSchema.safeParse({ ...t, booking_kind: 'x' }).success).toBe(false);
  });

  it('coverageRuleSaveSchema takes a space or a kind of space, not both', () => {
    const r = { location_id: ID, position_id: ID2, min_staff: 2 };
    expect(coverageRuleSaveSchema.safeParse(r).success).toBe(true);
    expect(coverageRuleSaveSchema.safeParse({ ...r, space_id: ID }).success).toBe(true);
    expect(
      coverageRuleSaveSchema.safeParse({ ...r, space_kind_id: ID, booking_kind: 'game' }).success,
    ).toBe(true);
    expect(
      firstMessage(coverageRuleSaveSchema.safeParse({ ...r, space_id: ID, space_kind_id: ID2 })),
    ).toBe('Choose a space or a kind of space, not both');
    expect(coverageRuleSaveSchema.safeParse({ ...r, min_staff: 0 }).success).toBe(false);
    expect(coverageRuleSaveSchema.safeParse({ ...r, min_staff: 21 }).success).toBe(false);
  });

  it('coverageGapsSchema allows at most 31 days', () => {
    const q = { location_id: ID, from: '2026-12-10T00:00:00Z', to: '2026-12-12T00:00:00Z' };
    expect(coverageGapsSchema.safeParse(q).success).toBe(true);
    expect(coverageGapsSchema.safeParse({ ...q, to: '2027-02-01T00:00:00Z' }).success).toBe(false);
    expect(coverageGapsSchema.safeParse({ ...q, to: q.from }).success).toBe(false);
  });
});
