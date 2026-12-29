-- The RinkReports add-on, Rec Reports half (ADR-0010, accepted by Kelly on Dec 29, 2026; roadmap
-- Phase 12). Links one RinkReports Pro rink to one Rec Reports location. RinkReports Pro is not
-- changed by this migration and is never read from here: everything that crosses goes through the
-- narrow contract in docs/plans/rink-link.md, version 1.
--
-- What it adds:
--   * the add-on switch per organization (rink_addon_grants), which only a platform admin turns on;
--   * links (rink_links): pending until a RinkReports manager confirms, then active, then ended.
--     One live link per location and one per rink (partial unique indexes);
--   * the two link secrets (private.rink_link_secrets): the one Rec Reports sends, and the sha256 of
--     the one it checks. No API role can read the table; secrets are never returned, logged or audited;
--   * one-time passes (private.rink_passes): 256 random bits, 60 seconds, one use, only the sha256
--     kept, tied to the link, the person, the tile, their rink level and the sha256 of the phone's
--     one-time value; and person references made for each link (private.rink_person_refs), so
--     RinkReports never sees a Rec Reports id or email;
--   * latest counts (rink_link_counts) and rink alerts (rink_alerts, the id from RinkReports unique
--     per link, so none is handled twice). Counts and dates only; no reading, name, note or typed text;
--   * the module rink_modules (view, edit, admin). Off at a location, or the add-on withdrawn, hides
--     everything and makes and swaps no pass;
--   * rink_alert.received (one per new alert, at most private.max_rink_alerts_per_hour() per link,
--     the rest recorded with events_capped), which the drain turns into a notification and, for the
--     kinds an admin chose, a work order (work_orders.source 'rink_alert', one per alert);
--   * the fifteenth job, /api/cron/rink-link, every 5 minutes.
--
-- anon gets EXECUTE on ONE more function, public.rink_pass_swap: the RinkReports server swaps a pass
-- there with its link secret (the route is /api/rink-link/v1/swap). The secret is checked first and
-- answers are rate limited per link; every failure is the same null.
--
-- HOT SPOTS restated here as the union of every lane: private.write_limits() (the 74 rows of
-- 20261227000400 plus rink_link_admin and rink_pass: 76) and private.install_job_schedule() (the 14
-- jobs of 20261225000300 plus rec-reports-rink-link: 15). admin_attention is not changed.
--
-- Load after 20261227000700 (the six migrations of the Dec 27 stack first). Then run
-- select private.install_job_schedule(); once in the SQL Editor of Rec Reports Live.

-- ===========================================================================
-- Limits and constants
-- ===========================================================================
-- HOT SPOT: every migration that adds a limit replaces this wholesale.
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
    ('quick_setup',     10,   3600),  -- apply_quick_setup: 10 per hour
    -- RinkReports add-on (20261228000100)
    ('rink_link_admin', 30,   3600),  -- set_rink_addon, start_rink_link, end_rink_link, set_rink_alert_work_orders: 30 per hour
    ('rink_pass',       60,   600)    -- issue_rink_pass: 60 per 10 minutes
$function$;

-- The fixed lists of the contract (docs/plans/rink-link.md). A tile is one of the five rink modules.
create function private.rink_tiles()
returns text[] language sql immutable set search_path = ''
as $$ select array['refrigeration', 'air_quality', 'ice_operations', 'ice_depth', 'dasher_boards'] $$;
create function private.rink_alert_kinds()
returns text[] language sql immutable set search_path = ''
as $$ select array['reading_out_of_range', 'log_missed', 'check_failed', 'alarm', 'equipment_problem'] $$;
-- How long a pass works, in seconds.
create function private.rink_pass_seconds()
returns integer language sql immutable set search_path = '' as $$ select 60 $$;
-- A session RinkReports makes from a pass lasts at most 12 hours, so a request to end sessions is
-- sent for 13 hours (an hour more), then dropped.
create function private.rink_session_hours()
returns integer language sql immutable set search_path = '' as $$ select 13 $$;
-- rink_alert.received events per link and hour; the rest are kept with events_capped.
create function private.max_rink_alerts_per_hour()
returns integer language sql immutable set search_path = '' as $$ select 60 $$;
-- At most this many alerts in one answer.
create function private.max_rink_alerts_per_answer()
returns integer language sql immutable set search_path = '' as $$ select 200 $$;
-- A link nobody at RinkReports confirmed in this many days ends by itself.
create function private.rink_pending_days()
returns integer language sql immutable set search_path = '' as $$ select 7 $$;
-- rink_pass_swap answers per link: at most this many in this many seconds.
create function private.rink_swap_rate()
returns table (max_hits integer, window_seconds integer) language sql immutable set search_path = ''
as $$ values (600, 60) $$;
-- An opaque value of the contract: 43 characters of base64url (32 random bytes).
create function private.is_rink_token(p text)
returns boolean language sql immutable set search_path = ''
as $$ select p is not null and p ~ '^[A-Za-z0-9_-]{43}$' $$;

revoke all on function
  private.rink_tiles(),
  private.rink_alert_kinds(),
  private.rink_pass_seconds(),
  private.rink_session_hours(),
  private.max_rink_alerts_per_hour(),
  private.max_rink_alerts_per_answer(),
  private.rink_pending_days(),
  private.rink_swap_rate(),
  private.is_rink_token(text)
from public, anon, authenticated;

-- ===========================================================================
-- The module and its seeded defaults
-- ===========================================================================
-- view: see the rink tiles and counts; edit: also get rink alerts; admin: rink manager in
-- RinkReports, the link settings here, and two-step sign-in before a pass is made.
insert into public.modules (key, name, sort_order) values ('rink_modules', 'RinkReports rink modules', 178);

insert into public.role_default_permissions (role_id, module_key, level)
select r.id, 'rink_modules', v.level::public.permission_level
from public.roles r
join (values ('super_admin', 'admin'), ('admin', 'admin'), ('manager', 'admin'), ('staff', 'edit')) v (role_key, level)
  on v.role_key = r.key
where r.organization_id is null;

-- ===========================================================================
-- Tables
-- ===========================================================================

-- rink_addon_grants: the paid add-on, allowed per organization by a platform admin ------------
create table public.rink_addon_grants (
  organization_id uuid primary key references public.organizations (id) on delete cascade,
  allowed boolean not null default false,
  allowed_at timestamptz,
  withdrawn_at timestamptz,
  changed_by_user_id uuid,                  -- the platform admin's login (not a person)
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint rink_addon_grants_allowed check (not allowed or allowed_at is not null)
);

