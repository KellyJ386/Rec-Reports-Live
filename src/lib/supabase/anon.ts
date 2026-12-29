import 'server-only';
// TYPES: callers use the untyped rpc helper in src/domains/time-clock/rpc.ts until the slice 5e
// functions are in database.types.ts.
import { createClient } from '@supabase/supabase-js';
import type { Database } from './database.types';
import { getPublicEnv } from '@/lib/env';

/**
 * A cookie-less client with the plain publishable (anon) key and no session: no user cookie is
 * read, no token is stored or refreshed, and no service-role key is involved. It exists only for
 * the shared kiosk (docs/plans/timesheets-and-kiosk.md), whose database functions are granted to
 * `anon` alone and prove themselves with the device token, and for the public schedule link, the
 * calendar feed and the display board (Phase 8), which call public_facility_schedule with a link
 * token, and for a person's own shift feed, which calls staff_shift_feed with that person's token,
 * and for the RinkReports pass swap (rink_pass_swap, proven by the link secret and a one-time pass).
 * Nothing signed in may ever reach it.
 *
 * Only src/app/kiosk/**, the kiosk service, the public schedule service and the shift feed service
 * (src/domains/staffing/shift-feed-service.ts) and the rink pass swap
 * (src/domains/rink-link/swap-service.ts) may import this file
 * (src/lib/supabase/anon-usage.test.ts fails otherwise). No caching between requests.
 */
export function createAnonClient() {
  const env = getPublicEnv();
  return createClient<Database>(
    env.NEXT_PUBLIC_SUPABASE_URL,
    env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY,
    {
      auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
      global: { fetch: (input, init) => fetch(input, { ...init, cache: 'no-store' }) },
    },
  );
}
