'use server';

// Drag to move or resize a booking in the day view. Called from the browser with four values
// (booking, space, start, end). The caller needs facility_schedule edit at the booking's location
// (the same rule as the edit page); move_booking checks it again and keeps every other field from
// the booking row it locks (title, setup, cleanup, contact, public name), then runs update_booking
// with every booking rule (clash, closures, opening hours, space moves, write limits), never an
// override. The contact is never read here. Nothing here logs a title.
import { revalidatePath } from 'next/cache';
import { requireModulePermission } from '@/lib/auth';
import { hasPermission } from '@/experiences/admin/access';
import { activeOrgId, BAD_ID } from '@/experiences/admin/actions/helpers';
import { currentTimeMs } from '@/experiences/employee/clock';
import { getBooking, moveBooking } from '@/domains/scheduling';
import { DENIED_ERROR } from '@/lib/db-errors';
import { moveRefusal, parseMove, type MoveResult } from '../facility-move';

export async function moveBookingAction(input: unknown): Promise<MoveResult> {
  const move = parseMove(input);
  if (!move.ok) return move;
  const orgId = await activeOrgId();
  const found = await getBooking(orgId, move.value.booking_id);
  if (!found.ok) return { ok: false, message: found.message };
  const booking = found.data;
  if (!booking) return { ok: false, message: BAD_ID };
  if (!(await hasPermission(orgId, booking.location_id, 'facility_schedule', 'edit'))) {
    return { ok: false, message: DENIED_ERROR };
  }
  // The guard every Server Action calls (answers "not found" if the level changed since).
  await requireModulePermission(orgId, booking.location_id, 'facility_schedule', 'edit');
  const refused = moveRefusal(booking, currentTimeMs());
  if (refused) return { ok: false, message: refused };
  const result = await moveBooking(move.value);
  if (!result.ok) return { ok: false, message: result.message };
  revalidatePath('/app/facility', 'layout');
  return { ok: true };
}
