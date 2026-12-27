// Each person's own shift calendar feed (Phase 8). Turning it on and off runs as the signed-in
// person; the feed itself is read by a calendar app with no sign-in, as anon through
// staff_shift_feed. Never logs the token or the answer. Not cached: a calendar app reads about once
// an hour, the database allows 60 reads a minute per address, and a feed that is turned off, or
// whose person has left, must stop at once.
import { createAnonClient } from '@/lib/supabase/anon';
import { createClient } from '@/lib/supabase/server';
import { failure, ok, type Result } from '@/lib/db-errors';
import { isShiftFeedToken, parseShiftFeed, type ShiftFeed } from './shift-feed';

export type ShiftFeedRead =
  | { status: 'ok'; data: ShiftFeed }
  | { status: 'not_found' }
  | { status: 'slow_down' }
  | { status: 'error' };

export async function readShiftFeed(token: string): Promise<ShiftFeedRead> {
  if (!isShiftFeedToken(token)) return { status: 'not_found' };
  const { data, error, status } = await createAnonClient().rpc('staff_shift_feed', {
    p_token: token,
  });
  if (error) {
    if (error.code === 'PT429' || status === 429) return { status: 'slow_down' };
    console.error('shift feed read failed', error.code ?? '');
    return { status: 'error' };
  }
  if (data === null) return { status: 'not_found' };
  const parsed = parseShiftFeed(data);
  if (!parsed) {
    console.error('shift feed answer was not in the expected shape');
    return { status: 'error' };
  }
  return { status: 'ok', data: parsed };
}

export type MyShiftFeed = { turned_on: boolean; issued_at: string | null };

/** The caller's own feed row (RLS), or null when it was never turned on. */
export async function getMyShiftFeed(
  orgId: string,
  personId: string,
): Promise<Result<MyShiftFeed | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('shift_calendar_feeds')
    .select('turned_on, issued_at')
    .eq('organization_id', orgId)
    .eq('person_id', personId)
    .maybeSingle();
  return error ? failure(error) : ok(data);
}

/** Turns the feed on, or makes a new address. Returns the token: the only time it is shown. */
export async function issueMyShiftFeed(orgId: string): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('issue_my_shift_feed', { p_organization_id: orgId });
  return error ? failure(error) : ok(data as string);
}

export async function turnOffMyShiftFeed(orgId: string): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('turn_off_my_shift_feed', { p_organization_id: orgId });
  return error ? failure(error) : ok(null);
}
