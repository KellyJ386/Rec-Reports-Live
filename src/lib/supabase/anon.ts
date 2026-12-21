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
 * `anon` alone and prove themselves with the device token. Nothing signed in may ever reach it.
 *
 * Only src/app/kiosk/** and the kiosk service may import this file
 * (src/lib/supabase/anon-usage.test.ts fails otherwise).
 */
export function createAnonClient() {
  const env = getPublicEnv();
  return createClient<Database>(
    env.NEXT_PUBLIC_SUPABASE_URL,
    env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY,
    {
      auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
    },
  );
}
