// The contract invoice job: calls make_contract_invoices (service role) once per location, so each
// location commits on its own (20261223000100 L5), and reports counts only.
// Safe to run twice: the database makes at most one live invoice per contract and month, and drafts
// a booking once.
import type { SupabaseClient } from '@supabase/supabase-js';
import type { Database } from '@/lib/supabase/database.types';
import { PortError } from '@/lib/cron/error-class';

/** The most locations one run asks for (the database allows 1 to 10,000). */
export const BILLING_JOB_LOCATION_LIMIT = 1000;

/** What one location's call does: the number drafted, or an error code. */
export type LocationCall = (locationId: string) => Promise<{ drafted: number } | { code: string }>;

export interface ContractJobPort {
  /** The locations to visit, oldest finished run first. */
  locations(limit: number): Promise<string[]>;
  run: LocationCall;
}

export function createContractJobPort(client: SupabaseClient<Database>): ContractJobPort {
  return {
    async locations(limit) {
      const { data, error } = await client.rpc('billing_job_locations', { p_limit: limit });
      if (error) throw new PortError('billing_job_locations', error.code);
      return ((data ?? []) as unknown[]).filter((v): v is string => typeof v === 'string');
    },
    async run(locationId) {
      const { data, error } = await client.rpc('make_contract_invoices', {
        p_location_id: locationId,
      });
      if (error) return { code: error.code ?? 'unknown' };
      return { drafted: typeof data === 'number' ? data : 0 };
    },
  };
}

/**
 * Visits the locations one call each until the soft budget is spent (the rest wait for the next
 * run, which starts with them: their last run is the oldest). A location whose call fails is
 * counted and the others carry on; the run then fails with the first error code, so a failure is
 * never reported as ok.
 */
export async function runContractJob(
  port: ContractJobPort,
  options: { softBudgetMs: number; now?: () => number },
): Promise<Record<string, number | boolean>> {
  const now = options.now ?? Date.now;
  const started = now();
  const ids = await port.locations(BILLING_JOB_LOCATION_LIMIT);
  let drafted = 0;
  let locations = 0;
  let firstCode: string | null = null;
  for (const id of ids) {
    if (now() - started >= options.softBudgetMs) break;
    const result = await port.run(id);
    locations += 1;
    if ('code' in result) {
      firstCode ??= result.code;
    } else {
      drafted += result.drafted;
    }
  }
  if (firstCode !== null) throw new PortError('make_contract_invoices', firstCode);
  return { drafted, locations, left: ids.length - locations };
}

export async function runContractInvoices(
  client: SupabaseClient<Database>,
  softBudgetMs: number,
): Promise<Record<string, number | boolean>> {
  return runContractJob(createContractJobPort(client), { softBudgetMs });
}
