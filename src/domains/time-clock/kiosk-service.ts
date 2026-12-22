import 'server-only';
// TYPES: callRpc until database.types.ts has the kiosk functions (see rpc.ts).
// The shared kiosk's calls. The kiosk has no signed-in person: its credential is the device token
// (from the httpOnly rr_kiosk cookie, read by the Server Actions in src/app/kiosk), sent to
// functions granted to `anon` only, through a cookie-less anon client. A wrong PIN is a returned
// `result`, never an error (so the database keeps the failure count). The PIN and the token are
// never logged, never put in a URL and never stored here.
import { createAnonClient } from '@/lib/supabase/anon';
import { failure, ok, type DbErrorLike, type Result } from '@/lib/db-errors';
import { callRpc, firstOf, rowsOf } from './rpc';
import { isKioskResult, type KioskResult } from './timesheet-logic';
import {
  kioskCheckSchema,
  kioskClockInSchema,
  kioskClockOutSchema,
  kioskTokenSchema,
} from './timesheet-schemas';
import type { z } from 'zod';

export type KioskPerson = { person_id: string; display_name: string };
export type KioskRoster = {
  kiosk_name: string;
  location_name: string;
  location_timezone: string;
  locked_until: string | null;
  people: KioskPerson[];
};

type RosterRow = {
  kiosk_name: string | null;
  location_name: string | null;
  location_timezone: string | null;
  locked_until: string | null;
  person_id: string | null;
  display_name: string | null;
};

export type KioskCheck = {
  result: KioskResult;
  locked_until: string | null;
  open_punch_id: string | null;
  open_clock_in_at: string | null;
  open_location_name: string | null;
  open_here: boolean;
  display_name: string | null;
};
export type KioskIn = {
  result: KioskResult;
  locked_until: string | null;
  punch_id: string | null;
  clock_in_at: string | null;
};
export type KioskOut = {
  result: KioskResult;
  locked_until: string | null;
  clock_out_at: string | null;
  worked_minutes: number | null;
};

const NOT_SET_UP = 'this kiosk is not set up';

/** True for the database's refusal of an unknown or revoked device token. */
export function isNotSetUp(error: DbErrorLike | null): boolean {
  return (error?.message ?? '').toLowerCase().includes(NOT_SET_UP);
}

function token(raw: string): string | null {
  const parsed = kioskTokenSchema.safeParse(raw);
  return parsed.success ? parsed.data : null;
}

function resultOf(row: { result?: unknown } | null): KioskResult | null {
  return row && isKioskResult(row.result) ? row.result : null;
}

/** The names on this kiosk's roster (people with a PIN), or `not_set_up`. */
export async function getKioskRoster(
  rawToken: string,
): Promise<Result<KioskRoster> | { ok: false; message: string; notSetUp: true }> {
  const t = token(rawToken);
  if (!t) return { ok: false, message: 'This kiosk is not set up.', notSetUp: true };
  const r = await callRpc(createAnonClient(), 'kiosk_roster', { p_token: t });
  if (r.error) {
    if (isNotSetUp(r.error))
      return { ok: false, message: 'This kiosk is not set up.', notSetUp: true };
    return failure(r.error);
  }
  const rows = rowsOf<RosterRow>(r.data);
  const head = rows[0];
  const people = rows
    .filter((x) => x.person_id && x.display_name)
    .map((x) => ({ person_id: x.person_id as string, display_name: x.display_name as string }));
  return ok({
    kiosk_name: head?.kiosk_name ?? 'Kiosk',
    location_name: head?.location_name ?? '',
    location_timezone: head?.location_timezone ?? 'UTC',
    locked_until: head?.locked_until ?? null,
    people,
  });
}

export async function kioskCheck(
  rawToken: string,
  input: z.infer<typeof kioskCheckSchema>,
): Promise<Result<KioskCheck> | { ok: false; message: string; notSetUp: true }> {
  const t = token(rawToken);
  if (!t) return { ok: false, message: 'This kiosk is not set up.', notSetUp: true };
  const r = await callRpc(createAnonClient(), 'kiosk_check', {
    p_token: t,
    p_person_id: input.person_id,
    p_pin: input.pin,
  });
  if (r.error) {
    if (isNotSetUp(r.error))
      return { ok: false, message: 'This kiosk is not set up.', notSetUp: true };
    return failure(r.error);
  }
  const row = firstOf<Partial<KioskCheck>>(r.data);
  const result = resultOf(row);
  if (!row || !result) return failure(null);
  return ok({
    result,
    locked_until: row.locked_until ?? null,
    open_punch_id: row.open_punch_id ?? null,
    open_clock_in_at: row.open_clock_in_at ?? null,
    open_location_name: row.open_location_name ?? null,
    open_here: row.open_here === true,
    display_name: row.display_name ?? null,
  });
}

export async function kioskClockIn(
  rawToken: string,
  input: z.infer<typeof kioskClockInSchema>,
): Promise<Result<KioskIn> | { ok: false; message: string; notSetUp: true }> {
  const t = token(rawToken);
  if (!t) return { ok: false, message: 'This kiosk is not set up.', notSetUp: true };
  const r = await callRpc(createAnonClient(), 'kiosk_clock_in', {
    p_token: t,
    p_person_id: input.person_id,
    p_pin: input.pin,
    p_client_submission_id: input.client_submission_id,
  });
  if (r.error) {
    if (isNotSetUp(r.error))
      return { ok: false, message: 'This kiosk is not set up.', notSetUp: true };
    return failure(r.error);
  }
  const row = firstOf<Partial<KioskIn>>(r.data);
  const result = resultOf(row);
  if (!row || !result) return failure(null);
  return ok({
    result,
    locked_until: row.locked_until ?? null,
    punch_id: row.punch_id ?? null,
    clock_in_at: row.clock_in_at ?? null,
  });
}

export async function kioskClockOut(
  rawToken: string,
  input: z.infer<typeof kioskClockOutSchema>,
): Promise<Result<KioskOut> | { ok: false; message: string; notSetUp: true }> {
  const t = token(rawToken);
  if (!t) return { ok: false, message: 'This kiosk is not set up.', notSetUp: true };
  const r = await callRpc(createAnonClient(), 'kiosk_clock_out', {
    p_token: t,
    p_person_id: input.person_id,
    p_pin: input.pin,
    p_punch_id: input.punch_id,
    p_break_minutes: input.break_minutes,
    p_client_submission_id: input.client_submission_id,
  });
  if (r.error) {
    if (isNotSetUp(r.error))
      return { ok: false, message: 'This kiosk is not set up.', notSetUp: true };
    return failure(r.error);
  }
  const row = firstOf<Partial<KioskOut>>(r.data);
  const result = resultOf(row);
  if (!row || !result) return failure(null);
  return ok({
    result,
    locked_until: row.locked_until ?? null,
    clock_out_at: row.clock_out_at ?? null,
    worked_minutes: row.worked_minutes ?? null,
  });
}
