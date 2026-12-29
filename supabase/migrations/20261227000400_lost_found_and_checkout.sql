-- Phase 15 (docs/ROADMAP.md), pieces 1 and 2: lost and found, and equipment checkout.
--
-- Lost and found (module `lost_found`): staff log an item that was found and where it is kept; they
-- search the list when someone asks, and hand it back. Past the holding time an admin gives it
-- away, throws it out or hands it to the police.
--   lost_items            held -> returned | disposed; an admin may reopen either (a mistake).
--                         Who collected it and the note are personal: no column grant for users,
--                         read only through lost_item_details (admin).
--   lost_found_settings   per location: how many days an item is kept (1 to 365; 30 without a row).
--
-- Equipment checkout (module `checkout`): lend a piece of equipment from the ONE asset list
-- (20261212000100) to a guest or a staff member, with a due time, and take it back.
--   assets.lendable, assets.loan_minutes   set by a checkout admin (set_asset_lending).
--   asset_checkouts       one open loan per asset (unique index). The borrower's name and contact are
--                         personal: the table is readable by the module's admins only; the desk
--                         (checkout_desk) shows the borrower of an OPEN loan to people who may lend.
--   Taking it back damaged or lost puts the asset out of service, so it is not lent again until an
--   equipment admin puts it back. It emits asset.out_of_service, as set_asset_status does.
--
-- Rules shared with the earlier phases: every write is a SECURITY DEFINER RPC (search_path '',
-- sign-in and level checked in its body, a write limit); tenants get SELECT policies only and
-- service_role nothing; a client submission id makes a double press write once; free text and names
-- are redacted in the audit log and are in no event or error. Neither module has an event of its own.
--
-- Module defaults: lost_found staff edit / manager admin; checkout staff edit / manager admin.

-- ===========================================================================
-- Limits and constants
-- ===========================================================================
-- HOT SPOT: every migration that adds a limit replaces this wholesale. This copy carries all 68
-- rows of 20261225000300 and the six of Phase 15 (used by this migration and the next two): 74.
create or replace function private.write_limits()
 RETURNS TABLE(action text, max_hits integer, window_seconds integer)
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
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
    -- Slice 7c (20261222000300)
    ('document_edit',   60,   600),   -- create_document (a replay is free), update_document, archive_document: 60 per 10 minutes
    ('document_upload', 30,   600),   -- begin_document_version (a replay is free): 30 per 10 minutes
    -- Billing (20261223000100)
    ('billing_config',  120,  600),   -- settings, customers, rate cards, booking and series customers, prices, contracts: 120 per 10 minutes
    ('invoice_edit',    300,  600),   -- make, edit and delete draft invoices and their lines, contract invoice now (a replay is free): 300 per 10 minutes
    ('invoice_issue',   60,   600),   -- issue_invoice, void_invoice: 60 per 10 minutes
    ('payment_record',  60,   600),   -- record_payment, reverse_payment (a replay is free): 60 per 10 minutes
    -- Lane 10 (20261224000100)
    ('schedule_import_admin', 120, 600), -- every schedule import RPC of a person (sources, links, rules, waivers, start_import_run): 120 per 10 minutes
    -- Phase 8 booking requests and waitlist (20261225000200)
    ('booking_request', 20,   3600),  -- request_booking (a replay is free): 20 per hour (below the location cap of 30)
    ('booking_request_decide', 120, 600),   -- approve_booking_request, decline_booking_request: 120 per 10 minutes
    ('booking_request_withdraw', 30, 3600), -- withdraw_booking_request: 30 per hour
    ('booking_waitlist', 30,  3600),  -- join_booking_waitlist (a replay is free), leave_booking_waitlist: 30 per hour
    -- Phase 11 (20261225000300)
    ('readings_config', 120,  600),   -- save / status / archive reading types, apply starters: 120 per 10 minutes
    ('reading_record',  60,   600),   -- record_reading (a replay is free): 60 per 10 minutes
    -- Phase 15 (20261227000400 lost and found, equipment checkout; 000500 reminders; 000600 quick setup)
    ('lost_item_edit',  60,   600),   -- record (a replay is free), update and hand back a found item: 60 per 10 minutes
    ('lost_item_admin', 120,  600),   -- dispose of or reopen a found item, the holding time: 120 per 10 minutes
    ('checkout_edit',   120,  600),   -- check_out_asset (a replay is free), extend_checkout, return_asset: 120 per 10 minutes
    ('checkout_config', 120,  600),   -- set_asset_lending: 120 per 10 minutes
    ('reminder_config', 60,   600),   -- save / pause / archive reminders: 60 per 10 minutes
    ('quick_setup',     10,   3600)   -- apply_quick_setup: 10 per hour
$function$;

create function private.max_held_lost_items_per_location()
returns integer language sql immutable set search_path = '' as $$ select 5000 $$;
create function private.lost_item_back_window()
returns interval language sql immutable set search_path = '' as $$ select interval '30 days' $$;
create function private.max_loan_minutes()
returns integer language sql immutable set search_path = '' as $$ select 43200 $$;   -- 30 days
create function private.default_loan_minutes()
returns integer language sql immutable set search_path = '' as $$ select 120 $$;
create function private.max_checkout_desk_rows()
returns integer language sql immutable set search_path = '' as $$ select 1000 $$;
create function private.max_lendable_assets_per_location()
returns integer language sql immutable set search_path = '' as $$ select 900 $$;     -- below the desk's rows
revoke all on function
  private.max_held_lost_items_per_location(), private.lost_item_back_window(), private.max_loan_minutes(),
  private.default_loan_minutes(), private.max_checkout_desk_rows(), private.max_lendable_assets_per_location()