-- rink_links -----------------------------------------------------------------------------
create table public.rink_links (
  id uuid primary key,                      -- made by the app before pairing (the contract's rec_link_id)
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  state text not null default 'pending' check (state in ('pending', 'active', 'ended')),
  rink_ref text not null check (rink_ref ~ '^[A-Za-z0-9_-]{1,64}$'),   -- RinkReports' id for the rink
  rink_name text not null check (char_length(rink_name) between 1 and 200 and rink_name = btrim(rink_name)
                                 and rink_name !~ '[[:cntrl:]]'),
  linked_by_person_id uuid,
  rink_confirmed_at timestamptz,            -- when RinkReports said a manager there confirmed
  work_order_kinds text[] not null default '{}'
    check (work_order_kinds <@ private.rink_alert_kinds() and array_position(work_order_kinds, null) is null),
  ended_at timestamptz,
  ended_by_person_id uuid,
  ended_reason text check (ended_reason is null or ended_reason in
                             ('admin', 'add_on_withdrawn', 'rinkreports', 'not_confirmed')),
  rink_told_at timestamptz,                 -- RinkReports confirmed the end; the secrets are gone
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (id, organization_id, location_id),
  constraint rink_links_active check (state <> 'active' or rink_confirmed_at is not null),
  constraint rink_links_ended check ((state = 'ended') = (ended_at is not null) and (ended_at is null) = (ended_reason is null)),
  constraint rink_links_told check (rink_told_at is null or state = 'ended'),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (linked_by_person_id, organization_id) references public.people (id, organization_id),
  foreign key (ended_by_person_id, organization_id) references public.people (id, organization_id)
);
-- One location to one rink and one rink to one location, while the link is live.
create unique index rink_links_live_location_key on public.rink_links (location_id) where state <> 'ended';
create unique index rink_links_live_rink_key on public.rink_links (rink_ref) where state <> 'ended';
create index rink_links_org_idx on public.rink_links (organization_id, location_id);
create index rink_links_linked_by_idx on public.rink_links (linked_by_person_id, organization_id);
create index rink_links_ended_by_idx on public.rink_links (ended_by_person_id, organization_id);

-- rink_link_counts: the latest counts per rink module -------------------------------------
create table public.rink_link_counts (
  link_id uuid not null,
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  module text not null check (module = any (private.rink_tiles())),
  needs_attention integer not null check (needs_attention between 0 and 100000),
  missed_logs integer not null check (missed_logs between 0 and 100000),
  received_at timestamptz not null default now(),   -- when this number last changed
  primary key (link_id, module),
  foreign key (link_id, organization_id, location_id) references public.rink_links (id, organization_id, location_id)
    on delete cascade
);
create index rink_link_counts_org_idx on public.rink_link_counts (organization_id, location_id);
create index rink_link_counts_link_idx on public.rink_link_counts (link_id, organization_id, location_id);

-- rink_alerts -----------------------------------------------------------------------------
create table public.rink_alerts (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  link_id uuid not null,
  remote_id text not null check (remote_id ~ '^[A-Za-z0-9_-]{1,64}$'),
  kind text not null check (kind = any (private.rink_alert_kinds())),
  module text not null check (module = any (private.rink_tiles())),
  tile text not null check (tile = any (private.rink_tiles())),
  occurred_at timestamptz not null,
  received_at timestamptz not null default now(),
  event_id uuid,                            -- the rink_alert.received event (not a reference)
  events_capped boolean not null default false,
  unique (id, organization_id),
  unique (id, organization_id, location_id),
  unique (link_id, remote_id),
  constraint rink_alerts_event check (not (events_capped and event_id is not null)),
  foreign key (link_id, organization_id, location_id) references public.rink_links (id, organization_id, location_id)
);
create index rink_alerts_org_idx on public.rink_alerts (organization_id, location_id, received_at desc);
create index rink_alerts_link_idx on public.rink_alerts (link_id, organization_id, location_id);
create index rink_alerts_link_recent_idx on public.rink_alerts (link_id, received_at) where event_id is not null;

-- No timestamp column accepts +/-infinity (000600 rule).
alter table public.rink_addon_grants
  add constraint finite_allowed_at check (allowed_at is null or isfinite(allowed_at)),
  add constraint finite_withdrawn_at check (withdrawn_at is null or isfinite(withdrawn_at)),
  add constraint finite_created_at check (created_at is null or isfinite(created_at)),
  add constraint finite_updated_at check (updated_at is null or isfinite(updated_at));
alter table public.rink_links
  add constraint finite_rink_confirmed_at check (rink_confirmed_at is null or isfinite(rink_confirmed_at)),
  add constraint finite_ended_at check (ended_at is null or isfinite(ended_at)),
  add constraint finite_rink_told_at check (rink_told_at is null or isfinite(rink_told_at)),
  add constraint finite_created_at check (created_at is null or isfinite(created_at)),
  add constraint finite_updated_at check (updated_at is null or isfinite(updated_at));
alter table public.rink_link_counts
  add constraint finite_received_at check (received_at is null or isfinite(received_at));
alter table public.rink_alerts
  add constraint finite_occurred_at check (occurred_at is null or isfinite(occurred_at)),
  add constraint finite_received_at check (received_at is null or isfinite(received_at));

create trigger rink_addon_grants_timestamps before insert or update on public.rink_addon_grants
  for each row execute function private.tg_set_timestamps();
create trigger rink_links_timestamps before insert or update on public.rink_links
  for each row execute function private.tg_set_timestamps();
create trigger rink_links_immutable before update on public.rink_links
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'rink_ref',
                                                             'linked_by_person_id', 'created_at');
create trigger rink_addon_grants_immutable before update on public.rink_addon_grants
  for each row execute function private.tg_immutable_columns('organization_id', 'created_at');
create trigger rink_link_counts_immutable before update on public.rink_link_counts
  for each row execute function private.tg_immutable_columns('link_id', 'organization_id', 'location_id', 'module');
create trigger rink_alerts_immutable before update on public.rink_alerts
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'link_id',
                                                             'remote_id', 'kind', 'module', 'tile', 'occurred_at',
                                                             'received_at');

-- Every table is audited (000_catalog_guards). Counts are written only when a number changes, so
-- the audit log does not grow every 15 minutes.
do $$
begin
  perform private.enable_audit('public.rink_addon_grants', 'organization_id');
  perform private.enable_audit('public.rink_links', 'id');
  perform private.enable_audit('public.rink_link_counts', 'link_id');
  perform private.enable_audit('public.rink_alerts', 'id');
end;
$$;

-- private tables: no API role has any privilege, RLS on with no policy -----------------------
create table private.rink_link_secrets (
  link_id uuid primary key,
  organization_id uuid not null,
  send_secret text not null check (private.is_rink_token(send_secret)),       -- Rec Reports -> RinkReports
  check_hash bytea not null check (octet_length(check_hash) = 32),             -- sha256 of RinkReports -> Rec Reports
  updated_at timestamptz not null default now(),
  foreign key (link_id, organization_id) references public.rink_links (id, organization_id) on delete cascade
);
create unique index rink_link_secrets_check_key on private.rink_link_secrets (check_hash);

