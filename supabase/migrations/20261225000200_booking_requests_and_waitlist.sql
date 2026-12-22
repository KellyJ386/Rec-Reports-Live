-- Phase 8: booking requests and the waitlist (module `facility_schedule`, domain `scheduling`).
-- Signed-in staff only: there is no public request form in this migration.
--
--   booking_requests          a person who can see the facility schedule asks for a space at one
--                             time (one time only: no weekly requests). An editor approves it,
--                             which books it through public.create_booking itself (the same
--                             clash, hold, closure, opening-hours, write-limit and
--                             booking.confirmed rules as the Book page), or declines it with a
--                             reason the requester reads. The requester can withdraw it while it
--                             waits. One request becomes at most one booking.
--   booking_waitlist_entries  a person waits for a space and time window that is taken. When a
--                             booking that overlapped it is cancelled or moved away, the drain
--                             tells each waiting person once (worker_waitlist_recipients). No
--                             automatic booking. An entry ends at its window's end (no sweep:
--                             "ended" is read from the time) or when the person leaves.
--
-- Levels (module facility_schedule; seeded staff / manager / admin = view / admin / admin):
--   view   ask for a space (request_booking), withdraw your own request, join and leave a
--          waitlist; read your own requests and waitlist entries
--   edit   also read every request and waitlist entry at the location, approve and decline
--          requests, read a request's contact (booking_request_contact). The same level that books
--          a space, so approving is never more than booking it yourself.
--
-- Built with the earlier review lessons: every write is a SECURITY DEFINER RPC (search_path '',
-- in-body checks); SELECT policies only; service_role reads none of these tables (the worker
-- calls the worker_* functions); required submission ids with same-person same-location replay;
-- per-person write limits (PT429); silent per-location hourly caps on the request events;
-- contacts and decline reasons are personal free text: not selectable by authenticated (contacts)
-- or only by the requester and editors (the reason), redacted in the audit log, never in an
-- event, a notification or a worker result; every loop and fan-out is bounded.
--
-- Events (schema_version 1, ids only; never a title, a contact or a reason):
--   booking_request.submitted  request_booking. request_id, location_id, space_id, actor_person_id.
--                              At most 30 per location per clock hour (over that the request saves
--                              with events_capped). Tells the location's facility_schedule editors.
--   booking_request.approved   approve_booking_request. request_id, booking_id, location_id, space_id,
--                              actor_person_id. Tells the requester.
--   booking_request.declined   decline_booking_request. request_id, location_id, space_id,
--                              actor_person_id. Tells the requester (the reason is read on the screen).
--   (approved and declined share a cap of 120 per location per clock hour.)
--   None of them is a workflow trigger. The booking an approval makes emits its own
--   booking.confirmed through create_booking (never capped, as before).
--   The waitlist has no event of its own: the drain reads it on booking.cancelled and
--   booking.rescheduled (worker_waitlist_recipients).
--
-- Imported spaces (imports lane, 20261224000100, not on main yet): request_booking and join_booking_waitlist refuse a
-- space an outside schedule import locks (42501, DETAIL imported_space) through private.booking_space_imported, which
-- calls private.import_source_for_space (20261224000100); an approval onto such a space is refused by that lane's
-- bookings_00_import_lock trigger inside create_booking. No imports column is read here.
--
-- Write limits: the four Phase 8 rows are one clearly marked block at the end of private.write_limits() below, after
-- the 62 rows of 20261224900100 (the records re-wire: base, security, 5e, records, billing, imports).
--
-- Not changed here: admin_attention and private.install_job_schedule.

-- ===========================================================================
-- Limits and constants
-- ===========================================================================

-- Same signature as 20261224900100 (the records re-wire), all 62 of its rows kept, the four Phase 8 request rows added.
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
    ('booking_waitlist', 30,  3600)   -- join_booking_waitlist (a replay is free), leave_booking_waitlist: 30 per hour
$$;

-- At most this many requests a person has waiting (pending, not yet ended) in an organization.
create function private.max_pending_booking_requests()
returns integer language sql immutable set search_path = '' as $$ select 20 $$;
-- At most this many booking_request.submitted events per location per clock hour.
create function private.max_booking_request_events_per_hour()
returns integer language sql immutable set search_path = '' as $$ select 30 $$;
-- At most this many booking_request.approved / .declined events (together) per location per clock hour.
create function private.max_booking_decision_events_per_hour()
returns integer language sql immutable set search_path = '' as $$ select 120 $$;
-- At most this many waiting (not ended) waitlist entries per person in an organization.
create function private.max_waitlist_entries_per_person()
returns integer language sql immutable set search_path = '' as $$ select 20 $$;
-- At most this many waiting entries for one space whose windows overlap a new one.
create function private.max_waitlist_entries_per_window()
returns integer language sql immutable set search_path = '' as $$ select 25 $$;
-- At most this many people are told about one freed booking.
create function private.max_waitlist_notifications_per_event()
returns integer language sql immutable set search_path = '' as $$ select 100 $$;
revoke all on function
  private.max_pending_booking_requests(),
  private.max_booking_request_events_per_hour(),
  private.max_booking_decision_events_per_hour(),
  private.max_waitlist_entries_per_person(),
  private.max_waitlist_entries_per_window(),
  private.max_waitlist_notifications_per_event()
