// Input of a drag in the day view (/app/facility): which booking, the space it was dropped on and
// its new start and end. The browser sends only these four values; the server reads the rest of
// the booking (title, setup, cleanup) and its contact itself and sends update_booking the same
// full replace the edit page does, so every database rule still applies. Pure: unit tested.
import { z } from 'zod';
import { firstIssue } from '@/lib/auth/schemas';
import {
  bookingUpdateSchema,
  type BookingContact,
  type BookingDetail,
  type BookingUpdate,
} from '@/domains/scheduling';

const ID = z.guid('Reload the page and try again');
// Instants as the browser's Date#toISOString writes them (UTC, with milliseconds or without).
const instant = z.iso.datetime({ offset: false, message: 'That time is not valid' });

export const bookingMoveSchema = z.strictObject({
  booking_id: ID,
  space_id: ID,
  start_at: instant,
  end_at: instant,
});

export type BookingMove = z.infer<typeof bookingMoveSchema>;

export type MoveResult = { ok: true } | { ok: false; message: string };

/** Checks what the browser sent. */
export function parseMove(
  input: unknown,
): { ok: true; value: BookingMove } | { ok: false; message: string } {
  const parsed = bookingMoveSchema.safeParse(input);
  return parsed.success
    ? { ok: true, value: parsed.data }
    : { ok: false, message: firstIssue(parsed.error) };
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

/**
 * The update_booking input for a drop: the new space and time, everything else as it is now (the
 * contact included, because update_booking replaces it). Never an override: like the edit form
 * left unticked, a move outside opening hours or into a closure is refused by the database.
 */
export function buildMoveUpdate(
  booking: Pick<BookingDetail, 'id' | 'title' | 'setup_minutes' | 'cleanup_minutes'>,
  contact: BookingContact,
  move: BookingMove,
): { ok: true; value: BookingUpdate } | { ok: false; message: string } {
  if (move.booking_id !== booking.id)
    return { ok: false, message: 'Reload the page and try again' };
  const parsed = bookingUpdateSchema.safeParse({
    booking_id: booking.id,
    space_id: move.space_id,
    title: booking.title,
    start_at: move.start_at,
    end_at: move.end_at,
    setup_minutes: booking.setup_minutes,
    cleanup_minutes: booking.cleanup_minutes,
    contact_name: contact.contact_name,
    contact_note: contact.contact_note,
    override: false,
  });
  return parsed.success
    ? { ok: true, value: parsed.data }
    : { ok: false, message: firstIssue(parsed.error) };
}
