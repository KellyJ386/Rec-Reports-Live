import { createClient } from '@supabase/supabase-js';
import type { Database } from './database.types';
import { getPublicEnv } from '@/lib/env';

/**
 * A client with the publishable key and no session: it acts as `anon`, the visitor who is not
 * signed in. For the public schedule link, the calendar feed and the display board ONLY, which
 * call the one function anon may run (public_facility_schedule). Never reads cookies, so a
 * signed-in visitor's session never reaches it. No caching between requests.
 */
export function createAnonClient() {
  const env = getPublicEnv();
  return createClient<Database>(env.NEXT_PUBLIC_SUPABASE_URL, env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY, {
    auth: { autoRefreshToken: false, persistSession: false, detectSessionInUrl: false },
    global: { fetch: (input, init) => fetch(input, { ...init, cache: 'no-store' }) },
  });
}
