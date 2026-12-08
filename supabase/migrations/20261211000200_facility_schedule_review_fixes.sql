-- Phase 5a review fixes (facility schedule). 20261211000100 may already be shared, so it is not
-- edited; everything here replaces or adds to it. See docs/SECURITY.md "Phase 5a review fixes
-- (20261211000200)" for the behaviour each item gives.
--
--   M1  archiving a space left its future bookings live (and a parent could then be booked over
--       them): a BEFORE UPDATE OF archived_at trigger on spaces refuses to archive a space that
--       holds a future active booking (its own, or as a child of a booked parent): 23514, DETAIL
--       space_has_bookings, "<space> has future bookings. Cancel or move its future bookings
--       first." update_booking refuses a booking whose space is archived (bookings from before
--       this migration): "the space of this booking is archived ..." (22023).
--   M2  a workflow-rule task on booking.confirmed could be made after the booking was cancelled or
--       moved: create_task_from_event (same signature as 20261112000300) makes nothing for a
--       booking.confirmed event unless the booking is still confirmed and recorded this event as
--       its confirmation (locked FOR SHARE, like create_booking_tasks); the anchor (start) and the
--       space come from the booking as it is now. Every other event type behaves as before.
--   L1  every facility_schedule viewer could read contact_name and contact_note: authenticated
--       loses SELECT on those columns of bookings and booking_series (column grants, like the
--       shifts override columns in 20261113000200); public.booking_contact(p_booking_id) returns
--       them to facility_schedule >= edit at the booking's location (42501 otherwise).
--   L2  setup and cleanup were never checked against closures, and a buffer-only edit skipped the
--       checks: closures are checked against the whole held range (setup to cleanup), opening
--       hours against the booked time only (staff may set up before opening). update_booking
--       checks again whenever the space, the start, the end, the setup or the cleanup changes.
--       A closure that only touches the setup or cleanup reads "<space> is closed during the
--       setup or cleanup time" (23514, DETAIL closed).
--   L3  update_booking could deadlock (old space's lock, then the new one's): it takes both
--       space locks in uuid order before rewriting the holds, as tg_spaces_booking_move does.
--   L4  a weekly series on a clock-change day silently shifted a start time that does not exist
--       (spring forward) or happens twice (fall back): those dates are left out and returned in
--       dst_dates (kept on the series as skipped_dst_dates, so a retry answers the same). They
--       never block the series (book them by hand). create_booking_series is dropped and created
--       again for the new column, with the same grants.
--   L5  volume: at most 1,000 booked occurrences per person per hour across create_booking (1)
--       and create_booking_series (each booking written), write limit booking_volume; over it,
--       PT429 and nothing is written.

-- ===========================================================================
-- L5: the booking volume limit
-- ===========================================================================
-- Same signature as 20261211000100, every earlier row kept, booking_volume added.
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
    ('booking_volume',  1000, 3600)   -- bookings written by create_booking (1) and create_booking_series (each one): 1,000 per hour
$$;

-- Like private.enforce_write_limit, but one call counts p_count hits (a series counts each booking
-- it writes). The same counters, keyed on the signed-in user; service code (no user) is not
-- limited. Over the limit: PT429 'slow down', and the call (with everything it wrote) rolls back,
-- so a refused call does not count.
create function private.enforce_write_volume(p_action text, p_count integer)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_max integer;
  v_window integer;
  v_bucket text;
  v_hash bytea;
  v_start timestamptz;
  v_hits integer;
begin
  if v_uid is null or coalesce(p_count, 0) <= 0 then
    return;
  end if;
  if p_count > 100000 then
    raise exception 'invalid count' using errcode = 'invalid_parameter_value';
  end if;
  select w.max_hits, w.window_seconds into v_max, v_window from private.write_limits() w where w.action = p_action;
  if v_max is null then
    raise exception 'unknown write limit %', p_action using errcode = 'invalid_parameter_value';
  end if;
  v_bucket := 'write.' || p_action;
  v_hash := extensions.hmac(
    convert_to(v_bucket, 'UTF8') || '\x00'::bytea || convert_to(private.normalize_rate_limit_key(v_uid::text), 'UTF8'),
    (select s.secret from private.rate_limit_secret s),
    'sha256');
  v_start := to_timestamp(floor(extract(epoch from now()) / v_window) * v_window);

  delete from private.rate_limit_counters c
  where c.bucket = v_bucket and c.key_hash = v_hash and c.window_end <= now();

  insert into private.rate_limit_counters as c (bucket, key_hash, window_start, window_end, hits)
  values (v_bucket, v_hash, v_start, v_start + make_interval(secs => v_window), p_count)
  on conflict (bucket, key_hash, window_start) do update set hits = c.hits + p_count
  returning c.hits into v_hits;

  if v_hits > v_max then
    raise exception 'slow down' using errcode = 'PT429',
      hint = 'Too many bookings in a short time. Wait a while and try again.';
  end if;
