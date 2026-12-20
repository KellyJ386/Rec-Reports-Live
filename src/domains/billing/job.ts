// The contract invoice job: calls make_contract_invoices (service role) and reports counts only.
// Safe to run twice: the database makes at most one live invoice per contract and month.
import type { SupabaseClient } from '@supabase/supabase-js';
import type { Database } from '@/lib/supabase/database.types';
import { PortError } from '@/lib/cron/error-class';

export async function runContractInvoices(
  client: SupabaseClient<Database>,
): Promise<Record<string, number | boolean>> {
  const { data, error } = await client.rpc('make_contract_invoices', {});
  if (error) throw new PortError('make_contract_invoices', error.code);
  // The function returns the number of invoices drafted. Counts only.
  return { drafted: typeof data === 'number' ? data : 0 };
}
