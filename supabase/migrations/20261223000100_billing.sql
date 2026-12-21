-- Phase 9: billing (module `billing`, domain `billing`; docs/plans/billing.md, ADR-0008 item 5). Customers, rate
-- cards, invoices made from bookings, manual payments, aging, season contracts with automatic monthly drafts.
-- No card processing, no payment provider, no money moves. Built with the Phase 4 and 5 review lessons from the start:
--   * every write is a SECURITY DEFINER RPC (search_path '', in-body checks); tenants get SELECT policies only and
--     service_role gets nothing on the tables here (the job calls make_contract_invoices);
--   * money is integer cents (bigint) everywhere and every total is worked out by the database: no API role holds
--     INSERT, UPDATE or DELETE on any billing table, a CHECK ties each line's amount to its quantity and unit price
--     and each invoice's total, balance and status to its amounts, and a deferred constraint trigger
--     (billing_totals_match) proves at commit that every invoice's subtotal is the sum of its lines and its amount
--     paid the sum of its payments;
--   * a booking is on at most one live invoice: a partial unique index on invoice_lines (booking_id) where live, so
--     two racing transactions cannot both succeed; voiding an invoice clears live on its lines (frees its bookings);
--   * invoice numbers are allocated at issue, gap-free per organization and local year, from a locked counter row
--     (private.invoice_number_counters): {prefix}-{YYYY}-{NNNN};
--   * a payment takes a client_payment_key: an exact retry returns the first payment, a different payment with the
--     same key is refused; overpayment is refused; a reversal needs a reason and is the exact negative of one
--     payment; payments are append-only;
--   * events carry ids, amounts, dates and numbers only, never a customer name, contact, address or note;
--   * customer contact fields, addresses, notes, line descriptions, payment references and reasons are redacted in
--     the audit log; no free text accepts a card number (private.no_card_number);
--   * per-person write limits (PT429); every loop is bounded; every level check goes through has_permission /
--     person_effective_level, so a module switched off at a location refuses there.
--
--   billing_settings          one per organization (written by save_billing_settings; defaults until then):
--                             invoice prefix, payment terms, tax rate (basis points) and label, remit-to, footer
--   customers                 who is billed (organization): name unique among active customers (case-insensitive)
--   rate_cards                prices per location: hourly, optional prime time, a flat amount per booking, active
--                             dates. Most specific wins (space and kind, space, kind, neither); two active cards of
--                             the same space and kind with overlapping dates are refused (exclusion constraint)
--   season_contracts          a customer's season at a location at a contract hourly rate, invoiced monthly on a
--                             bill day (draft / active / completed / cancelled; last_invoiced_month is the cursor)
--   booking_charges           billing-owned, one per booking that has a customer: the customer, the contract, the
--                             price (null = unpriced) and where it came from (rate_card / contract / manual)
--   booking_series_customers  the customer (and contract) of a booking series
--   invoices                  draft / issued / partially_paid / paid / void; numbered at issue; one live invoice per
--                             contract and month
--   invoice_lines             booking lines (one per booking, live until the invoice is voided) and manual lines
--   payments                  manual payments and their reversals (append-only)
--   billing_job_runs          one row per location per contract-invoice run (kept 180 days)
--   private.invoice_number_counters   the last number issued per organization and year
--   private.billing_booking_changes   the bookings changed in the running transaction (never committed)
--   bookings (changed)        billing-owned triggers: an AFTER UPDATE row trigger records a booking that has a charge
--                             when it moves, is cancelled or renamed, and a deferred constraint trigger prices it
--                             again and refreshes its draft line (or marks an issued invoice out_of_sync) at commit,
--                             invoices locked before charges; the scheduling code is not changed and never reads a
--                             billing table
--
-- Review fixes (in place, before the first load; docs/SECURITY.md "Billing review fixes"): M1 the deferred sync and one
-- lock order (booking, series or contract, then invoices by id, then charges by booking id) in every path; M2 masked
-- long digit runs in booking lines and a job that runs each contract on its own; L1 the cursor never passes an empty
-- month or closes the current month early, catch-up drafts, a booking drafted once (contract_drafted_at), the cap
-- noted; L2 set_series_customer locks before it checks; L3 the charge lock of create_invoice_from_bookings filtered
-- to its location; L4 1,000 bookings per attach call; L5 make_contract_invoices per location and
-- billing_job_locations; L6 no billing write without a person (DETAIL no_person); L7 organization rows need billing on
-- at one of the organization's locations.
--
-- Module (new key `billing`, sort 230; defaults staff / manager / admin = none / none / admin):
--   view   customers, rate cards, invoices, payments, aging, contracts at the location (an organization-scope
--          grant sees every location); customers and settings: billing >= view anywhere in the organization, with
--          billing switched on at at least one of its locations
--   edit   also create and edit customers (billing >= edit anywhere in the organization), attach a customer to a
--          booking or series, set a price by hand, make, edit and issue invoices, record and reverse payments,
--          make, edit and activate contracts, attach bookings to them, make a contract invoice now
--   admin  also rate cards, void an invoice, cancel a contract; billing settings need billing admin at
--          organization scope
--
-- Events (schema_version 1; ids, amounts, dates and numbers only; none is a workflow trigger, nothing is emailed):
--   invoice.issued           issue_invoice: invoice_id, location_id, customer_id, contract_id, number, issued_on,
--                            due_on, total_cents, anchor_at
--   invoice.voided           void_invoice: invoice_id, location_id, customer_id, number, total_cents, anchor_at
--   payment.recorded         record_payment and reverse_payment: payment_id, invoice_id, location_id, amount_cents
--                            (negative for a reversal), method, reverses_payment_id, balance_cents, anchor_at
--   contract.invoice_drafted make_contract_invoices and generate_contract_invoice_now: invoice_id, contract_id,
--                            location_id, period_month, total_cents, anchor_at

-- ===========================================================================
-- Limits and constants
-- ===========================================================================

-- Same signature as 20261221000300 (slice 5e), every earlier row kept, billing rows added.
create or replace function private.write_limits()
returns table (action text, max_hits integer, window_seconds integer)
language sql
immutable
set search_path = ''
as $$
  values
    ('task_create',     60,   600),   -- create_task: 60 per 10 minutes
    ('task_comment',    60,   600),   -- add_task_comment: 60 per 10 minutes
    ('task_transition', 120,  600),   -- start/complete/reopen/assign/cancel: 120 per 10 minutes
    ('message_send',    30,   600),   -- send_message: 30 per 10 minutes
    ('notice_publish',  20,   3600),  -- publish_notice: 20 per hour
    ('notice_critical', 5,    86400), -- publish_notice of a critical notice: 5 per day (on top of the above)
    ('push_save',       10,   3600),  -- save_push_subscription: 10 per hour
    -- Phase 3 (20261113000100)
    ('staffing_config', 120,  600),   -- positions, qualifications, person qualifications, templates: 120 per 10 minutes
    ('shift_edit',      300,  600),   -- create_schedule/create/update/assign/cancel shift, apply template: 300 per 10 minutes
    ('schedule_publish', 20,  3600),  -- publish_schedule: 20 per hour
    ('shift_exchange',  30,   600),   -- request/respond/cancel swap, drop, claim: 30 per 10 minutes
    ('shift_decide',    120,  600),   -- decide_shift_swap, decide_shift_claim: 120 per 10 minutes
    ('availability_edit', 60, 600),   -- add/remove availability: 60 per 10 minutes
    ('time_off_request', 20,  3600),  -- request_time_off, cancel_time_off: 20 per hour
    ('time_off_decide', 120,  600),   -- decide_time_off: 120 per 10 minutes
    -- Phase 4a (20261208000100)
    ('module_switch',   30,   600),   -- set_location_module: 30 per 10 minutes
    ('form_edit',       120,  600),   -- save_form_template, save_form_draft, archive_form_template: 120 per 10 minutes
    ('form_publish',    30,   3600),  -- publish_form_draft: 30 per hour
    ('checklist_config', 120, 600),   -- save / archive checklist assignments: 120 per 10 minutes
    ('checklist_submit', 120, 600),   -- submit_checklist_run: 120 per 10 minutes
    -- Phase 4a review fixes (20261208000200)
    ('checklist_adhoc', 30,   600),   -- submit_checklist_run on the spot: 30 per 10 minutes (on top of checklist_submit)
    -- Phase 4b (20261209000100)
    ('incident_config', 120,  600),   -- save / reorder / archive incident choices: 120 per 10 minutes
    ('incident_submit', 20,   600),   -- submit_incident, submit_accident: 20 per 10 minutes
    ('accident_submit', 10,   600),   -- submit_accident: 10 per 10 minutes (on top of incident_submit)
    ('incident_review', 120,  600),   -- transition_incident: 120 per 10 minutes
    ('incident_note',   60,   600),   -- add_incident_note: 60 per 10 minutes
    -- Phase 4b review fixes (20261209000200): below the location event caps (M2)
    ('incident_hourly', 6,    3600),  -- submit_incident: 6 per hour (on top of incident_submit)
    ('accident_hourly', 3,    3600),  -- submit_accident: 3 per hour (on top of incident_submit and accident_submit)
    -- Phase 4c (20261210000100)
    ('daily_log_config', 120, 600),   -- save / archive daily log categories: 120 per 10 minutes
    ('daily_log_post',  60,   600),   -- post_daily_log_entry: 60 per 10 minutes
    ('handoff_post',    6,    3600),  -- post_daily_log_entry of a handoff: 6 per hour (below the location cap of 20)
    ('handoff_read',    300,  600),   -- mark_handoff_read (first read only): 300 per 10 minutes
    ('headcount_config', 120, 600),   -- save / archive counting points: 120 per 10 minutes
    ('headcount_record', 60,  600),   -- record_headcount: 60 per 10 minutes
    ('starter_apply',   10,   3600),  -- apply_starter_checklists: 10 per hour
    -- Phase 5a (20261211000100)
    ('booking_edit',    120,  600),   -- create_booking, update_booking, cancel_booking: 120 per 10 minutes
    ('booking_series',  10,   3600),  -- create_booking_series, cancel_booking_series: 10 per hour
    ('facility_config', 120,  600),   -- save / archive booking task templates and coverage rules: 120 per 10 minutes
    -- Phase 5a review fixes (20261211000200, L5): booked occurrences, not calls
    ('booking_volume',  1000, 3600),  -- bookings written by create_booking (1) and create_booking_series (each one): 1,000 per hour
    -- Phase 5b (20261212000100)
    ('equipment_config', 120, 600),   -- asset categories, save_asset, set_asset_status, archive_asset: 120 per 10 minutes
    ('maintenance_report', 10, 3600), -- report_maintenance_problem: 10 per hour (below the location cap of 30)
    ('maintenance_triage', 120, 600), -- decline / accept requests, create / update / cancel work orders: 120 per 10 minutes
    ('work_order_update', 60, 600),   -- add_work_order_update: 60 per 10 minutes
    ('maintenance_config', 120, 600), -- save / archive maintenance plans: 120 per 10 minutes
    -- Phase 5c (20261213000100)
    ('time_clock_punch', 20,  3600),  -- clock_in, clock_out, kiosk_clock_in, kiosk_clock_out (a replay is free): 20 per hour
    ('time_clock_fix',  120,  600),   -- admin_fix_punch, admin_add_punch: 120 per 10 minutes
    -- Slice 4d (20261214000100)
    ('photo_add',       30,   600),   -- begin_incident_photo, begin_work_order_photo (a replay is free): 30 per 10 minutes
    ('photo_remove',    30,   600),   -- remove_incident_photo, remove_work_order_photo: 30 per 10 minutes
    ('report_export',   30,   600),   -- record_incident_export (a PDF): 30 per 10 minutes
    -- Function review fixes (20261221000200)
    ('profile_edit',    30,   600),   -- update_own_profile: 30 per 10 minutes
    ('person_create',   60,   600),   -- create_person_with_assignment: 60 per 10 minutes
    -- Slice 5e (20261221000300)
    ('time_clock_settings', 30, 600), -- set_time_clock_settings, set_time_clock_location_settings: 30 per 10 minutes
    ('timesheet_review', 600, 600),   -- confirm, approve, approve_timesheets (once a call), reopen: 600 per 10 minutes
    ('time_clock_pin',  10,   3600),  -- set_my_time_clock_pin: 10 per hour
    ('time_clock_kiosk_admin', 30, 3600), -- create / revoke / unlock a kiosk, clear_time_clock_pin: 30 per hour
    -- Billing (20261223000100)
    ('billing_config',  120,  600),   -- settings, customers, rate cards, booking and series customers, prices, contracts: 120 per 10 minutes
    ('invoice_edit',    300,  600),   -- make, edit and delete draft invoices and their lines, contract invoice now (a replay is free): 300 per 10 minutes
    ('invoice_issue',   60,   600),   -- issue_invoice, void_invoice: 60 per 10 minutes
    ('payment_record',  60,   600)    -- record_payment, reverse_payment (a replay is free): 60 per 10 minutes
$$;

-- At most this many customers (active and archived) per organization.
create function private.max_customers()
returns integer language sql immutable set search_path = '' as $$ select 10000 $$;
-- At most this many rate cards (active and archived) per location.
create function private.max_rate_cards_per_location()
returns integer language sql immutable set search_path = '' as $$ select 500 $$;
-- At most this many season contracts (any status) per location.
create function private.max_contracts_per_location()
returns integer language sql immutable set search_path = '' as $$ select 2000 $$;
-- At most this many lines per invoice.
create function private.max_invoice_lines()
returns integer language sql immutable set search_path = '' as $$ select 500 $$;
-- At most this many payments (reversals included) per invoice.
create function private.max_payments_per_invoice()
returns integer language sql immutable set search_path = '' as $$ select 200 $$;
-- At most this many bookings in one create_invoice_from_bookings / attach_contract_bookings call.
create function private.max_bookings_per_call()
returns integer language sql immutable set search_path = '' as $$ select 400 $$;
-- At most this many bookings changed (priced again) by one attach_contract_bookings call; the rest are left for
-- the next call (review fix L4).
create function private.max_attach_changes()
returns integer language sql immutable set search_path = '' as $$ select 1000 $$;
-- At most this many contract drafts per location per run of the job.
create function private.max_contract_drafts_per_run()
returns integer language sql immutable set search_path = '' as $$ select 200 $$;
-- At most this many locations in one make_contract_invoices call without a location (review fix L5).
create function private.max_job_locations_per_call()
returns integer language sql immutable set search_path = '' as $$ select 50 $$;
-- Payment methods.
create function private.payment_methods()
returns text[] language sql immutable set search_path = ''
as $$ select array['check', 'cash', 'bank_transfer', 'card_outside', 'other'] $$;

-- An issued invoice's status from its total and what was paid (total 0 counts as paid).
create function private.invoice_payment_status(p_total bigint, p_paid bigint)
returns text language sql immutable set search_path = ''
as $$ select case when p_paid >= p_total then 'paid' when p_paid > 0 then 'partially_paid' else 'issued' end $$;

-- Tax on a subtotal at a rate in basis points, rounded half away from zero to the cent.
create function private.tax_cents(p_subtotal bigint, p_rate_bp integer)
returns bigint language sql immutable set search_path = ''
as $$ select round(p_subtotal::numeric * coalesce(p_rate_bp, 0) / 10000)::bigint $$;

-- A line amount from a quantity in thousandths and a unit price in cents, rounded half away from zero.
create function private.line_amount_cents(p_quantity_milli integer, p_unit_cents bigint)
returns bigint language sql immutable set search_path = ''
as $$ select round(p_quantity_milli::numeric * p_unit_cents / 1000)::bigint $$;

-- "$1,234.56" (and "-$12.00") for messages.
create function private.money_text(p_cents bigint)
returns text language sql immutable set search_path = ''
as $$
  select case when p_cents < 0 then '-' else '' end || '$' || to_char(abs(p_cents)::numeric / 100, 'FM999,999,999,999,990.00')
$$;

revoke all on function
  private.max_customers(),
  private.max_rate_cards_per_location(),
  private.max_contracts_per_location(),
  private.max_invoice_lines(),
  private.max_payments_per_invoice(),
  private.max_bookings_per_call(),
  private.max_attach_changes(),
  private.max_contract_drafts_per_run(),
  private.max_job_locations_per_call(),
  private.payment_methods(),
  private.invoice_payment_status(bigint, bigint),
  private.tax_cents(bigint, integer),
  private.line_amount_cents(integer, bigint),
  private.money_text(bigint)
from public, anon, authenticated;

-- ===========================================================================
-- The module
-- ===========================================================================
insert into public.modules (key, name, sort_order) values ('billing', 'Billing', 230);

-- System role defaults: super_admin and admin admin (as for every module), manager none, staff none.
insert into public.role_default_permissions (role_id, module_key, level)
select r.id, 'billing', v.level::public.permission_level
from public.roles r
join (values ('super_admin', 'admin'), ('admin', 'admin'), ('manager', 'none'), ('staff', 'none')) v (role_key, level)
  on v.role_key = r.key
where r.organization_id is null;

-- ===========================================================================
-- Tables
-- ===========================================================================

-- billing_settings ------------------------------------------------------------------
create table public.billing_settings (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  invoice_prefix text not null default 'INV' check (invoice_prefix ~ '^[A-Z0-9]{1,10}$'),
  payment_terms_days integer not null default 30 check (payment_terms_days between 0 and 120),
  tax_rate_bp integer not null default 0 check (tax_rate_bp between 0 and 2500),
  tax_label text check (tax_label is null or (char_length(tax_label) between 1 and 40 and tax_label = btrim(tax_label)
                                              and private.no_card_number(tax_label))),
  remit_to text check (remit_to is null or (char_length(remit_to) between 1 and 500 and remit_to = btrim(remit_to)
                                            and private.no_card_number(remit_to))),
  footer_note text check (footer_note is null or (char_length(footer_note) between 1 and 500
                                                  and footer_note = btrim(footer_note)
                                                  and private.no_card_number(footer_note))),
  updated_by_person_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (organization_id),
  foreign key (updated_by_person_id, organization_id) references public.people (id, organization_id)
);
create index billing_settings_updated_by_idx on public.billing_settings (updated_by_person_id, organization_id)
  where updated_by_person_id is not null;

-- customers -----------------------------------------------------------------------
create table public.customers (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  name text not null check (char_length(name) between 1 and 200 and name = btrim(name) and private.no_card_number(name)),
  contact_name text check (contact_name is null or (char_length(contact_name) between 1 and 200
                                                    and contact_name = btrim(contact_name)
                                                    and private.no_card_number(contact_name))),
  email text check (email is null or (char_length(email) <= 320 and email ~ '^[^@\s]+@[^@\s]+$')),
  phone text check (phone is null or (char_length(phone) between 1 and 40 and phone = btrim(phone)
                                      and private.no_card_number(phone))),
  billing_address text check (billing_address is null or (char_length(billing_address) between 1 and 500
                                                          and billing_address = btrim(billing_address)
                                                          and private.no_card_number(billing_address))),
  notes text check (notes is null or (char_length(notes) between 1 and 1000 and notes = btrim(notes)
                                      and private.no_card_number(notes))),
  archived_at timestamptz,
  created_by_person_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  foreign key (created_by_person_id, organization_id) references public.people (id, organization_id)
);
create unique index customers_active_name_key on public.customers (organization_id, lower(name)) where archived_at is null;
create index customers_organization_idx on public.customers (organization_id);
create index customers_created_by_idx on public.customers (created_by_person_id, organization_id)
  where created_by_person_id is not null;

-- rate_cards ------------------------------------------------------------------------
create table public.rate_cards (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  name text not null check (char_length(name) between 1 and 200 and name = btrim(name) and private.no_card_number(name)),
  space_id uuid,                            -- null: any space of the location
  booking_kind text check (booking_kind is null or booking_kind = any (private.booking_kinds())),   -- null: any kind
  hourly_cents bigint not null check (hourly_cents between 0 and 10000000),
  prime_days smallint[] check (prime_days is null or private.valid_days_of_week(prime_days)),   -- ISO days, 1 = Monday
  prime_start time,                         -- local time at the location
  prime_end time,                           -- may be 24:00; a window never crosses midnight
  prime_hourly_cents bigint check (prime_hourly_cents is null or prime_hourly_cents between 0 and 10000000),
  flat_cents bigint not null default 0 check (flat_cents between 0 and 10000000),   -- per booking, on top
  active_from date,                         -- local dates of the booking's start; null: open
  active_to date,
  archived_at timestamptz,
  created_by_person_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (id, organization_id, location_id),
  constraint rate_cards_prime_all_or_none check (
    (prime_days is null) = (prime_start is null) and (prime_start is null) = (prime_end is null)
    and (prime_end is null) = (prime_hourly_cents is null)),
  constraint rate_cards_prime_window check (prime_start is null or prime_end > prime_start),
  constraint rate_cards_active_dates check (active_from is null or active_to is null or active_to >= active_from),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (space_id, organization_id, location_id) references public.spaces (id, organization_id, location_id),
  foreign key (created_by_person_id, organization_id) references public.people (id, organization_id),
  -- Ties are refused: no two active cards for the same space and kind (or both "any") on overlapping dates.
  constraint rate_cards_no_tie exclude using gist (
    location_id with =,
    (coalesce(space_id, '00000000-0000-0000-0000-000000000000'::uuid)) with =,
    (coalesce(booking_kind, '')) with =,
    (daterange(active_from, active_to, '[]')) with &&) where (archived_at is null)
);
create index rate_cards_location_idx on public.rate_cards (organization_id, location_id);
create index rate_cards_space_idx on public.rate_cards (space_id, organization_id, location_id) where space_id is not null;
create index rate_cards_created_by_idx on public.rate_cards (created_by_person_id, organization_id)
  where created_by_person_id is not null;