end;
$$;
revoke all on function private.enforce_write_volume(text, integer) from public, anon, authenticated;

-- ===========================================================================
-- L4: clock-change dates of a series are kept on it (a retry returns the same answer)
-- ===========================================================================
alter table public.booking_series
  add column skipped_dst_dates date[] not null default '{}' check (cardinality(skipped_dst_dates) <= 400);

-- Whether a local date and time exists once in a time zone: 'ok', 'missing' (skipped by a spring
-- clock change) or 'ambiguous' (repeated by an autumn one). Compares the UTC offsets a day before
-- and a day after; when they differ, counts the offsets that map back to the same local time.
create function private.local_time_status(p_local timestamp, p_tz text)
returns text
language plpgsql
stable
set search_path = ''
as $$
declare
  v_at timestamptz := p_local at time zone p_tz;
  v_before interval := ((v_at - interval '1 day') at time zone p_tz) - ((v_at - interval '1 day') at time zone 'UTC');
  v_after interval := ((v_at + interval '1 day') at time zone p_tz) - ((v_at + interval '1 day') at time zone 'UTC');
  v_n integer;
begin
  if v_before = v_after then
    return 'ok';
  end if;
  select count(*) into v_n
  from (values (v_before), (v_after)) o (off)
  where (((p_local - o.off) at time zone 'UTC') at time zone p_tz) = p_local;
  return case v_n when 0 then 'missing' when 1 then 'ok' else 'ambiguous' end;
end;
$$;
revoke all on function private.local_time_status(timestamp, text) from public, anon, authenticated;

-- ===========================================================================
-- L2: closures against the held range, opening hours against the booked time
-- ===========================================================================

