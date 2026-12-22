// Input of a drag in the day view (/app/facility): which booking, the space it was dropped on and
// its new start and end. The browser sends only these four values; move_booking keeps everything
// else (title, setup, cleanup, contact, public name) from the booking row it locks, and runs
// update_booking, so every database rule still applies. The contact never passes through the app.
// Pure: unit tested.
import { firstIssue } from '@/lib/auth/schemas';
import {
  MAX_BOOKING_MINUTES,
  bookingMoveSchema,
  type BookingDetail,
  type BookingMove,
} from '@/domains/scheduling';

export { bookingMoveSchema, type BookingMove };

export type MoveResult = { ok: true } | { ok: false; message: string };

/** Checks what the browser sent: the four values, a start before the end, at most 24 hours. */
export function parseMove(
  input: unknown,
): { ok: true; value: BookingMove } | { ok: false; message: string } {
  const parsed = bookingMoveSchema.safeParse(input);
  if (!parsed.success) return { ok: false, message: firstIssue(parsed.error) };
  const length = Date.parse(parsed.data.end_at) - Date.parse(parsed.data.start_at);
  if (!(length > 0)) return { ok: false, message: 'A booking ends after it starts' };
  if (length > MAX_BOOKING_MINUTES * 60_000)
    return { ok: false, message: 'A booking lasts at most 24 hours' };
  return { ok: true, value: parsed.data };
}

/** Why a booking cannot be dragged, or null when it can. */
export function moveRefusal(
  booking: Pick<BookingDetail, 'status' | 'end_at' | 'source'>,
  nowMs: number,
): string | null {
  // An imported booking is read only here (the database refuses it too: DETAIL imported_booking).
  if (booking.source === 'imported')
    return 'This booking comes from an outside schedule. Change it there.';
  if (booking.status !== 'confirmed') return 'This booking is cancelled, so it cannot be changed.';
  if (Date.parse(booking.end_at) <= nowMs) return 'A booking that has ended cannot be changed.';
  return null;
}