from public, anon, authenticated;

-- ===========================================================================
-- The modules and their seeded defaults
-- ===========================================================================
insert into public.modules (key, name, sort_order) values
  ('lost_found', 'Lost and found', 177),
  ('checkout', 'Equipment checkout', 195);

insert into public.role_default_permissions (role_id, module_key, level)
select r.id, m.key, v.level::public.permission_level
from public.roles r
join (values ('super_admin', 'admin'), ('admin', 'admin'), ('manager', 'admin'), ('staff', 'edit')) v (role_key, level)
  on v.role_key = r.key
cross join (values ('lost_found'), ('checkout')) m (key)
where r.organization_id is null;

-- ===========================================================================
-- Tables
-- ===========================================================================
create table public.lost_found_settings (
  location_id uuid primary key,
  organization_id uuid not null references public.organizations (id) on delete cascade,
  hold_days integer not null default 30 check (hold_days between 1 and 365),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (location_id, organization_id) references public.locations (id, organization_id)
);
create index lost_found_settings_org_idx on public.lost_found_settings (organization_id, location_id);

create table public.lost_items (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  space_id uuid,                            -- where it was found, when it was a known space
  category text not null check (category in ('clothing', 'bag', 'bottle', 'electronics', 'keys', 'wallet', 'jewelry', 'sports_gear', 'other')),
  description text not null check (char_length(description) between 1 and 500 and description = btrim(description)),
  found_place text check (found_place is null or (char_length(found_place) between 1 and 200 and found_place = btrim(found_place))),
  kept_at text check (kept_at is null or (char_length(kept_at) between 1 and 200 and kept_at = btrim(kept_at))),
  found_at timestamptz not null,
  recorded_by_person_id uuid not null,
  client_submission_id uuid not null,
  status text not null default 'held' check (status in ('held', 'returned', 'disposed')),
  disposal text check (disposal is null or disposal in ('donated', 'thrown_out', 'police')),
  returned_to text check (returned_to is null or (char_length(returned_to) between 1 and 200 and returned_to = btrim(returned_to))),
  closing_note text check (closing_note is null or (char_length(closing_note) between 1 and 500 and closing_note = btrim(closing_note))),
  closed_at timestamptz,
  closed_by_person_id uuid,
  -- A reopened item keeps every closing it had (who collected it, when, by whom): append only.
  reopened_count integer not null default 0 check (reopened_count between 0 and 20),
  earlier_closings jsonb not null default '[]' check (jsonb_typeof(earlier_closings) = 'array' and jsonb_array_length(earlier_closings) = reopened_count),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (recorded_by_person_id, client_submission_id),
  constraint lost_items_closing check (
    (status = 'held' and disposal is null and returned_to is null and closing_note is null and closed_at is null and closed_by_person_id is null)
    or (status = 'returned' and disposal is null and returned_to is not null and closed_at is not null)
    or (status = 'disposed' and disposal is not null and returned_to is null and closed_at is not null)),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (space_id, organization_id, location_id) references public.spaces (id, organization_id, location_id),
  foreign key (recorded_by_person_id, organization_id) references public.people (id, organization_id),
  foreign key (closed_by_person_id, organization_id) references public.people (id, organization_id)
);
create index lost_items_location_idx on public.lost_items (organization_id, location_id, status, found_at);
create index lost_items_space_idx on public.lost_items (space_id, organization_id, location_id) where space_id is not null;
create index lost_items_recorded_by_idx on public.lost_items (recorded_by_person_id, organization_id);
create index lost_items_closed_by_idx on public.lost_items (closed_by_person_id, organization_id) where closed_by_person_id is not null;

alter table public.assets
  add column lendable boolean not null default false,
  add column loan_minutes integer check (loan_minutes is null or loan_minutes between 15 and 43200);

create table public.asset_checkouts (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  asset_id uuid not null,
  borrower_kind text not null check (borrower_kind in ('guest', 'staff')),
  borrower_name text not null check (char_length(borrower_name) between 1 and 200 and borrower_name = btrim(borrower_name)),
  borrower_contact text check (borrower_contact is null or (char_length(borrower_contact) between 1 and 200 and borrower_contact = btrim(borrower_contact))),
  checked_out_at timestamptz not null default now(),
  checked_out_by_person_id uuid not null,
  due_at timestamptz not null,
  returned_at timestamptz,
  returned_by_person_id uuid,
  return_condition text check (return_condition is null or return_condition in ('ok', 'damaged', 'lost')),
  return_note text check (return_note is null or (char_length(return_note) between 1 and 500 and return_note = btrim(return_note))),
  client_submission_id uuid not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (checked_out_by_person_id, client_submission_id),
  constraint asset_checkouts_return check (
    (returned_at is null and return_condition is null and return_note is null and returned_by_person_id is null)
    or (returned_at is not null and return_condition is not null)),
  constraint asset_checkouts_order check (due_at > checked_out_at and (returned_at is null or returned_at >= checked_out_at)),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (asset_id, organization_id, location_id) references public.assets (id, organization_id, location_id),
  foreign key (checked_out_by_person_id, organization_id) references public.people (id, organization_id),
  foreign key (returned_by_person_id, organization_id) references public.people (id, organization_id)
);
create unique index asset_checkouts_open_key on public.asset_checkouts (asset_id) where returned_at is null;
create index asset_checkouts_asset_idx on public.asset_checkouts (asset_id, organization_id, location_id);
create index asset_checkouts_location_idx on public.asset_checkouts (organization_id, location_id, checked_out_at);
create index asset_checkouts_out_by_idx on public.asset_checkouts (checked_out_by_person_id, organization_id);
create index asset_checkouts_in_by_idx on public.asset_checkouts (returned_by_person_id, organization_id) where returned_by_person_id is not null;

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
      and c.relname in ('lost_found_settings', 'lost_items', 'asset_checkouts')
      and a.attnum > 0 and not a.attisdropped
      and a.atttypid in ('timestamptz'::regtype, 'timestamp'::regtype, 'date'::regtype)
    order by c.relname, a.attnum
  loop
    execute format('alter table public.%I add constraint %I check (%I is null or isfinite(%I))',
                   r.relname, left('finite_' || r.attname, 63), r.attname, r.attname);
  end loop;
