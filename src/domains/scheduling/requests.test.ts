import { describe, expect, it } from 'vitest';
import {
  REQUEST_TITLE_FALLBACK,
  WAITLIST_TITLE_FALLBACK,
  bookingRequestCreateSchema,
  bookingRequestDeclineSchema,
  bookingRequestIsOpen,
  bookingRequestStatusLabel,
  placeText,
  requestNotificationLink,
  requestNotificationTitle,
  waitlistIsOpen,
  waitlistJoinSchema,
  waitlistLink,
  waitlistNotificationTitle,
  waitlistStatusLabel,
  type PlaceAndTime,
} from './requests';

const LOC = '11111111-1111-4111-8111-111111111111';
const SPACE = '22222222-2222-4222-8222-222222222222';
const CSID = '33333333-3333-4333-8333-333333333333';
const REQ = '44444444-4444-4444-8444-444444444444';

const base = {
  location_id: LOC,
  space_id: SPACE,
  title: 'Birthday party',
  kind: 'rental',
  start_at: '2026-12-21T15:00:00.000Z',
  end_at: '2026-12-21T17:00:00.000Z',
  client_submission_id: CSID,
};

describe('bookingRequestCreateSchema', () => {
  it('accepts a one-time request with an optional contact', () => {
    expect(bookingRequestCreateSchema.safeParse(base).success).toBe(true);
    expect(
      bookingRequestCreateSchema.safeParse({ ...base, contact_name: 'Pat', contact_note: null })
        .success,
    ).toBe(true);
  });

  it('refuses unknown keys (no setup, no override, no weekly fields)', () => {
    expect(bookingRequestCreateSchema.safeParse({ ...base, override: true }).success).toBe(false);
    expect(bookingRequestCreateSchema.safeParse({ ...base, setup_minutes: 10 }).success).toBe(
      false,
    );
  });

  it('mirrors the database limits', () => {
    expect(bookingRequestCreateSchema.safeParse({ ...base, title: '  ' }).success).toBe(false);
    expect(bookingRequestCreateSchema.safeParse({ ...base, kind: 'party' }).success).toBe(false);
    expect(bookingRequestCreateSchema.safeParse({ ...base, end_at: base.start_at }).success).toBe(
      false,
    );
    expect(
      bookingRequestCreateSchema.safeParse({ ...base, end_at: '2026-12-22T16:00:00.000Z' }).success,
    ).toBe(false);
    expect(
      bookingRequestCreateSchema.safeParse({ ...base, client_submission_id: 'x' }).success,
    ).toBe(false);
  });

  it('refuses a card number in the contact without repeating it', () => {
    const r = bookingRequestCreateSchema.safeParse({
      ...base,
      contact_note: '4111 1111 1111 1111',
    });
    expect(r.success).toBe(false);
    expect(JSON.stringify(r.error?.issues)).not.toContain('4111');
  });
});

describe('bookingRequestDeclineSchema', () => {
  it('needs a reason of 1 to 500 characters with no card number', () => {
    expect(
      bookingRequestDeclineSchema.safeParse({ request_id: REQ, reason: 'Closed' }).success,
    ).toBe(true);
    expect(bookingRequestDeclineSchema.safeParse({ request_id: REQ, reason: ' ' }).success).toBe(
      false,
    );
    expect(
      bookingRequestDeclineSchema.safeParse({ request_id: REQ, reason: 'x'.repeat(501) }).success,
    ).toBe(false);
    expect(
      bookingRequestDeclineSchema.safeParse({ request_id: REQ, reason: '4111-1111-1111-1111' })
        .success,
    ).toBe(false);
  });
});