from public, anon, authenticated;

-- ===========================================================================
-- Tables
-- ===========================================================================

-- booking_requests --------------------------------------------------------------
create table public.booking_requests (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  space_id uuid not null,
  title text not null check (char_length(title) between 1 and 200 and title = btrim(title)),
  kind text not null check (kind = any (private.booking_kinds())),
  start_at timestamptz not null,
  end_at timestamptz not null,
  contact_name text check (contact_name is null or (char_length(contact_name) between 1 and 200
                                                    and contact_name = btrim(contact_name)
                                                    and private.no_card_number(contact_name))),
  contact_note text check (contact_note is null or (char_length(contact_note) between 1 and 500
                                                    and contact_note = btrim(contact_note)
                                                    and private.no_card_number(contact_note))),
  status text not null default 'pending' check (status in ('pending', 'approved', 'declined', 'withdrawn')),
  requested_by_person_id uuid not null,
  client_submission_id uuid not null,       -- the app's id for a retry; unique per requester
  booking_id uuid,                          -- the booking an approval made (at most one per request)
  decided_by_person_id uuid,
  decided_at timestamptz,
  decline_reason text check (decline_reason is null or (char_length(decline_reason) between 1 and 500
                                                        and decline_reason = btrim(decline_reason)
                                                        and private.no_card_number(decline_reason))),
  withdrawn_at timestamptz,
  events_capped boolean not null default false,   -- an event of this request was held back by a cap
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (id, organization_id, location_id),
  unique (requested_by_person_id, client_submission_id),
  constraint booking_requests_times check (end_at > start_at and end_at - start_at <= interval '24 hours'),
  constraint booking_requests_approved check ((status = 'approved') = (booking_id is not null)),
  constraint booking_requests_declined check ((status = 'declined') = (decline_reason is not null)),
  constraint booking_requests_decided check ((status in ('approved', 'declined')) = (decided_at is not null)),
  constraint booking_requests_decided_by check (decided_by_person_id is null or status in ('approved', 'declined')),
  constraint booking_requests_withdrawn check ((status = 'withdrawn') = (withdrawn_at is not null)),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (space_id, organization_id, location_id) references public.spaces (id, organization_id, location_id),
  foreign key (requested_by_person_id, organization_id) references public.people (id, organization_id),
  foreign key (decided_by_person_id, organization_id) references public.people (id, organization_id),
  foreign key (booking_id, organization_id, location_id) references public.bookings (id, organization_id, location_id)
);
-- One booking belongs to at most one request.
create unique index booking_requests_booking_key on public.booking_requests (booking_id, organization_id, location_id)
  where booking_id is not null;
create index booking_requests_location_idx on public.booking_requests (organization_id, location_id, status, start_at);
create index booking_requests_space_idx on public.booking_requests (space_id, organization_id, location_id);
create index booking_requests_requester_idx on public.booking_requests (requested_by_person_id, organization_id, created_at);
create index booking_requests_decided_by_idx on public.booking_requests (decided_by_person_id, organization_id)
  where decided_by_person_id is not null;

-- booking_waitlist_entries --------------------------------------------------------
create table public.booking_waitlist_entries (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  space_id uuid not null,
  person_id uuid not null,
  window_start timestamptz not null,
  window_end timestamptz not null,
  status text not null default 'waiting' check (status in ('waiting', 'left')),
  left_at timestamptz,
  client_submission_id uuid not null,       -- the app's id for a retry; unique per person
  created_at timestamptz not null default now(),   -- join order
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (person_id, client_submission_id),
  constraint booking_waitlist_window check (window_end > window_start and window_end - window_start <= interval '24 hours'),
  constraint booking_waitlist_left check ((status = 'left') = (left_at is not null)),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (space_id, organization_id, location_id) references public.spaces (id, organization_id, location_id),
  foreign key (person_id, organization_id) references public.people (id, organization_id)
);
create index booking_waitlist_location_idx on public.booking_waitlist_entries (organization_id, location_id);
create index booking_waitlist_space_idx on public.booking_waitlist_entries (space_id, organization_id, location_id);
create index booking_waitlist_person_idx on public.booking_waitlist_entries (person_id, organization_id, created_at);
create index booking_waitlist_waiting_idx on public.booking_waitlist_entries (location_id, window_end)
  where status = 'waiting';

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
      and c.relname in ('booking_requests', 'booking_waitlist_entries')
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
-- Triggers: timestamps, immutable columns, audit
-- ===========================================================================
create trigger booking_requests_timestamps before insert or update on public.booking_requests
  for each row execute function private.tg_set_timestamps();
