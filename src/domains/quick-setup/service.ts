// Quick setup services: each is one database function that checks who is asking and writes
// everything in one transaction. The first admin's name and email are never logged.
import { createClient } from '@/lib/supabase/server';
import type { Json } from '@/lib/supabase/database.types';
import { failure, ok, type Result } from '@/lib/db-errors';
import type { NewCustomer, QuickSetup } from './schemas';

export type NewCustomerIds = { organizationId: string; locationId: string; personId: string };

/** A new customer with its first location and first admin (platform admins only). */
export async function createCustomerOrganization(
  input: NewCustomer,
): Promise<Result<NewCustomerIds>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('create_customer_organization', {
    p_name: input.name,
    p_location_name: input.location_name,
    p_timezone: input.timezone,
    p_admin_first_name: input.first_name,
    p_admin_last_name: input.last_name,
    p_admin_email: input.email,
  });
  const row = data?.[0];
  if (error || !row) return failure(error);
  return ok({
    organizationId: row.organization_id,
    locationId: row.location_id,
    personId: row.person_id,
  });
}

export type SetupResultRow = { item: string; added: number; kept: number };

/** Everything ticked on the quick setup screen, at one location (organization admins). */
export async function applyQuickSetup(input: QuickSetup): Promise<Result<SetupResultRow[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('apply_quick_setup', {
    p_location_id: input.location_id,
    p_plan: input.plan as unknown as Json,
  });
  return error ? failure(error) : ok(data ?? []);
}
