// Booking requests and the waitlist (Phase 8, migration 20261225000200): input validation that
// mirrors request_booking, approve_booking_request, decline_booking_request,
// withdraw_booking_request, join_booking_waitlist and leave_booking_waitlist, plus the pure labels
// and notification titles. The database stays the authority. Strict objects: unknown keys are
// rejected. Messages never repeat what was typed (a contact and a decline reason are personal
// free text).
import { z } from 'zod';
import { btrim, charLength } from '@/domains/forms';
import { BOOKING_KINDS, MAX_BOOKING_MINUTES, MAX_TITLE, looksLikeCardNumber } from './schemas';
import { formatBookingSpan, localDateOf } from './logic';

export const MAX_DECLINE_REASON = 500;
/** private.max_pending_booking_requests() and private.max_waitlist_entries_per_person(). */
export const MAX_PENDING_REQUESTS = 20;
export const MAX_WAITLIST_ENTRIES = 20;

const ID = z.guid('Reload the page and try again');
const instant = z.string().refine((v) => !Number.isNaN(Date.parse(v)), 'That time is not valid');

function text(min: number, max: number, message: string) {
  return z.string().refine((v) => {
    const n = charLength(btrim(v));
    return n >= min && n <= max;
  }, message);
}

const optionalText = (max: number, message: string) =>
  z
    .string()
    .nullable()
    .optional()
    .refine((v) => v == null || charLength(btrim(v)) <= max, message)
    .refine((v) => v == null || !looksLikeCardNumber(v), 'Do not enter card or account numbers');

const span = (v: { start: string; end: string }) => Date.parse(v.end) > Date.parse(v.start);
const day = (v: { start: string; end: string }) =>
  Date.parse(v.end) - Date.parse(v.start) <= MAX_BOOKING_MINUTES * 60_000;

/** request_booking: one time. start_at / end_at are UTC ISO strings. */
export const bookingRequestCreateSchema = z
  .strictObject({
    location_id: ID,
    space_id: ID,
    title: text(1, MAX_TITLE, 'A title needs 1 to 200 characters'),
    kind: z.enum(BOOKING_KINDS, 'Choose a kind of booking'),
    start_at: instant,
    end_at: instant,
    client_submission_id: ID,
    contact_name: optionalText(200, 'A contact name has at most 200 characters'),
    contact_note: optionalText(500, 'A contact note has at most 500 characters'),
  })
  .refine((v) => span({ start: v.start_at, end: v.end_at }), {
    message: 'A booking ends after it starts',
    path: ['end_at'],
  })
  .refine((v) => day({ start: v.start_at, end: v.end_at }), {
    message: 'A booking lasts at most 24 hours',
    path: ['end_at'],
  });

/** approve_booking_request. The override (closures and hours) is for facility schedule admins. */
export const bookingRequestApproveSchema = z.strictObject({
  request_id: ID,
  override: z.boolean().optional(),
});

/** decline_booking_request: a reason the requester reads (1 to 500 characters, no card numbers). */
export const bookingRequestDeclineSchema = z.strictObject({
  request_id: ID,
  reason: text(1, MAX_DECLINE_REASON, 'Give a reason of 1 to 500 characters').refine(
    (v) => !looksLikeCardNumber(v),
    'Do not enter card or account numbers',
  ),
});

export const bookingRequestWithdrawSchema = z.strictObject({ request_id: ID });

/** join_booking_waitlist: a window of at most 24 hours. */
export const waitlistJoinSchema = z
  .strictObject({
    location_id: ID,
    space_id: ID,
    window_start: instant,
    window_end: instant,
    client_submission_id: ID,
  })
  .refine((v) => span({ start: v.window_start, end: v.window_end }), {
    message: 'The time must end after it starts',
    path: ['window_end'],
  })
  .refine((v) => day({ start: v.window_start, end: v.window_end }), {
    message: 'Wait for at most 24 hours at a time',
    path: ['window_end'],
  });

export const waitlistLeaveSchema = z.strictObject({ entry_id: ID });

export type BookingRequestCreate = z.infer<typeof bookingRequestCreateSchema>;
export type BookingRequestApprove = z.infer<typeof bookingRequestApproveSchema>;
export type BookingRequestDecline = z.infer<typeof bookingRequestDeclineSchema>;
export type WaitlistJoin = z.infer<typeof waitlistJoinSchema>;