create trigger booking_requests_immutable before update on public.booking_requests
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'space_id', 'title',
                                                            'kind', 'start_at', 'end_at', 'contact_name', 'contact_note',
                                                            'requested_by_person_id', 'client_submission_id', 'created_at');
create trigger booking_waitlist_entries_timestamps before insert or update on public.booking_waitlist_entries
  for each row execute function private.tg_set_timestamps();
create trigger booking_waitlist_entries_immutable before update on public.booking_waitlist_entries
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'space_id',
                                                            'person_id', 'window_start', 'window_end',
                                                            'client_submission_id', 'created_at');

-- Audit. Contact names, notes and decline reasons are personal free text: redacted.
do $$
begin
  perform private.enable_audit('public.booking_requests', 'id', array['contact_name', 'contact_note', 'decline_reason']);
  perform private.enable_audit('public.booking_waitlist_entries');
end;
$$;

-- ===========================================================================
-- RLS, policies, grants
-- ===========================================================================
alter table public.booking_requests enable row level security;
alter table public.booking_waitlist_entries enable row level security;

-- Your own rows, plus every row at a location where you hold facility_schedule >= edit (the people
-- who approve). A viewer at one location never sees another person's rows.
create policy booking_requests_select on public.booking_requests for select to authenticated
  using (requested_by_person_id in (select private.my_person_ids())
         or public.has_permission(organization_id, location_id, 'facility_schedule', 'edit'));
create policy booking_waitlist_entries_select on public.booking_waitlist_entries for select to authenticated
  using (person_id in (select private.my_person_ids())
         or public.has_permission(organization_id, location_id, 'facility_schedule', 'edit'));

revoke all on table public.booking_requests, public.booking_waitlist_entries
from public, anon, authenticated, service_role;
-- Reads only, for signed-in people; every write is an RPC. service_role reads neither table (the
-- worker calls the functions below). authenticated never reads contact_name or contact_note
-- (booking_request_contact, for editors); never select * here.
grant select (id, organization_id, location_id, space_id, title, kind, start_at, end_at, status, requested_by_person_id,
              client_submission_id, booking_id, decided_by_person_id, decided_at, decline_reason, withdrawn_at,
              events_capped, created_at, updated_at)
  on table public.booking_requests to authenticated;
grant select on table public.booking_waitlist_entries to authenticated;

-- ===========================================================================
-- Helpers
-- ===========================================================================

-- The request an earlier request_booking by p_person with p_client_submission_id made, when it was
-- for the same location. Null when there is none. Raises when the id was used for another location.
create function private.booking_request_replay(p_person_id uuid, p_client_submission_id uuid, p_location_id uuid)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_prev public.booking_requests%rowtype;
begin
  if p_person_id is null or p_client_submission_id is null then
    return null;
  end if;
  select * into v_prev from public.booking_requests r
  where r.requested_by_person_id = p_person_id and r.client_submission_id = p_client_submission_id;
  if not found then
    return null;
  end if;
  if v_prev.location_id = p_location_id then
    return v_prev.id;
  end if;
  raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
end;
$$;

-- The same, for a waitlist entry.
create function private.waitlist_replay(p_person_id uuid, p_client_submission_id uuid, p_location_id uuid)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_prev public.booking_waitlist_entries%rowtype;
begin
  if p_person_id is null or p_client_submission_id is null then
    return null;
  end if;
  select * into v_prev from public.booking_waitlist_entries w
  where w.person_id = p_person_id and w.client_submission_id = p_client_submission_id;
  if not found then
    return null;
  end if;
  if v_prev.location_id = p_location_id then
    return v_prev.id;
  end if;
  raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
end;
$$;

-- Emit a booking_request.* event (ids only) unless the location's hourly cap for that kind of event
-- is reached. Returns whether it was emitted. The cap is counted in the caller's transaction, so a
-- failed write rolls it back.
create function private.emit_booking_request_event(p_type text, p_r public.booking_requests)
returns boolean
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_bucket text := case when p_type = 'booking_request.submitted' then 'booking_request.submitted'
                        else 'booking_request.decided' end;
  v_max integer := case when p_type = 'booking_request.submitted' then private.max_booking_request_events_per_hour()
                        else private.max_booking_decision_events_per_hour() end;
begin
  if not public.consume_rate_limit(v_bucket, p_r.organization_id::text || ':' || p_r.location_id::text, v_max, 3600) then
    return false;
  end if;
  perform private.emit_event(
    p_r.organization_id, p_r.location_id, p_type, 'booking_requests', p_r.id,
    jsonb_build_object(
      'request_id', p_r.id, 'location_id', p_r.location_id, 'space_id', p_r.space_id,
      'actor_person_id', case when (select auth.uid()) is not null then public.current_person_id(p_r.organization_id) end)
    || case when p_type = 'booking_request.approved' then jsonb_build_object('booking_id', p_r.booking_id)
            else '{}'::jsonb end);
  return true;