end;
$$;

create trigger lost_found_settings_timestamps before insert or update on public.lost_found_settings
  for each row execute function private.tg_set_timestamps();
create trigger lost_found_settings_immutable before update on public.lost_found_settings
  for each row execute function private.tg_immutable_columns('location_id', 'organization_id');
create trigger lost_items_timestamps before insert or update on public.lost_items
  for each row execute function private.tg_set_timestamps();
create trigger lost_items_immutable before update on public.lost_items
  for each row execute function private.tg_immutable_columns(
    'id', 'organization_id', 'location_id', 'found_at', 'recorded_by_person_id', 'client_submission_id');
create trigger asset_checkouts_timestamps before insert or update on public.asset_checkouts
  for each row execute function private.tg_set_timestamps();
create trigger asset_checkouts_immutable before update on public.asset_checkouts
  for each row execute function private.tg_immutable_columns(
    'id', 'organization_id', 'location_id', 'asset_id', 'borrower_kind', 'borrower_name', 'borrower_contact',
    'checked_out_at', 'checked_out_by_person_id', 'client_submission_id');

do $$
begin
  perform private.enable_audit('public.lost_found_settings', 'location_id');
  -- What was found can name its owner ("wallet of ..."); who collected it is personal.
  perform private.enable_audit('public.lost_items', 'id', array['description', 'returned_to', 'closing_note', 'earlier_closings']);
  perform private.enable_audit('public.asset_checkouts', 'id', array['borrower_name', 'borrower_contact', 'return_note']);
end;
$$;

-- ===========================================================================
-- RLS and grants
-- ===========================================================================
alter table public.lost_found_settings enable row level security;
alter table public.lost_items enable row level security;
alter table public.asset_checkouts enable row level security;

create policy lost_found_settings_select on public.lost_found_settings for select to authenticated
  using (public.has_permission(organization_id, location_id, 'lost_found', 'view'));
create policy lost_items_select on public.lost_items for select to authenticated
  using (public.has_permission(organization_id, location_id, 'lost_found', 'view'));
-- Names and contacts of borrowers: the module's admins only. The desk goes through checkout_desk.
create policy asset_checkouts_select on public.asset_checkouts for select to authenticated
  using (public.has_permission(organization_id, location_id, 'checkout', 'admin'));

revoke all on table public.lost_found_settings, public.lost_items, public.asset_checkouts
from public, anon, authenticated, service_role;
grant select on table public.lost_found_settings, public.asset_checkouts to authenticated;
-- returned_to, closing_note and earlier_closings have no grant: lost_item_details (admin) reads them.
grant select (id, organization_id, location_id, space_id, category, description, found_place, kept_at, found_at,
              recorded_by_person_id, status, disposal, closed_at, closed_by_person_id, reopened_count, created_at, updated_at)
  on table public.lost_items to authenticated;

-- ===========================================================================
-- Lost and found
-- ===========================================================================
create function private.lost_item_hold_days(p_location_id uuid)
returns integer
language sql
stable
security definer
set search_path = ''
as $$ select coalesce((select s.hold_days from public.lost_found_settings s where s.location_id = p_location_id), 30) $$;
revoke all on function private.lost_item_hold_days(uuid) from public, anon, authenticated;