-- season_contracts ------------------------------------------------------------------
create table public.season_contracts (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  customer_id uuid not null,
  name text not null check (char_length(name) between 1 and 200 and name = btrim(name) and private.no_card_number(name)),
  starts_on date not null,
  ends_on date not null,
  hourly_cents bigint not null check (hourly_cents between 0 and 10000000),
  bill_day integer not null check (bill_day between 1 and 28),
  status text not null default 'draft' check (status in ('draft', 'active', 'completed', 'cancelled')),
  last_invoiced_month date check (last_invoiced_month is null or last_invoiced_month = date_trunc('month', last_invoiced_month)::date),
  activated_at timestamptz,
  cancelled_at timestamptz,
  created_by_person_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (id, organization_id, location_id),
  unique (id, organization_id, location_id, customer_id),
  constraint season_contracts_dates check (ends_on >= starts_on and ends_on <= starts_on + 365),
  constraint season_contracts_cancelled check ((status = 'cancelled') = (cancelled_at is not null)),
  constraint season_contracts_activated check (status = 'draft' or status = 'cancelled' or activated_at is not null),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (customer_id, organization_id) references public.customers (id, organization_id),
  foreign key (created_by_person_id, organization_id) references public.people (id, organization_id)
);
create index season_contracts_location_idx on public.season_contracts (organization_id, location_id, status);
create index season_contracts_customer_idx on public.season_contracts (customer_id, organization_id);
create index season_contracts_created_by_idx on public.season_contracts (created_by_person_id, organization_id)
  where created_by_person_id is not null;
create index season_contracts_active_idx on public.season_contracts (location_id) where status = 'active';

-- booking_charges -------------------------------------------------------------------
-- Billing-owned: written only by the billing functions (and the billing trigger on bookings).
create table public.booking_charges (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  booking_id uuid not null,
  customer_id uuid not null,
  contract_id uuid,                         -- priced at the contract's rate (the contract's customer, enforced by the FK)
  rate_card_id uuid,                        -- the card that priced it (price_source rate_card)
  amount_cents bigint check (amount_cents is null or amount_cents between 0 and 1000000000),   -- null: unpriced
  price_source text check (price_source is null or price_source in ('rate_card', 'contract', 'manual')),
  priced_at timestamptz,
  -- When the contract job (or generate now) put this booking on a contract draft: it is never drafted again, so a
  -- deleted draft is not made again, while a booking attached later to an invoiced or empty month still is
  -- (review fix L1). Cleared when the contract changes.
  contract_drafted_at timestamptz,
  created_by_person_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (booking_id),
  constraint booking_charges_drafted check (contract_drafted_at is null or contract_id is not null),
  constraint booking_charges_priced check ((amount_cents is null) = (price_source is null)
                                           and (amount_cents is null) = (priced_at is null)),
  constraint booking_charges_rate_card check ((price_source = 'rate_card') = (rate_card_id is not null)),
  constraint booking_charges_contract check (price_source is distinct from 'contract' or contract_id is not null),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (booking_id, organization_id, location_id)
    references public.bookings (id, organization_id, location_id) on delete cascade,
  foreign key (customer_id, organization_id) references public.customers (id, organization_id),
  foreign key (contract_id, organization_id, location_id, customer_id)
    references public.season_contracts (id, organization_id, location_id, customer_id),
  foreign key (rate_card_id, organization_id, location_id) references public.rate_cards (id, organization_id, location_id),
  foreign key (created_by_person_id, organization_id) references public.people (id, organization_id)
);
create index booking_charges_booking_idx on public.booking_charges (booking_id, organization_id, location_id);
create index booking_charges_location_idx on public.booking_charges (organization_id, location_id);
create index booking_charges_customer_idx on public.booking_charges (customer_id, organization_id);
create index booking_charges_contract_idx on public.booking_charges (contract_id, organization_id, location_id, customer_id)
  where contract_id is not null;
create index booking_charges_rate_card_idx on public.booking_charges (rate_card_id, organization_id, location_id)
  where rate_card_id is not null;
create index booking_charges_created_by_idx on public.booking_charges (created_by_person_id, organization_id)
  where created_by_person_id is not null;
create index booking_charges_unpriced_idx on public.booking_charges (location_id) where amount_cents is null;
create index booking_charges_undrafted_idx on public.booking_charges (contract_id)
  where contract_id is not null and contract_drafted_at is null;

-- booking_series_customers ------------------------------------------------------------
create table public.booking_series_customers (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  series_id uuid not null,
  customer_id uuid not null,
  contract_id uuid,
  created_by_person_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (series_id),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (series_id, organization_id, location_id)
    references public.booking_series (id, organization_id, location_id) on delete cascade,
  foreign key (customer_id, organization_id) references public.customers (id, organization_id),
  foreign key (contract_id, organization_id, location_id, customer_id)
    references public.season_contracts (id, organization_id, location_id, customer_id),
  foreign key (created_by_person_id, organization_id) references public.people (id, organization_id)
);
create index booking_series_customers_series_idx on public.booking_series_customers (series_id, organization_id, location_id);
create index booking_series_customers_location_idx on public.booking_series_customers (organization_id, location_id);
create index booking_series_customers_customer_idx on public.booking_series_customers (customer_id, organization_id);
create index booking_series_customers_contract_idx
  on public.booking_series_customers (contract_id, organization_id, location_id, customer_id) where contract_id is not null;
create index booking_series_customers_created_by_idx on public.booking_series_customers (created_by_person_id, organization_id)
  where created_by_person_id is not null;

-- invoices --------------------------------------------------------------------------
-- Money columns are written only by private.refresh_invoice_totals (and issue / void). balance_cents is a stored
-- column held equal to total_cents - amount_paid_cents by a CHECK.
create table public.invoices (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  customer_id uuid not null,
  contract_id uuid,
  period_month date check (period_month is null or period_month = date_trunc('month', period_month)::date),
  number text check (number is null or (char_length(number) between 1 and 40 and number ~ '^[A-Z0-9]{1,10}-[0-9]{4}-[0-9]{4,}$')),
  status text not null default 'draft' check (status in ('draft', 'issued', 'partially_paid', 'paid', 'void')),
  issued_on date,
  due_on date,
  tax_rate_bp integer not null default 0 check (tax_rate_bp between 0 and 2500),
  subtotal_cents bigint not null default 0 check (subtotal_cents between 0 and 100000000000),
  tax_cents bigint not null default 0 check (tax_cents >= 0),
  total_cents bigint not null default 0,
  amount_paid_cents bigint not null default 0,
  balance_cents bigint not null default 0,
  out_of_sync boolean not null default false,   -- a booking on this issued invoice moved or was cancelled
  notes text check (notes is null or (char_length(notes) between 1 and 1000 and notes = btrim(notes)
                                      and private.no_card_number(notes))),
  voided_at timestamptz,
  void_reason text check (void_reason is null or (char_length(void_reason) between 1 and 500
                                                  and void_reason = btrim(void_reason)
                                                  and private.no_card_number(void_reason))),
  voided_by_person_id uuid,
  issued_by_person_id uuid,
  created_by_person_id uuid,                -- null: made by the contract job
  client_submission_id uuid,                -- the app's id for a retry; unique per creator
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (id, organization_id, location_id),
  unique (organization_id, number),
  unique (created_by_person_id, client_submission_id),
  constraint invoices_totals check (total_cents = subtotal_cents + tax_cents),
  constraint invoices_paid check (amount_paid_cents between 0 and total_cents),
  constraint invoices_balance check (balance_cents = total_cents - amount_paid_cents),
  constraint invoices_number check ((status = 'draft') = (number is null)),
  constraint invoices_issued check ((number is null) = (issued_on is null) and (issued_on is null) = (due_on is null)
                                    and (due_on is null or due_on >= issued_on)),
  constraint invoices_void check ((status = 'void') = (voided_at is not null) and (voided_at is null) = (void_reason is null)
                                  and (status <> 'void' or amount_paid_cents = 0)),
  constraint invoices_voided_by check (voided_by_person_id is null or status = 'void'),
  constraint invoices_status check (status not in ('issued', 'partially_paid', 'paid')
                                    or status = private.invoice_payment_status(total_cents, amount_paid_cents)),
  constraint invoices_draft_unpaid check (status <> 'draft' or amount_paid_cents = 0),
  constraint invoices_period check (period_month is null or contract_id is not null),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (customer_id, organization_id) references public.customers (id, organization_id),
  foreign key (contract_id, organization_id, location_id, customer_id)
    references public.season_contracts (id, organization_id, location_id, customer_id),
  foreign key (voided_by_person_id, organization_id) references public.people (id, organization_id),
  foreign key (issued_by_person_id, organization_id) references public.people (id, organization_id),
  foreign key (created_by_person_id, organization_id) references public.people (id, organization_id)
);
-- One live invoice per contract and month.
create unique index invoices_contract_month_live_key on public.invoices (contract_id, period_month)
  where status <> 'void' and contract_id is not null;
create index invoices_location_idx on public.invoices (organization_id, location_id, status);
create index invoices_customer_idx on public.invoices (customer_id, organization_id);
create index invoices_contract_idx on public.invoices (contract_id, organization_id, location_id, customer_id)
  where contract_id is not null;
create index invoices_voided_by_idx on public.invoices (voided_by_person_id, organization_id) where voided_by_person_id is not null;
create index invoices_issued_by_idx on public.invoices (issued_by_person_id, organization_id) where issued_by_person_id is not null;
create index invoices_created_by_idx on public.invoices (created_by_person_id, organization_id) where created_by_person_id is not null;
create index invoices_open_due_idx on public.invoices (location_id, due_on) where status in ('issued', 'partially_paid');

-- invoice_lines ---------------------------------------------------------------------
create table public.invoice_lines (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  invoice_id uuid not null,
  line_type text not null check (line_type in ('booking', 'manual')),
  booking_id uuid,
  description text not null check (char_length(description) between 1 and 300 and description = btrim(description)
                                   and private.no_card_number(description)),
  quantity_milli integer not null check (quantity_milli between 1 and 10000000),   -- thousandths of an hour or unit
  unit_cents bigint not null check (unit_cents between 0 and 1000000000),
  amount_cents bigint not null,
  live boolean not null default true,       -- false once the invoice is void (frees the booking)
  sort_order integer not null default 0 check (sort_order between 0 and 100000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint invoice_lines_booking check ((line_type = 'booking') = (booking_id is not null)),
  constraint invoice_lines_amount check (amount_cents = private.line_amount_cents(quantity_milli, unit_cents)),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (invoice_id, organization_id, location_id)
    references public.invoices (id, organization_id, location_id) on delete cascade,
  foreign key (booking_id, organization_id, location_id) references public.bookings (id, organization_id, location_id)
);
-- The gate: a booking is on at most one live invoice.
create unique index invoice_lines_live_booking_key on public.invoice_lines (booking_id) where live and booking_id is not null;
create index invoice_lines_invoice_idx on public.invoice_lines (invoice_id, organization_id, location_id, sort_order);
create index invoice_lines_location_idx on public.invoice_lines (organization_id, location_id);
create index invoice_lines_booking_idx on public.invoice_lines (booking_id, organization_id, location_id) where booking_id is not null;

-- payments --------------------------------------------------------------------------
-- Append-only. An ordinary payment is positive and carries a client_payment_key; a reversal is the exact negative of
-- one ordinary payment (at most one each) and carries a reason.
create table public.payments (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  invoice_id uuid not null,
  amount_cents bigint not null check (amount_cents <> 0 and amount_cents between -100000000000 and 100000000000),
  paid_on date not null,
  method text not null check (method = any (private.payment_methods())),
  reference text check (reference is null or (char_length(reference) between 1 and 100 and reference = btrim(reference)
                                              and private.no_card_number(reference))),
  reverses_payment_id uuid,
  reversal_reason text check (reversal_reason is null or (char_length(reversal_reason) between 1 and 500
                                                          and reversal_reason = btrim(reversal_reason)
                                                          and private.no_card_number(reversal_reason))),
  client_payment_key uuid,
  recorded_by_person_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id, location_id),
  unique (organization_id, client_payment_key),
  unique (reverses_payment_id),
  constraint payments_kind check (
    (reverses_payment_id is null) = (amount_cents > 0)
    and (reverses_payment_id is null) = (reversal_reason is null)
    and (reverses_payment_id is null) = (client_payment_key is not null)),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (invoice_id, organization_id, location_id) references public.invoices (id, organization_id, location_id),
  foreign key (reverses_payment_id, organization_id, location_id) references public.payments (id, organization_id, location_id),
  foreign key (recorded_by_person_id, organization_id) references public.people (id, organization_id)
);
create index payments_invoice_idx on public.payments (invoice_id, organization_id, location_id);
create index payments_location_idx on public.payments (organization_id, location_id, paid_on);
create index payments_reverses_idx on public.payments (reverses_payment_id, organization_id, location_id)
  where reverses_payment_id is not null;
create index payments_recorded_by_idx on public.payments (recorded_by_person_id, organization_id)
  where recorded_by_person_id is not null;

-- billing_job_runs ------------------------------------------------------------------
create table public.billing_job_runs (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  run_on date not null,                     -- the location's local date the run counted as today
  status text not null check (status in ('succeeded', 'skipped', 'failed')),
  contracts_seen integer not null default 0 check (contracts_seen between 0 and 100000),
  drafted_count integer not null default 0 check (drafted_count between 0 and 100000),
  failed_count integer not null default 0 check (failed_count between 0 and 100000),   -- contracts that failed (review fix M2)
  note text check (note is null or (char_length(note) between 1 and 200 and note = btrim(note))),
  started_at timestamptz not null default now(),
  finished_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (location_id, organization_id) references public.locations (id, organization_id)
);
create index billing_job_runs_location_idx on public.billing_job_runs (organization_id, location_id, started_at);
create index billing_job_runs_started_idx on public.billing_job_runs (started_at);

-- private.invoice_number_counters ---------------------------------------------------
-- The last number issued per organization and local year. Locked FOR UPDATE by issue_invoice, so numbers are
-- gap-free: the allocation rolls back with a refused issue.
create table private.invoice_number_counters (
  organization_id uuid not null references public.organizations (id) on delete cascade,
  year integer not null check (year between 2000 and 2999),
  last_number integer not null default 0 check (last_number between 0 and 99999999),
  primary key (organization_id, year)
);
revoke all on table private.invoice_number_counters from public, anon, authenticated, service_role;

-- private.billing_booking_changes ----------------------------------------------------
-- Review fix M1: the bookings that changed in the running transaction (txid_current()), written by the row trigger
-- bookings_billing and emptied at commit by the deferred bookings_billing_sync, which prices them again and syncs
-- their lines with every lock taken in one order. A row is inserted and deleted by the same transaction, so no row
-- is ever committed (a rolled-back transaction leaves nothing either) and no other transaction ever sees one.
create table private.billing_booking_changes (
  txid bigint not null,
  booking_id uuid not null,
  reprice boolean not null,                 -- true: space or times changed (price again); false: status or title
  primary key (txid, booking_id)
);
revoke all on table private.billing_booking_changes from public, anon, authenticated, service_role;

-- No timestamp or date column accepts +/-infinity (000600 rule).
do $$
declare
  r record;
begin
  for r in
    select c.relname, a.attname
    from pg_catalog.pg_attribute a
    join pg_catalog.pg_class c on c.oid = a.attrelid
    where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p')
      and c.relname in ('billing_settings', 'customers', 'rate_cards', 'season_contracts', 'booking_charges',
                        'booking_series_customers', 'invoices', 'invoice_lines', 'payments', 'billing_job_runs')
      and a.attnum > 0 and not a.attisdropped
      and a.atttypid in ('timestamptz'::regtype, 'timestamp'::regtype, 'date'::regtype)
    order by c.relname, a.attnum
  loop
    execute format('alter table public.%I add constraint %I check (%I is null or isfinite(%I))',
                   r.relname, left('finite_' || r.attname, 63), r.attname, r.attname);
  end loop;
end;
$$;

-- ===========================================================================
-- Triggers: timestamps, immutable columns, guards, append-only rows, audit
-- ===========================================================================
create trigger billing_settings_timestamps before insert or update on public.billing_settings
  for each row execute function private.tg_set_timestamps();
create trigger billing_settings_immutable before update on public.billing_settings
  for each row execute function private.tg_immutable_columns('id', 'organization_id');
create trigger customers_timestamps before insert or update on public.customers
  for each row execute function private.tg_set_timestamps();
create trigger customers_immutable before update on public.customers
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'created_by_person_id');
create trigger rate_cards_timestamps before insert or update on public.rate_cards
  for each row execute function private.tg_set_timestamps();
create trigger rate_cards_immutable before update on public.rate_cards
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'created_by_person_id');
create trigger season_contracts_timestamps before insert or update on public.season_contracts
  for each row execute function private.tg_set_timestamps();
create trigger season_contracts_immutable before update on public.season_contracts
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'created_by_person_id');
create trigger booking_charges_timestamps before insert or update on public.booking_charges
  for each row execute function private.tg_set_timestamps();
create trigger booking_charges_immutable before update on public.booking_charges
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'booking_id',
                                                            'created_by_person_id');
create trigger booking_series_customers_timestamps before insert or update on public.booking_series_customers
  for each row execute function private.tg_set_timestamps();
create trigger booking_series_customers_immutable before update on public.booking_series_customers
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'series_id',
                                                            'created_by_person_id');
create trigger invoices_timestamps before insert or update on public.invoices
  for each row execute function private.tg_set_timestamps();
create trigger invoices_immutable before update on public.invoices
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'customer_id',
                                                            'contract_id', 'period_month', 'created_by_person_id',
                                                            'client_submission_id');
create trigger invoice_lines_timestamps before insert or update on public.invoice_lines
  for each row execute function private.tg_set_timestamps();
create trigger invoice_lines_immutable before update on public.invoice_lines
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'invoice_id',
                                                            'line_type', 'booking_id');
create trigger payments_timestamps before insert on public.payments
  for each row execute function private.tg_set_timestamps();
-- immutable-organization_id trigger (catalog guard), on top of append-only below
create trigger payments_immutable before update on public.payments
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'invoice_id');
-- Payments are written once, inside the RPCs. UPDATE, DELETE and TRUNCATE raise for every role, the owner included;
-- a DELETE passes only as the cascade of deleting the organization.
create trigger payments_append_only before update or delete on public.payments
  for each row execute function private.tg_append_only('public.invoices', 'invoice_id');
create trigger payments_append_only_truncate before truncate on public.payments
  for each statement execute function private.tg_append_only();
create trigger billing_job_runs_timestamps before insert or update on public.billing_job_runs
  for each row execute function private.tg_set_timestamps();
create trigger billing_job_runs_immutable before update on public.billing_job_runs
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'run_on');

-- An invoice's life cycle, for every role (the owner included):
--   * the status moves draft -> issued / paid (issue), between issued, partially_paid and paid (payments), and from
--     any of those to void; void is final, and nothing goes back to draft;
--   * a number, issue date, due date and tax rate never change once set;
--   * an issued (or void) invoice's subtotal, tax and total never change (its lines are frozen).
create function private.tg_invoices_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if old.status = 'void' and (to_jsonb(new) - 'updated_at') is distinct from (to_jsonb(old) - 'updated_at') then
    raise exception 'a void invoice never changes' using errcode = 'check_violation';
  end if;
  if old.status <> 'draft' and new.status = 'draft' then
    raise exception 'an issued invoice cannot go back to draft' using errcode = 'check_violation';
  end if;
  if old.number is not null and new.number is distinct from old.number then
    raise exception 'an invoice number never changes' using errcode = 'check_violation';
  end if;
  if old.status <> 'draft'
     and (new.issued_on, new.due_on, new.tax_rate_bp, new.subtotal_cents, new.tax_cents, new.total_cents, new.notes,
          new.issued_by_person_id)
         is distinct from (old.issued_on, old.due_on, old.tax_rate_bp, old.subtotal_cents, old.tax_cents, old.total_cents,
                           old.notes, old.issued_by_person_id) then
    raise exception 'an issued invoice''s dates, notes and totals never change' using errcode = 'check_violation';
  end if;
  return new;
end;
$$;
create trigger invoices_guard before update on public.invoices
  for each row execute function private.tg_invoices_guard();