describe('waitlistJoinSchema', () => {
  const w = {
    location_id: LOC,
    space_id: SPACE,
    window_start: base.start_at,
    window_end: base.end_at,
    client_submission_id: CSID,
  };
  it('accepts a window of at most 24 hours', () => {
    expect(waitlistJoinSchema.safeParse(w).success).toBe(true);
    expect(
      waitlistJoinSchema.safeParse({ ...w, window_end: '2026-12-22T16:00:00.000Z' }).success,
    ).toBe(false);
    expect(waitlistJoinSchema.safeParse({ ...w, window_end: w.window_start }).success).toBe(false);
  });
});

describe('status labels', () => {
  const now = Date.parse('2026-12-21T16:00:00.000Z');
  it('names a request in plain words, and a waiting one past its end is Ended', () => {
    expect(bookingRequestStatusLabel('pending', '2026-12-21T17:00:00Z', now)).toBe('Waiting');
    expect(bookingRequestStatusLabel('pending', '2026-12-21T15:00:00Z', now)).toBe('Ended');
    expect(bookingRequestStatusLabel('approved', '2026-12-21T15:00:00Z', now)).toBe('Approved');
    expect(bookingRequestStatusLabel('declined', '2026-12-21T17:00:00Z', now)).toBe('Declined');
    expect(bookingRequestStatusLabel('withdrawn', '2026-12-21T17:00:00Z', now)).toBe('Withdrawn');
    expect(bookingRequestIsOpen('pending', '2026-12-21T17:00:00Z', now)).toBe(true);
    expect(bookingRequestIsOpen('pending', '2026-12-21T15:00:00Z', now)).toBe(false);
    expect(bookingRequestIsOpen('approved', '2026-12-21T17:00:00Z', now)).toBe(false);
  });
  it('names a waitlist entry, which ends on its own', () => {
    expect(waitlistStatusLabel('waiting', '2026-12-21T17:00:00Z', now)).toBe('Waiting');
    expect(waitlistStatusLabel('waiting', '2026-12-21T15:00:00Z', now)).toBe('Ended');
    expect(waitlistStatusLabel('left', '2026-12-21T17:00:00Z', now)).toBe('Left');
    expect(waitlistIsOpen('waiting', '2026-12-21T17:00:00Z', now)).toBe(true);
    expect(waitlistIsOpen('left', '2026-12-21T17:00:00Z', now)).toBe(false);
  });
});

describe('notification titles', () => {
  const place: PlaceAndTime = {
    locationId: LOC,
    locationName: 'Lakeside',
    timezone: 'America/New_York',
    spaceName: 'Court A',
    startAt: '2026-12-21T23:00:00.000Z',
    endAt: '2026-12-22T00:00:00.000Z',
  };
  it('names the space, the location and the local time only', () => {
    expect(placeText(place)).toMatch(/^Court A, Lakeside, .*6:00 PM to 7:00 PM$/);
    expect(requestNotificationTitle('submitted', place)).toMatch(
      /^Space asked for: Court A, Lakeside, /,
    );
    expect(requestNotificationTitle('approved', place)).toMatch(/^Request approved: Court A/);
    expect(requestNotificationTitle('declined', place)).toMatch(/^Request declined: Court A/);
    expect(waitlistNotificationTitle(place)).toMatch(/^A space may be free: Court A, Lakeside, /);
  });
  it('falls back to a fixed sentence without a place', () => {
    expect(requestNotificationTitle('approved', null)).toBe(REQUEST_TITLE_FALLBACK.approved);
    expect(waitlistNotificationTitle(null)).toBe(WAITLIST_TITLE_FALLBACK);
    expect(waitlistNotificationTitle({ ...place, spaceName: ' ' })).toBe(WAITLIST_TITLE_FALLBACK);
  });
  it('links editors to the queue and requesters to their requests', () => {
    expect(requestNotificationLink('submitted', LOC)).toBe(`/app/admin/facility?location=${LOC}`);
    expect(requestNotificationLink('declined', LOC)).toBe('/app/facility/requests');
    expect(waitlistLink(place)).toBe(`/app/facility?location=${LOC}&date=2026-12-21`);
  });
});