-- The text fields of a found item, trimmed and checked; empty = null.
create function private.lost_item_text(p_text text, p_max integer, p_what text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v text := nullif(btrim(p_text), '');
begin
  if char_length(v) > p_max then
    raise exception '% has at most % characters', p_what, p_max using errcode = 'invalid_parameter_value';
  end if;
  return v;
end;
$$;
revoke all on function private.lost_item_text(text, integer, text) from public, anon, authenticated;

-- A found item the caller may act on at p_level, locked; one 42501 for unknown, foreign and not theirs.
create function private.lock_lost_item(p_item_id uuid, p_level public.permission_level, p_action text)
returns public.lost_items
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_i public.lost_items%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_i from public.lost_items i where i.id = p_item_id;
  if not found or public.has_permission(v_i.organization_id, v_i.location_id, 'lost_found', p_level) is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit(p_action);
  select * into v_i from public.lost_items i where i.id = p_item_id for update;
  return v_i;
end;
$$;
revoke all on function private.lock_lost_item(uuid, public.permission_level, text) from public, anon, authenticated;

create function public.record_lost_item(p_location_id uuid, p_category text, p_description text, p_client_submission_id uuid,
                                        p_space_id uuid default null, p_found_place text default null,
                                        p_kept_at text default null, p_found_at timestamptz default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_me uuid;
  v_prev public.lost_items%rowtype;
  v_description text := nullif(btrim(p_description), '');
  v_found_at timestamptz := coalesce(p_found_at, now());
  v_id uuid;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'lost_found', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_l.organization_id);
  if v_me is null or v_me not in (select private.my_person_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_client_submission_id is null then
    raise exception 'an item needs a submission id' using errcode = 'invalid_parameter_value';
  end if;
  -- One at a time per person and submission id, so a double press finds the first one.
  perform pg_advisory_xact_lock(hashtextextended('lost_item:' || v_me::text || ':' || p_client_submission_id::text, 0));
  select * into v_prev from public.lost_items i
  where i.recorded_by_person_id = v_me and i.client_submission_id = p_client_submission_id;
  if found then
    if v_prev.location_id <> v_l.id then
      raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
    end if;
    return v_prev.id;
  end if;

  perform private.enforce_write_limit('lost_item_edit');
  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if v_description is null or char_length(v_description) > 500 then
    raise exception 'describe the item in 1 to 500 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_category is null or p_category not in ('clothing', 'bag', 'bottle', 'electronics', 'keys', 'wallet', 'jewelry', 'sports_gear', 'other') then
    raise exception 'choose what kind of item it is' using errcode = 'invalid_parameter_value';
  end if;
  if not isfinite(v_found_at) or v_found_at > now() + interval '1 minute' or v_found_at < now() - private.lost_item_back_window() then
    raise exception 'an item was found in the last 30 days' using errcode = 'invalid_parameter_value';
  end if;
  if p_space_id is not null and not exists (
       select 1 from public.spaces s
       where s.id = p_space_id and s.organization_id = v_l.organization_id and s.location_id = v_l.id and s.archived_at is null) then
    raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('lost_items:' || v_l.id::text, 0));
  if (select count(*) from public.lost_items i where i.location_id = v_l.id and i.organization_id = v_l.organization_id
      and i.status = 'held') >= private.max_held_lost_items_per_location() then
    raise exception 'a location holds at most 5000 found items' using errcode = 'check_violation';
  end if;
  insert into public.lost_items (organization_id, location_id, space_id, category, description, found_place, kept_at, found_at,
                                 recorded_by_person_id, client_submission_id)
  values (v_l.organization_id, v_l.id, p_space_id, p_category, v_description,
          private.lost_item_text(p_found_place, 200, 'where it was found'), private.lost_item_text(p_kept_at, 200, 'where it is kept'),
          least(v_found_at, now()), v_me, p_client_submission_id)
  returning id into v_id;
  return v_id;
end;
$$;

create function public.update_lost_item(p_item_id uuid, p_category text, p_description text, p_space_id uuid default null,
                                        p_found_place text default null, p_kept_at text default null)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_i public.lost_items%rowtype;
  v_description text := nullif(btrim(p_description), '');
begin
  v_i := private.lock_lost_item(p_item_id, 'edit', 'lost_item_edit');
  if v_i.status <> 'held' then
    raise exception 'this item is no longer held' using errcode = 'invalid_parameter_value';
  end if;
  if v_description is null or char_length(v_description) > 500 then
    raise exception 'describe the item in 1 to 500 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_category is null or p_category not in ('clothing', 'bag', 'bottle', 'electronics', 'keys', 'wallet', 'jewelry', 'sports_gear', 'other') then
    raise exception 'choose what kind of item it is' using errcode = 'invalid_parameter_value';
  end if;
  if p_space_id is not null and p_space_id is distinct from v_i.space_id and not exists (
       select 1 from public.spaces s
       where s.id = p_space_id and s.organization_id = v_i.organization_id and s.location_id = v_i.location_id and s.archived_at is null) then
    raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
  end if;
  update public.lost_items i
  set category = p_category, description = v_description, space_id = p_space_id,
      found_place = private.lost_item_text(p_found_place, 200, 'where it was found'),
      kept_at = private.lost_item_text(p_kept_at, 200, 'where it is kept')
  where i.id = v_i.id;
end;
$$;

create function public.return_lost_item(p_item_id uuid, p_returned_to text, p_note text default null)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_i public.lost_items%rowtype;
  v_to text := nullif(btrim(p_returned_to), '');
begin
  v_i := private.lock_lost_item(p_item_id, 'edit', 'lost_item_edit');
  if v_i.status <> 'held' then
    raise exception 'this item is no longer held' using errcode = 'invalid_parameter_value';
  end if;
  if v_to is null or char_length(v_to) > 200 then
    raise exception 'say who collected it in 1 to 200 characters' using errcode = 'invalid_parameter_value';
  end if;
  update public.lost_items i
  set status = 'returned', returned_to = v_to, closing_note = private.lost_item_text(p_note, 500, 'a note'), closed_at = now(),
      closed_by_person_id = public.current_person_id(v_i.organization_id)
  where i.id = v_i.id;
end;
$$;

-- Give it away, throw it out or hand it to the police: an admin's decision.
create function public.dispose_lost_item(p_item_id uuid, p_disposal text, p_note text default null)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_i public.lost_items%rowtype;
begin
  v_i := private.lock_lost_item(p_item_id, 'admin', 'lost_item_admin');
  if v_i.status <> 'held' then
    raise exception 'this item is no longer held' using errcode = 'invalid_parameter_value';
  end if;
  if p_disposal is null or p_disposal not in ('donated', 'thrown_out', 'police') then
    raise exception 'choose donated, thrown out or handed to the police' using errcode = 'invalid_parameter_value';
  end if;
  -- An early hand over to the police is right; giving away or throwing out waits for the holding time.
  if p_disposal <> 'police'
     and v_i.found_at >= now() - make_interval(days => private.lost_item_hold_days(v_i.location_id)) then
    raise exception 'this item is still inside its holding time' using errcode = 'invalid_parameter_value';
  end if;
  update public.lost_items i
  set status = 'disposed', disposal = p_disposal, closing_note = private.lost_item_text(p_note, 500, 'a note'), closed_at = now(),
      closed_by_person_id = public.current_person_id(v_i.organization_id)
  where i.id = v_i.id;
end;
$$;

create function public.reopen_lost_item(p_item_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_i public.lost_items%rowtype;
begin
  v_i := private.lock_lost_item(p_item_id, 'admin', 'lost_item_admin');
  if v_i.status = 'held' then
    return;
  end if;
  if v_i.reopened_count >= 20 then
    raise exception 'this item was reopened too many times' using errcode = 'check_violation';
  end if;
  -- Nothing about the closing is lost: a wrong hand over is just what someone may ask about later.
  update public.lost_items i
  set reopened_count = i.reopened_count + 1,
      earlier_closings = i.earlier_closings || jsonb_build_array(jsonb_build_object(
        'status', i.status, 'disposal', i.disposal, 'returned_to', i.returned_to, 'note', i.closing_note, 'closed_at', i.closed_at,
        'closed_by_person_id', i.closed_by_person_id, 'reopened_at', now(),
        'reopened_by_person_id', public.current_person_id(i.organization_id))),
      status = 'held', disposal = null, returned_to = null, closing_note = null, closed_at = null, closed_by_person_id = null
  where i.id = v_i.id;
end;
$$;

create function public.set_lost_found_settings(p_location_id uuid, p_hold_days integer)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'lost_found', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('lost_item_admin');
  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_hold_days is null or p_hold_days not between 1 and 365 then
    raise exception 'keep found items for 1 to 365 days' using errcode = 'invalid_parameter_value';
  end if;
  insert into public.lost_found_settings (location_id, organization_id, hold_days)
  values (v_l.id, v_l.organization_id, p_hold_days)
  on conflict (location_id) do update set hold_days = excluded.hold_days
  where public.lost_found_settings.hold_days <> excluded.hold_days;
end;
$$;

-- One item with the personal part (who logged it, who collected it, the note), for an admin.
create function public.lost_item_details(p_item_id uuid)
returns table (item_id uuid, recorded_by_name text, returned_to text, closing_note text, closed_by_name text, earlier_closings jsonb)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_i public.lost_items%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_i from public.lost_items i where i.id = p_item_id;
  if not found or public.has_permission(v_i.organization_id, v_i.location_id, 'lost_found', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  return query
  select v_i.id,
         (select p.first_name || ' ' || p.last_name from public.people p where p.id = v_i.recorded_by_person_id and p.organization_id = v_i.organization_id),
         v_i.returned_to, v_i.closing_note,
         (select p.first_name || ' ' || p.last_name from public.people p where p.id = v_i.closed_by_person_id and p.organization_id = v_i.organization_id),
         -- The closings of a reopened item, with the name of who closed it instead of the id.
         (select coalesce(jsonb_agg(jsonb_build_object(
                   'status', c.e ->> 'status', 'disposal', c.e ->> 'disposal', 'returned_to', c.e ->> 'returned_to', 'note', c.e ->> 'note',
                   'closed_at', c.e ->> 'closed_at',
                   'closed_by_name', (select p.first_name || ' ' || p.last_name from public.people p
                                      where p.id = (c.e ->> 'closed_by_person_id')::uuid and p.organization_id = v_i.organization_id))
                 order by c.n desc), '[]'::jsonb)
          from jsonb_array_elements(v_i.earlier_closings) with ordinality c (e, n));
end;
$$;

-- ===========================================================================
-- Equipment checkout
-- ===========================================================================
create function public.set_asset_lending(p_asset_id uuid, p_lendable boolean, p_loan_minutes integer default null)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_a public.assets%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_a from public.assets a where a.id = p_asset_id;
  if not found or public.has_permission(v_a.organization_id, v_a.location_id, 'checkout', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('checkout_config');
  if exists (select 1 from public.locations l where l.id = v_a.location_id and l.archived_at is not null) then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_lendable is null then
    raise exception 'choose if it can be lent' using errcode = 'invalid_parameter_value';
  end if;
  if p_loan_minutes is not null and p_loan_minutes not between 15 and private.max_loan_minutes() then
    raise exception 'a loan is 15 minutes to 30 days' using errcode = 'invalid_parameter_value';
  end if;
  if p_lendable then
    perform pg_advisory_xact_lock(hashtextextended('checkout:lendable:' || v_a.location_id::text, 0));
  end if;
  select * into v_a from public.assets a where a.id = p_asset_id for update;
  if v_a.archived_at is not null then
    raise exception 'this asset is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_lendable and not v_a.lendable
     and (select count(*) from public.assets a where a.location_id = v_a.location_id and a.organization_id = v_a.organization_id
          and a.lendable and a.archived_at is null) >= private.max_lendable_assets_per_location() then
    raise exception 'a location lends at most 900 pieces of equipment' using errcode = 'check_violation';
  end if;
  update public.assets a
  set lendable = p_lendable, loan_minutes = case when p_lendable then p_loan_minutes end
  where a.id = v_a.id
    and (a.lendable, a.loan_minutes) is distinct from (p_lendable, case when p_lendable then p_loan_minutes end);
end;
$$;

-- The desk: everything that can be lent, and everything out on loan (also when it was archived or
-- taken off the list since). The borrower is shown only to people who may lend.
-- Everything that can be put on the lending list, and everything ever lent (for the loan history), for
-- the module's admin: the equipment table itself needs the equipment module, which may be off here.
create function public.lending_list(p_location_id uuid)
returns table (asset_id uuid, asset_name text, tag text, asset_status text, lendable boolean, loan_minutes integer, active boolean)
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
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'checkout', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  return query
  select a.id, a.name, a.tag, a.status, a.lendable, a.loan_minutes, a.archived_at is null and a.status <> 'retired'
  from public.assets a
  where a.organization_id = v_l.organization_id and a.location_id = v_l.id
    and ((a.archived_at is null and a.status <> 'retired')
         or exists (select 1 from public.asset_checkouts o where o.asset_id = a.id and o.organization_id = a.organization_id))
  order by a.lendable desc, lower(a.name), a.tag, a.id;
end;
$$;

create function public.checkout_desk(p_location_id uuid)
returns table (asset_id uuid, asset_name text, tag text, category_name text, space_name text, asset_status text, lendable boolean,
               loan_minutes integer, checkout_id uuid, borrower_kind text, borrower_name text, borrower_contact text,
               checked_out_at timestamptz, due_at timestamptz, overdue boolean)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_l public.locations%rowtype;
  v_edit boolean;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'checkout', 'view') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_edit := public.has_permission(v_l.organization_id, v_l.id, 'checkout', 'edit') is true;
  return query
  select a.id, a.name, a.tag, c.label, s.name, a.status, a.lendable and a.archived_at is null and a.status = 'in_service',
         coalesce(a.loan_minutes, private.default_loan_minutes()),
         o.id, case when v_edit then o.borrower_kind end, case when v_edit then o.borrower_name end,
         case when v_edit then o.borrower_contact end, o.checked_out_at, o.due_at, coalesce(o.due_at < now(), false)
  from public.assets a
  join public.asset_categories c on c.id = a.category_id and c.organization_id = a.organization_id
  left join public.spaces s on s.id = a.space_id and s.organization_id = a.organization_id
  left join public.asset_checkouts o on o.asset_id = a.id and o.organization_id = a.organization_id and o.returned_at is null
  where a.organization_id = v_l.organization_id and a.location_id = v_l.id
    and (o.id is not null or (a.lendable and a.archived_at is null and a.status <> 'retired'))
  order by o.id is null, o.due_at, lower(a.name), a.tag, a.id
  limit private.max_checkout_desk_rows();
end;
$$;

create function public.check_out_asset(p_asset_id uuid, p_borrower_kind text, p_borrower_name text, p_client_submission_id uuid,
                                       p_borrower_contact text default null, p_due_at timestamptz default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_a public.assets%rowtype;
  v_me uuid;
  v_prev public.asset_checkouts%rowtype;
  v_name text := nullif(btrim(p_borrower_name), '');
  v_contact text := nullif(btrim(p_borrower_contact), '');
  v_due timestamptz;
  v_id uuid;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_a from public.assets a where a.id = p_asset_id;
  if not found or public.has_permission(v_a.organization_id, v_a.location_id, 'checkout', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_a.organization_id);
  if v_me is null or v_me not in (select private.my_person_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_client_submission_id is null then
    raise exception 'a loan needs a submission id' using errcode = 'invalid_parameter_value';
  end if;
  -- Two desks lending the same thing: the asset row decides. A double press finds the first loan.
  select * into v_a from public.assets a where a.id = p_asset_id for update;
  select * into v_prev from public.asset_checkouts o
  where o.checked_out_by_person_id = v_me and o.client_submission_id = p_client_submission_id;
  if found then
    if v_prev.asset_id <> v_a.id then
      raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
    end if;
    return v_prev.id;
  end if;

  perform private.enforce_write_limit('checkout_edit');
  if exists (select 1 from public.locations l where l.id = v_a.location_id and l.archived_at is not null) then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if v_a.archived_at is not null or not v_a.lendable then
    raise exception 'this is not on the lending list' using errcode = 'invalid_parameter_value';
  end if;
  if v_a.status <> 'in_service' then
    raise exception 'this is out of service' using errcode = 'invalid_parameter_value';
  end if;
  if exists (select 1 from public.asset_checkouts o where o.asset_id = v_a.id and o.returned_at is null) then
    raise exception 'this is already out on loan' using errcode = 'invalid_parameter_value';
  end if;
  if p_borrower_kind is null or p_borrower_kind not in ('guest', 'staff') then
    raise exception 'choose guest or staff' using errcode = 'invalid_parameter_value';
  end if;
  if v_name is null or char_length(v_name) > 200 then
    raise exception 'the borrower''s name needs 1 to 200 characters' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(v_contact) > 200 then
    raise exception 'a phone or email has at most 200 characters' using errcode = 'invalid_parameter_value';
  end if;
  v_due := coalesce(p_due_at, now() + make_interval(mins => coalesce(v_a.loan_minutes, private.default_loan_minutes())));
  if not isfinite(v_due) or v_due < now() + interval '1 minute' or v_due > now() + make_interval(mins => private.max_loan_minutes()) then
    raise exception 'a loan ends within 30 days, in the future' using errcode = 'invalid_parameter_value';
  end if;
  insert into public.asset_checkouts (organization_id, location_id, asset_id, borrower_kind, borrower_name, borrower_contact,
                                      checked_out_by_person_id, due_at, client_submission_id)
  values (v_a.organization_id, v_a.location_id, v_a.id, p_borrower_kind, v_name, v_contact, v_me, v_due, p_client_submission_id)
  returning id into v_id;
  return v_id;
end;
$$;

-- A loan the caller may act on, its asset and then the loan locked (the order of check_out_asset).
create function private.lock_checkout(p_checkout_id uuid)
returns public.asset_checkouts
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_o public.asset_checkouts%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_o from public.asset_checkouts o where o.id = p_checkout_id;
  if not found or public.has_permission(v_o.organization_id, v_o.location_id, 'checkout', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('checkout_edit');
  perform 1 from public.assets a where a.id = v_o.asset_id for update;
  select * into v_o from public.asset_checkouts o where o.id = p_checkout_id for update;
  return v_o;
end;
$$;
revoke all on function private.lock_checkout(uuid) from public, anon, authenticated;

create function public.extend_checkout(p_checkout_id uuid, p_due_at timestamptz)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_o public.asset_checkouts%rowtype;
begin
  v_o := private.lock_checkout(p_checkout_id);
  if v_o.returned_at is not null then
    raise exception 'this is already back' using errcode = 'invalid_parameter_value';
  end if;
  if p_due_at is null or not isfinite(p_due_at) or p_due_at < now() + interval '1 minute'
     or p_due_at > now() + make_interval(mins => private.max_loan_minutes()) then
    raise exception 'a loan ends within 30 days, in the future' using errcode = 'invalid_parameter_value';
  end if;
  update public.asset_checkouts o set due_at = p_due_at where o.id = v_o.id and o.due_at <> p_due_at;
end;
$$;

create function public.return_asset(p_checkout_id uuid, p_condition text default 'ok', p_note text default null)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_o public.asset_checkouts%rowtype;
  v_a public.assets%rowtype;
  v_note text := nullif(btrim(p_note), '');
begin
  v_o := private.lock_checkout(p_checkout_id);
  if v_o.returned_at is not null then
    return;   -- pressed twice, or at two desks
  end if;
  if p_condition is null or p_condition not in ('ok', 'damaged', 'lost') then
    raise exception 'choose fine, damaged or lost' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(v_note) > 500 then
    raise exception 'a note has at most 500 characters' using errcode = 'invalid_parameter_value';
  end if;
  update public.asset_checkouts o
  set returned_at = now(), returned_by_person_id = public.current_person_id(v_o.organization_id), return_condition = p_condition,
      return_note = v_note
  where o.id = v_o.id;
  if p_condition <> 'ok' then
    -- Not lent again until an equipment admin puts it back. No name or note goes to the asset.
    update public.assets a
    set status = 'out_of_service', status_changed_at = now(),
        out_of_service_reason = case when p_condition = 'lost' then 'Lost on loan' else 'Came back damaged from a loan' end
    where a.id = v_o.asset_id and a.status = 'in_service' and a.archived_at is null
    returning * into v_a;
    if found then
      perform private.emit_event(
        v_a.organization_id, v_a.location_id, 'asset.out_of_service', 'assets', v_a.id,
        jsonb_build_object('asset_id', v_a.id, 'location_id', v_a.location_id, 'space_id', v_a.space_id,
                           'anchor_at', v_a.status_changed_at));
    end if;
  end if;
end;
$$;

revoke all on function
  public.record_lost_item(uuid, text, text, uuid, uuid, text, text, timestamptz),
  public.update_lost_item(uuid, text, text, uuid, text, text),
  public.return_lost_item(uuid, text, text),
  public.dispose_lost_item(uuid, text, text),
  public.reopen_lost_item(uuid),
  public.set_lost_found_settings(uuid, integer),
  public.lost_item_details(uuid),
  public.set_asset_lending(uuid, boolean, integer),
  public.lending_list(uuid),
  public.checkout_desk(uuid),
  public.check_out_asset(uuid, text, text, uuid, text, timestamptz),
  public.extend_checkout(uuid, timestamptz),
  public.return_asset(uuid, text, text)
from public, anon, authenticated, service_role;
grant execute on function
  public.record_lost_item(uuid, text, text, uuid, uuid, text, text, timestamptz),
  public.update_lost_item(uuid, text, text, uuid, text, text),
  public.return_lost_item(uuid, text, text),
  public.dispose_lost_item(uuid, text, text),
  public.reopen_lost_item(uuid),
  public.set_lost_found_settings(uuid, integer),
  public.lost_item_details(uuid),
  public.set_asset_lending(uuid, boolean, integer),
  public.lending_list(uuid),
  public.checkout_desk(uuid),
  public.check_out_asset(uuid, text, text, uuid, text, timestamptz),
  public.extend_checkout(uuid, timestamptz),
  public.return_asset(uuid, text, text)
to authenticated, service_role;

-- ===========================================================================
-- Retention: closed items and finished loans, kept a year unless the organization says otherwise
-- ===========================================================================
-- The keep period counts from the day of the find or the loan (so a legal hold over a range of dates
-- covers what happened in it), but nothing goes in the first 30 days after it was closed: that is
-- when someone asks who collected the ring they lost.
insert into private.retention_registry (record_type, label, root_table, ts_column, module_key, floor_days, default_days,
                                        archivable, configurable, location_mode, filter_sql, drop_columns, sort_order)
values
  ('lost_items', 'Lost and found', 'lost_items', 'found_at', 'lost_found', 30, 365, true, true, 'required',
   $q$x.status <> 'held' and x.closed_at < now() - interval '30 days'$q$, '{returned_to,closing_note,earlier_closings}', 120),
  ('asset_checkouts', 'Equipment loans', 'asset_checkouts', 'checked_out_at', 'checkout', 30, 365, true, true, 'required',
   $q$x.returned_at < now() - interval '30 days'$q$, '{borrower_name,borrower_contact,return_note}', 130);

-- The hold guard of every archivable table (20261222000100 made the others in a loop).
create trigger zz_legal_hold before delete on public.lost_items for each row
  execute function private.tg_legal_hold_guard('lost_items');
create trigger zz_legal_hold before delete on public.asset_checkouts for each row
  execute function private.tg_legal_hold_guard('asset_checkouts');

-- ===========================================================================
-- Admin home: two counts at the end (the columns change, so the function is dropped first)
-- ===========================================================================
-- HOT SPOT: carries the 23 columns of 20261225000300 as written there, and these two: 25.
drop function public.admin_attention(uuid);
create function public.admin_attention(p_location_id uuid)
 RETURNS TABLE(overdue_tasks bigint, uncovered_shifts_48h bigint, missed_checklists_today bigint, open_checklists_now bigint, incidents_waiting bigint, accidents_waiting bigint, pending_time_off bigint, pending_swaps_and_claims bigint, handoffs_unread_by_me bigint, over_capacity_today bigint, coverage_gaps_48h bigint, open_urgent_requests bigint, overdue_work_orders bigint, no_shows_today bigint, open_punches_over_16h bigint, audit_destruction_pending bigint, qualifications_expiring_30d bigint, documents_expiring_30d bigint, overdue_invoices bigint, unpriced_bookings bigint, import_sources_failing bigint, out_of_range_readings_today bigint, missed_readings_today bigint,
               lost_items_past_hold bigint, checkouts_overdue bigint)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_l public.locations%rowtype;
  v_org uuid;
  v_me uuid;
  v_day_start timestamptz;
  v_day_end timestamptz;
  v_now timestamptz := now();
  v_org_today date;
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
  v_org_today := private.organization_today(v_org);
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
    -- Phase 7 (records lane): audit log deletions waiting for approval (organization-wide; the same
    -- count at every location), qualifications and documents running out in the next 30 days.
    case when public.has_permission(v_org, null, 'audit_log', 'admin') then
      (select count(*) from public.audit_destructions d
       where d.organization_id = v_org and d.status = 'pending') end,
    case when public.has_permission(v_org, v_l.id, 'certifications', 'admin') then
      (select count(*) from public.person_qualifications x
       join public.qualifications q on q.id = x.qualification_id and q.organization_id = x.organization_id
       join public.people p on p.id = x.person_id and p.organization_id = x.organization_id
       where x.organization_id = v_org
         and x.expires_on between v_org_today and v_org_today + 30
         and q.archived_at is null and p.archived_at is null
         and private.person_is_active_member(v_org, x.person_id)
         and exists (select 1 from public.role_assignments ra
                     where ra.organization_id = v_org and ra.person_id = x.person_id and ra.location_id = v_l.id)) end,
    case when public.has_permission(v_org, v_l.id, 'documents', 'admin') then
      (select count(*) from public.documents d
       where d.organization_id = v_org and d.location_id = v_l.id and d.archived_at is null
         and d.expires_on <= private.document_today(v_org, v_l.id) + 30) end,
    -- Billing (20261223000100, as written there): issued invoices past their due day, and confirmed
    -- bookings with a charge but no price and no live invoice line (billing view at the location).
    case when public.has_permission(v_org, v_l.id, 'billing', 'view') then
      (select count(*) from public.invoices i
       where i.organization_id = v_org and i.location_id = v_l.id and i.status in ('issued', 'partially_paid')
         and i.due_on < (v_now at time zone v_l.timezone)::date) end,
    case when public.has_permission(v_org, v_l.id, 'billing', 'view') then
      (select count(*) from public.booking_charges c
       join public.bookings b on b.id = c.booking_id and b.organization_id = c.organization_id
       where c.organization_id = v_org and c.location_id = v_l.id and c.amount_cents is null and b.status = 'confirmed'
         and not exists (select 1 from public.invoice_lines l where l.booking_id = c.booking_id and l.live)) end,
    -- Lane 10 (20261224000100, as written there): sources that failed, were refused or went stale
    -- (facility_schedule admin at the location).
    case when public.has_permission(v_org, v_l.id, 'facility_schedule', 'admin') then
      (select count(*) from public.schedule_import_sources s
       where s.organization_id = v_org and s.location_id = v_l.id and s.status <> 'archived'
         and (s.last_status in ('failed', 'refused') or private.import_source_stale(s.provider, s.last_synced_at))) end,
    -- Phase 11 (20261225000300): readings out of range today and not corrected, missed readings today
    -- that no reading covers yet (readings admin at the location).
    case when public.has_permission(v_org, v_l.id, 'readings', 'admin') then
      (select count(*) from public.readings r
       where r.organization_id = v_org and r.location_id = v_l.id and r.taken_at >= v_day_start
         and r.taken_at < v_day_end and r.out_of_range
         and not exists (select 1 from public.readings c
                         where c.corrects_reading_id = r.id and c.organization_id = r.organization_id
                           and c.location_id = r.location_id)) end,
    case when public.has_permission(v_org, v_l.id, 'readings', 'admin') then
      (select count(*) from public.reading_missed_slots m
       join public.reading_types t on t.id = m.reading_type_id and t.organization_id = m.organization_id
       where m.organization_id = v_org and m.location_id = v_l.id and m.slot_at >= v_day_start and m.slot_at < v_day_end
         and t.status = 'active' and t.archived_at is null
         and not private.reading_slot_covered(t.id, t.organization_id, m.slot_at, t.grace_minutes)) end,
    -- Phase 15 (20261227000400): found items past their holding time (lost_found admin), equipment on
    -- loan past its due time (checkout admin).
    case when public.has_permission(v_org, v_l.id, 'lost_found', 'admin') then
      (select count(*) from public.lost_items i
       where i.organization_id = v_org and i.location_id = v_l.id and i.status = 'held'
         and i.found_at < v_now - make_interval(days => private.lost_item_hold_days(v_l.id))) end,
    case when public.has_permission(v_org, v_l.id, 'checkout', 'admin') then
      (select count(*) from public.asset_checkouts c
       where c.organization_id = v_org and c.location_id = v_l.id and c.returned_at is null and c.due_at < v_now) end;
end;
$function$;
revoke all on function public.admin_attention(uuid) from public, anon, authenticated, service_role;
grant execute on function public.admin_attention(uuid) to authenticated, service_role;
