-- Lane 10 and billing (ADR-0008): an imported booking is billed by the system it came from, never here.
--
-- 20261223000100_billing asks private.booking_billable(p_booking_id) before every charge (private.write_charge:
-- set_booking_customer, set_series_customer, attach_contract_bookings) and every booking line
-- (private.add_booking_line: create_invoice_from_bookings, add_invoice_line with a booking, the contract drafts),
-- and private.require_billable refuses a false answer with 22023 "This booking is billed by another system",
-- DETAIL not_billable. Billing defined it as always true; this redefines it (same signature, language, volatility,
-- security, search_path and grants) to answer false for a booking whose source is 'imported'.
--
-- No booking ever changes source (bookings_immutable lists source, import_source_id, import_uid and
-- import_occurrence_start since 20261224000100), apply_import_run only inserts rows with source 'imported', and a
-- native booking cannot be made on or moved onto an imported space. So an imported booking never had a charge or a
-- booking line, and nothing needs deleting here.
--
-- An unknown booking answers true, as before: the callers check that the booking exists (and where it is) on
-- their own, and their own refusal stays the one shown.

create or replace function private.booking_billable(p_booking_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select not exists (
    select 1 from public.bookings b where b.id = p_booking_id and b.source = 'imported'
  )
$$;

comment on function private.booking_billable(uuid) is
  'ADR-0008: false for an imported booking (bookings.source = ''imported''), which the other system bills.';

revoke all on function private.booking_billable(uuid) from public, anon, authenticated;