-- Why a space cannot be booked from p_start to p_end with p_setup and p_cleanup minutes around it,
-- or null when it can:
--   'closed'         a closure of the whole location, of the space, of its parent or of one of its
--                    active children overlaps the booked time
--   'closed_buffer'  such a closure overlaps only the setup or cleanup time
--   'outside_hours'  the space has opening hours (its own, or else its parent's) and the booked
--                    time (not the setup or cleanup: staff may set up before opening) is not inside
--                    them (each local date checked against that day's rows; adjacent rows join).
--                    A space without hours (and whose parent has none) is always open.
-- Replaces the three-argument version of 20261211000100 (dropped below).
create function private.booking_time_refusal(
  p_space_id uuid, p_start timestamptz, p_end timestamptz, p_setup integer, p_cleanup integer)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_s public.spaces%rowtype;
  v_tz text;
  v_hours_space uuid;
  v_hold_start timestamptz := p_start - make_interval(mins => greatest(coalesce(p_setup, 0), 0));
  v_hold_end timestamptz := p_end + make_interval(mins => greatest(coalesce(p_cleanup, 0), 0));
  v_closed_booked boolean;
  v_ls timestamp;
  v_le timestamp;
  v_d date;
begin
  select * into v_s from public.spaces s where s.id = p_space_id;
  if not found then
    return 'closed';
  end if;
  select l.timezone into v_tz from public.locations l where l.id = v_s.location_id and l.organization_id = v_s.organization_id;
  select bool_or(c.starts_at < p_end and c.ends_at > p_start) into v_closed_booked
  from public.space_closures c
  where c.organization_id = v_s.organization_id and c.location_id = v_s.location_id
    and c.starts_at < v_hold_end and c.ends_at > v_hold_start
    and (c.space_id is null or c.space_id = v_s.id or c.space_id = v_s.parent_space_id
         or c.space_id in (select k.id from public.spaces k
                           where k.parent_space_id = v_s.id and k.organization_id = v_s.organization_id
                             and k.archived_at is null));
  if v_closed_booked is not null then
    return case when v_closed_booked then 'closed' else 'closed_buffer' end;
  end if;
  v_hours_space := case
    when exists (select 1 from public.space_hours h where h.space_id = v_s.id) then v_s.id
    when v_s.parent_space_id is not null
         and exists (select 1 from public.space_hours h where h.space_id = v_s.parent_space_id) then v_s.parent_space_id
  end;
  if v_hours_space is null then
    return null;
  end if;
  v_ls := p_start at time zone v_tz;
  v_le := p_end at time zone v_tz;
  if v_le <= v_ls then
    -- An autumn clock change can make a short booking end "before" it starts in local time.
    v_le := v_ls + (p_end - p_start);
  end if;
  v_d := v_ls::date;
  -- A booking lasts at most 24 hours, so this runs at most 3 times.
  while v_d::timestamp < v_le loop
    if not coalesce(
         (select range_agg(tsrange(v_d + h.opens_at, v_d + h.closes_at, '[)'))
          from public.space_hours h
          where h.space_id = v_hours_space and h.day_of_week = extract(isodow from v_d)
            and (h.effective_from is null or h.effective_from <= v_d)
            and (h.effective_to is null or h.effective_to >= v_d)),
         '{}'::tsmultirange)
       @> tsrange(greatest(v_ls, v_d::timestamp), least(v_le, (v_d + 1)::timestamp), '[)') then
      return 'outside_hours';
    end if;
    v_d := v_d + 1;
  end loop;
  return null;
end;
$$;

-- Refuse a booking the space is closed for (booked time, setup or cleanup) or outside its hours
-- (booked time), unless p_override (the caller has already been checked for facility_schedule
-- admin). Returns whether an override was used. Replaces the four-argument version (dropped below).
create function private.check_booking_time(
  p_space_id uuid, p_start timestamptz, p_end timestamptz, p_setup integer, p_cleanup integer, p_override boolean)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_why text := private.booking_time_refusal(p_space_id, p_start, p_end, p_setup, p_cleanup);
  v_name text;
begin
  if v_why is null then
    return false;
  end if;
  if coalesce(p_override, false) then
    return true;
  end if;
  select s.name into v_name from public.spaces s where s.id = p_space_id;
  if v_why = 'closed' then
    raise exception '% is closed at that time', v_name using errcode = 'check_violation', detail = 'closed';
  end if;
  if v_why = 'closed_buffer' then
    raise exception '% is closed during the setup or cleanup time', v_name using errcode = 'check_violation',
      detail = 'closed';
  end if;
  raise exception 'that time is outside the opening hours of %', v_name using errcode = 'check_violation',
    detail = 'outside_hours';
end;
$$;

revoke all on function
  private.booking_time_refusal(uuid, timestamptz, timestamptz, integer, integer),
  private.check_booking_time(uuid, timestamptz, timestamptz, integer, integer, boolean)
from public, anon, authenticated;

-- ===========================================================================
-- M1: a space with future bookings is not archived
-- ===========================================================================

-- BEFORE UPDATE OF archived_at: archiving a space is refused while it holds a future active booking
-- (its own, or as a child of a booked parent: both are holds on the space). Takes the per-space locks
-- the booking functions take (the space and its parents, in uuid order), so a booking made at the
-- same moment either is seen here or sees the space archived.
create function private.tg_spaces_booking_archive()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  if old.archived_at is not null or new.archived_at is null then
    return new;
  end if;
  for v_id in select distinct x from unnest(array[new.id, old.parent_space_id, new.parent_space_id]) x
              where x is not null order by x loop
    perform pg_advisory_xact_lock(hashtextextended('facility:space:' || v_id::text, 0));
  end loop;
  if exists (select 1 from public.booking_space_holds h
             where h.organization_id = new.organization_id and h.space_id = new.id
               and h.active and upper(h.held_range) > now()) then
    raise exception '% has future bookings. Cancel or move its future bookings first.', new.name
      using errcode = 'check_violation', detail = 'space_has_bookings';
  end if;
  return new;
end;
$$;
revoke all on function private.tg_spaces_booking_archive() from public, anon, authenticated;

create trigger spaces_booking_archive before update of archived_at on public.spaces
  for each row execute function private.tg_spaces_booking_archive();

-- ===========================================================================
-- Bookings: create_booking (L2, L5) and update_booking (M1, L2, L3); same signatures
-- ===========================================================================

-- As in 20261211000100, and: closures are checked against setup and cleanup too (L2); each booking
-- counts against booking_volume (L5).
create or replace function public.create_booking(
  p_location_id uuid, p_space_id uuid, p_title text, p_kind text, p_start_at timestamptz, p_end_at timestamptz,
  p_client_submission_id uuid, p_setup_minutes integer default 0, p_cleanup_minutes integer default 0,
  p_contact_name text default null, p_contact_note text default null, p_override boolean default false)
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
  v_b public.bookings%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'facility_schedule', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_l.organization_id);
  if v_me is null or v_me not in (select private.my_person_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_client_submission_id is null then
    raise exception 'a booking needs a submission id' using errcode = 'invalid_parameter_value';
  end if;

  v_prev := private.booking_submission_replay(v_me, p_client_submission_id, v_l.id);
  if v_prev is not null then
    return v_prev;
  end if;

  perform private.enforce_write_limit('booking_edit');
  perform private.enforce_write_volume('booking_volume', 1);
  if coalesce(p_override, false)
     and public.has_permission(v_l.organization_id, v_l.id, 'facility_schedule', 'admin') is not true then
    raise exception 'only a facility schedule admin can book outside opening hours' using errcode = 'insufficient_privilege';
  end if;
  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_space_id is null or not exists (
       select 1 from public.spaces s
       where s.id = p_space_id and s.organization_id = v_l.organization_id and s.location_id = v_l.id
         and s.archived_at is null) then
    raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
  end if;
  perform private.check_booking_fields(p_title, p_kind, p_start_at, p_end_at, p_setup_minutes, p_cleanup_minutes,
                                       p_contact_name, p_contact_note);

  v_b.organization_id := v_l.organization_id;
  v_b.location_id := v_l.id;
  v_b.space_id := p_space_id;
  v_b.title := btrim(p_title);
  v_b.kind := p_kind;
  v_b.start_at := p_start_at;
  v_b.end_at := p_end_at;
  v_b.setup_minutes := p_setup_minutes;
  v_b.cleanup_minutes := p_cleanup_minutes;
  v_b.contact_name := nullif(btrim(p_contact_name), '');
  v_b.contact_note := nullif(btrim(p_contact_note), '');
  v_b.created_by_person_id := v_me;
  v_b.client_submission_id := p_client_submission_id;
  v_b.hours_override := private.check_booking_time(p_space_id, p_start_at, p_end_at, p_setup_minutes,
                                                   p_cleanup_minutes, p_override);

  begin
    v_b := private.write_booking(v_b);
  exception when unique_violation then
    -- A concurrent retry with the same submission id won.
    v_prev := private.booking_submission_replay(v_me, p_client_submission_id, v_l.id);
    if v_prev is not null then
      return v_prev;
    end if;
    raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
  end;
  return v_b.id;
end;
$$;

-- As in 20261211000100, and:
--   M1  a booking whose space is archived is refused ("the space of this booking is archived");
--   L2  opening hours and closures are checked again whenever the space, the start, the end, the
--       setup or the cleanup changes (closures against setup and cleanup too);
--   L3  both space locks (old and new) are taken in uuid order before the holds are rewritten.
create or replace function public.update_booking(
  p_booking_id uuid, p_space_id uuid, p_title text, p_start_at timestamptz, p_end_at timestamptz,
  p_setup_minutes integer, p_cleanup_minutes integer, p_contact_name text, p_contact_note text,
  p_override boolean default false)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_b public.bookings%rowtype;
  v_old public.bookings%rowtype;
  v_moved boolean;
  v_holds boolean;
  v_override boolean;
  v_id uuid;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_b from public.bookings b where b.id = p_booking_id;
  if not found or public.has_permission(v_b.organization_id, v_b.location_id, 'facility_schedule', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('booking_edit');
  if coalesce(p_override, false)
     and public.has_permission(v_b.organization_id, v_b.location_id, 'facility_schedule', 'admin') is not true then
    raise exception 'only a facility schedule admin can book outside opening hours' using errcode = 'insufficient_privilege';
  end if;
  select * into v_old from public.bookings b where b.id = p_booking_id for update;
  if v_old.status <> 'confirmed' then
    raise exception 'this booking is cancelled' using errcode = 'invalid_parameter_value';
  end if;
  if v_old.end_at <= now() then
    raise exception 'a booking that has ended cannot change' using errcode = 'invalid_parameter_value';
  end if;
  if exists (select 1 from public.spaces s
             where s.id = v_old.space_id and s.organization_id = v_old.organization_id and s.archived_at is not null) then
    raise exception 'the space of this booking is archived: cancel the booking, or restore the space first'
      using errcode = 'invalid_parameter_value';
  end if;
  if p_space_id is distinct from v_old.space_id and (p_space_id is null or not exists (
       select 1 from public.spaces s
       where s.id = p_space_id and s.organization_id = v_old.organization_id and s.location_id = v_old.location_id
         and s.archived_at is null)) then
    raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
  end if;
  perform private.check_booking_fields(p_title, v_old.kind, p_start_at, p_end_at, p_setup_minutes, p_cleanup_minutes,
                                       p_contact_name, p_contact_note);
  v_moved := (p_space_id, p_start_at, p_end_at) is distinct from (v_old.space_id, v_old.start_at, v_old.end_at);
  v_holds := v_moved or (p_setup_minutes, p_cleanup_minutes) is distinct from (v_old.setup_minutes, v_old.cleanup_minutes);
  v_override := case when v_holds
                     then private.check_booking_time(p_space_id, p_start_at, p_end_at, p_setup_minutes, p_cleanup_minutes,
                                                     p_override)
                     else v_old.hours_override end;

  update public.bookings b
  set space_id = p_space_id, title = btrim(p_title), start_at = p_start_at, end_at = p_end_at,
      setup_minutes = p_setup_minutes, cleanup_minutes = p_cleanup_minutes,
      contact_name = nullif(btrim(p_contact_name), ''), contact_note = nullif(btrim(p_contact_note), ''),
      hours_override = v_override
  where b.id = v_old.id
    and (b.space_id, b.title, b.start_at, b.end_at, b.setup_minutes, b.cleanup_minutes, b.contact_name, b.contact_note,
         b.hours_override)
        is distinct from (p_space_id, btrim(p_title), p_start_at, p_end_at, p_setup_minutes, p_cleanup_minutes,
                          nullif(btrim(p_contact_name), ''), nullif(btrim(p_contact_note), ''), v_override)
  returning * into v_b;
  if v_b.id is null then
    return;   -- nothing changed
  end if;
  if v_holds then
    -- The old and the new space's locks, in uuid order (as tg_spaces_booking_move), so two moves
    -- in opposite directions cannot deadlock and a child added under either now is not missed.
    for v_id in select distinct x from unnest(array[v_old.space_id, v_b.space_id]) x order by x loop
      perform pg_advisory_xact_lock(hashtextextended('facility:space:' || v_id::text, 0));
    end loop;
    delete from public.booking_space_holds h where h.booking_id = v_b.id;
    perform private.place_booking_holds(v_b);
  end if;
  if v_moved then
    perform private.emit_booking_event('booking.rescheduled', v_b,
      jsonb_build_object('previous_space_id', v_old.space_id, 'previous_start_at', v_old.start_at,
                         'previous_end_at', v_old.end_at));
  end if;
end;
$$;

-- ===========================================================================
-- Series: create_booking_series gains dst_dates (L4), closures with buffers (L2) and the volume
-- limit (L5). A new output column, so drop and create; the grants are restated as before.
-- ===========================================================================
drop function public.create_booking_series(uuid, uuid, text, text, integer[], time, integer, date, date, uuid, integer,
                                           integer, text, text, boolean, boolean);

-- Book a space every week on p_days_of_week (ISO 1 = Monday .. 7 = Sunday) at p_start_time (local)
-- for p_duration_minutes, from p_starts_on (today or later) to p_ends_on (at most 52 weeks, at most
-- 400 bookings). facility_schedule >= edit, with a person there; p_override as in create_booking
-- (admin only). Every booking is written in this one transaction.
--   Default (all or nothing): if any date clashes with another booking (clash_dates) or falls in a
--   closure (booked time, setup or cleanup) or outside opening hours (closed_dates), nothing is
--   written and series_id is null.
--   p_skip_conflicts: those dates are skipped and the rest are written (when no date is left,
--   nothing is written).
--   Either way, a date whose local start time does not exist or happens twice (a clock change) is
--   left out and listed in dst_dates, never written and never blocking: book it by hand.
-- Returns one row: series_id, booking_count, clash_dates, closed_dates, dst_dates. Same retry rule
-- as create_booking (a retry returns the first call's row). Each booking emits booking.confirmed and
-- counts against booking_volume (over it: PT429, nothing written).
create function public.create_booking_series(
  p_location_id uuid, p_space_id uuid, p_title text, p_kind text, p_days_of_week integer[], p_start_time time,
  p_duration_minutes integer, p_starts_on date, p_ends_on date, p_client_submission_id uuid,
  p_setup_minutes integer default 0, p_cleanup_minutes integer default 0, p_contact_name text default null,
  p_contact_note text default null, p_skip_conflicts boolean default false, p_override boolean default false)
returns table (series_id uuid, booking_count integer, clash_dates date[], closed_dates date[], dst_dates date[])
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_l public.locations%rowtype;
  v_me uuid;
  v_prev public.booking_series%rowtype;
  v_ser public.booking_series%rowtype;
  v_days smallint[];
  v_dates date[];
  v_d date;
  v_b public.bookings%rowtype;
  v_clash date[] := '{}';
  v_closed date[] := '{}';
  v_dst date[] := '{}';
  v_n integer := 0;
  v_any_override boolean := false;
  v_why text;
  v_override boolean := coalesce(p_override, false);
  v_skip boolean := coalesce(p_skip_conflicts, false);
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'facility_schedule', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_l.organization_id);
  if v_me is null or v_me not in (select private.my_person_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_client_submission_id is null then
    raise exception 'a series needs a submission id' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_prev from public.booking_series s
  where s.created_by_person_id = v_me and s.client_submission_id = p_client_submission_id;
  if found then
    if v_prev.location_id <> v_l.id then
      raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
    end if;
    return query select v_prev.id, v_prev.booking_count, v_prev.skipped_clash_dates, v_prev.skipped_closed_dates,
                        v_prev.skipped_dst_dates;
    return;
  end if;

  perform private.enforce_write_limit('booking_series');
  if v_override and public.has_permission(v_l.organization_id, v_l.id, 'facility_schedule', 'admin') is not true then
    raise exception 'only a facility schedule admin can book outside opening hours' using errcode = 'insufficient_privilege';
  end if;
  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_space_id is null or not exists (
       select 1 from public.spaces s
       where s.id = p_space_id and s.organization_id = v_l.organization_id and s.location_id = v_l.id
         and s.archived_at is null) then
    raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
  end if;
  if p_days_of_week is null or cardinality(p_days_of_week) > 7 or array_position(p_days_of_week, null) is not null
     or not (p_days_of_week <@ array[1, 2, 3, 4, 5, 6, 7]) then
    raise exception 'choose days of the week' using errcode = 'invalid_parameter_value';
  end if;
  v_days := p_days_of_week::smallint[];
  if not private.valid_days_of_week(v_days) then
    raise exception 'choose days of the week' using errcode = 'invalid_parameter_value';
  end if;
  if p_start_time is null then
    raise exception 'choose a start time' using errcode = 'invalid_parameter_value';
  end if;
  if p_duration_minutes is null or p_duration_minutes not between 1 and 1440 then
    raise exception 'a booking lasts 1 to 1440 minutes' using errcode = 'invalid_parameter_value';
  end if;
  if p_starts_on is null or p_ends_on is null or not isfinite(p_starts_on) or not isfinite(p_ends_on) then
    raise exception 'invalid date' using errcode = 'invalid_parameter_value';
  end if;
  if p_starts_on < (now() at time zone v_l.timezone)::date then
    raise exception 'a series starts today or later' using errcode = 'invalid_parameter_value';
  end if;
  if p_ends_on < p_starts_on then
    raise exception 'a series ends on or after its first day' using errcode = 'invalid_parameter_value';
  end if;
  if p_ends_on >= p_starts_on + 364 then
    raise exception 'a series spans at most 52 weeks' using errcode = 'invalid_parameter_value';
  end if;
  select array_agg(d::date order by d) into v_dates
  from generate_series(p_starts_on::timestamp, p_ends_on::timestamp, interval '1 day') d
  where extract(isodow from d)::smallint = any (v_days);
  if v_dates is null then
    raise exception 'no dates match those days' using errcode = 'invalid_parameter_value';
  end if;
  if cardinality(v_dates) > private.max_bookings_per_series() then
    raise exception 'a series holds at most 400 bookings' using errcode = 'invalid_parameter_value';
  end if;
  -- The shared fields, checked on the last date (it must end in the future and start within the
  -- horizon; every earlier date then starts within it too).
  perform private.check_booking_fields(
    p_title, p_kind, (v_dates[cardinality(v_dates)] + p_start_time) at time zone v_l.timezone,
    ((v_dates[cardinality(v_dates)] + p_start_time) at time zone v_l.timezone) + make_interval(mins => p_duration_minutes),
    p_setup_minutes, p_cleanup_minutes, p_contact_name, p_contact_note);

  begin
    insert into public.booking_series (organization_id, location_id, space_id, title, kind, days_of_week, start_time,
                                       duration_minutes, setup_minutes, cleanup_minutes, starts_on, ends_on,
                                       contact_name, contact_note, created_by_person_id, client_submission_id)
    values (v_l.organization_id, v_l.id, p_space_id, btrim(p_title), p_kind, v_days, p_start_time,
            p_duration_minutes, p_setup_minutes, p_cleanup_minutes, p_starts_on, p_ends_on,
            nullif(btrim(p_contact_name), ''), nullif(btrim(p_contact_note), ''), v_me, p_client_submission_id)
    returning * into v_ser;

    -- At most 400 dates (checked above).
    foreach v_d in array v_dates loop
      v_b := null;
      v_b.organization_id := v_l.organization_id;
      v_b.location_id := v_l.id;
      v_b.space_id := p_space_id;
      v_b.series_id := v_ser.id;
      v_b.title := v_ser.title;
      v_b.kind := p_kind;
      v_b.start_at := (v_d + p_start_time) at time zone v_l.timezone;
      v_b.end_at := v_b.start_at + make_interval(mins => p_duration_minutes);
      v_b.setup_minutes := p_setup_minutes;
      v_b.cleanup_minutes := p_cleanup_minutes;
      v_b.contact_name := v_ser.contact_name;
      v_b.contact_note := v_ser.contact_note;
      v_b.created_by_person_id := v_me;
      if v_b.end_at <= now() then
        -- Today's time has already passed: not booked, not reported.
        continue;
      end if;
      if private.local_time_status(v_d + p_start_time, v_l.timezone) <> 'ok' then
        -- A clock change: that local start time does not exist or happens twice. Left out, listed.
        v_dst := v_dst || v_d;
        continue;
      end if;
      v_why := private.booking_time_refusal(p_space_id, v_b.start_at, v_b.end_at, p_setup_minutes, p_cleanup_minutes);
      if v_why is not null and not v_override then
        v_closed := v_closed || v_d;
        continue;
      end if;
      v_b.hours_override := v_why is not null;
      begin
        perform private.write_booking(v_b);
        v_n := v_n + 1;
        v_any_override := v_any_override or v_b.hours_override;
      exception when exclusion_violation then
        v_clash := v_clash || v_d;
      end;
    end loop;

    if v_n = 0 or (not v_skip and (cardinality(v_clash) > 0 or cardinality(v_closed) > 0)) then
      raise exception 'series not written' using errcode = 'RR001';
    end if;
    -- L5: every booking written counts (over the limit: PT429, and all of this rolls back).
    perform private.enforce_write_volume('booking_volume', v_n);
    update public.booking_series s
    set booking_count = v_n, skipped_clash_dates = v_clash, skipped_closed_dates = v_closed,
        skipped_dst_dates = v_dst, hours_override = v_any_override
    where s.id = v_ser.id;
  exception
    when sqlstate 'RR001' then
      -- Everything in this block (the series, its bookings, holds and events) is rolled back.
      return query select null::uuid, 0, v_clash, v_closed, v_dst;
      return;
    when unique_violation then
      -- A concurrent retry with the same submission id won.
      select * into v_prev from public.booking_series s
      where s.created_by_person_id = v_me and s.client_submission_id = p_client_submission_id;
      if found and v_prev.location_id = v_l.id then
        return query select v_prev.id, v_prev.booking_count, v_prev.skipped_clash_dates, v_prev.skipped_closed_dates,
                            v_prev.skipped_dst_dates;
        return;
      end if;
      raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
  end;
  return query select v_ser.id, v_n, v_clash, v_closed, v_dst;
end;
$$;

revoke all on function
  public.create_booking_series(uuid, uuid, text, text, integer[], time, integer, date, date, uuid, integer, integer, text, text, boolean, boolean)
from public, anon, authenticated;
grant execute on function
  public.create_booking_series(uuid, uuid, text, text, integer[], time, integer, date, date, uuid, integer, integer, text, text, boolean, boolean)
to authenticated, service_role;

-- ===========================================================================
-- L2: find_free_spaces leaves out a space closed during the setup or cleanup (same signature)
-- ===========================================================================
create or replace function public.find_free_spaces(
  p_location_id uuid, p_start timestamptz, p_end timestamptz, p_setup_minutes integer default 0,
  p_cleanup_minutes integer default 0)
returns table (space_id uuid, space_name text, parent_space_id uuid, space_kind_id uuid, capacity integer)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_l public.locations%rowtype;
  v_range tstzrange;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'facility_schedule', 'view') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_start is null or p_end is null or not isfinite(p_start) or not isfinite(p_end) then
    raise exception 'invalid time' using errcode = 'invalid_parameter_value';
  end if;
  if p_end <= p_start then
    raise exception 'a booking ends after it starts' using errcode = 'invalid_parameter_value';
  end if;
  if p_end - p_start > interval '24 hours' then
    raise exception 'a booking lasts at most 24 hours' using errcode = 'invalid_parameter_value';
  end if;
  if p_setup_minutes is null or p_cleanup_minutes is null
     or p_setup_minutes not between 0 and 240 or p_cleanup_minutes not between 0 and 240 then
    raise exception 'setup and cleanup are 0 to 240 minutes' using errcode = 'invalid_parameter_value';
  end if;
  v_range := tstzrange(p_start - make_interval(mins => p_setup_minutes), p_end + make_interval(mins => p_cleanup_minutes), '[)');
  return query
  select s.id, s.name, s.parent_space_id, s.space_kind_id, s.capacity
  from public.spaces s
  where s.organization_id = v_l.organization_id and s.location_id = v_l.id and s.archived_at is null
    and not exists (select 1 from public.booking_space_holds h
                    where h.active and h.space_id = any (private.booking_hold_spaces(s.id)) and h.held_range && v_range)
    and private.booking_time_refusal(s.id, p_start, p_end, p_setup_minutes, p_cleanup_minutes) is null
  order by coalesce(s.parent_space_id, s.id), s.parent_space_id nulls first, s.sort_order, s.name;
end;
$$;

-- Every caller now uses the versions with setup and cleanup.
drop function private.check_booking_time(uuid, timestamptz, timestamptz, boolean);
drop function private.booking_time_refusal(uuid, timestamptz, timestamptz);

-- ===========================================================================
-- L1: booking contacts are not readable by every viewer
-- ===========================================================================
-- authenticated keeps SELECT on every column except contact_name and contact_note (RLS unchanged).
-- service_role still reads neither table (20261211000100).
revoke select on table public.bookings, public.booking_series from authenticated;
grant select (id, organization_id, location_id, space_id, series_id, title, kind, start_at, end_at, setup_minutes,
              cleanup_minutes, status, program_session_id, hours_override, created_by_person_id, cancelled_at,
              cancelled_by_person_id, confirmed_event_id, client_submission_id, created_at, updated_at)
  on table public.bookings to authenticated;
grant select (id, organization_id, location_id, space_id, title, kind, days_of_week, start_time, duration_minutes,
              setup_minutes, cleanup_minutes, starts_on, ends_on, booking_count, skipped_clash_dates,
              skipped_closed_dates, skipped_dst_dates, cancelled_from, hours_override, created_by_person_id,
              client_submission_id, created_at, updated_at)
  on table public.booking_series to authenticated;

-- The contact name and note of a booking, for facility_schedule >= edit at its location (the
-- people who can change them); 42501 for anyone else and for a booking the caller cannot see.
-- One row (both may be null).
create function public.booking_contact(p_booking_id uuid)
returns table (contact_name text, contact_note text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_b public.bookings%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_b from public.bookings b where b.id = p_booking_id;
  if not found or public.has_permission(v_b.organization_id, v_b.location_id, 'facility_schedule', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  return query select v_b.contact_name, v_b.contact_note;
end;
$$;
revoke all on function public.booking_contact(uuid) from public, anon, authenticated;
grant execute on function public.booking_contact(uuid) to authenticated, service_role;

-- ===========================================================================
-- M2: a workflow-rule task on booking.confirmed follows the booking as it is now
-- ===========================================================================
-- Same signature and behaviour as 20261112000300, except for a booking.confirmed event about a
-- booking: nothing is made (null) unless the booking is still confirmed and recorded this event as
-- its confirmation, read FOR SHARE (a cancel or a move waits for this to commit, so its
-- booking.cancelled / booking.rescheduled sees the task); the due time is anchored on the booking's
-- start as it is now and the task is at its space as it is now. A retry still returns the task the
-- event already made.
create or replace function public.create_task_from_event(p_event_id uuid, p_rule_id uuid)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_e public.outbox_events%rowtype;
  v_r public.workflow_rules%rowtype;
  v_tpl public.task_templates%rowtype;
  v_b public.bookings%rowtype;
  v_anchor timestamptz;
  v_space uuid;
  v_person uuid;
  v_t public.tasks%rowtype;
begin
  perform private.assert_service_caller();
  select * into v_e from public.outbox_events e where e.id = p_event_id;
  if not found then
    raise exception 'no such event' using errcode = 'invalid_parameter_value';
  end if;
  if not exists (select 1 from public.match_workflow_rules(p_event_id) m where m.rule_id = p_rule_id) then
    return null;
  end if;
  select * into v_r from public.workflow_rules r where r.id = p_rule_id;
  select * into v_tpl from public.task_templates t where t.id = v_r.task_template_id;

  -- Fast path for a retry.
  select * into v_t from public.tasks t where t.source_event_id = v_e.id and t.task_template_id = v_tpl.id;
  if found then
    return v_t.id;
  end if;

  if v_e.type = 'booking.confirmed' and v_e.entity_table = 'bookings' then
    select * into v_b from public.bookings b
    where b.id = v_e.entity_id and b.organization_id = v_e.organization_id
    for share;
    if not found or v_b.status <> 'confirmed' or v_b.confirmed_event_id is distinct from v_e.id then
      return null;
    end if;
    v_anchor := v_b.start_at;
    v_space := v_b.space_id;
  else
    begin
      v_anchor := (v_e.payload ->> 'anchor_at')::timestamptz;
    exception when others then
      v_anchor := null;
    end;
    v_anchor := coalesce(v_anchor, v_e.created_at);

    begin
      v_space := (v_e.payload ->> 'space_id')::uuid;
    exception when others then
      v_space := null;
    end;
  end if;
  if v_space is not null and not exists (
       select 1 from public.spaces s
       where s.id = v_space and s.organization_id = v_e.organization_id and s.location_id = v_e.location_id) then
    v_space := null;
  end if;

  v_person := case when v_tpl.assign_to = 'person'
                        and private.valid_task_assignee(v_e.organization_id, v_e.location_id, v_tpl.assign_person_id)
                   then v_tpl.assign_person_id end;

  insert into public.tasks (
    organization_id, location_id, space_id, title, instructions, priority, due_at,
    assigned_person_id, assigned_job_title_id, source_event_id, source_rule_id, task_template_id)
  values (
    v_e.organization_id, v_e.location_id, v_space, v_tpl.title, v_tpl.instructions, v_tpl.default_priority,
    case when v_tpl.due_offset_minutes is not null then v_anchor + make_interval(mins => v_tpl.due_offset_minutes) end,
    v_person,
    case when v_tpl.assign_to = 'job_title' then v_tpl.assign_job_title_id end,
    v_e.id, v_r.id, v_tpl.id)
  on conflict (source_event_id, task_template_id) do nothing
  returning * into v_t;

  if v_t.id is null then
    -- A concurrent run inserted it first.
    select t.id into v_t.id from public.tasks t where t.source_event_id = v_e.id and t.task_template_id = v_tpl.id;
    return v_t.id;
  end if;

  perform private.record_task_change(v_t, 'created', null, null, v_e.id, v_e.correlation_id);
  return v_t.id;
end;
$$;
-- Grants unchanged by create or replace (service_role only, 20261112000300).
