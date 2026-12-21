import 'server-only';
// A sync started by a person ("Sync now", a file upload). The person's OWN session client calls
// `start_import_run` (it checks facility_schedule admin at the source's location, the person's
// write limit and the 2-minute limit as them); the service role then continues with that run id:
// its secret, apply and fail. This is the one file besides the cron composition root that creates
// the service-role client (src/lib/admin-client-usage.test.ts allowlists it, and only service.ts
// may import it). It is never reached from a worker or a route that has no signed-in admin.
import { createAdminClient } from '@/lib/supabase/admin';
import { createClient } from '@/lib/supabase/server';
import { PortError } from '@/lib/cron/error-class';
import { failure, fail, type Result } from '@/lib/db-errors';

import type { SyncOutcome, RunSyncOptions } from './sync-core';
import { syncSource } from './sync';
import type { SyncTrigger } from './types';

/**
 * One sync as the signed-in person. Callers must already have checked the person's admin level
 * (the database checks it again when the run starts). Never throws: a refusal of the start is a
 * plain failure.
 */
export async function syncAsPerson(
  sourceId: string,
  trigger: Extract<SyncTrigger, 'manual' | 'file'>,
  opts: RunSyncOptions = {},
): Promise<Result<SyncOutcome>> {
  try {
    const starter = await createClient();
    const admin = createAdminClient();
    const outcome = await syncSource({ admin, starter }, sourceId, trigger, opts);
    return { ok: true, data: outcome };
  } catch (e) {
    if (e instanceof PortError) return failure({ code: e.code });
    return fail('The sync could not be started. Try again.');
  }
}