-- Lines change only while their invoice is a draft, for every role (the owner included). The one change allowed
-- later is void_invoice clearing live (the invoice is void by then). A DELETE passes as the cascade of deleting the
-- (draft) invoice.
create function private.tg_invoice_lines_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_status text;
begin
  select i.status into v_status from public.invoices i
  where i.id = case when tg_op = 'DELETE' then old.invoice_id else new.invoice_id end;
  if tg_op = 'DELETE' then
    if v_status is null or v_status = 'draft' then
      return old;
    end if;
  elsif tg_op = 'UPDATE' and v_status = 'void' and old.live and not new.live
        and (new.description, new.quantity_milli, new.unit_cents, new.amount_cents, new.sort_order)
            is not distinct from (old.description, old.quantity_milli, old.unit_cents, old.amount_cents, old.sort_order) then
    return new;
  elsif v_status = 'draft' then
    if tg_op = 'INSERT' and not new.live then
      raise exception 'a new line is live' using errcode = 'check_violation';
    end if;
    if tg_op = 'UPDATE' and new.live is distinct from old.live then
      raise exception 'a draft line stays live' using errcode = 'check_violation';
    end if;
    return new;
  end if;
  raise exception 'the lines of an issued invoice never change' using errcode = 'check_violation';
end;
$$;
create trigger invoice_lines_guard before insert or update or delete on public.invoice_lines
  for each row execute function private.tg_invoice_lines_guard();

-- The totals gate, checked at commit (deferred): every invoice touched in the transaction has a subtotal equal to the
-- sum of its lines, tax equal to the subtotal at its rate, a total equal to subtotal plus tax, and an amount paid
-- equal to the sum of its payments.
create function private.tg_billing_totals_match()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_i public.invoices%rowtype;
  v_lines bigint;
  v_paid bigint;
begin
  if tg_table_name = 'invoices' then
    v_id := new.id;
  elsif tg_op = 'DELETE' then
    v_id := old.invoice_id;
  else
    v_id := new.invoice_id;
  end if;
  select * into v_i from public.invoices i where i.id = v_id;
  if not found then
    return null;
  end if;
  select coalesce(sum(l.amount_cents), 0) into v_lines from public.invoice_lines l where l.invoice_id = v_id;
  select coalesce(sum(p.amount_cents), 0) into v_paid from public.payments p where p.invoice_id = v_id;
  if v_i.subtotal_cents <> v_lines or v_i.tax_cents <> private.tax_cents(v_i.subtotal_cents, v_i.tax_rate_bp)
     or v_i.total_cents <> v_i.subtotal_cents + v_i.tax_cents or v_i.amount_paid_cents <> v_paid then
    raise exception 'the totals of an invoice do not match its lines and payments' using errcode = 'check_violation',
      detail = 'invoice_totals';
  end if;
  return null;
end;
$$;
create constraint trigger billing_totals_match after insert or update on public.invoices
  deferrable initially deferred for each row execute function private.tg_billing_totals_match();
create constraint trigger billing_totals_match after insert or update or delete on public.invoice_lines
  deferrable initially deferred for each row execute function private.tg_billing_totals_match();
create constraint trigger billing_totals_match after insert on public.payments
  deferrable initially deferred for each row execute function private.tg_billing_totals_match();

-- A reversal is the exact negative of one ordinary payment of the same invoice, for every role (the owner included).
create function private.tg_payments_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_o public.payments%rowtype;
begin
  if new.reverses_payment_id is not null then
    select * into v_o from public.payments p where p.id = new.reverses_payment_id;
    if not found or v_o.invoice_id <> new.invoice_id or v_o.reverses_payment_id is not null
       or new.amount_cents <> -v_o.amount_cents then
      raise exception 'a reversal is the exact negative of one payment of the same invoice' using errcode = 'check_violation';
    end if;
  end if;
  return new;
end;
$$;
create trigger payments_guard before insert on public.payments
  for each row execute function private.tg_payments_guard();

revoke all on function
  private.tg_invoices_guard(),
  private.tg_payments_guard(),
  private.tg_invoice_lines_guard(),
  private.tg_billing_totals_match()
from public, anon, authenticated;

-- Audit. Customer contact fields and addresses, settings free text, notes, line descriptions, payment references
-- and reasons are redacted. Customer, card and contract names are like task titles.
do $$
begin
  perform private.enable_audit('public.billing_settings', 'id', array['remit_to', 'footer_note']);
  perform private.enable_audit('public.customers', 'id', array['contact_name', 'email', 'phone', 'billing_address', 'notes']);
  perform private.enable_audit('public.rate_cards');
  perform private.enable_audit('public.season_contracts');
  perform private.enable_audit('public.booking_charges');
  perform private.enable_audit('public.booking_series_customers');
  perform private.enable_audit('public.invoices', 'id', array['notes', 'void_reason']);
  perform private.enable_audit('public.invoice_lines', 'id', array['description']);
  perform private.enable_audit('public.payments', 'id', array['reference', 'reversal_reason']);
  perform private.enable_audit('public.billing_job_runs');
end;
$$;

-- ===========================================================================
-- RLS, policies, grants
-- ===========================================================================
alter table public.billing_settings enable row level security;
alter table public.customers enable row level security;
alter table public.rate_cards enable row level security;
alter table public.season_contracts enable row level security;
alter table public.booking_charges enable row level security;
alter table public.booking_series_customers enable row level security;
alter table public.invoices enable row level security;
alter table public.invoice_lines enable row level security;
alter table public.payments enable row level security;
alter table public.billing_job_runs enable row level security;

-- Review fix L7: whether billing is switched on at at least one (not archived) location of an organization. An
-- organization-scope grant (location null) is not touched by the per-location switch, so the organization rows
-- (customers, settings) need this as well: with billing off at every location, nobody reads or writes them.
create function private.billing_on_in_organization(p_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.locations l
                 where l.organization_id = p_organization_id and l.archived_at is null
                   and private.module_enabled_at(l.id, 'billing'))
$$;
-- billing >= p_level anywhere in the organization, and billing on at at least one of its locations.
create function private.has_billing_anywhere(p_organization_id uuid, p_level public.permission_level)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_organization_id is not null and private.billing_on_in_organization(p_organization_id)
         and coalesce(private.has_permission_anywhere(p_organization_id, 'billing', p_level), false)
$$;
revoke all on function private.billing_on_in_organization(uuid), private.has_billing_anywhere(uuid, public.permission_level)
  from public, anon, authenticated;
-- The two policies below call it as the reader.
grant execute on function private.has_billing_anywhere(uuid, public.permission_level) to authenticated;

-- Organization rows: billing >= view anywhere in the organization, with billing on at one of its locations.
create policy billing_settings_select on public.billing_settings for select to authenticated
  using (private.has_billing_anywhere(organization_id, 'view'));
create policy customers_select on public.customers for select to authenticated
  using (private.has_billing_anywhere(organization_id, 'view'));
-- Location rows: billing >= view at the location (an organization-scope grant covers every location).
create policy rate_cards_select on public.rate_cards for select to authenticated
  using (public.has_permission(organization_id, location_id, 'billing', 'view'));
create policy season_contracts_select on public.season_contracts for select to authenticated
  using (public.has_permission(organization_id, location_id, 'billing', 'view'));
create policy booking_charges_select on public.booking_charges for select to authenticated
  using (public.has_permission(organization_id, location_id, 'billing', 'view'));
create policy booking_series_customers_select on public.booking_series_customers for select to authenticated
  using (public.has_permission(organization_id, location_id, 'billing', 'view'));
create policy invoices_select on public.invoices for select to authenticated
  using (public.has_permission(organization_id, location_id, 'billing', 'view'));
create policy invoice_lines_select on public.invoice_lines for select to authenticated
  using (public.has_permission(organization_id, location_id, 'billing', 'view'));
create policy payments_select on public.payments for select to authenticated
  using (public.has_permission(organization_id, location_id, 'billing', 'view'));
create policy billing_job_runs_select on public.billing_job_runs for select to authenticated
  using (public.has_permission(organization_id, location_id, 'billing', 'view'));

revoke all on table public.billing_settings, public.customers, public.rate_cards, public.season_contracts,
  public.booking_charges, public.booking_series_customers, public.invoices, public.invoice_lines, public.payments,
  public.billing_job_runs
from public, anon, authenticated, service_role;
-- Reads only, for signed-in people. No API role writes any of these tables (no money column can be written by a
-- client); service_role reads none of them (the job calls make_contract_invoices).
grant select on table public.billing_settings, public.customers, public.rate_cards, public.season_contracts,
  public.booking_charges, public.booking_series_customers, public.invoices, public.invoice_lines, public.payments,
  public.billing_job_runs
to authenticated;

-- ===========================================================================
-- Helpers
-- ===========================================================================

-- Refuse (42501 'not allowed') unless signed in with billing >= p_level at the location.
create function private.require_billing(p_organization_id uuid, p_location_id uuid, p_level public.permission_level)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if p_organization_id is null
     or public.has_permission(p_organization_id, p_location_id, 'billing', p_level) is not true
     -- organization scope (L7): billing must be on at one of the organization's locations
     or (p_location_id is null and not private.billing_on_in_organization(p_organization_id)) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
end;
$$;

-- The caller's person in an organization (null for a platform admin without an account there).
create function private.billing_me(p_organization_id uuid)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select p.id from public.people p
  where p.id = public.current_person_id(p_organization_id) and p.id in (select private.my_person_ids())
$$;

-- Review fix L6: the caller's person for a billing write. A platform admin without a person in the organization
-- would write rows with no author and lose the same-person replay of submission ids, so every billing write refuses
-- (42501, DETAIL no_person) instead.
create function private.require_billing_me(p_organization_id uuid)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_me uuid := private.billing_me(p_organization_id);
begin
  if v_me is null then
    raise exception 'Billing changes need a staff profile in this organization' using errcode = 'insufficient_privilege',
      detail = 'no_person';
  end if;
  return v_me;
end;
$$;

-- The organization's billing settings, or the defaults when none are saved.
create function private.billing_settings_for(p_organization_id uuid)
returns public.billing_settings
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_s public.billing_settings%rowtype;
begin
  select * into v_s from public.billing_settings s where s.organization_id = p_organization_id;
  if not found then
    v_s.organization_id := p_organization_id;
    v_s.invoice_prefix := 'INV';
    v_s.payment_terms_days := 30;
    v_s.tax_rate_bp := 0;
  end if;
  return v_s;
end;
$$;

