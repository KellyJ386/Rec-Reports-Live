'use server';

// The shared kiosk's Server Actions. No session: the device token is read from the httpOnly
// rr_kiosk cookie and sent, with the PIN, to the kiosk functions through a cookie-less anon
// client (src/domains/time-clock/kiosk-service.ts). A per-IP limit comes first. The PIN is never
// logged, never put in a URL, never stored: it is a Server Action argument and nothing else. A
// wrong PIN is an answer, not an error, because the database must keep the failure count.
import { cookies } from 'next/headers';
import { rateLimited } from '@/lib/rate-limit';
import { RATE_LIMITED_MESSAGE } from '@/lib/rate-limit-constants';
import {
  KIOSK_COOKIE,
  KIOSK_NOT_SET_UP,
  clockText,
  dayClockText,
  kioskCheck,
  kioskCheckSchema,
  kioskClockIn,
  kioskClockInSchema,
  kioskClockOut,
  kioskClockOutSchema,
  kioskDoneText,
  kioskResultText,
  parseBreakMinutes,
  type KioskResult,
} from '@/domains/time-clock';
import type { KioskCheckState, KioskPunchState } from './types';

const TRY_AGAIN = 'That did not work. Try again.';

async function deviceToken(): Promise<string | null> {
  return (await cookies()).get(KIOSK_COOKIE)?.value ?? null;
}

function notSetUp(): { status: 'not_set_up'; message: string } {
  return { status: 'not_set_up', message: KIOSK_NOT_SET_UP };
}

/** wrong_pin stays on the pad; a lock or a turned-off PIN goes back to the names. */
function refusal(
  result: KioskResult,
  lockedUntil: string | null,
): { status: 'wrong' | 'locked'; message: string } {
  return {
    status: result === 'wrong_pin' ? 'wrong' : 'locked',
    message: kioskResultText(result, lockedUntil, Date.now()),
  };
}

/** Step 1: is this the right PIN for this person, and are they clocked in? */
export async function kioskCheckAction(input: {
  personId: string;
  pin: string;
  zone: string;
}): Promise<KioskCheckState> {
  const parsed = kioskCheckSchema.safeParse({ person_id: input.personId, pin: input.pin });
  if (!parsed.success) return { status: 'wrong', message: 'A PIN is 4 to 8 digits.' };
  const token = await deviceToken();
  if (!token) return notSetUp();
  if (await rateLimited('kioskPin')) return { status: 'error', message: RATE_LIMITED_MESSAGE };
  const r = await kioskCheck(token, parsed.data);
  if (!r.ok) return 'notSetUp' in r ? notSetUp() : { status: 'error', message: r.message };
  if (r.data.result !== 'ok') return refusal(r.data.result, r.data.locked_until);
  const zone = input.zone || 'UTC';
  return {
    status: 'ready',
    name: r.data.display_name ?? '',
    open:
      r.data.open_punch_id && r.data.open_clock_in_at
        ? {
            punchId: r.data.open_punch_id,
            since: dayClockText(r.data.open_clock_in_at, zone),
            here: r.data.open_here,
            where: r.data.open_location_name ?? '',
          }
        : null,
  };
}

/** Step 2: the punch itself. One tap, one submission id from the pad, one punch. */
export async function kioskPunchAction(input: {
  kind: 'in' | 'out';
  personId: string;
  pin: string;
  punchId: string;
  breakText: string;
  submissionId: string;
  zone: string;
}): Promise<KioskPunchState> {
  const token = await deviceToken();
  if (!token) return notSetUp();
  if (await rateLimited('kioskPin')) return { status: 'error', message: RATE_LIMITED_MESSAGE };
  const zone = input.zone || 'UTC';

  if (input.kind === 'in') {
    const parsed = kioskClockInSchema.safeParse({
      person_id: input.personId,
      pin: input.pin,
      client_submission_id: input.submissionId,
    });
    if (!parsed.success) return { status: 'error', message: TRY_AGAIN };
    const r = await kioskClockIn(token, parsed.data);
    if (!r.ok) return 'notSetUp' in r ? notSetUp() : { status: 'error', message: r.message };
    if (r.data.result !== 'ok') return refusal(r.data.result, r.data.locked_until);
    return {
      status: 'done',
      message: kioskDoneText('in', clockText(r.data.clock_in_at, zone)),
    };
  }

  const parsed = kioskClockOutSchema.safeParse({
    person_id: input.personId,
    pin: input.pin,
    punch_id: input.punchId,
    break_minutes: parseBreakMinutes(input.breakText),
    client_submission_id: input.submissionId,
  });
  if (!parsed.success) {
    const first = parsed.error.issues[0]?.message;
    return { status: 'error', message: first ? `${first}.`.replace(/\.\.$/, '.') : TRY_AGAIN };
  }
  const r = await kioskClockOut(token, parsed.data);
  if (!r.ok) return 'notSetUp' in r ? notSetUp() : { status: 'error', message: r.message };
  if (r.data.result !== 'ok') return refusal(r.data.result, r.data.locked_until);
  return {
    status: 'done',
    message: kioskDoneText('out', clockText(r.data.clock_out_at, zone), r.data.worked_minutes),
  };
}