create table private.rink_person_refs (
  link_id uuid not null,
  person_id uuid not null,
  organization_id uuid not null,
  person_ref uuid not null unique default gen_random_uuid(),   -- what RinkReports knows the person by
  first_pass_at timestamptz not null default now(),
  last_pass_at timestamptz not null default now(),
  end_before timestamptz,                   -- sessions made before this must end (sign-out)
  primary key (link_id, person_id),
  foreign key (link_id, organization_id) references public.rink_links (id, organization_id) on delete cascade,
  foreign key (person_id, organization_id) references public.people (id, organization_id) on delete cascade
);
create index rink_person_refs_person_idx on private.rink_person_refs (person_id, organization_id);

create table private.rink_passes (
  pass_hash bytea primary key check (octet_length(pass_hash) = 32),
  link_id uuid not null,
  organization_id uuid not null,
  person_id uuid not null,
  tile text not null check (tile = any (private.rink_tiles())),
  level public.permission_level not null,   -- the person's rink level when it was made
  aal2 boolean not null,                    -- whether that session had passed two-step sign-in
  nonce_hash bytea not null check (octet_length(nonce_hash) = 32),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  used_at timestamptz,
  foreign key (link_id, organization_id) references public.rink_links (id, organization_id) on delete cascade,
  foreign key (person_id, organization_id) references public.people (id, organization_id) on delete cascade
);
-- How the job's calls are going, per link. Changes every 5 minutes, so it is kept out of the audited
-- public tables; the app reads it through rink_link_health().
create table private.rink_link_health (
  link_id uuid primary key,
  organization_id uuid not null,
  last_answer_at timestamptz,               -- the last good answer from RinkReports
  last_error text check (last_error is null or last_error in
                           ('not_set_up', 'network', 'timeout', 'refused', 'bad_answer', 'http')),
  last_error_at timestamptz,
  counts_as_of timestamptz,                 -- RinkReports' time of the counts in rink_link_counts
  counts_received_at timestamptz,           -- when they last arrived (the numbers may not have changed)
  check (last_answer_at is null or isfinite(last_answer_at)),
  check (last_error_at is null or isfinite(last_error_at)),
  check (counts_as_of is null or isfinite(counts_as_of)),
  check (counts_received_at is null or isfinite(counts_received_at)),
  foreign key (link_id, organization_id) references public.rink_links (id, organization_id) on delete cascade
);

create index rink_passes_expires_idx on private.rink_passes (expires_at);
create index rink_passes_person_idx on private.rink_passes (person_id, organization_id);

alter table private.rink_link_secrets enable row level security;
alter table private.rink_person_refs enable row level security;
alter table private.rink_passes enable row level security;
alter table private.rink_link_health enable row level security;
revoke all on table private.rink_link_secrets, private.rink_person_refs, private.rink_passes, private.rink_link_health
  from public, anon, authenticated, service_role;