-- Whether a booking may be billed here at all. Every charge (private.write_charge) and every booking line
-- (private.add_booking_line) asks it. Always true in this migration; the outside-schedule import lane
-- (20261224) redefines it to return false for imported bookings, because the other system bills them (ADR-0008).
create function private.booking_billable(p_booking_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$ select true $$;

create function private.require_billable(p_booking_id uuid)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(private.booking_billable(p_booking_id), false) then
    raise exception 'This booking is billed by another system' using errcode = 'invalid_parameter_value',
      detail = 'not_billable';
  end if;
end;
$$;

-- A booking's facts billing needs (never the contact columns).
create function private.billing_booking(p_booking_id uuid,
  out id uuid, out organization_id uuid, out location_id uuid, out space_id uuid, out series_id uuid, out title text,
  out kind text, out start_at timestamptz, out end_at timestamptz, out status text, out timezone text, out space_name text)
language sql
stable
security definer
set search_path = ''
as $$
  select b.id, b.organization_id, b.location_id, b.space_id, b.series_id, b.title, b.kind, b.start_at, b.end_at, b.status,
         l.timezone, s.name
  from public.bookings b
  join public.locations l on l.id = b.location_id and l.organization_id = b.organization_id
  join public.spaces s on s.id = b.space_id and s.organization_id = b.organization_id
  where b.id = p_booking_id
$$;

-- Review fix M2: a booking's title or space name with every run of 13 or more digits (spaces and dashes between them
-- allowed, the private.no_card_number pattern) shown as '#' and its last 4 digits, so a title like "PO 1234567890123"
-- never makes a line that invoice_lines' no_card_number check refuses (it would break scheduler edits, invoicing and
-- the job). Bookings themselves are scheduling's and keep their title as typed.
create function private.mask_long_numbers(p_text text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_out text := '';
  v_rest text := p_text;
  v_m text;
  v_pos integer;
  i integer := 0;
begin
  if p_text is null then
    return null;
  end if;
  -- at most 100 runs (a title has at most 200 characters)
  while i < 100 loop
    i := i + 1;
    v_m := substring(v_rest from '(?:[0-9][ -]?){13,}');
    exit when v_m is null;
    v_pos := strpos(v_rest, v_m);
    v_out := v_out || left(v_rest, v_pos - 1) || '#' || right(regexp_replace(v_m, '[^0-9]', '', 'g'), 4)
             || case when v_m ~ '[ -]$' then right(v_m, 1) else '' end;
    v_rest := substr(v_rest, v_pos + char_length(v_m));
  end loop;
  return v_out || v_rest;
end;
$$;

-- The line text of a booking: "<title>, <space>, Tue Jan 8, 10:00 AM to 11:00 AM" (300 characters at most), long
-- digit runs masked (M2), so it always passes private.no_card_number.
create function private.booking_line_text(p_booking_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select left(private.mask_long_numbers(b.title) || ', ' || private.mask_long_numbers(b.space_name) || ', '
              || private.local_span(b.start_at, b.end_at, b.timezone), 300)
  from private.billing_booking(p_booking_id) b
$$;

-- The price of a booking, worked out in the database (read only). With a contract: the contract's hourly rate for the
-- booked minutes. Otherwise the most specific active rate card of the booking's location on the booking's local start
-- date (space and kind, then space, then kind, then neither): hourly for the booked minutes, prime hourly for the
-- minutes inside the card's prime window (local time, on its prime days), plus the flat amount. Booked minutes are
-- real elapsed minutes (a booking across a clock change is billed for the time it really lasts); setup and cleanup
-- are not billed. No card: amount null and a reason.
create function private.price_booking(p_booking_id uuid, p_contract_id uuid,
  out amount_cents bigint, out rate_card_id uuid, out price_source text, out minutes integer, out prime_minutes integer,
  out reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_b record;
  v_c public.season_contracts%rowtype;
  v_r public.rate_cards%rowtype;
  v_day date;
  v_from timestamptz;
  v_to timestamptz;
  v_prime numeric := 0;
  i integer := 0;
begin
  select * into v_b from private.billing_booking(p_booking_id);
  if v_b.id is null then
    reason := 'unknown booking';
    return;
  end if;
  minutes := (extract(epoch from (v_b.end_at - v_b.start_at)) / 60)::integer;
  prime_minutes := 0;
  if p_contract_id is not null then
    select * into v_c from public.season_contracts c where c.id = p_contract_id;
    if found then
      amount_cents := round(minutes::numeric * v_c.hourly_cents / 60)::bigint;
      price_source := 'contract';
      return;
    end if;
  end if;
  select * into v_r from public.rate_cards r
  where r.organization_id = v_b.organization_id and r.location_id = v_b.location_id and r.archived_at is null
    and (r.space_id is null or r.space_id = v_b.space_id)
    and (r.booking_kind is null or r.booking_kind = v_b.kind)
    and (r.active_from is null or r.active_from <= (v_b.start_at at time zone v_b.timezone)::date)
    and (r.active_to is null or r.active_to >= (v_b.start_at at time zone v_b.timezone)::date)
  order by (r.space_id is not null) desc, (r.booking_kind is not null) desc, r.created_at, r.id
  limit 1;
  if not found then
    reason := 'no rate card matches this booking';
    return;
  end if;
  if v_r.prime_days is not null then
    -- A booking lasts at most 24 hours: it touches at most three local dates.
    v_day := (v_b.start_at at time zone v_b.timezone)::date - 1;
    while v_day <= (v_b.end_at at time zone v_b.timezone)::date and i < 4 loop
      i := i + 1;
      if extract(isodow from v_day)::smallint = any (v_r.prime_days) then
        v_from := greatest(v_b.start_at, (v_day + v_r.prime_start) at time zone v_b.timezone);
        v_to := least(v_b.end_at, case when v_r.prime_end = time '24:00' then (v_day + 1)::timestamp at time zone v_b.timezone
                                       else (v_day + v_r.prime_end) at time zone v_b.timezone end);
        if v_to > v_from then
          v_prime := v_prime + extract(epoch from (v_to - v_from)) / 60;
        end if;
      end if;
      v_day := v_day + 1;
    end loop;
  end if;
  prime_minutes := least(round(v_prime)::integer, minutes);
  amount_cents := round(((minutes - prime_minutes)::numeric * v_r.hourly_cents
                         + prime_minutes::numeric * coalesce(v_r.prime_hourly_cents, v_r.hourly_cents)) / 60)::bigint
                  + v_r.flat_cents;
  rate_card_id := v_r.id;
  price_source := 'rate_card';
end;
$$;

-- The live line of a booking, if any, with its invoice's status and number.
create function private.booking_live_line(p_booking_id uuid,
  out line_id uuid, out invoice_id uuid, out invoice_status text, out invoice_number text)
language sql
stable
security definer
set search_path = ''
as $$
  select l.id, i.id, i.status, i.number
  from public.invoice_lines l join public.invoices i on i.id = l.invoice_id
  where l.booking_id = p_booking_id and l.live
$$;

-- Work out an invoice's money columns again from its lines and payments (a draft also takes the organization's tax
-- rate as it is now) and set the status of an issued invoice from what was paid. The only writer of the money
-- columns. The invoice must be locked by the caller.
create function private.refresh_invoice_totals(p_invoice_id uuid)
returns public.invoices
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_i public.invoices%rowtype;
  v_rate integer;
  v_sub bigint;
  v_tax bigint;
  v_paid bigint;
begin
  select * into v_i from public.invoices i where i.id = p_invoice_id;
  if v_i.status = 'draft' then
    v_rate := (private.billing_settings_for(v_i.organization_id)).tax_rate_bp;
  else
    v_rate := v_i.tax_rate_bp;
  end if;
  select coalesce(sum(l.amount_cents), 0) into v_sub from public.invoice_lines l where l.invoice_id = v_i.id;
  v_tax := private.tax_cents(v_sub, v_rate);
  select coalesce(sum(p.amount_cents), 0) into v_paid from public.payments p where p.invoice_id = v_i.id;
  update public.invoices i
  set tax_rate_bp = v_rate, subtotal_cents = v_sub, tax_cents = v_tax, total_cents = v_sub + v_tax,
      amount_paid_cents = v_paid, balance_cents = v_sub + v_tax - v_paid,
      status = case when i.status in ('issued', 'partially_paid', 'paid')
                    then private.invoice_payment_status(v_sub + v_tax, v_paid) else i.status end
  where i.id = v_i.id
    and (i.tax_rate_bp, i.subtotal_cents, i.tax_cents, i.total_cents, i.amount_paid_cents, i.balance_cents, i.status)
        is distinct from (v_rate, v_sub, v_tax, v_sub + v_tax, v_paid, v_sub + v_tax - v_paid,
                          case when i.status in ('issued', 'partially_paid', 'paid')
                               then private.invoice_payment_status(v_sub + v_tax, v_paid) else i.status end)
  returning * into v_i;
  if v_i.id is null then
    select * into v_i from public.invoices i where i.id = p_invoice_id;
  end if;
  return v_i;
end;
$$;

-- Review fix M1: the one lock order of billing. Every path that changes a booking's charge or its live line takes
-- the invoices first (the invoices of the bookings' live lines, sorted by id), then the charges (sorted by booking
-- id); booking rows, series rows and contracts, when a path locks them, come before both. A line added between the
-- two steps (by a transaction that held a charge and has committed since) brings its invoice in afterwards: that
-- invoice was not locked before, and nothing that holds it waits for these charges unless it also holds one of
-- them, which the first step rules out for every invoice known then. A caller that already holds these locks pays
-- two index lookups. At most p_booking_ids' length rows of each.
create function private.lock_booking_billing(p_booking_ids uuid[])
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_locked uuid[];
  v_more uuid[];
  i integer := 0;
begin
  if p_booking_ids is null or cardinality(p_booking_ids) = 0 then
    return;
  end if;
  select coalesce(array_agg(distinct l.invoice_id), '{}') into v_locked
  from public.invoice_lines l where l.booking_id = any (p_booking_ids) and l.live;
  perform 1 from public.invoices i where i.id = any (v_locked) order by i.id for update;
  perform 1 from public.booking_charges c where c.booking_id = any (p_booking_ids) order by c.booking_id for update;
  while i < 10 loop
    i := i + 1;
    select array_agg(distinct l.invoice_id) into v_more
    from public.invoice_lines l
    where l.booking_id = any (p_booking_ids) and l.live and not (l.invoice_id = any (v_locked));
    exit when v_more is null;
    perform 1 from public.invoices i where i.id = any (v_more) order by i.id for update;
    v_locked := v_locked || v_more;
  end loop;
end;
$$;

-- Bring a booking's live line in line with its charge: on a draft invoice the line is rewritten (or removed when the
-- booking is cancelled, unpriced or no longer the invoice customer's); on an issued invoice the line is kept and the
-- invoice is marked out_of_sync when anything differs.
create function private.sync_booking_line(p_booking_id uuid, p_refresh boolean default true)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_line public.invoice_lines%rowtype;
  v_i public.invoices%rowtype;
  v_ch public.booking_charges%rowtype;
  v_status text;
  v_text text;
begin
  -- invoice before charge (M1); a no-op when the caller holds them already
  perform private.lock_booking_billing(array[p_booking_id]);
  select l.* into v_line from public.invoice_lines l where l.booking_id = p_booking_id and l.live;
  if not found then
    return;
  end if;
  select * into v_i from public.invoices i where i.id = v_line.invoice_id for update;
  select * into v_ch from public.booking_charges c where c.booking_id = p_booking_id;
  select b.status into v_status from public.bookings b where b.id = p_booking_id;
  v_text := private.booking_line_text(p_booking_id);
  if v_i.status = 'draft' then
    if v_status <> 'confirmed' or v_ch.id is null or v_ch.amount_cents is null or v_ch.customer_id <> v_i.customer_id then
      delete from public.invoice_lines l where l.id = v_line.id;
    else
      update public.invoice_lines l set description = v_text, quantity_milli = 1000, unit_cents = v_ch.amount_cents,
                                        amount_cents = v_ch.amount_cents
      where l.id = v_line.id
        and (l.description, l.quantity_milli, l.unit_cents) is distinct from (v_text, 1000, v_ch.amount_cents);
    end if;
    -- p_refresh false: the caller works the totals out once per invoice afterwards
    if p_refresh then
      perform private.refresh_invoice_totals(v_i.id);
    end if;
  elsif v_i.status <> 'void' and not v_i.out_of_sync
        and (v_status <> 'confirmed' or v_ch.id is null or v_ch.amount_cents is distinct from v_line.unit_cents
             or v_text is distinct from v_line.description) then
    update public.invoices i set out_of_sync = true where i.id = v_i.id;
  end if;
end;
$$;

-- Price a charge again (a manual price stays) and sync its live line.
create function private.reprice_charge(p_booking_id uuid, p_refresh boolean default true)
returns public.booking_charges
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_ch public.booking_charges%rowtype;
  v_q record;
begin
  -- invoice before charge (M1); a no-op when the caller holds them already
  perform private.lock_booking_billing(array[p_booking_id]);
  select * into v_ch from public.booking_charges c where c.booking_id = p_booking_id for update;
  if not found then
    return null;
  end if;
  if v_ch.price_source is distinct from 'manual' then
    select * into v_q from private.price_booking(p_booking_id, v_ch.contract_id);
    update public.booking_charges c
    set amount_cents = v_q.amount_cents, rate_card_id = v_q.rate_card_id, price_source = v_q.price_source,
        priced_at = case when v_q.amount_cents is null then null else now() end
    where c.id = v_ch.id
      and (c.amount_cents, c.rate_card_id, c.price_source) is distinct from (v_q.amount_cents, v_q.rate_card_id, v_q.price_source)
    returning * into v_ch;
    if v_ch.id is null then
      select * into v_ch from public.booking_charges c where c.booking_id = p_booking_id;
    end if;
  end if;
  perform private.sync_booking_line(p_booking_id, p_refresh);
  return v_ch;
end;
$$;

-- Refuse (22023, naming the invoice) when a booking is on a live invoice.
create function private.require_not_invoiced(p_booking_id uuid)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_l record;
begin
  select * into v_l from private.booking_live_line(p_booking_id);
  if v_l.line_id is not null then
    if v_l.invoice_number is not null then
      raise exception 'this booking is on invoice %', v_l.invoice_number using errcode = 'invalid_parameter_value',
        detail = 'on_invoice';
    end if;
    raise exception 'this booking is on a draft invoice: remove it from the draft first' using errcode = 'invalid_parameter_value',
      detail = 'on_invoice';
  end if;
end;
$$;

-- Check a customer of the organization that is not archived (22023).
create function private.require_active_customer(p_organization_id uuid, p_customer_id uuid)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if p_customer_id is null or not exists (
       select 1 from public.customers c
       where c.id = p_customer_id and c.organization_id = p_organization_id and c.archived_at is null) then
    raise exception 'unknown customer' using errcode = 'invalid_parameter_value';
  end if;
end;
$$;

-- Write (or change) a booking's charge for a customer and contract and price it. A customer change clears the
-- contract unless p_contract_id is given. Returns the charge.
create function private.write_charge(p_booking_id uuid, p_customer_id uuid, p_contract_id uuid, p_me uuid)
returns public.booking_charges
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_b record;
  v_ch public.booking_charges%rowtype;
begin
  perform private.require_billable(p_booking_id);
  select * into v_b from private.billing_booking(p_booking_id);
  -- invoice before charge (M1): the upsert below locks the charge row
  perform private.lock_booking_billing(array[p_booking_id]);
  insert into public.booking_charges as c (organization_id, location_id, booking_id, customer_id, contract_id,
                                           created_by_person_id)
  values (v_b.organization_id, v_b.location_id, v_b.id, p_customer_id, p_contract_id, p_me)
  on conflict (booking_id) do update
    set customer_id = excluded.customer_id,
        contract_id = excluded.contract_id,
        -- a manual price stays with the customer it was set for; anything else is worked out again below
        amount_cents = case when c.customer_id = excluded.customer_id and c.price_source = 'manual' then c.amount_cents end,
        price_source = case when c.customer_id = excluded.customer_id and c.price_source = 'manual' then 'manual' end,
        rate_card_id = null,
        priced_at = case when c.customer_id = excluded.customer_id and c.price_source = 'manual' then c.priced_at end,
        contract_drafted_at = case when c.contract_id is not distinct from excluded.contract_id
                                   then c.contract_drafted_at end
    where (c.customer_id, c.contract_id) is distinct from (excluded.customer_id, excluded.contract_id);
  return private.reprice_charge(p_booking_id);
end;
$$;

-- Lock and return an invoice for a caller with billing >= p_level at its location (42501 otherwise, without saying
-- whether it exists).
create function private.lock_invoice(p_invoice_id uuid, p_level public.permission_level)
returns public.invoices
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_i public.invoices%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_i from public.invoices i where i.id = p_invoice_id;
  if not found or public.has_permission(v_i.organization_id, v_i.location_id, 'billing', p_level) is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  select * into v_i from public.invoices i where i.id = p_invoice_id for update;
  return v_i;
end;
$$;

-- Refuse a change to an invoice that is not a draft (22023).
create function private.require_draft(p_i public.invoices)
returns void
language plpgsql
immutable
set search_path = ''
as $$
begin
  if p_i.status <> 'draft' then
    raise exception 'only a draft invoice can change' using errcode = 'invalid_parameter_value', detail = 'not_draft';
  end if;
end;
$$;

-- Check a manual line's fields (22023).
create function private.check_line_fields(p_description text, p_quantity_milli integer, p_unit_cents bigint)
returns void
language plpgsql
immutable
set search_path = ''
as $$
begin
  if p_description is null or char_length(btrim(p_description)) not between 1 and 300 then
    raise exception 'a line needs a description of 1 to 300 characters' using errcode = 'invalid_parameter_value';
  end if;
  if not private.no_card_number(p_description) then
    raise exception 'a card or account number cannot be stored here' using errcode = 'invalid_parameter_value';
  end if;
  if p_quantity_milli is null or p_quantity_milli not between 1 and 10000000 then
    raise exception 'a quantity is more than 0 and at most 10,000' using errcode = 'invalid_parameter_value';
  end if;
  if p_unit_cents is null or p_unit_cents not between 0 and 1000000000 then
    raise exception 'a unit price is $0.00 to $10,000,000.00' using errcode = 'invalid_parameter_value';
  end if;
end;
$$;

-- Add a booking's line to a locked draft invoice. Refuses (22023, naming the booking) a booking that is not at the
-- invoice's location, not the invoice customer's, not confirmed, unpriced or on a live invoice. The partial unique
-- index refuses the second of two racing transactions.
create function private.add_booking_line(p_i public.invoices, p_booking_id uuid, p_sort integer)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_b record;
  v_ch public.booking_charges%rowtype;
  v_q record;
  v_name text;
  v_id uuid;
begin
  select * into v_b from private.billing_booking(p_booking_id);
  if v_b.id is null or v_b.organization_id <> p_i.organization_id or v_b.location_id <> p_i.location_id then
    raise exception 'unknown booking at this location' using errcode = 'invalid_parameter_value';
  end if;
  perform private.require_billable(p_booking_id);
  v_name := v_b.title || ' on ' || private.local_span(v_b.start_at, v_b.end_at, v_b.timezone);
  select * into v_ch from public.booking_charges c where c.booking_id = p_booking_id for update;
  if not found or v_ch.customer_id <> p_i.customer_id then
    raise exception '% is not booked for this customer', v_name using errcode = 'invalid_parameter_value',
      detail = 'not_customer';
  end if;
  if v_b.status <> 'confirmed' then
    raise exception '% is cancelled', v_name using errcode = 'invalid_parameter_value', detail = 'cancelled';
  end if;
  if v_ch.amount_cents is null then
    select * into v_q from private.price_booking(p_booking_id, v_ch.contract_id);
    raise exception '% has no price: %', v_name, coalesce(v_q.reason, 'set a price first')
      using errcode = 'invalid_parameter_value', detail = 'unpriced';
  end if;
  if exists (select 1 from public.invoice_lines l where l.booking_id = p_booking_id and l.live) then
    raise exception '% is already on an invoice', v_name using errcode = 'invalid_parameter_value', detail = 'on_invoice';
  end if;
  begin
    insert into public.invoice_lines (organization_id, location_id, invoice_id, line_type, booking_id, description,
                                      quantity_milli, unit_cents, amount_cents, sort_order)
    values (p_i.organization_id, p_i.location_id, p_i.id, 'booking', p_booking_id, private.booking_line_text(p_booking_id),
            1000, v_ch.amount_cents, v_ch.amount_cents, least(greatest(p_sort, 0), 100000))
    returning id into v_id;
  exception when unique_violation then
    raise exception '% is already on an invoice', v_name using errcode = 'invalid_parameter_value', detail = 'on_invoice';
  end;
  return v_id;
end;
$$;

-- The invoice an earlier call by p_person with p_client_submission_id made, when it was for the same location and
-- customer. Null when there is none. Raises when the id was used for another one.
create function private.invoice_submission_replay(p_person_id uuid, p_client_submission_id uuid, p_location_id uuid,
                                                  p_customer_id uuid)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_prev public.invoices%rowtype;
begin
  if p_person_id is null or p_client_submission_id is null then
    return null;
  end if;
  select * into v_prev from public.invoices i
  where i.created_by_person_id = p_person_id and i.client_submission_id = p_client_submission_id;
  if not found then
    return null;
  end if;
  if v_prev.location_id = p_location_id and v_prev.customer_id = p_customer_id then
    return v_prev.id;
  end if;
  raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
end;
$$;

-- Insert a draft invoice. Returns it.
create function private.write_invoice(p_organization_id uuid, p_location_id uuid, p_customer_id uuid, p_contract_id uuid,
                                      p_period_month date, p_notes text, p_me uuid, p_client_submission_id uuid)
returns public.invoices
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_i public.invoices%rowtype;
begin
  insert into public.invoices (organization_id, location_id, customer_id, contract_id, period_month, notes, tax_rate_bp,
                               created_by_person_id, client_submission_id)
  values (p_organization_id, p_location_id, p_customer_id, p_contract_id, p_period_month, nullif(btrim(p_notes), ''),
          (private.billing_settings_for(p_organization_id)).tax_rate_bp, p_me, p_client_submission_id)
  returning * into v_i;
  return v_i;
end;
$$;

-- One contract draft (review fix L1): a new draft invoice of the contract's priced, confirmed bookings that start
-- (local date) in the season and in one of p_months, are not on a live invoice and were never drafted by the job
-- (contract_drafted_at), at most 500 by start time; each is marked drafted. p_period_month is the month of a monthly
-- draft, or null for a catch-up draft. Nothing to bill: no invoice. more: bookings were left for the next run (the
-- 500-line cap). Emits contract.invoice_drafted. The contract is locked by the caller.
create function private.draft_contract_invoice(p_c public.season_contracts, p_tz text, p_period_month date,
                                               p_months date[], out invoice_id uuid, out more boolean)
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_i public.invoices%rowtype;
  v_bk record;
  v_n integer := 0;
begin
  more := false;
  for v_bk in
    select c.booking_id
    from public.booking_charges c
    join public.bookings b on b.id = c.booking_id and b.organization_id = c.organization_id
    where c.contract_id = p_c.id and c.contract_drafted_at is null and c.amount_cents is not null
      and b.status = 'confirmed'
      and (b.start_at at time zone p_tz)::date between p_c.starts_on and p_c.ends_on
      and date_trunc('month', b.start_at at time zone p_tz)::date = any (p_months)
      and not exists (select 1 from public.invoice_lines l where l.booking_id = c.booking_id and l.live)
    order by b.start_at, b.id
    limit private.max_invoice_lines() + 1
  loop
    if v_n >= private.max_invoice_lines() then
      more := true;
      exit;
    end if;
    if v_i.id is null then
      v_i := private.write_invoice(p_c.organization_id, p_c.location_id, p_c.customer_id, p_c.id, p_period_month, null,
                                   null, null);
    end if;
    v_n := v_n + 1;
    perform private.add_booking_line(v_i, v_bk.booking_id, v_n * 10);
    update public.booking_charges c set contract_drafted_at = now() where c.booking_id = v_bk.booking_id;
  end loop;
  if v_i.id is null then
    return;
  end if;
  v_i := private.refresh_invoice_totals(v_i.id);
  perform private.emit_event(
    v_i.organization_id, v_i.location_id, 'contract.invoice_drafted', 'invoices', v_i.id,
    jsonb_build_object('invoice_id', v_i.id, 'contract_id', p_c.id, 'location_id', v_i.location_id,
                       'period_month', to_char(p_period_month, 'YYYY-MM-DD'), 'total_cents', v_i.total_cents,
                       'anchor_at', now()));
  invoice_id := v_i.id;
end;
$$;

-- Draft the invoices of an active contract that are due on p_today (the location's local date), locking the
-- contract. Review fix L1:
--   * months: from the month after the cursor (or the season's first month) to the season's last, each month whose
--     bill day has come (with p_force also the current month, early): a month without a live monthly draft gets one
--     with its bookings (none to bill: none made). The cursor (last_invoiced_month) moves only over months that are
--     due and have their live monthly invoice, and never past one that is empty, so a booking attached to an empty
--     month later is drafted in that month's invoice; an early (forced) current month never moves it;
--   * catch-up: then one draft (period_month null) of the contract's bookings never drafted in the months behind
--     (a booking attached to a month that already has its invoice, or one the 500-line cap left);
--   * a booking is drafted once (contract_drafted_at), so a deleted draft is not made again.
-- At most p_max drafts and 24 months a call. The contract is completed once every month is behind, p_today is after
-- its end and nothing is left to draft. more: something was left for the next call (a cap). Returns how many were
-- drafted and the last one.
create function private.draft_contract_invoices(p_contract_id uuid, p_today date, p_force boolean, p_max integer,
                                                out drafted integer, out last_invoice_id uuid, out more boolean)
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_c public.season_contracts%rowtype;
  v_tz text;
  v_m date;
  v_last date;
  v_cur date;
  v_cursor date;
  v_due boolean;
  v_has boolean;
  v_hold boolean := false;
  v_r record;
  v_months date[];
  i integer := 0;
begin
  drafted := 0;
  more := false;
  select * into v_c from public.season_contracts c where c.id = p_contract_id for update;
  if not found or v_c.status <> 'active' then
    return;
  end if;
  select l.timezone into v_tz from public.locations l where l.id = v_c.location_id;
  v_cur := date_trunc('month', p_today)::date;
  v_cursor := v_c.last_invoiced_month;
  v_m := coalesce((v_c.last_invoiced_month + interval '1 month')::date, date_trunc('month', v_c.starts_on)::date);
  v_last := date_trunc('month', v_c.ends_on)::date;
  while v_m <= v_last and i < 24 loop
    i := i + 1;
    v_due := v_m + (v_c.bill_day - 1) <= p_today;
    exit when not v_due and not (p_force and v_m <= v_cur);
    v_has := exists (select 1 from public.invoices x where x.contract_id = v_c.id and x.period_month = v_m
                                                     and x.status <> 'void');
    if not v_has then
      if drafted >= p_max then
        more := true;
      else
        select * into v_r from private.draft_contract_invoice(v_c, v_tz, v_m, array[v_m]);
        if v_r.invoice_id is not null then
          drafted := drafted + 1;
          last_invoice_id := v_r.invoice_id;
          v_has := true;
          more := more or v_r.more;
        end if;
      end if;
    end if;
    if v_due and v_has and not v_hold then
      v_cursor := v_m;
    elsif v_due then
      v_hold := true;          -- an empty month stays open
    end if;
    v_m := (v_m + interval '1 month')::date;
  end loop;
  -- Catch-up: the months the loop has passed (from the season's first). When a cap was hit, the rest wait for the
  -- next call.
  select coalesce(array_agg(m::date), '{}') into v_months
  from generate_series(date_trunc('month', v_c.starts_on::timestamp), (v_m - interval '1 month')::timestamp,
                       interval '1 month') m;
  if cardinality(v_months) > 0 then
    if more or drafted >= p_max then
      more := more or exists (
        select 1 from public.booking_charges c
        join public.bookings b on b.id = c.booking_id and b.organization_id = c.organization_id
        where c.contract_id = v_c.id and c.contract_drafted_at is null and c.amount_cents is not null
          and b.status = 'confirmed' and (b.start_at at time zone v_tz)::date between v_c.starts_on and v_c.ends_on
          and date_trunc('month', b.start_at at time zone v_tz)::date = any (v_months)
          and not exists (select 1 from public.invoice_lines l where l.booking_id = c.booking_id and l.live));
    else
      select * into v_r from private.draft_contract_invoice(v_c, v_tz, null, v_months);
      if v_r.invoice_id is not null then
        drafted := drafted + 1;
        last_invoice_id := v_r.invoice_id;
        more := more or v_r.more;
      end if;
    end if;
  end if;
  if v_cursor is distinct from v_c.last_invoiced_month then
    update public.season_contracts c set last_invoiced_month = v_cursor where c.id = v_c.id;
  end if;
  if v_m > v_last and p_today > v_c.ends_on and not more then
    update public.season_contracts c set status = 'completed' where c.id = v_c.id and c.status = 'active';
  end if;
end;
$$;

revoke all on function
  private.require_billing(uuid, uuid, public.permission_level),
  private.billing_me(uuid),
  private.billing_settings_for(uuid),
  private.booking_billable(uuid),
  private.require_billable(uuid),
  private.billing_booking(uuid),
  private.booking_line_text(uuid),
  private.price_booking(uuid, uuid),
  private.booking_live_line(uuid),
  private.refresh_invoice_totals(uuid),
  private.sync_booking_line(uuid, boolean),
  private.reprice_charge(uuid, boolean),
  private.require_not_invoiced(uuid),
  private.require_active_customer(uuid, uuid),
  private.write_charge(uuid, uuid, uuid, uuid),
  private.lock_invoice(uuid, public.permission_level),
  private.require_draft(public.invoices),
  private.check_line_fields(text, integer, bigint),
  private.add_booking_line(public.invoices, uuid, integer),
  private.invoice_submission_replay(uuid, uuid, uuid, uuid),
  private.write_invoice(uuid, uuid, uuid, uuid, date, text, uuid, uuid),
  private.draft_contract_invoice(public.season_contracts, text, date, date[]),
  private.draft_contract_invoices(uuid, date, boolean, integer),
  private.require_billing_me(uuid),
  private.mask_long_numbers(text),
  private.lock_booking_billing(uuid[])
from public, anon, authenticated;

-- ===========================================================================
-- The billing triggers on bookings: record a change, reprice and sync at commit (review fix M1)
-- ===========================================================================
-- Billing-owned (scheduling is not changed). A booking with a charge that moves (space or times) is priced again (a
-- manual price stays), and one that is cancelled or renamed has its line synced: a draft line follows (a cancelled
-- booking leaves the draft), an issued invoice keeps the line and is marked out_of_sync.
--
-- The scheduler holds the booking rows it updates until it commits. Locking an invoice while holding them (as a
-- row trigger would) deadlocks two schedulers moving bookings of the same draft in opposite orders. So the row
-- trigger bookings_billing only records the booking in private.billing_booking_changes (a booking without a charge
-- costs one index lookup and records nothing), and the deferred constraint trigger bookings_billing_sync does the
-- work at commit, once for the whole transaction: invoices locked sorted by id, then charges sorted by booking id
-- (private.lock_booking_billing), then each booking priced again or synced in booking id order. Its other firings
-- in the same commit find the queue empty. cancel_booking_series of 400 bookings: 400 queue rows, one pass.
create function private.tg_bookings_billing()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_reprice boolean := (new.space_id, new.start_at, new.end_at) is distinct from (old.space_id, old.start_at, old.end_at);
begin
  if not v_reprice and (new.status, new.title) is not distinct from (old.status, old.title) then
    return null;
  end if;
  if not exists (select 1 from public.booking_charges c where c.booking_id = new.id) then
    return null;
  end if;
  insert into private.billing_booking_changes as q (txid, booking_id, reprice)
  values (txid_current(), new.id, v_reprice)
  on conflict (txid, booking_id) do update set reprice = q.reprice or excluded.reprice
    where not q.reprice and excluded.reprice;
  return null;
end;
$$;

-- Price again and sync every booking this transaction recorded, with the locks in the one order. Bounded by the
-- bookings the transaction changed.
create function private.process_billing_booking_changes()
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_ids uuid[];
  v_reprice boolean[];
  v_invoices uuid[];
  v_id uuid;
  v_n integer;
begin
  with gone as (
    delete from private.billing_booking_changes q where q.txid = txid_current()
    returning q.booking_id, q.reprice
  )
  select array_agg(g.booking_id order by g.booking_id), array_agg(g.reprice order by g.booking_id)
  into v_ids, v_reprice from gone g;
  if v_ids is null then
    return 0;
  end if;
  perform private.lock_booking_billing(v_ids);
  -- the draft invoices touched get their totals worked out once each, after every line is done
  select coalesce(array_agg(distinct l.invoice_id), '{}') into v_invoices
  from public.invoice_lines l where l.booking_id = any (v_ids) and l.live;
  v_n := cardinality(v_ids);
  for k in 1 .. v_n loop
    if v_reprice[k] then
      perform private.reprice_charge(v_ids[k], false);
    else
      perform private.sync_booking_line(v_ids[k], false);
    end if;
  end loop;
  foreach v_id in array v_invoices loop
    if exists (select 1 from public.invoices i where i.id = v_id and i.status = 'draft') then
      perform private.refresh_invoice_totals(v_id);
    end if;
  end loop;
  return v_n;
end;
$$;

create function private.tg_bookings_billing_sync()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.process_billing_booking_changes();
  return null;
end;
$$;
revoke all on function private.tg_bookings_billing(), private.process_billing_booking_changes(),
  private.tg_bookings_billing_sync() from public, anon, authenticated;
create trigger bookings_billing after update of space_id, start_at, end_at, status, title on public.bookings
  for each row execute function private.tg_bookings_billing();
create constraint trigger bookings_billing_sync after update of space_id, start_at, end_at, status, title on public.bookings
  deferrable initially deferred
  for each row
  when ((old.space_id, old.start_at, old.end_at, old.status, old.title)
        is distinct from (new.space_id, new.start_at, new.end_at, new.status, new.title))
  execute function private.tg_bookings_billing_sync();

-- ===========================================================================
-- Settings, customers, rate cards
-- ===========================================================================

-- Save the organization's billing settings (billing admin at organization scope). Every argument is the whole new
-- value (null clears the optional text).
create function public.save_billing_settings(
  p_organization_id uuid, p_invoice_prefix text, p_payment_terms_days integer, p_tax_rate_bp integer,
  p_tax_label text default null, p_remit_to text default null, p_footer_note text default null)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  perform private.require_billing(p_organization_id, null, 'admin');
  perform private.require_billing_me(p_organization_id);
  perform private.enforce_write_limit('billing_config');
  if p_invoice_prefix is null or upper(btrim(p_invoice_prefix)) !~ '^[A-Z0-9]{1,10}$' then
    raise exception 'an invoice prefix is 1 to 10 letters or digits' using errcode = 'invalid_parameter_value';
  end if;
  if p_payment_terms_days is null or p_payment_terms_days not between 0 and 120 then
    raise exception 'payment terms are 0 to 120 days' using errcode = 'invalid_parameter_value';
  end if;
  if p_tax_rate_bp is null or p_tax_rate_bp not between 0 and 2500 then
    raise exception 'a tax rate is 0%% to 25%%' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(btrim(p_tax_label)) > 40 or char_length(btrim(p_remit_to)) > 500 or char_length(btrim(p_footer_note)) > 500 then
    raise exception 'a tax label has at most 40 characters, remit-to and the footer at most 500' using errcode = 'invalid_parameter_value';
  end if;
  if not private.no_card_number(p_tax_label) or not private.no_card_number(p_remit_to)
     or not private.no_card_number(p_footer_note) then
    raise exception 'a card or account number cannot be stored here' using errcode = 'invalid_parameter_value';
  end if;
  insert into public.billing_settings as s (organization_id, invoice_prefix, payment_terms_days, tax_rate_bp, tax_label,
                                            remit_to, footer_note, updated_by_person_id)
  values (p_organization_id, upper(btrim(p_invoice_prefix)), p_payment_terms_days, p_tax_rate_bp,
          nullif(btrim(p_tax_label), ''), nullif(btrim(p_remit_to), ''), nullif(btrim(p_footer_note), ''),
          private.billing_me(p_organization_id))
  on conflict (organization_id) do update
    set invoice_prefix = excluded.invoice_prefix, payment_terms_days = excluded.payment_terms_days,
        tax_rate_bp = excluded.tax_rate_bp, tax_label = excluded.tax_label, remit_to = excluded.remit_to,
        footer_note = excluded.footer_note, updated_by_person_id = excluded.updated_by_person_id
    where (s.invoice_prefix, s.payment_terms_days, s.tax_rate_bp, s.tax_label, s.remit_to, s.footer_note)
          is distinct from (excluded.invoice_prefix, excluded.payment_terms_days, excluded.tax_rate_bp, excluded.tax_label,
                            excluded.remit_to, excluded.footer_note);
end;
$$;

-- Create (p_customer_id null) or edit a customer (billing >= edit anywhere in the organization). Every argument is
-- the whole new value. At most 10,000 per organization (archived ones count).
create function public.save_customer(
  p_organization_id uuid, p_name text, p_contact_name text default null, p_email text default null,
  p_phone text default null, p_billing_address text default null, p_notes text default null,
  p_customer_id uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_c public.customers%rowtype;
  v_email text := nullif(lower(btrim(p_email)), '');
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if p_customer_id is not null then
    select * into v_c from public.customers c where c.id = p_customer_id;
    if not found or v_c.organization_id is distinct from p_organization_id then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
  end if;
  if private.has_billing_anywhere(p_organization_id, 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.require_billing_me(p_organization_id);
  perform private.enforce_write_limit('billing_config');
  if p_name is null or char_length(btrim(p_name)) not between 1 and 200 then
    raise exception 'a customer needs a name of 1 to 200 characters' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(btrim(p_contact_name)) > 200 or char_length(btrim(p_phone)) > 40
     or char_length(btrim(p_billing_address)) > 500 or char_length(btrim(p_notes)) > 1000 then
    raise exception 'a contact has at most 200 characters, a phone 40, an address 500 and notes 1000'
      using errcode = 'invalid_parameter_value';
  end if;
  if v_email is not null and (char_length(v_email) > 320 or v_email !~ '^[^@\s]+@[^@\s]+$') then
    raise exception 'that email address does not look right' using errcode = 'invalid_parameter_value';
  end if;
  if not private.no_card_number(p_name) or not private.no_card_number(p_contact_name) or not private.no_card_number(p_phone)
     or not private.no_card_number(p_billing_address) or not private.no_card_number(p_notes) then
    raise exception 'a card or account number cannot be stored here' using errcode = 'invalid_parameter_value';
  end if;
  begin
    if p_customer_id is not null then
      update public.customers c
      set name = btrim(p_name), contact_name = nullif(btrim(p_contact_name), ''), email = v_email,
          phone = nullif(btrim(p_phone), ''), billing_address = nullif(btrim(p_billing_address), ''),
          notes = nullif(btrim(p_notes), '')
      where c.id = p_customer_id
        and (c.name, c.contact_name, c.email, c.phone, c.billing_address, c.notes)
            is distinct from (btrim(p_name), nullif(btrim(p_contact_name), ''), v_email, nullif(btrim(p_phone), ''),
                              nullif(btrim(p_billing_address), ''), nullif(btrim(p_notes), ''));
      return p_customer_id;
    end if;
    perform pg_advisory_xact_lock(hashtextextended('billing:customers:' || p_organization_id::text, 0));
    if (select count(*) from public.customers c where c.organization_id = p_organization_id) >= private.max_customers() then
      raise exception 'at most 10,000 customers' using errcode = 'check_violation', detail = 'too_many_customers';
    end if;
    insert into public.customers (organization_id, name, contact_name, email, phone, billing_address, notes,
                                  created_by_person_id)
    values (p_organization_id, btrim(p_name), nullif(btrim(p_contact_name), ''), v_email, nullif(btrim(p_phone), ''),
            nullif(btrim(p_billing_address), ''), nullif(btrim(p_notes), ''), private.billing_me(p_organization_id))
    returning * into v_c;
  exception when unique_violation then
    raise exception 'a customer with that name already exists' using errcode = 'invalid_parameter_value',
      detail = 'duplicate_name';
  end;
  return v_c.id;
end;
$$;

-- Archive (or restore) a customer (billing >= edit anywhere in the organization). Their bookings, invoices and
-- payments stay; a customer with a draft or active contract cannot be archived.
create function public.archive_customer(p_customer_id uuid, p_archived boolean default true)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_c public.customers%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_c from public.customers c where c.id = p_customer_id;
  if not found or private.has_billing_anywhere(v_c.organization_id, 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.require_billing_me(v_c.organization_id);
  perform private.enforce_write_limit('billing_config');
  if coalesce(p_archived, true) and exists (select 1 from public.season_contracts s
                                            where s.customer_id = v_c.id and s.status in ('draft', 'active')) then
    raise exception 'this customer has a contract: end or cancel it first' using errcode = 'invalid_parameter_value',
      detail = 'has_contract';
  end if;
  begin
    update public.customers c set archived_at = case when coalesce(p_archived, true) then coalesce(c.archived_at, now()) end
    where c.id = v_c.id and (c.archived_at is null) = coalesce(p_archived, true);
  exception when unique_violation then
    raise exception 'an active customer already has that name' using errcode = 'invalid_parameter_value',
      detail = 'duplicate_name';
  end;
end;
$$;

-- Create (p_rate_card_id null) or edit a rate card (billing admin at the location). Every argument is the whole new
-- value. A prime window needs its days, start, end (24:00 allowed, after the start) and hourly price together. A card
-- applies to bookings priced from then on (a customer attached, a move). At most 500 per location.
create function public.save_rate_card(
  p_location_id uuid, p_name text, p_hourly_cents bigint, p_space_id uuid default null, p_booking_kind text default null,
  p_flat_cents bigint default 0, p_prime_days smallint[] default null, p_prime_start time default null,
  p_prime_end time default null, p_prime_hourly_cents bigint default null, p_active_from date default null,
  p_active_to date default null, p_rate_card_id uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_r public.rate_cards%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if p_rate_card_id is not null then
    select * into v_r from public.rate_cards r where r.id = p_rate_card_id;
    if not found or v_r.location_id is distinct from p_location_id then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.require_billing(v_l.organization_id, v_l.id, 'admin');
  perform private.require_billing_me(v_l.organization_id);
  perform private.enforce_write_limit('billing_config');
  if p_name is null or char_length(btrim(p_name)) not between 1 and 200 or not private.no_card_number(p_name) then
    raise exception 'a rate card needs a name of 1 to 200 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_hourly_cents is null or p_hourly_cents not between 0 and 10000000
     or coalesce(p_flat_cents, 0) not between 0 and 10000000
     or (p_prime_hourly_cents is not null and p_prime_hourly_cents not between 0 and 10000000) then
    raise exception 'a price is $0.00 to $100,000.00' using errcode = 'invalid_parameter_value';
  end if;
  if p_space_id is not null and not exists (select 1 from public.spaces s where s.id = p_space_id
                                            and s.organization_id = v_l.organization_id and s.location_id = v_l.id
                                            and s.archived_at is null) then
    raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
  end if;
  if p_booking_kind is not null and not (p_booking_kind = any (private.booking_kinds())) then
    raise exception 'unknown booking kind' using errcode = 'invalid_parameter_value';
  end if;
  if not ((p_prime_days is null) = (p_prime_start is null) and (p_prime_start is null) = (p_prime_end is null)
          and (p_prime_end is null) = (p_prime_hourly_cents is null)) then
    raise exception 'prime time needs its days, start, end and hourly price' using errcode = 'invalid_parameter_value';
  end if;
  if p_prime_days is not null and (not private.valid_days_of_week(p_prime_days) or p_prime_end <= p_prime_start) then
    raise exception 'prime time needs 1 to 7 days and an end after its start (the same day)' using errcode = 'invalid_parameter_value';
  end if;
  if (p_active_from is not null and not isfinite(p_active_from)) or (p_active_to is not null and not isfinite(p_active_to))
     or p_active_to < p_active_from then
    raise exception 'the last day comes on or after the first' using errcode = 'invalid_parameter_value';
  end if;
  begin
    if p_rate_card_id is not null then
      select * into v_r from public.rate_cards r where r.id = p_rate_card_id for update;
      if v_r.archived_at is not null then
        raise exception 'this rate card is archived' using errcode = 'invalid_parameter_value';
      end if;
      update public.rate_cards r
      set name = btrim(p_name), space_id = p_space_id, booking_kind = p_booking_kind, hourly_cents = p_hourly_cents,
          flat_cents = coalesce(p_flat_cents, 0), prime_days = p_prime_days, prime_start = p_prime_start,
          prime_end = p_prime_end, prime_hourly_cents = p_prime_hourly_cents, active_from = p_active_from,
          active_to = p_active_to
      where r.id = v_r.id
        and (r.name, r.space_id, r.booking_kind, r.hourly_cents, r.flat_cents, r.prime_days, r.prime_start, r.prime_end,
             r.prime_hourly_cents, r.active_from, r.active_to)
            is distinct from (btrim(p_name), p_space_id, p_booking_kind, p_hourly_cents, coalesce(p_flat_cents, 0),
                              p_prime_days, p_prime_start, p_prime_end, p_prime_hourly_cents, p_active_from, p_active_to);
      return v_r.id;
    end if;
    perform pg_advisory_xact_lock(hashtextextended('billing:rate_cards:' || v_l.id::text, 0));
    if (select count(*) from public.rate_cards r where r.location_id = v_l.id) >= private.max_rate_cards_per_location() then
      raise exception 'at most 500 rate cards per location' using errcode = 'check_violation', detail = 'too_many_rate_cards';
    end if;
    insert into public.rate_cards (organization_id, location_id, name, space_id, booking_kind, hourly_cents, flat_cents,
                                   prime_days, prime_start, prime_end, prime_hourly_cents, active_from, active_to,
                                   created_by_person_id)
    values (v_l.organization_id, v_l.id, btrim(p_name), p_space_id, p_booking_kind, p_hourly_cents, coalesce(p_flat_cents, 0),
            p_prime_days, p_prime_start, p_prime_end, p_prime_hourly_cents, p_active_from, p_active_to,
            private.billing_me(v_l.organization_id))
    returning * into v_r;
  exception when exclusion_violation then
    raise exception 'another active rate card already covers that space and kind on those dates'
      using errcode = 'invalid_parameter_value', detail = 'rate_card_tie';
  end;
  return v_r.id;
end;
$$;

-- Archive (or restore) a rate card (billing admin at its location). Prices already worked out stay.
create function public.archive_rate_card(p_rate_card_id uuid, p_archived boolean default true)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_r public.rate_cards%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_r from public.rate_cards r where r.id = p_rate_card_id;
  if not found then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.require_billing(v_r.organization_id, v_r.location_id, 'admin');
  perform private.require_billing_me(v_r.organization_id);
  perform private.enforce_write_limit('billing_config');
  begin
    update public.rate_cards r set archived_at = case when coalesce(p_archived, true) then coalesce(r.archived_at, now()) end
    where r.id = v_r.id and (r.archived_at is null) = coalesce(p_archived, true);
  exception when exclusion_violation then
    raise exception 'another active rate card already covers that space and kind on those dates'
      using errcode = 'invalid_parameter_value', detail = 'rate_card_tie';
  end;
end;
$$;

-- What a booking would cost now (billing >= view at its location; read only): its contract's rate when it is on a
-- contract, otherwise the rate cards. amount_cents null and a reason when nothing prices it.
create function public.quote_booking(p_booking_id uuid)
returns table (amount_cents bigint, rate_card_id uuid, rate_card_name text, price_source text, minutes integer,
               prime_minutes integer, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_b record;
  v_q record;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_b from private.billing_booking(p_booking_id);
  if v_b.id is null then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.require_billing(v_b.organization_id, v_b.location_id, 'view');
  select * into v_q from private.price_booking(p_booking_id,
    (select c.contract_id from public.booking_charges c where c.booking_id = p_booking_id));
  return query select v_q.amount_cents, v_q.rate_card_id, (select r.name from public.rate_cards r where r.id = v_q.rate_card_id),
                      v_q.price_source, v_q.minutes, v_q.prime_minutes, v_q.reason;
end;
$$;

-- ===========================================================================
-- Bookings and series
-- ===========================================================================

-- Attach a customer to a confirmed booking (or, with p_customer_id null, take it off) and price it (billing >= edit
-- at the booking's location). Keeps the contract when the customer stays the same. A booking on a live invoice keeps
-- its customer. Returns the charge (no row when taken off).
create function public.set_booking_customer(p_booking_id uuid, p_customer_id uuid)
returns table (charge_id uuid, amount_cents bigint, price_source text, rate_card_id uuid, contract_id uuid)
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_b record;
  v_ch public.booking_charges%rowtype;
  v_me uuid;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_b from private.billing_booking(p_booking_id);
  if v_b.id is null then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.require_billing(v_b.organization_id, v_b.location_id, 'edit');
  v_me := private.require_billing_me(v_b.organization_id);
  perform private.enforce_write_limit('billing_config');
  -- booking, then invoice, then charge (M1)
  perform 1 from public.bookings b where b.id = p_booking_id for update;
  perform private.lock_booking_billing(array[p_booking_id]);
  select * into v_ch from public.booking_charges c where c.booking_id = p_booking_id;
  if p_customer_id is null then
    if v_ch.id is not null then
      perform private.require_not_invoiced(p_booking_id);
      delete from public.booking_charges c where c.id = v_ch.id;
    end if;
    return;
  end if;
  perform private.require_active_customer(v_b.organization_id, p_customer_id);
  if v_b.status <> 'confirmed' then
    raise exception 'this booking is cancelled' using errcode = 'invalid_parameter_value', detail = 'cancelled';
  end if;
  if v_ch.id is not null and v_ch.customer_id <> p_customer_id then
    perform private.require_not_invoiced(p_booking_id);
  end if;
  v_ch := private.write_charge(p_booking_id, p_customer_id,
                               case when v_ch.customer_id = p_customer_id then v_ch.contract_id end, v_me);
  return query select v_ch.id, v_ch.amount_cents, v_ch.price_source, v_ch.rate_card_id, v_ch.contract_id;
end;
$$;

-- Attach a customer to a booking series (or, with null, take it off) (billing >= edit at its location): each of its
-- confirmed bookings that is not on a live invoice gets the customer and a price (bookings already on an invoice keep
-- theirs). Taking it off removes the charges of the series' bookings that are not on a live invoice. The series, then
-- the invoices and the charges of its bookings (sorted, M1 and L2) are locked before anything is checked, so a line
-- added meanwhile cannot slip past the "no live line" test. Returns how many bookings changed.
create function public.set_series_customer(p_series_id uuid, p_customer_id uuid)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_s record;
  v_sc public.booking_series_customers%rowtype;
  v_bk record;
  v_me uuid;
  v_ids uuid[];
  v_n integer := 0;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select s.id, s.organization_id, s.location_id into v_s from public.booking_series s where s.id = p_series_id;
  if v_s.id is null then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.require_billing(v_s.organization_id, v_s.location_id, 'edit');
  v_me := private.require_billing_me(v_s.organization_id);
  perform private.enforce_write_limit('billing_config');
  perform 1 from public.booking_series s where s.id = p_series_id for update;
  select * into v_sc from public.booking_series_customers x where x.series_id = p_series_id for update;
  -- The series' bookings (a series holds at most private.max_bookings_per_series()).
  select coalesce(array_agg(b.id order by b.id), '{}') into v_ids
  from (select b.id from public.bookings b
        where b.series_id = p_series_id and b.organization_id = v_s.organization_id and b.location_id = v_s.location_id
        order by b.id limit 5000) b;
  perform private.lock_booking_billing(v_ids);
  if p_customer_id is null then
    delete from public.booking_series_customers x where x.series_id = p_series_id;
    for v_bk in
      select c.id, c.booking_id from public.booking_charges c
      where c.booking_id = any (v_ids)
        and not exists (select 1 from public.invoice_lines l where l.booking_id = c.booking_id and l.live)
      order by c.booking_id
      limit 5000
    loop
      delete from public.booking_charges c where c.id = v_bk.id;
      v_n := v_n + 1;
    end loop;
    return v_n;
  end if;
  perform private.require_active_customer(v_s.organization_id, p_customer_id);
  insert into public.booking_series_customers as x (organization_id, location_id, series_id, customer_id, contract_id,
                                                    created_by_person_id)
  values (v_s.organization_id, v_s.location_id, p_series_id, p_customer_id, null, v_me)
  on conflict (series_id) do update set customer_id = excluded.customer_id,
    contract_id = case when x.customer_id = excluded.customer_id then x.contract_id end
    where x.customer_id is distinct from excluded.customer_id
  returning * into v_sc;
  if v_sc.id is null then
    select * into v_sc from public.booking_series_customers x where x.series_id = p_series_id;
  end if;
  for v_bk in
    select b.id from public.bookings b
    where b.id = any (v_ids) and b.status = 'confirmed'
      and not exists (select 1 from public.invoice_lines l where l.booking_id = b.id and l.live)
      and not exists (select 1 from public.booking_charges c where c.booking_id = b.id and c.customer_id = p_customer_id
                        and c.contract_id is not distinct from v_sc.contract_id)
    order by b.id
    limit 5000
  loop
    perform private.write_charge(v_bk.id, p_customer_id, v_sc.contract_id, v_me);
    v_n := v_n + 1;
  end loop;
  return v_n;
end;
$$;

-- Set a booking's price by hand (billing >= edit at its location), or with p_amount_cents null go back to the
-- automatic price (contract or rate cards). The booking needs a customer first. Its draft line follows; an issued
-- invoice is marked out_of_sync. Returns the charge.
create function public.set_booking_price(p_booking_id uuid, p_amount_cents bigint)
returns table (charge_id uuid, amount_cents bigint, price_source text, rate_card_id uuid, contract_id uuid)
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_b record;
  v_ch public.booking_charges%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_b from private.billing_booking(p_booking_id);
  if v_b.id is null then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.require_billing(v_b.organization_id, v_b.location_id, 'edit');
  perform private.require_billing_me(v_b.organization_id);
  perform private.enforce_write_limit('billing_config');
  -- invoice, then charge (M1)
  perform private.lock_booking_billing(array[p_booking_id]);
  select * into v_ch from public.booking_charges c where c.booking_id = p_booking_id for update;
  if not found then
    raise exception 'attach a customer to this booking first' using errcode = 'invalid_parameter_value',
      detail = 'no_customer';
  end if;
  if p_amount_cents is not null and p_amount_cents not between 0 and 1000000000 then
    raise exception 'a price is $0.00 to $10,000,000.00' using errcode = 'invalid_parameter_value';
  end if;
  if p_amount_cents is null then
    update public.booking_charges c set amount_cents = null, price_source = null, rate_card_id = null, priced_at = null
    where c.id = v_ch.id and c.price_source = 'manual';
  else
    update public.booking_charges c set amount_cents = p_amount_cents, price_source = 'manual', rate_card_id = null,
                                        priced_at = now()
    where c.id = v_ch.id and (c.amount_cents, c.price_source) is distinct from (p_amount_cents, 'manual');
  end if;
  v_ch := private.reprice_charge(p_booking_id);
  return query select v_ch.id, v_ch.amount_cents, v_ch.price_source, v_ch.rate_card_id, v_ch.contract_id;
end;
$$;

-- ===========================================================================
-- Invoices
-- ===========================================================================

-- A draft invoice for a customer's bookings at a location (billing >= edit there): every booking must be the
-- customer's, at the location, confirmed, priced and not on a live invoice, or nothing is written and the refusal
-- names the booking. 1 to 400 distinct bookings. The same person sending the same p_client_submission_id again for
-- the same location and customer gets the first invoice back and nothing is written.
create function public.create_invoice_from_bookings(
  p_location_id uuid, p_customer_id uuid, p_booking_ids uuid[], p_client_submission_id uuid)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_me uuid;
  v_prev uuid;
  v_i public.invoices%rowtype;
  v_bk record;
  v_n integer := 0;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.require_billing(v_l.organization_id, v_l.id, 'edit');
  if p_client_submission_id is null then
    raise exception 'an invoice needs a submission id' using errcode = 'invalid_parameter_value';
  end if;
  v_me := private.require_billing_me(v_l.organization_id);
  v_prev := private.invoice_submission_replay(v_me, p_client_submission_id, v_l.id, p_customer_id);
  if v_prev is not null then
    return v_prev;
  end if;
  perform private.enforce_write_limit('invoice_edit');
  if p_booking_ids is null or cardinality(p_booking_ids) not between 1 and private.max_bookings_per_call()
     or array_position(p_booking_ids, null) is not null
     or cardinality(p_booking_ids) <> (select count(distinct x) from unnest(p_booking_ids) x) then
    raise exception 'choose 1 to 400 different bookings' using errcode = 'invalid_parameter_value';
  end if;
  perform private.require_active_customer(v_l.organization_id, p_customer_id);
  v_i := private.write_invoice(v_l.organization_id, v_l.id, p_customer_id, null, null, null, v_me, p_client_submission_id);
  -- The new invoice is this transaction's own; lock the charges in one order (booking id), only this location's
  -- (L3), then add lines by start time.
  perform 1 from public.booking_charges c
  where c.booking_id = any (p_booking_ids) and c.organization_id = v_l.organization_id and c.location_id = v_l.id
  order by c.booking_id for update;
  for v_bk in
    select x.id from unnest(p_booking_ids) x (id)
    left join public.bookings b on b.id = x.id
    order by b.start_at nulls last, x.id
  loop
    v_n := v_n + 1;
    perform private.add_booking_line(v_i, v_bk.id, v_n * 10);
  end loop;
  perform private.refresh_invoice_totals(v_i.id);
  return v_i.id;
end;
$$;

-- An empty draft invoice for a customer at a location (billing >= edit there), for manual lines. Replay as above.
create function public.create_manual_invoice(
  p_location_id uuid, p_customer_id uuid, p_client_submission_id uuid, p_notes text default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_me uuid;
  v_prev uuid;
  v_i public.invoices%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.require_billing(v_l.organization_id, v_l.id, 'edit');
  if p_client_submission_id is null then
    raise exception 'an invoice needs a submission id' using errcode = 'invalid_parameter_value';
  end if;
  v_me := private.require_billing_me(v_l.organization_id);
  v_prev := private.invoice_submission_replay(v_me, p_client_submission_id, v_l.id, p_customer_id);
  if v_prev is not null then
    return v_prev;
  end if;
  perform private.enforce_write_limit('invoice_edit');
  if char_length(btrim(p_notes)) > 1000 or not private.no_card_number(p_notes) then
    raise exception 'notes have at most 1000 characters and no card numbers' using errcode = 'invalid_parameter_value';
  end if;
  perform private.require_active_customer(v_l.organization_id, p_customer_id);
  v_i := private.write_invoice(v_l.organization_id, v_l.id, p_customer_id, null, null, p_notes, v_me, p_client_submission_id);
  return v_i.id;
end;
$$;

-- Add a line to a draft invoice (billing >= edit at its location): a manual line (description, quantity in
-- thousandths, unit price in cents; the database works out the amount), or, with p_booking_id, the booking's line
-- (the other arguments are ignored; the same rules as create_invoice_from_bookings). At most 500 lines.
create function public.add_invoice_line(
  p_invoice_id uuid, p_description text, p_quantity_milli integer, p_unit_cents bigint, p_booking_id uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_i public.invoices%rowtype;
  v_sort integer;
  v_id uuid;
begin
  v_i := private.lock_invoice(p_invoice_id, 'edit');
  perform private.require_billing_me(v_i.organization_id);
  perform private.enforce_write_limit('invoice_edit');
  perform private.require_draft(v_i);
  if (select count(*) from public.invoice_lines l where l.invoice_id = v_i.id) >= private.max_invoice_lines() then
    raise exception 'at most 500 lines on an invoice' using errcode = 'check_violation', detail = 'too_many_lines';
  end if;
  select coalesce(max(l.sort_order), 0) + 10 into v_sort from public.invoice_lines l where l.invoice_id = v_i.id;
  if p_booking_id is not null then
    perform 1 from public.booking_charges c where c.booking_id = p_booking_id for update;
    v_id := private.add_booking_line(v_i, p_booking_id, v_sort);
  else
    perform private.check_line_fields(p_description, p_quantity_milli, p_unit_cents);
    insert into public.invoice_lines (organization_id, location_id, invoice_id, line_type, description, quantity_milli,
                                      unit_cents, amount_cents, sort_order)
    values (v_i.organization_id, v_i.location_id, v_i.id, 'manual', btrim(p_description), p_quantity_milli, p_unit_cents,
            private.line_amount_cents(p_quantity_milli, p_unit_cents), least(v_sort, 100000))
    returning id into v_id;
  end if;
  perform private.refresh_invoice_totals(v_i.id);
  return v_id;
end;
$$;

-- Change a manual line of a draft invoice (billing >= edit). A booking line follows its booking's price instead.
create function public.update_invoice_line(
  p_line_id uuid, p_description text, p_quantity_milli integer, p_unit_cents bigint)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_line public.invoice_lines%rowtype;
  v_i public.invoices%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_line from public.invoice_lines l where l.id = p_line_id;
  if not found then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_i := private.lock_invoice(v_line.invoice_id, 'edit');
  perform private.require_billing_me(v_i.organization_id);
  perform private.enforce_write_limit('invoice_edit');
  perform private.require_draft(v_i);
  if v_line.line_type = 'booking' then
    raise exception 'a booking line follows the booking''s price: change the price of the booking instead'
      using errcode = 'invalid_parameter_value', detail = 'booking_line';
  end if;
  perform private.check_line_fields(p_description, p_quantity_milli, p_unit_cents);
  update public.invoice_lines l
  set description = btrim(p_description), quantity_milli = p_quantity_milli, unit_cents = p_unit_cents,
      amount_cents = private.line_amount_cents(p_quantity_milli, p_unit_cents)
  where l.id = v_line.id
    and (l.description, l.quantity_milli, l.unit_cents) is distinct from (btrim(p_description), p_quantity_milli, p_unit_cents);
  perform private.refresh_invoice_totals(v_i.id);
end;
$$;

-- Remove a line (manual or booking) from a draft invoice (billing >= edit). A booking line frees its booking.
create function public.remove_invoice_line(p_line_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_line public.invoice_lines%rowtype;
  v_i public.invoices%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_line from public.invoice_lines l where l.id = p_line_id;
  if not found then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_i := private.lock_invoice(v_line.invoice_id, 'edit');
  perform private.require_billing_me(v_i.organization_id);
  perform private.enforce_write_limit('invoice_edit');
  perform private.require_draft(v_i);
  delete from public.invoice_lines l where l.id = v_line.id;
  perform private.refresh_invoice_totals(v_i.id);
end;
$$;

-- Replace a draft invoice's notes (billing >= edit; null clears them). Notes print on the invoice and freeze at issue.
create function public.update_invoice_notes(p_invoice_id uuid, p_notes text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_i public.invoices%rowtype;
begin
  v_i := private.lock_invoice(p_invoice_id, 'edit');
  perform private.require_billing_me(v_i.organization_id);
  perform private.enforce_write_limit('invoice_edit');
  perform private.require_draft(v_i);
  if char_length(btrim(p_notes)) > 1000 or not private.no_card_number(p_notes) then
    raise exception 'notes have at most 1000 characters and no card numbers' using errcode = 'invalid_parameter_value';
  end if;
  update public.invoices i set notes = nullif(btrim(p_notes), '')
  where i.id = v_i.id and i.notes is distinct from nullif(btrim(p_notes), '');
end;
$$;

-- Issue a draft invoice (billing >= edit at its location): it needs at least one line; its number is the next of the
-- organization's local year at its location ({prefix}-{YYYY}-{NNNN}, gap-free: a locked counter row); the issue date
-- is the location's date today and the due date that plus the payment terms; tax is worked out at the organization's
-- rate now and frozen with the lines. Emits invoice.issued. Returns the number.
create function public.issue_invoice(p_invoice_id uuid)
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_i public.invoices%rowtype;
  v_s public.billing_settings%rowtype;
  v_today date;
  v_year integer;
  v_next integer;
  v_number text;
begin
  v_i := private.lock_invoice(p_invoice_id, 'edit');
  perform private.require_billing_me(v_i.organization_id);
  perform private.enforce_write_limit('invoice_issue');
  perform private.require_draft(v_i);
  if not exists (select 1 from public.invoice_lines l where l.invoice_id = v_i.id) then
    raise exception 'an invoice needs at least one line' using errcode = 'invalid_parameter_value', detail = 'no_lines';
  end if;
  v_i := private.refresh_invoice_totals(v_i.id);
  v_s := private.billing_settings_for(v_i.organization_id);
  select (now() at time zone l.timezone)::date into v_today from public.locations l where l.id = v_i.location_id;
  v_year := extract(year from v_today)::integer;
  insert into private.invoice_number_counters as n (organization_id, year, last_number)
  values (v_i.organization_id, v_year, 1)
  on conflict (organization_id, year) do update set last_number = n.last_number + 1
  returning n.last_number into v_next;
  v_number := v_s.invoice_prefix || '-' || v_year::text || '-' || lpad(v_next::text, 4, '0');
  begin
    update public.invoices i
    set number = v_number, issued_on = v_today, due_on = v_today + v_s.payment_terms_days,
        status = private.invoice_payment_status(i.total_cents, i.amount_paid_cents),
        issued_by_person_id = private.billing_me(i.organization_id)
    where i.id = v_i.id
    returning * into v_i;
  exception when unique_violation then
    raise exception 'that invoice number is already used: change the invoice prefix' using errcode = 'invalid_parameter_value',
      detail = 'number_taken';
  end;
  perform private.emit_event(
    v_i.organization_id, v_i.location_id, 'invoice.issued', 'invoices', v_i.id,
    jsonb_build_object('invoice_id', v_i.id, 'location_id', v_i.location_id, 'customer_id', v_i.customer_id,
                       'contract_id', v_i.contract_id, 'number', v_i.number, 'issued_on', to_char(v_i.issued_on, 'YYYY-MM-DD'),
                       'due_on', to_char(v_i.due_on, 'YYYY-MM-DD'), 'total_cents', v_i.total_cents, 'anchor_at', now()));
  return v_i.number;
end;
$$;

-- Void an issued invoice (billing admin at its location) with a reason (1 to 500 characters). Its payments must be
-- reversed first. Its lines stop being live, so its bookings can go on a new invoice; it keeps its number. Emits
-- invoice.voided.
create function public.void_invoice(p_invoice_id uuid, p_reason text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_i public.invoices%rowtype;
begin
  v_i := private.lock_invoice(p_invoice_id, 'admin');
  perform private.require_billing_me(v_i.organization_id);
  perform private.enforce_write_limit('invoice_issue');
  if v_i.status = 'void' then
    raise exception 'this invoice is already void' using errcode = 'invalid_parameter_value', detail = 'void';
  end if;
  if v_i.status = 'draft' then
    raise exception 'a draft is deleted, not voided' using errcode = 'invalid_parameter_value', detail = 'draft';
  end if;
  if p_reason is null or char_length(btrim(p_reason)) not between 1 and 500 or not private.no_card_number(p_reason) then
    raise exception 'voiding needs a reason of 1 to 500 characters' using errcode = 'invalid_parameter_value';
  end if;
  if v_i.amount_paid_cents <> 0 then
    raise exception 'this invoice has payments of %: reverse them first', private.money_text(v_i.amount_paid_cents)
      using errcode = 'invalid_parameter_value', detail = 'has_payments';
  end if;
  update public.invoices i
  set status = 'void', voided_at = now(), void_reason = btrim(p_reason), voided_by_person_id = private.billing_me(i.organization_id),
      out_of_sync = false
  where i.id = v_i.id
  returning * into v_i;
  update public.invoice_lines l set live = false where l.invoice_id = v_i.id and l.live;
  perform private.emit_event(
    v_i.organization_id, v_i.location_id, 'invoice.voided', 'invoices', v_i.id,
    jsonb_build_object('invoice_id', v_i.id, 'location_id', v_i.location_id, 'customer_id', v_i.customer_id,
                       'number', v_i.number, 'total_cents', v_i.total_cents, 'anchor_at', now()));
end;
$$;

-- Delete a draft invoice and its lines (billing >= edit). Its bookings are free again. A deleted contract draft is
-- not made again by the job (its month is behind the cursor).
create function public.delete_draft_invoice(p_invoice_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_i public.invoices%rowtype;
begin
  v_i := private.lock_invoice(p_invoice_id, 'edit');
  perform private.require_billing_me(v_i.organization_id);
  perform private.enforce_write_limit('invoice_edit');
  perform private.require_draft(v_i);
  delete from public.invoice_lines l where l.invoice_id = v_i.id;
  delete from public.invoices i where i.id = v_i.id;
end;
$$;

-- ===========================================================================
-- Payments
-- ===========================================================================

-- Record a payment on an issued (or partly paid) invoice (billing >= edit at its location): more than $0.00 and at
-- most the balance (overpayment is refused), paid on a date that is not in the future (the location's date). The
-- client_payment_key makes a retry safe: the same key with the same invoice, amount, date, method and reference
-- returns the first payment and writes nothing; the same key with anything else is refused. Emits payment.recorded.
create function public.record_payment(
  p_invoice_id uuid, p_amount_cents bigint, p_paid_on date, p_method text, p_reference text,
  p_client_payment_key uuid)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_i public.invoices%rowtype;
  v_prev public.payments%rowtype;
  v_today date;
  v_p public.payments%rowtype;
begin
  v_i := private.lock_invoice(p_invoice_id, 'edit');
  perform private.require_billing_me(v_i.organization_id);
  if p_client_payment_key is null then
    raise exception 'a payment needs a payment key' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_prev from public.payments p
  where p.organization_id = v_i.organization_id and p.client_payment_key = p_client_payment_key;
  if found then
    if (v_prev.invoice_id, v_prev.amount_cents, v_prev.paid_on, v_prev.method, v_prev.reference)
       is not distinct from (p_invoice_id, p_amount_cents, p_paid_on, p_method, nullif(btrim(p_reference), '')) then
      return v_prev.id;
    end if;
    raise exception 'that payment key was already used for a different payment' using errcode = 'invalid_parameter_value',
      detail = 'key_reused';
  end if;
  perform private.enforce_write_limit('payment_record');
  if v_i.status = 'draft' then
    raise exception 'issue the invoice before recording a payment' using errcode = 'invalid_parameter_value', detail = 'draft';
  end if;
  if v_i.status = 'void' then
    raise exception 'this invoice is void' using errcode = 'invalid_parameter_value', detail = 'void';
  end if;
  if p_amount_cents is null or p_amount_cents <= 0 then
    raise exception 'a payment is more than $0.00' using errcode = 'invalid_parameter_value';
  end if;
  if p_amount_cents > v_i.balance_cents then
    raise exception 'that is more than the balance of %', private.money_text(v_i.balance_cents)
      using errcode = 'invalid_parameter_value', detail = 'overpayment';
  end if;
  if p_method is null or not (p_method = any (private.payment_methods())) then
    raise exception 'choose check, cash, bank transfer, card (outside) or other' using errcode = 'invalid_parameter_value';
  end if;
  select (now() at time zone l.timezone)::date into v_today from public.locations l where l.id = v_i.location_id;
  if p_paid_on is null or not isfinite(p_paid_on) or p_paid_on > v_today or p_paid_on < v_today - 3660 then
    raise exception 'a payment date is today or earlier' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(btrim(p_reference)) > 100 then
    raise exception 'a reference has at most 100 characters' using errcode = 'invalid_parameter_value';
  end if;
  if not private.no_card_number(p_reference) then
    raise exception 'a card or account number cannot be stored here' using errcode = 'invalid_parameter_value';
  end if;
  if (select count(*) from public.payments p where p.invoice_id = v_i.id) >= private.max_payments_per_invoice() then
    raise exception 'at most 200 payments on an invoice' using errcode = 'check_violation', detail = 'too_many_payments';
  end if;
  begin
    insert into public.payments (organization_id, location_id, invoice_id, amount_cents, paid_on, method, reference,
                                 client_payment_key, recorded_by_person_id)
    values (v_i.organization_id, v_i.location_id, v_i.id, p_amount_cents, p_paid_on, p_method, nullif(btrim(p_reference), ''),
            p_client_payment_key, private.billing_me(v_i.organization_id))
    returning * into v_p;
  exception when unique_violation then
    raise exception 'that payment key was already used for a different payment' using errcode = 'invalid_parameter_value',
      detail = 'key_reused';
  end;
  v_i := private.refresh_invoice_totals(v_i.id);
  perform private.emit_event(
    v_i.organization_id, v_i.location_id, 'payment.recorded', 'payments', v_p.id,
    jsonb_build_object('payment_id', v_p.id, 'invoice_id', v_i.id, 'location_id', v_i.location_id,
                       'amount_cents', v_p.amount_cents, 'method', v_p.method, 'reverses_payment_id', null,
                       'balance_cents', v_i.balance_cents, 'anchor_at', now()));
  return v_p.id;
end;
$$;

-- Reverse a payment (billing >= edit at its location) with a reason (1 to 500 characters): a new payment row, the
-- exact negative of the first, paid on the location's date today, same method. A payment is reversed once: asking
-- again returns the reversal. A reversal is never reversed. Emits payment.recorded (negative amount).
create function public.reverse_payment(p_payment_id uuid, p_reason text)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_p public.payments%rowtype;
  v_i public.invoices%rowtype;
  v_r public.payments%rowtype;
  v_today date;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_p from public.payments p where p.id = p_payment_id;
  if not found then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_i := private.lock_invoice(v_p.invoice_id, 'edit');
  perform private.require_billing_me(v_i.organization_id);
  select * into v_r from public.payments p where p.reverses_payment_id = v_p.id;
  if found then
    return v_r.id;
  end if;
  perform private.enforce_write_limit('payment_record');
  if v_p.reverses_payment_id is not null then
    raise exception 'a reversal cannot be reversed' using errcode = 'invalid_parameter_value', detail = 'reversal';
  end if;
  if p_reason is null or char_length(btrim(p_reason)) not between 1 and 500 or not private.no_card_number(p_reason) then
    raise exception 'a reversal needs a reason of 1 to 500 characters' using errcode = 'invalid_parameter_value';
  end if;
  if v_i.status = 'void' then
    raise exception 'this invoice is void' using errcode = 'invalid_parameter_value', detail = 'void';
  end if;
  if (select count(*) from public.payments p where p.invoice_id = v_i.id) >= private.max_payments_per_invoice() then
    raise exception 'at most 200 payments on an invoice' using errcode = 'check_violation', detail = 'too_many_payments';
  end if;
  select (now() at time zone l.timezone)::date into v_today from public.locations l where l.id = v_i.location_id;
  insert into public.payments (organization_id, location_id, invoice_id, amount_cents, paid_on, method, reverses_payment_id,
                               reversal_reason, recorded_by_person_id)
  values (v_i.organization_id, v_i.location_id, v_i.id, -v_p.amount_cents, v_today, v_p.method, v_p.id, btrim(p_reason),
          private.billing_me(v_i.organization_id))
  returning * into v_r;
  v_i := private.refresh_invoice_totals(v_i.id);
  perform private.emit_event(
    v_i.organization_id, v_i.location_id, 'payment.recorded', 'payments', v_r.id,
    jsonb_build_object('payment_id', v_r.id, 'invoice_id', v_i.id, 'location_id', v_i.location_id,
                       'amount_cents', v_r.amount_cents, 'method', v_r.method, 'reverses_payment_id', v_p.id,
                       'balance_cents', v_i.balance_cents, 'anchor_at', now()));
  return v_r.id;
end;
$$;

-- ===========================================================================
-- Season contracts
-- ===========================================================================

-- Create (p_contract_id null) or edit a season contract (billing >= edit at the location). A draft changes freely
-- (its customer only while no booking, series or invoice names it: the foreign keys refuse it otherwise); an active
-- contract keeps its customer, start and bill day, and its end cannot move before the last invoiced month; a
-- completed or cancelled one never changes. A new rate prices its bookings again (issued invoices keep theirs and are
-- marked out_of_sync). The season is at most 366 days. At most 2,000 per location.
create function public.save_season_contract(
  p_location_id uuid, p_customer_id uuid, p_name text, p_starts_on date, p_ends_on date, p_hourly_cents bigint,
  p_bill_day integer, p_contract_id uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_c public.season_contracts%rowtype;
  v_ids uuid[];
  v_id uuid;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if p_contract_id is not null then
    select * into v_c from public.season_contracts c where c.id = p_contract_id;
    if not found or v_c.location_id is distinct from p_location_id then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.require_billing(v_l.organization_id, v_l.id, 'edit');
  perform private.require_billing_me(v_l.organization_id);
  perform private.enforce_write_limit('billing_config');
  if p_name is null or char_length(btrim(p_name)) not between 1 and 200 or not private.no_card_number(p_name) then
    raise exception 'a contract needs a name of 1 to 200 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_starts_on is null or p_ends_on is null or not isfinite(p_starts_on) or not isfinite(p_ends_on)
     or p_ends_on < p_starts_on or p_ends_on > p_starts_on + 365 then
    raise exception 'a season ends on or after its start and lasts at most 366 days' using errcode = 'invalid_parameter_value';
  end if;
  if p_hourly_cents is null or p_hourly_cents not between 0 and 10000000 then
    raise exception 'a price is $0.00 to $100,000.00' using errcode = 'invalid_parameter_value';
  end if;
  if p_bill_day is null or p_bill_day not between 1 and 28 then
    raise exception 'a bill day is 1 to 28' using errcode = 'invalid_parameter_value';
  end if;
  if p_contract_id is null then
    perform private.require_active_customer(v_l.organization_id, p_customer_id);
    perform pg_advisory_xact_lock(hashtextextended('billing:contracts:' || v_l.id::text, 0));
    if (select count(*) from public.season_contracts c where c.location_id = v_l.id) >= private.max_contracts_per_location() then
      raise exception 'at most 2,000 contracts per location' using errcode = 'check_violation', detail = 'too_many_contracts';
    end if;
    insert into public.season_contracts (organization_id, location_id, customer_id, name, starts_on, ends_on, hourly_cents,
                                         bill_day, created_by_person_id)
    values (v_l.organization_id, v_l.id, p_customer_id, btrim(p_name), p_starts_on, p_ends_on, p_hourly_cents, p_bill_day,
            private.billing_me(v_l.organization_id))
    returning * into v_c;
    return v_c.id;
  end if;
  select * into v_c from public.season_contracts c where c.id = p_contract_id for update;
  if v_c.status in ('completed', 'cancelled') then
    raise exception 'this contract is %', v_c.status using errcode = 'invalid_parameter_value', detail = 'closed';
  end if;
  if v_c.status = 'active' then
    if (p_customer_id, p_starts_on, p_bill_day) is distinct from (v_c.customer_id, v_c.starts_on, v_c.bill_day) then
      raise exception 'an active contract keeps its customer, start and bill day' using errcode = 'invalid_parameter_value',
        detail = 'active';
    end if;
    if v_c.last_invoiced_month is not null and p_ends_on < v_c.last_invoiced_month then
      raise exception 'the season cannot end before a month that was already invoiced' using errcode = 'invalid_parameter_value';
    end if;
  elsif p_customer_id is distinct from v_c.customer_id then
    perform private.require_active_customer(v_l.organization_id, p_customer_id);
  end if;
  begin
    update public.season_contracts c
    set customer_id = p_customer_id, name = btrim(p_name), starts_on = p_starts_on, ends_on = p_ends_on,
        hourly_cents = p_hourly_cents, bill_day = p_bill_day
    where c.id = v_c.id
      and (c.customer_id, c.name, c.starts_on, c.ends_on, c.hourly_cents, c.bill_day)
          is distinct from (p_customer_id, btrim(p_name), p_starts_on, p_ends_on, p_hourly_cents, p_bill_day);
  exception when foreign_key_violation then
    raise exception 'bookings or invoices already name this contract''s customer' using errcode = 'invalid_parameter_value',
      detail = 'customer_in_use';
  end;
  if p_hourly_cents is distinct from v_c.hourly_cents then
    -- contract, then the invoices, then the charges (M1)
    select coalesce(array_agg(x.booking_id order by x.booking_id), '{}') into v_ids
    from (select c.booking_id from public.booking_charges c where c.contract_id = v_c.id
          order by c.booking_id limit 5000) x;
    perform private.lock_booking_billing(v_ids);
    foreach v_id in array v_ids loop
      perform private.reprice_charge(v_id);
    end loop;
  end if;
  return v_c.id;
end;
$$;

-- Activate a draft contract (billing >= edit at its location): the job starts drafting its monthly invoices.
create function public.activate_season_contract(p_contract_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_c public.season_contracts%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_c from public.season_contracts c where c.id = p_contract_id;
  if not found then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.require_billing(v_c.organization_id, v_c.location_id, 'edit');
  perform private.require_billing_me(v_c.organization_id);
  perform private.enforce_write_limit('billing_config');
  select * into v_c from public.season_contracts c where c.id = p_contract_id for update;
  if v_c.status = 'active' then
    return;
  end if;
  if v_c.status <> 'draft' then
    raise exception 'this contract is %', v_c.status using errcode = 'invalid_parameter_value', detail = 'closed';
  end if;
  update public.season_contracts c set status = 'active', activated_at = now() where c.id = v_c.id;
end;
$$;

-- Cancel a draft or active contract (billing admin at its location). No more invoices are drafted for it; invoices
-- already made stay, and its bookings keep their price.
create function public.cancel_season_contract(p_contract_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_c public.season_contracts%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_c from public.season_contracts c where c.id = p_contract_id;
  if not found then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.require_billing(v_c.organization_id, v_c.location_id, 'admin');
  perform private.require_billing_me(v_c.organization_id);
  perform private.enforce_write_limit('billing_config');
  select * into v_c from public.season_contracts c where c.id = p_contract_id for update;
  if v_c.status = 'cancelled' then
    return;
  end if;
  if v_c.status = 'completed' then
    raise exception 'this contract is completed' using errcode = 'invalid_parameter_value', detail = 'closed';
  end if;
  update public.season_contracts c set status = 'cancelled', cancelled_at = now() where c.id = v_c.id;
end;
$$;

-- Put bookings and series on a draft or active contract (billing >= edit at its location): each booking must already
-- be the contract's customer's, at its location, confirmed, start (local date) within the season and not be on a live
-- invoice; each series must have the contract's customer (its bookings in the season that are not on a live invoice
-- follow). They are priced at the contract's rate. Nothing is written when one is refused. At most 1,000 bookings
-- are priced again per call (review fix L4): the listed bookings first, then the series' bookings by start time;
-- calling again with the same series carries on. Returns how many bookings were put on the contract and how many of
-- the series' bookings are left for another call.
create function public.attach_contract_bookings(
  p_contract_id uuid, p_booking_ids uuid[] default '{}', p_series_ids uuid[] default '{}')
returns table (attached integer, remaining integer)
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_c public.season_contracts%rowtype;
  v_tz text;
  v_me uuid;
  v_b record;
  v_id uuid;
  v_explicit uuid[] := '{}';
  v_series uuid[] := '{}';
  v_all uuid[];
  v_room integer;
  v_n integer := 0;
  v_left integer := 0;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_c from public.season_contracts c where c.id = p_contract_id;
  if not found then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.require_billing(v_c.organization_id, v_c.location_id, 'edit');
  v_me := private.require_billing_me(v_c.organization_id);
  perform private.enforce_write_limit('billing_config');
  select * into v_c from public.season_contracts c where c.id = p_contract_id for update;
  if v_c.status not in ('draft', 'active') then
    raise exception 'this contract is %', v_c.status using errcode = 'invalid_parameter_value', detail = 'closed';
  end if;
  if coalesce(cardinality(p_booking_ids), 0) + coalesce(cardinality(p_series_ids), 0) not between 1 and private.max_bookings_per_call()
     or array_position(p_booking_ids, null) is not null or array_position(p_series_ids, null) is not null then
    raise exception 'choose 1 to 400 bookings or series' using errcode = 'invalid_parameter_value';
  end if;
  select l.timezone into v_tz from public.locations l where l.id = v_c.location_id;
  -- Check everything first.
  foreach v_id in array coalesce(p_series_ids, '{}'::uuid[]) loop
    if not exists (select 1 from public.booking_series_customers x
                   where x.series_id = v_id and x.location_id = v_c.location_id and x.customer_id = v_c.customer_id) then
      raise exception 'a series is not booked for this contract''s customer' using errcode = 'invalid_parameter_value',
        detail = 'not_customer';
    end if;
  end loop;
  foreach v_id in array coalesce(p_booking_ids, '{}'::uuid[]) loop
    select * into v_b from private.billing_booking(v_id);
    if v_b.id is null or v_b.location_id <> v_c.location_id then
      raise exception 'unknown booking at this location' using errcode = 'invalid_parameter_value';
    end if;
    if not exists (select 1 from public.booking_charges ch where ch.booking_id = v_id and ch.customer_id = v_c.customer_id) then
      raise exception '% is not booked for this contract''s customer', v_b.title using errcode = 'invalid_parameter_value',
        detail = 'not_customer';
    end if;
    if v_b.status <> 'confirmed' then
      raise exception '% is cancelled', v_b.title using errcode = 'invalid_parameter_value', detail = 'cancelled';
    end if;
    if (v_b.start_at at time zone v_b.timezone)::date not between v_c.starts_on and v_c.ends_on then
      raise exception '% is outside the season', v_b.title using errcode = 'invalid_parameter_value', detail = 'outside_season';
    end if;
    if exists (select 1 from public.booking_charges ch where ch.booking_id = v_id and ch.contract_id = v_c.id) then
      continue;
    end if;
    perform private.require_not_invoiced(v_id);
    if not (v_id = any (v_explicit)) then
      v_explicit := v_explicit || v_id;
    end if;
  end loop;
  -- The series' bookings to change, within the room left (at most 1,000 in all).
  v_room := greatest(private.max_attach_changes() - cardinality(v_explicit), 0);
  if coalesce(cardinality(p_series_ids), 0) > 0 then
    select coalesce(array_agg(x.id order by x.start_at, x.id), '{}') into v_series
    from (select b.id, b.start_at from public.bookings b
          join public.booking_charges ch on ch.booking_id = b.id and ch.customer_id = v_c.customer_id
          where b.series_id = any (p_series_ids) and b.organization_id = v_c.organization_id
            and b.location_id = v_c.location_id and b.status = 'confirmed'
            and (b.start_at at time zone v_tz)::date between v_c.starts_on and v_c.ends_on
            and ch.contract_id is distinct from v_c.id
            and not (b.id = any (v_explicit))
            and not exists (select 1 from public.invoice_lines l where l.booking_id = b.id and l.live)
          order by b.start_at, b.id
          limit v_room + 1) x;
    if cardinality(v_series) > v_room then
      v_series := v_series[1:v_room];
    end if;
  end if;
  -- Contract, then the invoices, then the charges (M1); then write.
  select coalesce(array_agg(x order by x), '{}') into v_all from unnest(v_explicit || v_series) x;
  perform private.lock_booking_billing(v_all);
  update public.booking_series_customers x set contract_id = v_c.id
  where x.series_id = any (coalesce(p_series_ids, '{}'::uuid[])) and x.contract_id is distinct from v_c.id;
  foreach v_id in array v_explicit || v_series loop
    perform private.write_charge(v_id, v_c.customer_id, v_c.id, v_me);
    v_n := v_n + 1;
  end loop;
  if coalesce(cardinality(p_series_ids), 0) > 0 then
    select count(*)::integer into v_left
    from public.bookings b
    join public.booking_charges ch on ch.booking_id = b.id and ch.customer_id = v_c.customer_id
    where b.series_id = any (p_series_ids) and b.organization_id = v_c.organization_id
      and b.location_id = v_c.location_id and b.status = 'confirmed'
      and (b.start_at at time zone v_tz)::date between v_c.starts_on and v_c.ends_on
      and ch.contract_id is distinct from v_c.id
      and not exists (select 1 from public.invoice_lines l where l.booking_id = b.id and l.live);
  end if;
  return query select v_n, v_left;
end;
$$;

-- Draft a contract's due monthly invoices now, the current month included even before its bill day (billing >= edit
-- at its location; the contract must be active), and a catch-up draft of bookings attached to months that already
-- have their invoice (private.draft_contract_invoices). The current month is not closed early: the job still drafts
-- bookings attached to it later. Returns the last invoice drafted, or the current month's live invoice; refuses when
-- there is nothing to bill. Emits contract.invoice_drafted per draft.
create function public.generate_contract_invoice_now(p_contract_id uuid)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_c public.season_contracts%rowtype;
  v_today date;
  v_r record;
  v_id uuid;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_c from public.season_contracts c where c.id = p_contract_id;
  if not found then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.require_billing(v_c.organization_id, v_c.location_id, 'edit');
  perform private.require_billing_me(v_c.organization_id);
  perform private.enforce_write_limit('invoice_edit');
  if v_c.status <> 'active' then
    raise exception 'activate the contract first' using errcode = 'invalid_parameter_value', detail = 'not_active';
  end if;
  select (now() at time zone l.timezone)::date into v_today from public.locations l where l.id = v_c.location_id;
  select * into v_r from private.draft_contract_invoices(v_c.id, v_today, true, 24);
  select x.id into v_id from public.invoices x
  where x.contract_id = v_c.id and x.period_month = date_trunc('month', v_today)::date and x.status <> 'void';
  v_id := coalesce(v_r.last_invoice_id, v_id);
  if v_id is null then
    raise exception 'there is nothing to bill on this contract yet' using errcode = 'invalid_parameter_value',
      detail = 'nothing_to_bill';
  end if;
  return v_id;
end;
$$;

-- ===========================================================================
-- Reads
-- ===========================================================================

-- One invoice for its page and its PDF (billing >= view at its location): the invoice, the customer, the location,
-- the organization's settings, its lines in order and its payments in order, as one JSON object.
create function public.invoice_detail(p_invoice_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_i public.invoices%rowtype;
  v_s public.billing_settings%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_i from public.invoices i where i.id = p_invoice_id;
  if not found or public.has_permission(v_i.organization_id, v_i.location_id, 'billing', 'view') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_s := private.billing_settings_for(v_i.organization_id);
  return jsonb_build_object(
    'invoice', jsonb_build_object(
      'id', v_i.id, 'organization_id', v_i.organization_id, 'location_id', v_i.location_id, 'customer_id', v_i.customer_id,
      'contract_id', v_i.contract_id, 'period_month', v_i.period_month, 'number', v_i.number, 'status', v_i.status,
      'issued_on', v_i.issued_on, 'due_on', v_i.due_on, 'tax_rate_bp', v_i.tax_rate_bp,
      'subtotal_cents', v_i.subtotal_cents, 'tax_cents', v_i.tax_cents, 'total_cents', v_i.total_cents,
      'amount_paid_cents', v_i.amount_paid_cents, 'balance_cents', v_i.balance_cents, 'out_of_sync', v_i.out_of_sync,
      'notes', v_i.notes, 'voided_at', v_i.voided_at, 'void_reason', v_i.void_reason, 'created_at', v_i.created_at),
    'customer', (select jsonb_build_object('id', c.id, 'name', c.name, 'contact_name', c.contact_name, 'email', c.email,
                                           'phone', c.phone, 'billing_address', c.billing_address,
                                           'archived', c.archived_at is not null)
                 from public.customers c where c.id = v_i.customer_id),
    'location', (select jsonb_build_object('id', l.id, 'name', l.name, 'timezone', l.timezone)
                 from public.locations l where l.id = v_i.location_id),
    'organization', (select jsonb_build_object('id', o.id, 'name', o.name) from public.organizations o
                     where o.id = v_i.organization_id),
    'settings', jsonb_build_object('invoice_prefix', v_s.invoice_prefix, 'payment_terms_days', v_s.payment_terms_days,
                                   'tax_rate_bp', v_s.tax_rate_bp, 'tax_label', v_s.tax_label, 'remit_to', v_s.remit_to,
                                   'footer_note', v_s.footer_note),
    'lines', coalesce((select jsonb_agg(jsonb_build_object(
                         'id', l.id, 'line_type', l.line_type, 'booking_id', l.booking_id, 'description', l.description,
                         'quantity_milli', l.quantity_milli, 'unit_cents', l.unit_cents, 'amount_cents', l.amount_cents,
                         'live', l.live, 'sort_order', l.sort_order) order by l.sort_order, l.created_at, l.id)
                       from public.invoice_lines l where l.invoice_id = v_i.id), '[]'::jsonb),
    'payments', coalesce((select jsonb_agg(jsonb_build_object(
                            'id', p.id, 'amount_cents', p.amount_cents, 'paid_on', p.paid_on, 'method', p.method,
                            'reference', p.reference, 'reverses_payment_id', p.reverses_payment_id,
                            'reversal_reason', p.reversal_reason, 'created_at', p.created_at)
                            order by p.created_at, p.id)
                          from public.payments p where p.invoice_id = v_i.id), '[]'::jsonb));
end;
$$;

-- Money owed per customer by how far past due (billing >= view): issued and partly paid invoices with a balance, at
-- one location (p_location_id) or, with null, at every location where the caller has billing view. Days past due are
-- counted from the due date to p_as_of (default: each location's date today): current (not yet past due), 1-30,
-- 31-60, 61-90, over 90.
create function public.billing_aging(p_location_id uuid default null, p_as_of date default null)
returns table (customer_id uuid, customer_name text, current_cents bigint, days_1_30_cents bigint, days_31_60_cents bigint,
               days_61_90_cents bigint, over_90_cents bigint, total_cents bigint, invoice_count integer)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_l public.locations%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if p_as_of is not null and not isfinite(p_as_of) then
    raise exception 'invalid date' using errcode = 'invalid_parameter_value';
  end if;
  if p_location_id is not null then
    select * into v_l from public.locations l where l.id = p_location_id;
    if not found then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
    perform private.require_billing(v_l.organization_id, v_l.id, 'view');
  end if;
  return query
  with open_invoices as (
    select i.customer_id, i.balance_cents,
           coalesce(p_as_of, (now() at time zone l.timezone)::date) - i.due_on as days
    from public.invoices i
    join public.locations l on l.id = i.location_id and l.organization_id = i.organization_id
    where i.status in ('issued', 'partially_paid') and i.balance_cents > 0
      and (p_location_id is null or i.location_id = p_location_id)
      and public.has_permission(i.organization_id, i.location_id, 'billing', 'view')
  )
  select o.customer_id, c.name,
         coalesce(sum(o.balance_cents) filter (where o.days <= 0), 0)::bigint,
         coalesce(sum(o.balance_cents) filter (where o.days between 1 and 30), 0)::bigint,
         coalesce(sum(o.balance_cents) filter (where o.days between 31 and 60), 0)::bigint,
         coalesce(sum(o.balance_cents) filter (where o.days between 61 and 90), 0)::bigint,
         coalesce(sum(o.balance_cents) filter (where o.days > 90), 0)::bigint,
         sum(o.balance_cents)::bigint,
         count(*)::integer
  from open_invoices o
  join public.customers c on c.id = o.customer_id
  group by o.customer_id, c.name
  order by c.name, o.customer_id;
end;
$$;

-- A location's confirmed bookings that have a customer and are not on a live invoice (billing >= view), of one
-- customer or every one, by start time: the price (null = unpriced), where it came from, the contract.
create function public.uninvoiced_bookings(p_location_id uuid, p_customer_id uuid default null)
returns table (booking_id uuid, customer_id uuid, contract_id uuid, series_id uuid, space_id uuid, title text,
               start_at timestamptz, end_at timestamptz, amount_cents bigint, price_source text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_l public.locations%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.require_billing(v_l.organization_id, v_l.id, 'view');
  return query
  select b.id, c.customer_id, c.contract_id, b.series_id, b.space_id, b.title, b.start_at, b.end_at, c.amount_cents,
         c.price_source
  from public.booking_charges c
  join public.bookings b on b.id = c.booking_id and b.organization_id = c.organization_id
  where c.organization_id = v_l.organization_id and c.location_id = v_l.id and b.status = 'confirmed'
    and (p_customer_id is null or c.customer_id = p_customer_id)
    and not exists (select 1 from public.invoice_lines l where l.booking_id = c.booking_id and l.live)
  order by b.start_at, b.id
  limit 5000;
end;
$$;

revoke all on function
  public.save_billing_settings(uuid, text, integer, integer, text, text, text),
  public.save_customer(uuid, text, text, text, text, text, text, uuid),
  public.archive_customer(uuid, boolean),
  public.save_rate_card(uuid, text, bigint, uuid, text, bigint, smallint[], time, time, bigint, date, date, uuid),
  public.archive_rate_card(uuid, boolean),
  public.quote_booking(uuid),
  public.set_booking_customer(uuid, uuid),
  public.set_series_customer(uuid, uuid),
  public.set_booking_price(uuid, bigint),
  public.create_invoice_from_bookings(uuid, uuid, uuid[], uuid),
  public.create_manual_invoice(uuid, uuid, uuid, text),
  public.add_invoice_line(uuid, text, integer, bigint, uuid),
  public.update_invoice_line(uuid, text, integer, bigint),
  public.remove_invoice_line(uuid),
  public.update_invoice_notes(uuid, text),
  public.issue_invoice(uuid),
  public.void_invoice(uuid, text),
  public.delete_draft_invoice(uuid),
  public.record_payment(uuid, bigint, date, text, text, uuid),
  public.reverse_payment(uuid, text),
  public.save_season_contract(uuid, uuid, text, date, date, bigint, integer, uuid),
  public.activate_season_contract(uuid),
  public.cancel_season_contract(uuid),
  public.attach_contract_bookings(uuid, uuid[], uuid[]),
  public.generate_contract_invoice_now(uuid),
  public.invoice_detail(uuid),
  public.billing_aging(uuid, date),
  public.uninvoiced_bookings(uuid, uuid)
from public, anon, authenticated;
grant execute on function
  public.save_billing_settings(uuid, text, integer, integer, text, text, text),
  public.save_customer(uuid, text, text, text, text, text, text, uuid),
  public.archive_customer(uuid, boolean),
  public.save_rate_card(uuid, text, bigint, uuid, text, bigint, smallint[], time, time, bigint, date, date, uuid),
  public.archive_rate_card(uuid, boolean),
  public.quote_booking(uuid),
  public.set_booking_customer(uuid, uuid),
  public.set_series_customer(uuid, uuid),
  public.set_booking_price(uuid, bigint),
  public.create_invoice_from_bookings(uuid, uuid, uuid[], uuid),
  public.create_manual_invoice(uuid, uuid, uuid, text),
  public.add_invoice_line(uuid, text, integer, bigint, uuid),
  public.update_invoice_line(uuid, text, integer, bigint),
  public.remove_invoice_line(uuid),
  public.update_invoice_notes(uuid, text),
  public.issue_invoice(uuid),
  public.void_invoice(uuid, text),
  public.delete_draft_invoice(uuid),
  public.record_payment(uuid, bigint, date, text, text, uuid),
  public.reverse_payment(uuid, text),
  public.save_season_contract(uuid, uuid, text, date, date, bigint, integer, uuid),
  public.activate_season_contract(uuid),
  public.cancel_season_contract(uuid),
  public.attach_contract_bookings(uuid, uuid[], uuid[]),
  public.generate_contract_invoice_now(uuid),
  public.invoice_detail(uuid),
  public.billing_aging(uuid, date),
  public.uninvoiced_bookings(uuid, uuid)
to authenticated;

-- ===========================================================================
-- The job (service_role only; refuses a JWT with a sub)
-- ===========================================================================

-- The locations the contract-invoice run has to visit (review fix L5): not archived, billing on, an active contract;
-- the ones whose last finished run is oldest come first (never run: first of all). /api/cron/billing reads this list
-- and calls make_contract_invoices once per location, so each location commits on its own. At most p_limit (1 to
-- 10,000) ids.
create function public.billing_job_locations(p_limit integer default 1000)
returns setof uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.assert_service_caller();
  if p_limit is null or p_limit not between 1 and 10000 then
    raise exception 'a limit is 1 to 10,000' using errcode = 'invalid_parameter_value';
  end if;
  return query
  select l.id from public.locations l
  where l.archived_at is null and private.module_enabled_at(l.id, 'billing')
    and exists (select 1 from public.season_contracts c where c.location_id = l.id and c.status = 'active')
  order by (select max(r.finished_at) from public.billing_job_runs r where r.location_id = l.id) asc nulls first, l.id
  limit p_limit;
end;
$$;
revoke all on function public.billing_job_locations(integer) from public, anon, authenticated;
grant execute on function public.billing_job_locations(integer) to service_role;

-- The contract-invoice run (/api/cron/billing, daily). With p_location_id: that location alone (when it is not
-- archived, billing is on there and it has an active contract). Without: at most 50 such locations, the ones whose
-- last finished run is oldest first (L5; the route calls it per location instead). For each location: one
-- billing_job_runs row; the location's date today (or p_today) decides which months are due
-- (private.draft_contract_invoices); at most 200 drafts per location per run (the rest the next run, and the note
-- says so, as it does when the 500-line cap leaves bookings behind). A location another run is working on is
-- skipped. Each contract runs on its own (M2): one that fails is rolled back alone and counted in failed_count, with
-- its SQLSTATE in the note (never a name), and the location's other contracts carry on; the run is 'failed' only
-- when every contract it tried failed. Running again on the same local day drafts nothing new (the one live invoice
-- per contract and month, and contract_drafted_at). Runs older than 180 days are deleted. Returns the number of
-- invoices drafted.
create function public.make_contract_invoices(p_today date default null, p_location_id uuid default null)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l record;
  v_c record;
  v_today date;
  v_run public.billing_job_runs%rowtype;
  v_r record;
  v_drafted integer;
  v_seen integer;
  v_failed integer;
  v_more boolean;
  v_total integer := 0;
  v_state text;
  v_first_state text;
begin
  perform private.assert_service_caller();
  if p_today is not null and not isfinite(p_today) then
    raise exception 'invalid date' using errcode = 'invalid_parameter_value';
  end if;
  delete from public.billing_job_runs r where r.started_at < now() - interval '180 days';
  for v_l in
    select l.id, l.organization_id, l.timezone from public.locations l
    where l.archived_at is null and private.module_enabled_at(l.id, 'billing')
      and (p_location_id is null or l.id = p_location_id)
      and exists (select 1 from public.season_contracts c where c.location_id = l.id and c.status = 'active')
    order by (select max(r.finished_at) from public.billing_job_runs r where r.location_id = l.id) asc nulls first, l.id
    limit private.max_job_locations_per_call()
  loop
    v_today := coalesce(p_today, (now() at time zone v_l.timezone)::date);
    insert into public.billing_job_runs (organization_id, location_id, run_on, status)
    values (v_l.organization_id, v_l.id, v_today, 'succeeded')
    returning * into v_run;
    if not pg_try_advisory_xact_lock(hashtextextended('billing:job:' || v_l.id::text, 0)) then
      update public.billing_job_runs r set status = 'skipped', note = 'another run was working on this location',
                                           finished_at = clock_timestamp()
      where r.id = v_run.id;
      continue;
    end if;
    v_drafted := 0;
    v_seen := 0;
    v_failed := 0;
    v_more := false;
    v_first_state := null;
    for v_c in
      select c.id from public.season_contracts c
      where c.location_id = v_l.id and c.status = 'active'
      order by c.starts_on, c.id
      limit 2000
    loop
      if v_drafted >= private.max_contract_drafts_per_run() then
        v_more := true;
        exit;
      end if;
      v_seen := v_seen + 1;
      begin
        select * into v_r from private.draft_contract_invoices(v_c.id, v_today, false,
                                                               private.max_contract_drafts_per_run() - v_drafted);
        v_drafted := v_drafted + coalesce(v_r.drafted, 0);
        v_more := v_more or coalesce(v_r.more, false);
      exception when others then
        get stacked diagnostics v_state = returned_sqlstate;
        v_failed := v_failed + 1;
        v_first_state := coalesce(v_first_state, v_state);
      end;
    end loop;
    update public.billing_job_runs r
    set status = case when v_failed > 0 and v_failed = v_seen then 'failed' else 'succeeded' end,
        contracts_seen = v_seen, drafted_count = v_drafted, failed_count = v_failed, finished_at = clock_timestamp(),
        note = nullif(concat_ws('; ',
                 case when v_failed > 0 then v_failed || ' contract' || case when v_failed = 1 then '' else 's' end
                                             || ' failed (SQLSTATE ' || v_first_state || ')' end,
                 case when v_more then 'some bookings or contracts were left for the next run' end), '')
    where r.id = v_run.id;
    v_total := v_total + v_drafted;
  end loop;
  return v_total;
end;
$$;
revoke all on function public.make_contract_invoices(date, uuid) from public, anon, authenticated;
grant execute on function public.make_contract_invoices(date, uuid) to service_role;

-- ===========================================================================
-- Admin home: admin_attention gains two billing counts (new columns, so drop and create)
-- ===========================================================================
-- Same as 20261213000100 (every count, null rule, refusal and column order unchanged), plus, at the end:
--   overdue_invoices    billing >= view: issued or partly paid invoices at the location past their due date (the
--                       location's date)
--   unpriced_bookings   billing >= view: confirmed bookings at the location with a customer and no price, not on a
--                       live invoice
drop function public.admin_attention(uuid);
create function public.admin_attention(p_location_id uuid)
returns table (
  overdue_tasks bigint, uncovered_shifts_48h bigint, missed_checklists_today bigint, open_checklists_now bigint,
  incidents_waiting bigint, accidents_waiting bigint, pending_time_off bigint, pending_swaps_and_claims bigint,
  handoffs_unread_by_me bigint, over_capacity_today bigint, coverage_gaps_48h bigint, open_urgent_requests bigint,
  overdue_work_orders bigint, no_shows_today bigint, open_punches_over_16h bigint, overdue_invoices bigint,
  unpriced_bookings bigint)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_org uuid;
  v_me uuid;
  v_day_start timestamptz;
  v_day_end timestamptz;
  v_now timestamptz := now();
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'locations_spaces', 'none') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_org := v_l.organization_id;
  v_me := public.current_person_id(v_org);
  if v_me is not null and v_me not in (select private.my_person_ids()) then
    v_me := null;
  end if;
  v_day_start := date_trunc('day', v_now at time zone v_l.timezone) at time zone v_l.timezone;
  v_day_end := (date_trunc('day', v_now at time zone v_l.timezone) + interval '1 day') at time zone v_l.timezone;

  return query select
    case when public.has_permission(v_org, v_l.id, 'tasks', 'admin') then
      (select count(*) from public.tasks t
       where t.organization_id = v_org and t.location_id = v_l.id and t.status in ('open', 'in_progress')
         and t.due_at < v_now) end,
    case when public.has_permission(v_org, v_l.id, 'staff_schedule', 'edit') then
      (select count(*) from public.shifts s
       join public.schedules sc on sc.id = s.schedule_id and sc.organization_id = s.organization_id
       where s.organization_id = v_org and s.location_id = v_l.id and s.starts_at > v_now
         and s.starts_at <= v_now + interval '48 hours' and s.assigned_person_id is null
         and s.status = 'scheduled' and sc.status = 'published') end,
    case when public.has_permission(v_org, v_l.id, 'checklists', 'admin') then
      (select count(*) from public.checklist_runs r
       where r.organization_id = v_org and r.location_id = v_l.id and r.due_at >= v_day_start and r.due_at < v_day_end
         and r.status = 'missed') end,
    case when public.has_permission(v_org, v_l.id, 'checklists', 'admin') then
      (select count(*) from public.checklist_runs r
       where r.organization_id = v_org and r.location_id = v_l.id
         and r.due_at >= v_now - make_interval(mins => private.checklist_late_minutes())
         and r.due_at <= v_now + interval '1440 minutes'
         and r.opens_at <= v_now and r.status = 'open') end,
    case when public.has_permission(v_org, v_l.id, 'incidents', 'admin') then
      (select count(*) from public.incidents i
       where i.organization_id = v_org and i.location_id = v_l.id and i.kind = 'incident' and i.status = 'submitted') end,
    case when public.has_permission(v_org, v_l.id, 'accidents', 'admin') then
      (select count(*) from public.incidents i
       where i.organization_id = v_org and i.location_id = v_l.id and i.kind = 'accident' and i.status = 'submitted') end,
    case when public.has_permission(v_org, v_l.id, 'availability_time_off', 'admin') then
      (select count(*) from public.time_off_requests r
       where r.organization_id = v_org and r.status = 'pending' and r.person_id is distinct from v_me
         and exists (select 1 from public.role_assignments ra
                     where ra.organization_id = v_org and ra.person_id = r.person_id and ra.location_id = v_l.id)) end,
    case when public.has_permission(v_org, v_l.id, 'shift_swaps', 'admin') then
      (select count(*) from public.shift_swaps w
       where w.location_id = v_l.id and w.organization_id = v_org and w.status in ('requested', 'accepted')
         and ((w.kind = 'drop' and w.status = 'requested') or (w.kind = 'swap' and w.status = 'accepted')))
      + (select count(*) from public.shift_claims c
         where c.location_id = v_l.id and c.organization_id = v_org and c.status = 'requested') end,
    case when v_me is not null and public.has_permission(v_org, v_l.id, 'daily_log', 'view') then
      (select count(*) from public.daily_log_entries e
       where e.organization_id = v_org and e.location_id = v_l.id and e.is_handoff
         and e.created_at > v_now - interval '24 hours' and e.author_person_id <> v_me
         and not exists (select 1 from public.daily_log_reads r where r.entry_id = e.id and r.person_id = v_me)) end,
    case when public.has_permission(v_org, v_l.id, 'headcounts', 'view') then
      (select count(*) from public.headcounts h
       where h.organization_id = v_org and h.location_id = v_l.id and h.counted_at >= v_day_start
         and h.counted_at < v_day_end and h.over_capacity) end,
    case when public.has_permission(v_org, v_l.id, 'facility_schedule', 'admin') then
      (select count(*) from private.location_coverage_gaps(v_org, v_l.id, v_now, v_now + interval '48 hours') g
       where g.start_at > v_now and g.start_at <= v_now + interval '48 hours') end,
    case when public.has_permission(v_org, v_l.id, 'maintenance', 'admin') then
      (select count(*) from public.maintenance_requests r
       where r.organization_id = v_org and r.location_id = v_l.id and r.status = 'new' and r.urgency = 'urgent') end,
    case when public.has_permission(v_org, v_l.id, 'maintenance', 'admin') then
      (select count(*) from public.work_orders w
       where w.organization_id = v_org and w.location_id = v_l.id and w.status in ('open', 'in_progress', 'on_hold')
         and w.due_on < (v_now at time zone v_l.timezone)::date) end,
    case when public.has_permission(v_org, v_l.id, 'time_clock', 'admin') then
      (select count(*) from private.time_clock_rows(v_org, v_l.id, v_day_start, v_day_end, v_now) r
       where r.no_show) end,
    case when public.has_permission(v_org, v_l.id, 'time_clock', 'admin') then
      (select count(*) from public.time_punches p
       where p.organization_id = v_org and p.location_id = v_l.id and p.clock_out_at is null
         and p.clock_in_at < v_now - make_interval(hours => private.time_clock_missed_out_hours())) end,
    case when public.has_permission(v_org, v_l.id, 'billing', 'view') then
      (select count(*) from public.invoices i
       where i.organization_id = v_org and i.location_id = v_l.id and i.status in ('issued', 'partially_paid')
         and i.due_on < (v_now at time zone v_l.timezone)::date) end,
    case when public.has_permission(v_org, v_l.id, 'billing', 'view') then
      (select count(*) from public.booking_charges c
       join public.bookings b on b.id = c.booking_id and b.organization_id = c.organization_id
       where c.organization_id = v_org and c.location_id = v_l.id and c.amount_cents is null and b.status = 'confirmed'
         and not exists (select 1 from public.invoice_lines l where l.booking_id = c.booking_id and l.live)) end;
end;
$$;

revoke all on function public.admin_attention(uuid) from public, anon, authenticated;
grant execute on function public.admin_attention(uuid) to authenticated, service_role;

-- ===========================================================================
-- Job schedule (20261207000100, ADR-0007): a ninth job for /api/cron/billing
-- ===========================================================================
create or replace function private.install_job_schedule()
returns text
language plpgsql
security invoker
set search_path = pg_catalog, pg_temp
as $$
declare
  v_url text;
  v_secret text;
  v_job record;
  v_jobs constant jsonb := jsonb_build_array(
    jsonb_build_object('name', 'rec-reports-drain-outbox',          'schedule', '*/5 * * * *',  'path', '/api/cron/drain-outbox'),
    jsonb_build_object('name', 'rec-reports-deliver-notifications', 'schedule', '1-59/5 * * * *', 'path', '/api/cron/deliver-notifications'),
    jsonb_build_object('name', 'rec-reports-task-overdue',          'schedule', '2-59/15 * * * *', 'path', '/api/cron/task-overdue'),
    jsonb_build_object('name', 'rec-reports-uncovered-shifts',      'schedule', '7-59/15 * * * *', 'path', '/api/cron/uncovered-shifts'),
    jsonb_build_object('name', 'rec-reports-checklists',            'schedule', '4-59/15 * * * *', 'path', '/api/cron/checklists'),
    jsonb_build_object('name', 'rec-reports-coverage',              'schedule', '9-59/15 * * * *', 'path', '/api/cron/coverage'),
    jsonb_build_object('name', 'rec-reports-maintenance',           'schedule', '11 * * * *',      'path', '/api/cron/maintenance'),
    jsonb_build_object('name', 'rec-reports-time-clock',            'schedule', '13-59/15 * * * *', 'path', '/api/cron/time-clock'),
    jsonb_build_object('name', 'rec-reports-billing',               'schedule', '10 7 * * *',       'path', '/api/cron/billing')
  );
  v_names text[] := array[]::text[];
begin
  if to_regprocedure('cron.schedule(text,text,text)') is null then
    raise exception 'turn on the pg_cron extension first (Database, Extensions)' using errcode = '55000';
  end if;
  if to_regprocedure('net.http_get(text,jsonb,jsonb,integer)') is null then
    raise exception 'turn on the pg_net extension first (Database, Extensions)' using errcode = '55000';
  end if;
  if to_regclass('vault.decrypted_secrets') is null then
    raise exception 'Supabase Vault is not available in this database' using errcode = '55000';
  end if;

  execute 'select decrypted_secret from vault.decrypted_secrets where name = $1 limit 1'
    into v_url using 'rec_reports_app_url';
  execute 'select decrypted_secret from vault.decrypted_secrets where name = $1 limit 1'
    into v_secret using 'rec_reports_cron_secret';

  if v_url is null or v_url !~ '^https://[A-Za-z0-9.-]+$' then
    raise exception 'store the Vault secret rec_reports_app_url as https://<host>, with no path or trailing slash'
      using errcode = '22023';
  end if;
  if v_secret is null or length(v_secret) < 32 then
    raise exception 'store the Vault secret rec_reports_cron_secret (at least 32 characters, same as CRON_SECRET in Vercel)'
      using errcode = '22023';
  end if;

  for v_job in select j->>'name' as name, j->>'schedule' as schedule, j->>'path' as path
               from jsonb_array_elements(v_jobs) j
  loop
    -- Replace a job of the same name, if any.
    execute 'select cron.unschedule(jobid) from cron.job where jobname = $1' using v_job.name;
    execute 'select cron.schedule($1, $2, $3)'
      using v_job.name, v_job.schedule, format(
        $cmd$select net.http_get(
  url := (select decrypted_secret from vault.decrypted_secrets where name = 'rec_reports_app_url' limit 1) || %L,
  headers := jsonb_build_object('Authorization', 'Bearer ' || (select decrypted_secret from vault.decrypted_secrets where name = 'rec_reports_cron_secret' limit 1)),
  timeout_milliseconds := 60000)$cmd$, v_job.path);
    v_names := v_names || v_job.name;
  end loop;

  return format('scheduled %s jobs: %s', cardinality(v_names), array_to_string(v_names, ', '));
end;
$$;

comment on function private.install_job_schedule() is
  'ADR-0007: schedules the /api/cron/* routes with Supabase Cron + pg_net. Run once in the SQL Editor; safe to repeat.';

-- Owner only (postgres, as in the SQL Editor). No API role may run it.
revoke all on function private.install_job_schedule() from public, anon, authenticated, service_role;