end;
$$;

-- Lock a request for a facility_schedule editor at its location. 42501 'not allowed' for an unknown
-- id, another organization or location, or a caller without edit there or without a person there.
create function private.lock_booking_request_for_editor(p_request_id uuid)
returns public.booking_requests
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_r public.booking_requests%rowtype;
  v_me uuid;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_r from public.booking_requests r where r.id = p_request_id;
  if not found or public.has_permission(v_r.organization_id, v_r.location_id, 'facility_schedule', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_r.organization_id);
  if v_me is null or v_me not in (select private.my_person_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  select * into v_r from public.booking_requests r where r.id = p_request_id for update;
  return v_r;
end;
$$;

-- Whether a booking of one space and a booking of another would hold a space in common (ADR-0006:
-- the same space, or one is the parent of the other).
create function private.spaces_overlap(p_a uuid, p_b uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(private.booking_hold_spaces(p_a) && private.booking_hold_spaces(p_b), false)
$$;

-- Whether a space (itself, its parent or one of its active children) is locked by an outside
-- schedule import (private.import_source_for_space, 20261224000100, already looks at related
-- spaces). Requests and waitlists are off for such spaces (an approval would be refused by the
-- imports lane's bookings_00_import_lock trigger anyway).
create function private.booking_space_imported(p_space_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_space_id is not null
     and exists (select 1 from private.import_source_for_space(p_space_id))
$$;

revoke all on function
  private.booking_request_replay(uuid, uuid, uuid),
  private.waitlist_replay(uuid, uuid, uuid),
  private.emit_booking_request_event(text, public.booking_requests),
  private.lock_booking_request_for_editor(uuid),
  private.spaces_overlap(uuid, uuid),
  private.booking_space_imported(uuid)
from public, anon, authenticated;

-- ===========================================================================
-- Booking requests
-- ===========================================================================

-- Ask for a space at one time. facility_schedule >= view at the location, with a person there. The
-- space must be active at the location; the fields follow create_booking's rules (title, kind,
-- times, contact); the time must be free and open now (a clash raises 23P01 and a closed or
-- outside-hours time 23514, in the same plain words as booking). At most 20 waiting requests per
-- person. p_client_submission_id: required; the same person sending it again for the same location
-- gets the first request's id back. Emits booking_request.submitted (capped at 30 per location per
-- clock hour; over it the request saves with events_capped).
create function public.request_booking(
  p_location_id uuid, p_space_id uuid, p_title text, p_kind text, p_start_at timestamptz, p_end_at timestamptz,
  p_client_submission_id uuid, p_contact_name text default null, p_contact_note text default null)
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
  v_msg text;
  v_r public.booking_requests%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'facility_schedule', 'view') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_l.organization_id);
  if v_me is null or v_me not in (select private.my_person_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_client_submission_id is null then
    raise exception 'a request needs a submission id' using errcode = 'invalid_parameter_value';
  end if;

  v_prev := private.booking_request_replay(v_me, p_client_submission_id, v_l.id);
  if v_prev is not null then
    return v_prev;
  end if;

  perform private.enforce_write_limit('booking_request');
  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_space_id is null or not exists (
       select 1 from public.spaces s
       where s.id = p_space_id and s.organization_id = v_l.organization_id and s.location_id = v_l.id
         and s.archived_at is null) then
    raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
  end if;
  if private.booking_space_imported(p_space_id) then
    raise exception 'This space gets its schedule from another system. Ask the office.' using errcode = 'insufficient_privilege',
      detail = 'imported_space';
  end if;
  perform private.check_booking_fields(p_title, p_kind, p_start_at, p_end_at, 0, 0, p_contact_name, p_contact_note);

  -- One person at a time per organization, so the count below cannot be raced past.
  perform pg_advisory_xact_lock(hashtextextended('facility:request-person:' || v_me::text, 0));
  if (select count(*) from public.booking_requests r
      where r.organization_id = v_l.organization_id and r.requested_by_person_id = v_me
        and r.status = 'pending' and r.end_at > now()) >= private.max_pending_booking_requests() then
    raise exception 'you have 20 requests waiting already' using errcode = 'check_violation',
      detail = 'too_many_requests';
  end if;

  -- Free and open now, in the booking functions' own words. Approval checks both again.
  v_msg := private.booking_clash_message(private.booking_hold_spaces(p_space_id),
                                         tstzrange(p_start_at, p_end_at, '[)'), null);
  if v_msg is not null then
    raise exception '%', v_msg using errcode = 'exclusion_violation';
  end if;
  perform private.check_booking_time(p_space_id, p_start_at, p_end_at, 0, 0, false);

  begin
    insert into public.booking_requests (organization_id, location_id, space_id, title, kind, start_at, end_at,
                                         contact_name, contact_note, requested_by_person_id, client_submission_id)
    values (v_l.organization_id, v_l.id, p_space_id, btrim(p_title), p_kind, p_start_at, p_end_at,
            nullif(btrim(p_contact_name), ''), nullif(btrim(p_contact_note), ''), v_me, p_client_submission_id)
    returning * into v_r;
  exception when unique_violation then
    -- A concurrent retry with the same submission id won.
    v_prev := private.booking_request_replay(v_me, p_client_submission_id, v_l.id);
    if v_prev is not null then
      return v_prev;
    end if;
    raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
  end;

  if not private.emit_booking_request_event('booking_request.submitted', v_r) then
    update public.booking_requests r set events_capped = true where r.id = v_r.id;
  end if;
  return v_r.id;
end;
$$;

-- Approve a waiting request: books it through public.create_booking as the approver, so every rule
-- of booking applies (facility_schedule edit, a clash refused with 23P01 in plain words, closures
-- and opening hours with p_override for admins only, the booking_edit and booking_volume limits,
-- booking.confirmed and the booking's tasks). The request's id is the booking's submission id.
-- Any refusal leaves the request waiting. Returns the booking id. Running it again on an approved
-- request returns the same booking and writes nothing: one request makes at most one booking.
-- Emits booking_request.approved (capped).
create function public.approve_booking_request(p_request_id uuid, p_override boolean default false)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_r public.booking_requests%rowtype;
  v_booking uuid;
begin
  v_r := private.lock_booking_request_for_editor(p_request_id);
  if v_r.status = 'approved' then
    return v_r.booking_id;
  end if;
  if v_r.status <> 'pending' then
    raise exception 'this request is no longer waiting' using errcode = 'invalid_parameter_value';
  end if;
  perform private.enforce_write_limit('booking_request_decide');

  v_booking := public.create_booking(v_r.location_id, v_r.space_id, v_r.title, v_r.kind, v_r.start_at, v_r.end_at,
                                     v_r.id, 0, 0, v_r.contact_name, v_r.contact_note, coalesce(p_override, false));

  update public.booking_requests r
  set status = 'approved', booking_id = v_booking, decided_by_person_id = public.current_person_id(v_r.organization_id),
      decided_at = now()
  where r.id = v_r.id
  returning * into v_r;
  if not private.emit_booking_request_event('booking_request.approved', v_r) then
    update public.booking_requests r set events_capped = true where r.id = v_r.id;
  end if;
  return v_booking;
end;
$$;

-- Decline a waiting request with a reason (1 to 500 characters, no card numbers). The requester
-- reads the reason on their requests page; it is never in an event, a notification or a log.
-- Emits booking_request.declined (capped).
create function public.decline_booking_request(p_request_id uuid, p_reason text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_r public.booking_requests%rowtype;
  v_reason text := btrim(p_reason);
begin
  v_r := private.lock_booking_request_for_editor(p_request_id);
  if v_r.status <> 'pending' then
    raise exception 'this request is no longer waiting' using errcode = 'invalid_parameter_value';
  end if;
  perform private.enforce_write_limit('booking_request_decide');
  if v_reason is null or char_length(v_reason) not between 1 and 500 then
    raise exception 'a reason needs 1 to 500 characters' using errcode = 'invalid_parameter_value';
  end if;
  if not private.no_card_number(v_reason) then
    raise exception 'do not enter card or account numbers' using errcode = 'invalid_parameter_value';
  end if;
  update public.booking_requests r
  set status = 'declined', decline_reason = v_reason, decided_by_person_id = public.current_person_id(v_r.organization_id),
      decided_at = now()
  where r.id = v_r.id
  returning * into v_r;
  if not private.emit_booking_request_event('booking_request.declined', v_r) then
    update public.booking_requests r set events_capped = true where r.id = v_r.id;
  end if;
end;
$$;

-- Withdraw your own waiting request. Only the requester; only while it waits. No event.
create function public.withdraw_booking_request(p_request_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_r public.booking_requests%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_r from public.booking_requests r where r.id = p_request_id;
  if not found or v_r.requested_by_person_id not in (select private.my_person_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  select * into v_r from public.booking_requests r where r.id = p_request_id for update;
  if v_r.status <> 'pending' then
    raise exception 'this request is no longer waiting' using errcode = 'invalid_parameter_value';
  end if;
  perform private.enforce_write_limit('booking_request_withdraw');
  update public.booking_requests r set status = 'withdrawn', withdrawn_at = now() where r.id = v_r.id;
end;
$$;

-- The contact name and note of a request, for facility_schedule >= edit at its location (the people
-- who approve it); 42501 for anyone else, the requester included, and for a request the caller
-- cannot see. One row (both may be null).
create function public.booking_request_contact(p_request_id uuid)
returns table (contact_name text, contact_note text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_r public.booking_requests%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_r from public.booking_requests r where r.id = p_request_id;
  if not found or public.has_permission(v_r.organization_id, v_r.location_id, 'facility_schedule', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  return query select v_r.contact_name, v_r.contact_note;
end;
$$;

-- ===========================================================================
-- Waitlist
-- ===========================================================================

-- Wait for a space at a time that is taken. facility_schedule >= view at the location, with a person
-- there. An active space of the location; a window that ends in the future, at most 24 hours long,
-- starting at most 2 years ahead; the space (or a space it holds or that holds it) must be booked at
-- some time inside the window, else 22023 "that space is free then". One waiting entry per person,
-- space and overlapping window; at most 20 waiting entries per person and 25 per space and window.
-- p_client_submission_id: required; a retry returns the first entry. No event.
create function public.join_booking_waitlist(
  p_location_id uuid, p_space_id uuid, p_window_start timestamptz, p_window_end timestamptz,
  p_client_submission_id uuid)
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
  v_range tstzrange;
  v_w public.booking_waitlist_entries%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'facility_schedule', 'view') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_l.organization_id);
  if v_me is null or v_me not in (select private.my_person_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_client_submission_id is null then
    raise exception 'a waitlist entry needs a submission id' using errcode = 'invalid_parameter_value';
  end if;

  v_prev := private.waitlist_replay(v_me, p_client_submission_id, v_l.id);
  if v_prev is not null then
    return v_prev;
  end if;

  perform private.enforce_write_limit('booking_waitlist');
  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_space_id is null or not exists (
       select 1 from public.spaces s
       where s.id = p_space_id and s.organization_id = v_l.organization_id and s.location_id = v_l.id
         and s.archived_at is null) then
    raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
  end if;
  if private.booking_space_imported(p_space_id) then
    raise exception 'This space gets its schedule from another system. Ask the office.' using errcode = 'insufficient_privilege',
      detail = 'imported_space';
  end if;
  if p_window_start is null or p_window_end is null or not isfinite(p_window_start) or not isfinite(p_window_end) then
    raise exception 'invalid time' using errcode = 'invalid_parameter_value';
  end if;
  if p_window_end <= p_window_start then
    raise exception 'a window ends after it starts' using errcode = 'invalid_parameter_value';
  end if;
  if p_window_end - p_window_start > interval '24 hours' then
    raise exception 'a window lasts at most 24 hours' using errcode = 'invalid_parameter_value';
  end if;
  if p_window_end <= now() then
    raise exception 'a window must end in the future' using errcode = 'invalid_parameter_value';
  end if;
  if p_window_start > now() + private.max_booking_horizon() then
    raise exception 'a window starts at most 2 years ahead' using errcode = 'invalid_parameter_value';
  end if;
  v_range := tstzrange(p_window_start, p_window_end, '[)');

  -- The person's lock, then the space's: the duplicate and the two counts cannot be raced past.
  perform pg_advisory_xact_lock(hashtextextended('facility:waitlist-person:' || v_me::text, 0));
  perform pg_advisory_xact_lock(hashtextextended('facility:waitlist-space:' || p_space_id::text, 0));

  if not exists (select 1 from public.booking_space_holds h
                 where h.organization_id = v_l.organization_id and h.active
                   and h.space_id = any (private.booking_hold_spaces(p_space_id)) and h.held_range && v_range) then
    raise exception 'that space is free then: book it or ask for it' using errcode = 'invalid_parameter_value';
  end if;
  if exists (select 1 from public.booking_waitlist_entries w
             where w.person_id = v_me and w.organization_id = v_l.organization_id and w.space_id = p_space_id
               and w.status = 'waiting' and w.window_end > now()
               and tstzrange(w.window_start, w.window_end, '[)') && v_range) then
    raise exception 'you are already on the waitlist for that time' using errcode = 'invalid_parameter_value';
  end if;
  if (select count(*) from public.booking_waitlist_entries w
      where w.person_id = v_me and w.organization_id = v_l.organization_id
        and w.status = 'waiting' and w.window_end > now()) >= private.max_waitlist_entries_per_person() then
    raise exception 'you are on 20 waitlists already' using errcode = 'check_violation', detail = 'too_many_waitlists';
  end if;
  if (select count(*) from public.booking_waitlist_entries w
      where w.organization_id = v_l.organization_id and w.space_id = p_space_id
        and w.status = 'waiting' and w.window_end > now()
        and tstzrange(w.window_start, w.window_end, '[)') && v_range) >= private.max_waitlist_entries_per_window() then
    raise exception 'the waitlist for that time is full' using errcode = 'check_violation', detail = 'waitlist_full';
  end if;

  begin
    insert into public.booking_waitlist_entries (organization_id, location_id, space_id, person_id, window_start,
                                                 window_end, client_submission_id)
    values (v_l.organization_id, v_l.id, p_space_id, v_me, p_window_start, p_window_end, p_client_submission_id)
    returning * into v_w;
  exception when unique_violation then
    v_prev := private.waitlist_replay(v_me, p_client_submission_id, v_l.id);
    if v_prev is not null then
      return v_prev;
    end if;
    raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
  end;
  return v_w.id;
end;
$$;

-- Leave a waitlist: your own waiting entry only.
create function public.leave_booking_waitlist(p_entry_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_w public.booking_waitlist_entries%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_w from public.booking_waitlist_entries w where w.id = p_entry_id;
  if not found or v_w.person_id not in (select private.my_person_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  select * into v_w from public.booking_waitlist_entries w where w.id = p_entry_id for update;
  if v_w.status <> 'waiting' then
    raise exception 'you already left this waitlist' using errcode = 'invalid_parameter_value';
  end if;
  perform private.enforce_write_limit('booking_waitlist');
  update public.booking_waitlist_entries w set status = 'left', left_at = now() where w.id = v_w.id;
end;
$$;

revoke all on function
  public.request_booking(uuid, uuid, text, text, timestamptz, timestamptz, uuid, text, text),
  public.approve_booking_request(uuid, boolean),
  public.decline_booking_request(uuid, text),
  public.withdraw_booking_request(uuid),
  public.booking_request_contact(uuid),
  public.join_booking_waitlist(uuid, uuid, timestamptz, timestamptz, uuid),
  public.leave_booking_waitlist(uuid)
from public, anon, authenticated;
-- The server key without a user gets 'not signed in' from each.
grant execute on function
  public.request_booking(uuid, uuid, text, text, timestamptz, timestamptz, uuid, text, text),
  public.approve_booking_request(uuid, boolean),
  public.decline_booking_request(uuid, text),
  public.withdraw_booking_request(uuid),
  public.booking_request_contact(uuid),
  public.join_booking_waitlist(uuid, uuid, timestamptz, timestamptz, uuid),
  public.leave_booking_waitlist(uuid)
to authenticated, service_role;

-- ===========================================================================
-- Worker functions (service_role only; each refuses a JWT with a user; each reads only rows of the
-- event's organization; each is read-only and safe to run twice)
-- ===========================================================================

-- The request a booking_request.* event is about: ids, the location and space names, the time
-- zone, the times, the status and the booking. Never the title, the contact or the reason.
create function public.worker_booking_request_for_event(p_event_id uuid)
returns table (request_id uuid, organization_id uuid, location_id uuid, location_name text, location_timezone text,
               space_id uuid, space_name text, start_at timestamptz, end_at timestamptz, status text, booking_id uuid)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  perform private.assert_service_caller();
  return query
  select r.id, r.organization_id, r.location_id, l.name, l.timezone, s.id, s.name, r.start_at, r.end_at, r.status,
         r.booking_id
  from public.outbox_events e
  join public.booking_requests r on r.id = e.entity_id and r.organization_id = e.organization_id
  join public.locations l on l.id = r.location_id and l.organization_id = r.organization_id
  join public.spaces s on s.id = r.space_id and s.organization_id = r.organization_id
  where e.id = p_event_id and e.entity_table = 'booking_requests' and e.type like 'booking_request.%';
end;
$$;

-- Who to tell about a booking_request.* event (one row per person; active, non-archived members):
--   booking_request.submitted  'editor': facility_schedule >= edit at the location, the requester
--                              excluded; only while the request still waits
--   booking_request.approved   'requester': while the request is approved
--   booking_request.declined   'requester': while the request is declined
create function public.worker_booking_request_recipients(p_event_id uuid)
returns table (person_id uuid, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_ev public.outbox_events%rowtype;
  v_r public.booking_requests%rowtype;
  v_want text;
begin
  perform private.assert_service_caller();
  select * into v_ev from public.outbox_events e where e.id = p_event_id;
  if not found or v_ev.entity_table <> 'booking_requests'
     or v_ev.type not in ('booking_request.submitted', 'booking_request.approved', 'booking_request.declined') then
    return;
  end if;
  select * into v_r from public.booking_requests r
  where r.id = v_ev.entity_id and r.organization_id = v_ev.organization_id;
  if not found then
    return;
  end if;
  if v_ev.type = 'booking_request.submitted' then
    if v_r.status <> 'pending' then
      return;
    end if;
    return query
    select x, 'editor'::text
    from private.staffing_location_people(v_r.organization_id, v_r.location_id, 'facility_schedule', 'edit') x
    where x <> v_r.requested_by_person_id
    order by x
    limit 500;
    return;
  end if;
  v_want := case v_ev.type when 'booking_request.approved' then 'approved' else 'declined' end;
  if v_r.status <> v_want
     or not private.person_is_active_member(v_r.organization_id, v_r.requested_by_person_id) then
    return;
  end if;
  return query select v_r.requested_by_person_id, 'requester'::text;
end;
$$;

-- Who to tell that a space may be free, for a booking.cancelled or booking.rescheduled event (one
-- row per person, in join order, at most 100): people with a waiting, not ended waitlist entry at
-- the booking's location whose space overlaps the space the booking held (ADR-0006: the same space,
-- or a parent or child of it) and whose window overlaps the time it held (setup and cleanup
-- included), while they are active members with facility_schedule >= view there.
--   booking.cancelled    the booking as it was (it is cancelled; nothing for a confirmed one)
--   booking.rescheduled  the space and times before the move (the event's previous_* values);
--                        an entry the booking still overlaps where it is now is left out
-- Each row names the person's earliest matching entry: its space, window and location (names and
-- times only, never a booking title or contact). Read-only: the drain's notification key (event,
-- person, kind) makes a second run create nothing new.
create function public.worker_waitlist_recipients(p_event_id uuid)
returns table (person_id uuid, entry_id uuid, location_id uuid, location_name text, location_timezone text,
               space_id uuid, space_name text, window_start timestamptz, window_end timestamptz)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_ev public.outbox_events%rowtype;
  v_b public.bookings%rowtype;
  v_space uuid;
  v_range tstzrange;
  v_cur_space uuid;
  v_cur_range tstzrange;
  v_from timestamptz;
  v_to timestamptz;
begin
  perform private.assert_service_caller();
  select * into v_ev from public.outbox_events e where e.id = p_event_id;
  if not found or v_ev.entity_table <> 'bookings' or v_ev.type not in ('booking.cancelled', 'booking.rescheduled') then
    return;
  end if;
  select * into v_b from public.bookings b where b.id = v_ev.entity_id and b.organization_id = v_ev.organization_id;
  if not found then
    return;
  end if;
  if v_ev.type = 'booking.cancelled' then
    if v_b.status <> 'cancelled' then
      return;
    end if;
    v_space := v_b.space_id;
    v_range := tstzrange(v_b.start_at - make_interval(mins => v_b.setup_minutes),
                         v_b.end_at + make_interval(mins => v_b.cleanup_minutes), '[)');
  else
    begin
      v_space := (v_ev.payload ->> 'previous_space_id')::uuid;
      v_from := (v_ev.payload ->> 'previous_start_at')::timestamptz;
      v_to := (v_ev.payload ->> 'previous_end_at')::timestamptz;
    exception when others then
      return;
    end;
    if v_space is null or v_from is null or v_to is null or v_to <= v_from
       or not exists (select 1 from public.spaces s where s.id = v_space and s.organization_id = v_b.organization_id
                        and s.location_id = v_b.location_id) then
      return;
    end if;
    v_range := tstzrange(v_from - make_interval(mins => v_b.setup_minutes),
                         v_to + make_interval(mins => v_b.cleanup_minutes), '[)');
    if v_b.status = 'confirmed' then
      v_cur_space := v_b.space_id;
      v_cur_range := tstzrange(v_b.start_at - make_interval(mins => v_b.setup_minutes),
                               v_b.end_at + make_interval(mins => v_b.cleanup_minutes), '[)');
    end if;
  end if;

  return query
  with m as (
    select w.id, w.person_id, w.space_id, w.window_start, w.window_end, w.created_at,
           row_number() over (partition by w.person_id order by w.created_at, w.id) as rn
    from public.booking_waitlist_entries w
    where w.organization_id = v_b.organization_id and w.location_id = v_b.location_id
      and w.status = 'waiting' and w.window_end > now()
      and tstzrange(w.window_start, w.window_end, '[)') && v_range
      and private.spaces_overlap(w.space_id, v_space)
      and not (v_cur_space is not null and private.spaces_overlap(w.space_id, v_cur_space)
               and tstzrange(w.window_start, w.window_end, '[)') && v_cur_range)
      and private.person_is_active_member(w.organization_id, w.person_id)
      and coalesce(private.person_effective_level(w.organization_id, w.person_id, w.location_id, 'facility_schedule')
                   >= 'view', false)
  )
  select m.person_id, m.id, l.id, l.name, l.timezone, s.id, s.name, m.window_start, m.window_end
  from m
  join public.spaces s on s.id = m.space_id and s.organization_id = v_b.organization_id
  join public.locations l on l.id = v_b.location_id and l.organization_id = v_b.organization_id
  where m.rn = 1
  order by m.created_at, m.id
  limit private.max_waitlist_notifications_per_event();
end;
$$;

revoke all on function
  public.worker_booking_request_for_event(uuid),
  public.worker_booking_request_recipients(uuid),
  public.worker_waitlist_recipients(uuid)
from public, anon, authenticated;
grant execute on function
  public.worker_booking_request_for_event(uuid),
  public.worker_booking_request_recipients(uuid),
  public.worker_waitlist_recipients(uuid)
to service_role;
