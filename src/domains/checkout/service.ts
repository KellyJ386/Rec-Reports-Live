// Equipment checkout services. The desk is one database function (checkout_desk): it shows the
// borrower of an open loan only to people who may lend. The loan history is a table read that RLS
// allows to the module's admins. Every change is a database RPC. Names and contacts are never logged.
import { createClient } from '@/lib/supabase/server';
import type { Tables } from '@/lib/supabase/database.types';
import { failure, ok, type DbErrorLike, type Result } from '@/lib/db-errors';
import { fetchAllRows, fetchClampedPage, type Paged } from '@/lib/paging';
import type { DeskRow } from './logic';
import type { AssetReturn, CheckOut, Lending } from './schemas';

function done<T>(error: DbErrorLike | null, data: T): Result<T> {
  return error ? failure(error) : ok(data);
}

export async function checkoutDesk(locationId: string): Promise<Result<DeskRow[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('checkout_desk', { p_location_id: locationId });
  return done(error, data ?? []);
}

/** Lend one piece of equipment. A repeat with the same submission id returns the first loan's id. */
export async function checkOutAsset(input: CheckOut): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('check_out_asset', {
    p_asset_id: input.asset_id,
    p_borrower_kind: input.borrower_kind,
    p_borrower_name: input.borrower_name,
    p_client_submission_id: input.client_submission_id,
    p_borrower_contact: input.borrower_contact === '' ? null : input.borrower_contact,
    p_due_at: input.due_at,
  });
  return done(error, data as string);
}

export async function extendCheckout(id: string, dueAt: string): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('extend_checkout', { p_checkout_id: id, p_due_at: dueAt });
  return done(error, null);
}

export async function returnAsset(input: AssetReturn): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('return_asset', {
    p_checkout_id: input.checkout_id,
    p_condition: input.condition,
    p_note: input.note === '' ? null : input.note,
  });
  return done(error, null);
}

export async function setAssetLending(input: Lending): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('set_asset_lending', {
    p_asset_id: input.asset_id,
    p_lendable: input.lendable,
    p_loan_minutes: input.loan_minutes,
  });
  return done(error, null);
}

export type LendingAsset = {
  asset_id: string;
  asset_name: string;
  tag: string | null;
  asset_status: string;
  lendable: boolean;
  loan_minutes: number | null;
  /** False for equipment that is archived or retired but was lent once (for the loan history). */
  active: boolean;
};

/** What can be put on the lending list, for the module's admins, also where Equipment is off. */
export async function lendingList(locationId: string): Promise<Result<LendingAsset[]>> {
  const supabase = await createClient();
  return fetchAllRows<LendingAsset>((from, to) =>
    supabase.rpc('lending_list', { p_location_id: locationId }).range(from, to),
  );
}

export type LoanRow = Pick<
  Tables<'asset_checkouts'>,
  | 'id'
  | 'asset_id'
  | 'borrower_kind'
  | 'borrower_name'
  | 'borrower_contact'
  | 'checked_out_at'
  | 'due_at'
  | 'returned_at'
  | 'return_condition'
  | 'return_note'
>;

/** The loan history of a location, the newest first (admins of the module). */
export async function listLoans(
  orgId: string,
  locationId: string,
  page: number,
): Promise<Result<Paged<LoanRow>>> {
  const supabase = await createClient();
  return fetchClampedPage(page, (from, to) =>
    supabase
      .from('asset_checkouts')
      .select(
        'id, asset_id, borrower_kind, borrower_name, borrower_contact, checked_out_at, due_at, returned_at, return_condition, return_note',
        { count: 'exact' },
      )
      .eq('organization_id', orgId)
      .eq('location_id', locationId)
      .order('checked_out_at', { ascending: false })
      .order('id')
      .range(from, to),
  );
}