export type RequestStatus = 'pending' | 'approved' | 'declined' | 'withdrawn';

/**
 * A request's status in plain words. A request still waiting after its time has ended can no
 * longer be approved (create_booking refuses the past): "Ended".
 */
export function bookingRequestStatusLabel(status: string, endAt: string, nowMs: number): string {
  switch (status) {
    case 'approved':
      return 'Approved';
    case 'declined':
      return 'Declined';
    case 'withdrawn':
      return 'Withdrawn';
    case 'pending':
      return Date.parse(endAt) <= nowMs ? 'Ended' : 'Waiting';
    default:
      return 'Unknown';
  }
}

/** Whether the requester may still withdraw (and an editor approve or decline). */
export function bookingRequestIsOpen(status: string, endAt: string, nowMs: number): boolean {
  return status === 'pending' && Date.parse(endAt) > nowMs;
}

/** A waitlist entry in plain words: it ends on its own at the window's end (no sweep). */
export function waitlistStatusLabel(status: string, windowEnd: string, nowMs: number): string {
  if (status === 'left') return 'Left';
  if (status !== 'waiting') return 'Unknown';
  return Date.parse(windowEnd) <= nowMs ? 'Ended' : 'Waiting';
}

export function waitlistIsOpen(status: string, windowEnd: string, nowMs: number): boolean {
  return status === 'waiting' && Date.parse(windowEnd) > nowMs;
}

// ---- notifications (names and times only; never a title, a contact or a reason) ----

/** Where and when a notification is about: the database's names and the location's zone. */
export type PlaceAndTime = {
  locationId: string;
  locationName: string;
  timezone: string;
  spaceName: string;
  startAt: string;
  endAt: string;
};

function clip(text: string, max: number): string {
  return text.length <= max ? text : `${text.slice(0, max - 1)}…`;
}

/** "<space>, <location>, <local time>"; '' when a part is missing. */
export function placeText(p: PlaceAndTime): string {
  const when = formatBookingSpan(p.startAt, p.endAt, p.timezone);
  const space = p.spaceName.trim();
  const location = p.locationName.trim();
  if (when === '' || space === '' || location === '') return '';
  return `${space}, ${location}, ${when}`;
}

export const REQUEST_TITLE_FALLBACK = {
  submitted: 'A space was asked for',
  approved: 'Your space request was approved',
  declined: 'Your space request was declined',
} as const;
export const WAITLIST_TITLE_FALLBACK = 'A space may be free';

export type RequestEventKind = keyof typeof REQUEST_TITLE_FALLBACK;

export function requestNotificationTitle(
  kind: RequestEventKind,
  place: PlaceAndTime | null,
): string {
  const where = place ? placeText(place) : '';
  if (where === '') return REQUEST_TITLE_FALLBACK[kind];
  const lead =
    kind === 'submitted'
      ? 'Space asked for'
      : kind === 'approved'
        ? 'Request approved'
        : 'Request declined';
  return clip(`${lead}: ${where}`, 120);
}

/** "A space may be free: <space>, <location>, <local time>" (the person's own waiting window). */
export function waitlistNotificationTitle(place: PlaceAndTime | null): string {
  const where = place ? placeText(place) : '';
  return where === '' ? WAITLIST_TITLE_FALLBACK : clip(`A space may be free: ${where}`, 120);
}

/** Where each notification leads. Editors to the admin queue, requesters to their requests. */
export function requestNotificationLink(kind: RequestEventKind, locationId: string | null): string {
  if (kind === 'submitted') {
    return locationId ? `/app/admin/facility?location=${locationId}` : '/app/admin/facility';
  }
  return '/app/facility/requests';
}

/** A waiting person goes to the day of their window, where they can book or ask. */
export function waitlistLink(place: PlaceAndTime | null): string {
  if (!place) return '/app/facility/requests';
  const ms = Date.parse(place.startAt);
  if (Number.isNaN(ms)) return `/app/facility?location=${place.locationId}`;
  return `/app/facility?location=${place.locationId}&date=${localDateOf(ms, place.timezone)}`;
}