-- ===========================================================================
-- Helpers
-- ===========================================================================
create function private.rink_addon_allowed(p_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((select g.allowed from public.rink_addon_grants g where g.organization_id = p_organization_id), false)
$$;
revoke all on function private.rink_addon_allowed(uuid) from public, anon, authenticated;
grant execute on function private.rink_addon_allowed(uuid) to authenticated;

-- Ends a live link: tiles, counts and passes stop at once. The secrets stay until RinkReports has
-- been told (the job sends state 'ended'), except when RinkReports itself ended it.
create function private.end_rink_link_row(p_link_id uuid, p_reason text, p_person_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  update public.rink_links k
  set state = 'ended', ended_at = now(), ended_reason = p_reason, ended_by_person_id = p_person_id,
      rink_told_at = case when p_reason = 'rinkreports' then now() else null end
  where k.id = p_link_id and k.state <> 'ended';
  if p_reason = 'rinkreports' then
    delete from private.rink_link_secrets s where s.link_id = p_link_id;
  end if;
  -- No pass made for the link works any more.
  delete from private.rink_passes p where p.link_id = p_link_id and p.used_at is null;
end;
$$;
revoke all on function private.end_rink_link_row(uuid, text, uuid) from public, anon, authenticated;

-- The signed-in caller as a rink_modules admin for the whole organization, with two-step sign-in.
create function private.assert_rink_org_admin(p_organization_id uuid)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_me uuid;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if public.has_permission(p_organization_id, null, 'rink_modules', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if not private.session_is_aal2() then
    raise exception 'two-step sign-in is required for this' using errcode = 'insufficient_privilege',
      detail = 'aal2_required';
  end if;
  v_me := public.current_person_id(p_organization_id);
  return v_me;
end;
$$;
revoke all on function private.assert_rink_org_admin(uuid) from public, anon, authenticated;

-- ===========================================================================
-- RLS
-- ===========================================================================
alter table public.rink_addon_grants enable row level security;
alter table public.rink_links enable row level security;
alter table public.rink_link_counts enable row level security;
alter table public.rink_alerts enable row level security;

-- An organization's members see whether the add-on is allowed; platform admins see every row.
create policy rink_addon_grants_select on public.rink_addon_grants for select to authenticated
  using (organization_id in (select public.auth_org_ids()) or public.is_platform_admin());
-- With the add-on withdrawn nothing about rinks shows (platform admins excepted).
create policy rink_links_select on public.rink_links for select to authenticated
  using ((private.rink_addon_allowed(organization_id)
          and public.has_permission(organization_id, location_id, 'rink_modules', 'view'))
         or public.is_platform_admin());
create policy rink_link_counts_select on public.rink_link_counts for select to authenticated
  using (private.rink_addon_allowed(organization_id)
         and public.has_permission(organization_id, location_id, 'rink_modules', 'view'));
create policy rink_alerts_select on public.rink_alerts for select to authenticated
  using (private.rink_addon_allowed(organization_id)
         and public.has_permission(organization_id, location_id, 'rink_modules', 'view'));

revoke all on table public.rink_addon_grants, public.rink_links, public.rink_link_counts, public.rink_alerts
  from public, anon, authenticated, service_role;
grant select on table public.rink_addon_grants, public.rink_links, public.rink_link_counts, public.rink_alerts
  to authenticated;

-- ===========================================================================
-- The add-on switch (platform admins)
-- ===========================================================================
-- Allows or withdraws the add-on for an organization. Withdrawing ends every live link at once.
create function public.set_rink_addon(p_organization_id uuid, p_allowed boolean)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_k record;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if public.is_platform_admin() is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('rink_link_admin');
  if p_allowed is null then
    raise exception 'choose on or off' using errcode = 'invalid_parameter_value';
  end if;
  if not exists (select 1 from public.organizations o where o.id = p_organization_id) then
    raise exception 'unknown organization' using errcode = 'invalid_parameter_value';
  end if;
  insert into public.rink_addon_grants as g (organization_id, allowed, allowed_at, withdrawn_at, changed_by_user_id)
  values (p_organization_id, p_allowed, case when p_allowed then now() end, case when not p_allowed then now() end,
          (select auth.uid()))
  on conflict (organization_id) do update
    set allowed = excluded.allowed,
        allowed_at = case when excluded.allowed and not g.allowed then now() else g.allowed_at end,
        withdrawn_at = case when not excluded.allowed and g.allowed then now() else g.withdrawn_at end,
        changed_by_user_id = excluded.changed_by_user_id
    where g.allowed is distinct from excluded.allowed;
  if not p_allowed then
    for v_k in select k.id from public.rink_links k
               where k.organization_id = p_organization_id and k.state <> 'ended' for update
    loop
      perform private.end_rink_link_row(v_k.id, 'add_on_withdrawn', null);
    end loop;
  end if;
end;
$$;

-- ===========================================================================
-- Linking and unlinking (organization admins with two-step sign-in)
-- ===========================================================================
-- Whether the caller may link a rink to this location now (the app asks before it calls
-- RinkReports with a pairing code). Never raises.
create function public.can_link_rink(p_location_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.locations l
    where l.id = p_location_id and l.archived_at is null
      and (select auth.uid()) is not null
      and private.session_is_aal2()
      and private.rink_addon_allowed(l.organization_id)
      and private.module_enabled_at(l.id, 'rink_modules')
      and coalesce(public.has_permission(l.organization_id, null, 'rink_modules', 'admin'), false)
      and not exists (select 1 from public.rink_links k where k.location_id = l.id and k.state <> 'ended'))
$$;

-- Records a pairing RinkReports accepted (its claim answer): the rink, its name, the secret Rec
-- Reports sends (made by the app) and the secret RinkReports sends (only its sha256 is kept). The
-- link stays pending until a RinkReports manager confirms it there. Returns the link id.
create function public.start_rink_link(
  p_link_id uuid, p_location_id uuid, p_rink_ref text, p_rink_name text, p_send_secret text, p_check_secret text)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_me uuid;
  v_name text := btrim(p_rink_name);
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := private.assert_rink_org_admin(v_l.organization_id);
  perform private.enforce_write_limit('rink_link_admin');
  if not private.rink_addon_allowed(v_l.organization_id) then
    raise exception 'the RinkReports add-on is not turned on for this organization' using errcode = 'P0001',
      detail = 'rink_addon_off';
  end if;
  if v_l.archived_at is not null or not private.module_enabled_at(v_l.id, 'rink_modules') then
    raise exception 'RinkReports is turned off at this location' using errcode = 'P0001', detail = 'rink_module_off';
  end if;
  if p_link_id is null or p_rink_ref is null or p_rink_ref !~ '^[A-Za-z0-9_-]{1,64}$'
     or v_name is null or char_length(v_name) not between 1 and 200 or v_name ~ '[[:cntrl:]]'
     or not private.is_rink_token(p_send_secret) or not private.is_rink_token(p_check_secret)
     or p_send_secret = p_check_secret then
    raise exception 'RinkReports sent an answer that is not valid' using errcode = 'invalid_parameter_value';
  end if;
  -- One at a time per location and per rink, so a double press meets the first one.
  perform pg_advisory_xact_lock(hashtextextended('rink_link_location:' || v_l.id::text, 0));
  perform pg_advisory_xact_lock(hashtextextended('rink_link_rink:' || p_rink_ref, 0));
  if exists (select 1 from public.rink_links k where k.location_id = v_l.id and k.state <> 'ended') then
    raise exception 'this location is already linked to a rink' using errcode = 'P0001', detail = 'rink_location_linked';
  end if;
  if exists (select 1 from public.rink_links k where k.rink_ref = p_rink_ref and k.state <> 'ended') then
    raise exception 'that rink is already linked to a location' using errcode = 'P0001', detail = 'rink_already_linked';
  end if;
  insert into public.rink_links (id, organization_id, location_id, state, rink_ref, rink_name, linked_by_person_id)
  values (p_link_id, v_l.organization_id, v_l.id, 'pending', p_rink_ref, v_name, v_me);
  insert into private.rink_link_secrets (link_id, organization_id, send_secret, check_hash)
  values (p_link_id, v_l.organization_id, p_send_secret, pg_catalog.sha256(convert_to(p_check_secret, 'UTF8')));
  insert into private.rink_link_health (link_id, organization_id) values (p_link_id, v_l.organization_id);
  return p_link_id;
end;
$$;

-- Ends a link now. A rink_modules admin of the organization or of the location (unlinking is the
-- safe direction, so the location's admin may do it too).
create function public.end_rink_link(p_link_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_k public.rink_links%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_k from public.rink_links k where k.id = p_link_id for update;
  if not found or public.has_permission(v_k.organization_id, v_k.location_id, 'rink_modules', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('rink_link_admin');
  if v_k.state = 'ended' then
    return;
  end if;
  perform private.end_rink_link_row(v_k.id, 'admin', public.current_person_id(v_k.organization_id));
end;
$$;

-- Which rink alert kinds also open a work order at the location (empty: none).
create function public.set_rink_alert_work_orders(p_link_id uuid, p_kinds text[])
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_k public.rink_links%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_k from public.rink_links k where k.id = p_link_id for update;
  if not found or public.has_permission(v_k.organization_id, v_k.location_id, 'rink_modules', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('rink_link_admin');
  if p_kinds is null or array_position(p_kinds, null) is not null or not (p_kinds <@ private.rink_alert_kinds()) then
    raise exception 'choose kinds from the list' using errcode = 'invalid_parameter_value';
  end if;
  if v_k.state = 'ended' then
    raise exception 'this link has ended' using errcode = 'P0001', detail = 'rink_link_ended';
  end if;
  update public.rink_links k
  set work_order_kinds = (select coalesce(array_agg(distinct x order by x), '{}') from unnest(p_kinds) x)
  where k.id = v_k.id;
end;
$$;

-- ===========================================================================
-- One-time passes
-- ===========================================================================
-- Makes a pass for the caller to open one rink tile. Only while the add-on is allowed, the link is
-- active, the location is not archived and rink_modules is on there, and the caller has at least
-- rink_modules view at the location now. The admin level needs two-step sign-in first. Returns the
-- pass (43 characters), the only time it exists outside its sha256. p_nonce is the phone's one-time
-- value from RinkReports' cookie (only its sha256 is kept).
create function public.issue_rink_pass(p_link_id uuid, p_tile text, p_nonce text)
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_k public.rink_links%rowtype;
  v_me uuid;
  v_level public.permission_level;
  v_pass text;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_k from public.rink_links k where k.id = p_link_id;
  if not found then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_k.organization_id);
  v_level := case when v_me is null then null
                  else private.person_effective_level(v_k.organization_id, v_me, v_k.location_id, 'rink_modules') end;
  if v_me is null or v_me not in (select private.my_person_ids()) or coalesce(v_level < 'view', true) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('rink_pass');
  if p_tile is null or not (p_tile = any (private.rink_tiles()))
     or p_nonce is null or p_nonce !~ '^[A-Za-z0-9_-]{22,128}$' then
    raise exception 'that rink link is not valid' using errcode = 'invalid_parameter_value';
  end if;
  if v_k.state <> 'active' or not private.rink_addon_allowed(v_k.organization_id)
     or not private.module_enabled_at(v_k.location_id, 'rink_modules')
     or exists (select 1 from public.locations l where l.id = v_k.location_id and l.archived_at is not null) then
    raise exception 'this rink is not linked right now' using errcode = 'P0001', detail = 'rink_link_off';
  end if;
  if v_level = 'admin' and not private.session_is_aal2() then
    raise exception 'two-step sign-in is required for this' using errcode = 'insufficient_privilege',
      detail = 'aal2_required';
  end if;
  v_pass := rtrim(translate(encode(extensions.gen_random_bytes(32), 'base64'), '+/', '-_'), '=');
  insert into private.rink_passes (pass_hash, link_id, organization_id, person_id, tile, level, aal2, nonce_hash, expires_at)
  values (pg_catalog.sha256(convert_to(v_pass, 'UTF8')), v_k.id, v_k.organization_id, v_me, p_tile, v_level,
          private.session_is_aal2(), pg_catalog.sha256(convert_to(p_nonce, 'UTF8')),
          now() + make_interval(secs => private.rink_pass_seconds()));
  insert into private.rink_person_refs (link_id, person_id, organization_id)
  values (v_k.id, v_me, v_k.organization_id)
  on conflict (link_id, person_id) do update set last_pass_at = now();
  return v_pass;
end;
$$;

-- Sign-out: every session RinkReports made from the caller's passes ends (the job passes it on).
create function public.end_my_rink_sessions()
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  update private.rink_person_refs r set end_before = now()
  where r.person_id in (select private.my_person_ids())
    and r.last_pass_at > now() - make_interval(hours => private.rink_session_hours());
  delete from private.rink_passes p where p.person_id in (select private.my_person_ids()) and p.used_at is null;
end;
$$;

-- What RinkReports' server calls (anon, through /api/rink-link/v1/swap) to swap a pass. Checks the
-- link secret first, then counts the answer against the link's rate limit. A pass is used up the
-- first time it is shown for its link, whatever happens next. Access is checked again now. Null
-- (always the same null) for anything wrong. Otherwise, contract version 1:
--   {"version": 1, "person_ref": uuid, "name": text, "level": "view"|"edit"|"admin",
--    "aal2": bool, "tile": text}
-- The level is never higher than when the pass was made.
create function public.rink_pass_swap(p_link_id uuid, p_secret text, p_pass text, p_nonce text)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_k public.rink_links%rowtype;
  v_p private.rink_passes%rowtype;
  v_rate record;
  v_level public.permission_level;
  v_ref uuid;
  v_name text;
begin
  if p_link_id is null or not private.is_rink_token(p_secret) or not private.is_rink_token(p_pass)
     or p_nonce is null or p_nonce !~ '^[A-Za-z0-9_-]{22,128}$' then
    return null;
  end if;
  select k.* into v_k from public.rink_links k
  join private.rink_link_secrets s on s.link_id = k.id and s.organization_id = k.organization_id
  where k.id = p_link_id and s.check_hash = pg_catalog.sha256(convert_to(p_secret, 'UTF8'));
  if not found then
    return null;
  end if;
  select * into v_rate from private.rink_swap_rate();
  if not public.consume_rate_limit('rink_swap', v_k.id::text, v_rate.max_hits, v_rate.window_seconds) then
    raise exception 'slow down' using errcode = 'PT429', hint = 'Too many passes for this link. Wait a minute.';
  end if;
  update private.rink_passes p set used_at = now()
  where p.pass_hash = pg_catalog.sha256(convert_to(p_pass, 'UTF8')) and p.link_id = v_k.id and p.used_at is null
  returning * into v_p;
  if not found or v_p.expires_at <= now()
     or v_p.nonce_hash <> pg_catalog.sha256(convert_to(p_nonce, 'UTF8')) then
    return null;
  end if;
  if v_k.state <> 'active' or not private.rink_addon_allowed(v_k.organization_id)
     or not private.module_enabled_at(v_k.location_id, 'rink_modules')
     or exists (select 1 from public.locations l where l.id = v_k.location_id and l.archived_at is not null)
     or not private.person_is_active_member(v_k.organization_id, v_p.person_id) then
    return null;
  end if;
  v_level := private.person_effective_level(v_k.organization_id, v_p.person_id, v_k.location_id, 'rink_modules');
  if v_level is null or v_level < 'view' then
    return null;
  end if;
  v_level := least(v_level, v_p.level);
  if v_level = 'admin' and not v_p.aal2 then
    v_level := 'edit';
  end if;
  select r.person_ref into v_ref from private.rink_person_refs r
  where r.link_id = v_k.id and r.person_id = v_p.person_id;
  select btrim(coalesce(nullif(btrim(p.preferred_name), ''), btrim(p.first_name)) || ' ' || btrim(p.last_name))
  into v_name from public.people p where p.id = v_p.person_id and p.organization_id = v_k.organization_id;
  if v_ref is null or v_name is null then
    return null;
  end if;
  return jsonb_build_object('version', 1, 'person_ref', v_ref, 'name', left(v_name, 200), 'level', v_level::text,
                            'aal2', v_p.aal2, 'tile', v_p.tile);
end;
$$;

-- ===========================================================================
-- Rink alerts open work orders (maintenance's side of the hook)
-- ===========================================================================
alter table public.work_orders drop constraint work_orders_source_check;
alter table public.work_orders
  add constraint work_orders_source_check check (source in ('request', 'checklist', 'preventive', 'manual', 'rink_alert')),
  add column source_rink_alert_id uuid,
  add constraint work_orders_source_rink_alert_key unique (source_rink_alert_id),
  add constraint work_orders_source_rink_alert check ((source = 'rink_alert') = (source_rink_alert_id is not null)),
  add constraint work_orders_source_rink_alert_fk foreign key (source_rink_alert_id, organization_id, location_id)
    references public.rink_alerts (id, organization_id, location_id);
create index work_orders_source_rink_alert_idx on public.work_orders (source_rink_alert_id, organization_id, location_id)
  where source_rink_alert_id is not null;

-- The plain title of a rink alert: fixed words only, never anything RinkReports typed.
create function private.rink_alert_title(p_kind text, p_module text)
returns text
language sql
immutable
set search_path = ''
as $$
  select (case p_module
            when 'refrigeration' then 'Refrigeration'
            when 'air_quality' then 'Air quality'
            when 'ice_operations' then 'Ice operations'
            when 'ice_depth' then 'Ice depth'
            when 'dasher_boards' then 'Dasher boards'
            else 'Rink' end)
         || ': '
         || (case p_kind
               when 'reading_out_of_range' then 'reading out of range'
               when 'log_missed' then 'log missed'
               when 'check_failed' then 'check failed'
               when 'alarm' then 'alarm'
               when 'equipment_problem' then 'equipment problem'
               else 'alert' end)
$$;
revoke all on function private.rink_alert_title(text, text) from public, anon, authenticated;

-- One work order per rink alert (unique source_rink_alert_id), unassigned, at the link's location,
-- while the alert's kind is one the admin chose, the link is active and maintenance is on there.
-- service_role only. Returns the work order's id (new or existing), or null.
create function public.create_work_order_from_rink_alert(p_event_id uuid)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_e public.outbox_events%rowtype;
  v_a public.rink_alerts%rowtype;
  v_k public.rink_links%rowtype;
  v_w public.work_orders%rowtype;
  v_id uuid;
begin
  perform private.assert_service_caller();
  select * into v_e from public.outbox_events e where e.id = p_event_id;
  if not found or v_e.type <> 'rink_alert.received' or v_e.entity_table <> 'rink_alerts' then
    return null;
  end if;
  select * into v_a from public.rink_alerts a where a.id = v_e.entity_id and a.organization_id = v_e.organization_id;
  if not found then
    return null;
  end if;
  select w.id into v_id from public.work_orders w where w.source_rink_alert_id = v_a.id;
  if v_id is not null then
    return v_id;
  end if;
  select * into v_k from public.rink_links k where k.id = v_a.link_id and k.organization_id = v_a.organization_id;
  if not found or v_k.state <> 'active' or not (v_a.kind = any (v_k.work_order_kinds))
     or not private.rink_addon_allowed(v_a.organization_id)
     or not private.module_enabled_at(v_a.location_id, 'maintenance')
     or not private.module_enabled_at(v_a.location_id, 'rink_modules') then
    return null;
  end if;
  insert into public.work_orders (organization_id, location_id, source, source_rink_alert_id, title, priority)
  values (v_a.organization_id, v_a.location_id, 'rink_alert', v_a.id, private.rink_alert_title(v_a.kind, v_a.module),
          case when v_a.kind = 'alarm' then 'urgent' else 'normal' end)
  on conflict (source_rink_alert_id) do nothing
  returning * into v_w;
  if v_w.id is null then
    select w.id into v_id from public.work_orders w where w.source_rink_alert_id = v_a.id;
    return v_id;
  end if;
  perform private.record_work_order_update(v_w, 'created', null, null, null, 'open', null, null);
  return v_w.id;
end;
$$;

-- ===========================================================================
-- The job (service_role): what to ask RinkReports, and what it answered
-- ===========================================================================
-- Links to call now: pending and active ones, and ended ones RinkReports has not confirmed yet.
-- For each: the secret to send, whether counts are due (none in the last 14 minutes), and the
-- sessions to end: [{"person_ref", "before"}] for people who signed out, or who no longer have
-- rink access there (then "before" is now). Also ends links nobody confirmed in time and drops
-- passes past their time. Never returns a person's id or name.
create function public.worker_rink_links_due(p_limit integer default 50)
returns table (link_id uuid, rink_ref text, state text, send_secret text, want_counts boolean, end_sessions jsonb)
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_k record;
begin
  perform private.assert_service_caller();
  if p_limit is null or p_limit not between 1 and 500 then
    raise exception 'invalid limit' using errcode = 'invalid_parameter_value';
  end if;
  delete from private.rink_passes p where p.expires_at < now() - interval '1 day';
  for v_k in select k.id from public.rink_links k
             where k.state = 'pending' and k.created_at < now() - make_interval(days => private.rink_pending_days())
             for update skip locked
  loop
    perform private.end_rink_link_row(v_k.id, 'not_confirmed', null);
  end loop;

  return query
  select k.id, k.rink_ref, k.state, s.send_secret,
         (k.state = 'active' and coalesce(h.counts_received_at < now() - interval '14 minutes', true)),
         case when k.state <> 'active' then '[]'::jsonb else coalesce((
           select jsonb_agg(jsonb_build_object('person_ref', x.person_ref, 'before', x.before) order by x.person_ref)
           from (
             select r.person_ref,
                    case when coalesce(private.person_effective_level(k.organization_id, r.person_id, k.location_id,
                                                                      'rink_modules') >= 'view', false)
                              and private.person_is_active_member(k.organization_id, r.person_id)
                              and private.rink_addon_allowed(k.organization_id)
                         then r.end_before else now() end as before
             from private.rink_person_refs r
             where r.link_id = k.id
               and r.last_pass_at > now() - make_interval(hours => private.rink_session_hours())
           ) x
           where x.before is not null and x.before > now() - make_interval(hours => private.rink_session_hours())
           limit 1000), '[]'::jsonb) end
  from public.rink_links k
  join private.rink_link_secrets s on s.link_id = k.id and s.organization_id = k.organization_id
  left join private.rink_link_health h on h.link_id = k.id
  where k.state in ('pending', 'active') or (k.state = 'ended' and k.rink_told_at is null)
  order by coalesce(h.last_answer_at, k.created_at), k.id
  limit p_limit;
end;
$$;

-- Records one answer of RinkReports, or one failure (p_error, from the fixed list). Every value is
-- checked again here (the app checks first): counts for known modules only, whole numbers 0 to
-- 100,000; alerts with a known kind, module and tile, an id of the contract's shape and a time
-- within the last 7 days. A link RinkReports confirmed becomes active; one it ended ends; an ended
-- link it confirmed loses its secrets. New alerts of an active link write rink_alert.received once
-- each, at most private.max_rink_alerts_per_hour() per link per hour (the rest events_capped).
-- Returns {"new_alerts": n, "events": n}.
create function public.worker_rink_link_answer(
  p_link_id uuid, p_error text, p_link_state text, p_counts jsonb, p_counts_as_of timestamptz, p_alerts jsonb)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_k public.rink_links%rowtype;
  v_c jsonb;
  v_al jsonb;
  v_id uuid;
  v_event uuid;
  v_sent integer;
  v_new integer := 0;
  v_events integer := 0;
begin
  perform private.assert_service_caller();
  select * into v_k from public.rink_links k where k.id = p_link_id for update;
  if not found then
    return null;
  end if;
  if p_error is not null then
    if p_error not in ('not_set_up', 'network', 'timeout', 'refused', 'bad_answer', 'http') then
      raise exception 'unknown error code' using errcode = 'invalid_parameter_value';
    end if;
    update private.rink_link_health h set last_error = p_error, last_error_at = now() where h.link_id = v_k.id;
    return jsonb_build_object('new_alerts', 0, 'events', 0);
  end if;
  if p_link_state is null or p_link_state not in ('waiting', 'confirmed', 'ended') then
    raise exception 'unknown link state' using errcode = 'invalid_parameter_value';
  end if;

  -- An ended link: RinkReports has been told. Forget the secrets.
  if v_k.state = 'ended' then
    if p_link_state = 'ended' then
      update public.rink_links k set rink_told_at = now() where k.id = v_k.id;
      delete from private.rink_link_secrets s where s.link_id = v_k.id;
    end if;
    return jsonb_build_object('new_alerts', 0, 'events', 0);
  end if;
  if p_link_state = 'ended' then
    perform private.end_rink_link_row(v_k.id, 'rinkreports', null);
    return jsonb_build_object('new_alerts', 0, 'events', 0);
  end if;
  if v_k.state = 'pending' and p_link_state = 'confirmed' then
    update public.rink_links k set state = 'active', rink_confirmed_at = now() where k.id = v_k.id;
    v_k.state := 'active';
  end if;
  update private.rink_link_health h set last_answer_at = now(), last_error = null, last_error_at = null
  where h.link_id = v_k.id;
  if v_k.state <> 'active' then
    return jsonb_build_object('new_alerts', 0, 'events', 0);
  end if;

  -- Counts: all five or none, replacing the earlier ones.
  if p_counts is not null then
    if jsonb_typeof(p_counts) <> 'array' or jsonb_array_length(p_counts) > 5
       or p_counts_as_of is null or not isfinite(p_counts_as_of)
       or p_counts_as_of > now() + interval '5 minutes' or p_counts_as_of < now() - interval '1 day'
       or exists (select 1 from jsonb_array_elements(p_counts) c
                  where jsonb_typeof(c) <> 'object'
                     or (select count(*) from jsonb_object_keys(c)) <> 3
                     or not (c ? 'module' and c ? 'needs_attention' and c ? 'missed_logs')
                     or jsonb_typeof(c -> 'module') <> 'string' or not ((c ->> 'module') = any (private.rink_tiles()))
                     or jsonb_typeof(c -> 'needs_attention') <> 'number' or jsonb_typeof(c -> 'missed_logs') <> 'number'
                     or (c ->> 'needs_attention') !~ '^[0-9]{1,6}$' or (c ->> 'missed_logs') !~ '^[0-9]{1,6}$'
                     or (c ->> 'needs_attention')::integer > 100000 or (c ->> 'missed_logs')::integer > 100000)
       or (select count(distinct c ->> 'module') from jsonb_array_elements(p_counts) c) <> jsonb_array_length(p_counts) then
      raise exception 'counts are not in the expected shape' using errcode = 'invalid_parameter_value';
    end if;
    delete from public.rink_link_counts c
    where c.link_id = v_k.id
      and not exists (select 1 from jsonb_array_elements(p_counts) x where x ->> 'module' = c.module);
    insert into public.rink_link_counts as r (link_id, organization_id, location_id, module, needs_attention, missed_logs)
    select v_k.id, v_k.organization_id, v_k.location_id, c ->> 'module', (c ->> 'needs_attention')::integer,
           (c ->> 'missed_logs')::integer
    from jsonb_array_elements(p_counts) c
    on conflict (link_id, module) do update
      set needs_attention = excluded.needs_attention, missed_logs = excluded.missed_logs, received_at = now()
      where (r.needs_attention, r.missed_logs) is distinct from (excluded.needs_attention, excluded.missed_logs);
    update private.rink_link_health h set counts_as_of = p_counts_as_of, counts_received_at = now()
    where h.link_id = v_k.id;
  end if;

  -- Alerts.
  if p_alerts is not null then
    if jsonb_typeof(p_alerts) <> 'array' or jsonb_array_length(p_alerts) > private.max_rink_alerts_per_answer()
       or exists (select 1 from jsonb_array_elements(p_alerts) a
                  where jsonb_typeof(a) <> 'object'
                     or (select count(*) from jsonb_object_keys(a)) <> 5
                     or not (a ? 'id' and a ? 'kind' and a ? 'module' and a ? 'at' and a ? 'tile')
                     or jsonb_typeof(a -> 'id') <> 'string' or (a ->> 'id') !~ '^[A-Za-z0-9_-]{1,64}$'
                     or jsonb_typeof(a -> 'kind') <> 'string' or not ((a ->> 'kind') = any (private.rink_alert_kinds()))
                     or jsonb_typeof(a -> 'module') <> 'string' or not ((a ->> 'module') = any (private.rink_tiles()))
                     or jsonb_typeof(a -> 'tile') <> 'string' or not ((a ->> 'tile') = any (private.rink_tiles()))
                     or jsonb_typeof(a -> 'at') <> 'string'
                     or (a ->> 'at') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,6})?(Z|[+-][0-9]{2}:[0-9]{2})$') then
      raise exception 'alerts are not in the expected shape' using errcode = 'invalid_parameter_value';
    end if;
    if exists (select 1 from jsonb_array_elements(p_alerts) a
               where (a ->> 'at')::timestamptz > now() + interval '5 minutes'
                  or (a ->> 'at')::timestamptz < now() - interval '7 days') then
      raise exception 'an alert time is out of range' using errcode = 'invalid_parameter_value';
    end if;
    select count(*)::integer into v_sent from public.rink_alerts a
    where a.link_id = v_k.id and a.event_id is not null and a.received_at > now() - interval '1 hour';
    -- The link row is locked (for update above), so answers of one link never race here.
    for v_al in select a from jsonb_array_elements(p_alerts) a order by (a ->> 'at')::timestamptz, a ->> 'id'
    loop
      if exists (select 1 from public.rink_alerts a where a.link_id = v_k.id and a.remote_id = v_al ->> 'id') then
        continue;
      end if;
      v_id := gen_random_uuid();
      v_event := null;
      if v_sent < private.max_rink_alerts_per_hour() then
        v_event := private.emit_event(v_k.organization_id, v_k.location_id, 'rink_alert.received', 'rink_alerts', v_id,
                                      jsonb_build_object('kind', v_al ->> 'kind', 'module', v_al ->> 'module'));
        v_sent := v_sent + 1;
        v_events := v_events + 1;
      end if;
      insert into public.rink_alerts (id, organization_id, location_id, link_id, remote_id, kind, module, tile, occurred_at,
                                      event_id, events_capped)
      values (v_id, v_k.organization_id, v_k.location_id, v_k.id, v_al ->> 'id', v_al ->> 'kind', v_al ->> 'module',
              v_al ->> 'tile', (v_al ->> 'at')::timestamptz, v_event, v_event is null);
      v_new := v_new + 1;
    end loop;
  end if;
  return jsonb_build_object('new_alerts', v_new, 'events', v_events);
end;
$$;

-- Who hears about a rink alert: active members with rink_modules edit or more at the location,
-- while the link is active and the add-on allowed.
create function public.worker_rink_alert_recipients(p_event_id uuid)
returns table (person_id uuid)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_e public.outbox_events%rowtype;
  v_a public.rink_alerts%rowtype;
begin
  perform private.assert_service_caller();
  select * into v_e from public.outbox_events e where e.id = p_event_id;
  if not found or v_e.type <> 'rink_alert.received' or v_e.entity_table <> 'rink_alerts' then
    return;
  end if;
  select * into v_a from public.rink_alerts a where a.id = v_e.entity_id and a.organization_id = v_e.organization_id;
  if not found or not private.rink_addon_allowed(v_a.organization_id)
     or not exists (select 1 from public.rink_links k where k.id = v_a.link_id and k.state = 'active') then
    return;
  end if;
  return query
  select x from private.staffing_location_people(v_a.organization_id, v_a.location_id, 'rink_modules', 'edit') x
  order by x
  limit 500;
end;
$$;

-- The alert's place for a notification title: the location's name and time zone, the kind, the
-- module, the tile and the time. Nothing else crosses.
create function public.worker_rink_alert_for_event(p_event_id uuid)
returns table (location_id uuid, location_name text, location_timezone text, link_id uuid, kind text, module text,
               tile text, occurred_at timestamptz)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  perform private.assert_service_caller();
  return query
  select l.id, l.name, l.timezone, a.link_id, a.kind, a.module, a.tile, a.occurred_at
  from public.outbox_events e
  join public.rink_alerts a on a.id = e.entity_id and a.organization_id = e.organization_id
  join public.locations l on l.id = a.location_id and l.organization_id = a.organization_id
  where e.id = p_event_id and e.type = 'rink_alert.received' and e.entity_table = 'rink_alerts';
end;
$$;

-- How the link's calls are going, for the links the caller can see (rink_links' RLS rules): the
-- last good answer, the last failure (a code from the fixed list) and the time of the counts.
create function public.rink_link_health(p_organization_id uuid)
returns table (link_id uuid, last_answer_at timestamptz, last_error text, last_error_at timestamptz,
               counts_as_of timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select h.link_id, h.last_answer_at, h.last_error, h.last_error_at, h.counts_as_of
  from private.rink_link_health h
  join public.rink_links k on k.id = h.link_id and k.organization_id = h.organization_id
  where k.organization_id = p_organization_id
    and (select auth.uid()) is not null
    and ((private.rink_addon_allowed(k.organization_id)
          and coalesce(public.has_permission(k.organization_id, k.location_id, 'rink_modules', 'view'), false))
         or coalesce(public.is_platform_admin(), false))
  order by h.link_id
$$;

-- ===========================================================================
-- Grants
-- ===========================================================================
revoke all on function
  public.set_rink_addon(uuid, boolean),
  public.can_link_rink(uuid),
  public.rink_link_health(uuid),
  public.start_rink_link(uuid, uuid, text, text, text, text),
  public.end_rink_link(uuid),
  public.set_rink_alert_work_orders(uuid, text[]),
  public.issue_rink_pass(uuid, text, text),
  public.end_my_rink_sessions(),
  public.rink_pass_swap(uuid, text, text, text),
  public.create_work_order_from_rink_alert(uuid),
  public.worker_rink_links_due(integer),
  public.worker_rink_link_answer(uuid, text, text, jsonb, timestamptz, jsonb),
  public.worker_rink_alert_recipients(uuid),
  public.worker_rink_alert_for_event(uuid)
from public, anon, authenticated, service_role;
grant execute on function
  public.set_rink_addon(uuid, boolean),
  public.can_link_rink(uuid),
  public.rink_link_health(uuid),
  public.start_rink_link(uuid, uuid, text, text, text, text),
  public.end_rink_link(uuid),
  public.set_rink_alert_work_orders(uuid, text[]),
  public.issue_rink_pass(uuid, text, text),
  public.end_my_rink_sessions()
to authenticated;
grant execute on function
  public.create_work_order_from_rink_alert(uuid),
  public.worker_rink_links_due(integer),
  public.worker_rink_link_answer(uuid, text, text, jsonb, timestamptz, jsonb),
  public.worker_rink_alert_recipients(uuid),
  public.worker_rink_alert_for_event(uuid)
to service_role;
-- The fourth kind of function anon may call, beside the kiosk's, the public schedule's and the
-- shift feed's (000_catalog_guards lists them all).
grant execute on function public.rink_pass_swap(uuid, text, text, text) to anon;

-- ===========================================================================
-- Job schedule (20261207000100, ADR-0007): a fifteenth job for /api/cron/rink-link
-- HOT SPOT: the same fourteen jobs as 20261225000300, then rec-reports-rink-link every 5 minutes at
-- minute 3. Run select private.install_job_schedule(); again after loading this migration.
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
    jsonb_build_object('name', 'rec-reports-retention',             'schedule', '23 7 * * *',       'path', '/api/cron/retention'),
    jsonb_build_object('name', 'rec-reports-records',               'schedule', '30 10 * * *',      'path', '/api/cron/records'),
    jsonb_build_object('name', 'rec-reports-report-emails',         'schedule', '5 11 * * *',       'path', '/api/cron/report-emails'),
    jsonb_build_object('name', 'rec-reports-billing',               'schedule', '10 7 * * *',       'path', '/api/cron/billing'),
    jsonb_build_object('name', 'rec-reports-schedule-imports',      'schedule', '37 * * * *',      'path', '/api/cron/schedule-imports'),
    -- Phase 11 (20261225000300): the missed-log watch, every 15 minutes at minute 3
    jsonb_build_object('name', 'rec-reports-readings',              'schedule', '3-59/15 * * * *', 'path', '/api/cron/readings'),
    -- RinkReports add-on (20261228000100): counts, alerts and ended sessions, every 5 minutes at minute 3
    jsonb_build_object('name', 'rec-reports-rink-link',             'schedule', '3-59/5 * * * *',  'path', '/api/cron/rink-link')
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
