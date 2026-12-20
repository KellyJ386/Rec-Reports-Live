-- Lane 10 review fixes (schedule imports). 20261224000100 may already be shared, so it is not
-- edited; everything here replaces or adds to it. See docs/SECURITY.md "Schedule imports review
-- fixes (20261224000200)" for the behaviour each item gives.
--
--   R1  (medium) no volume cap. A source holds at most 5,000 confirmed upcoming (end in the future)
--       imported bookings (private.max_import_future_bookings). apply_import_run counts what it will
--       keep (the upcoming bookings now, less the ones a complete read will remove); a new or
--       returning booking, or one moved from the past into the future, past that room is skipped,
--       counted in skipped, and named in a warning ("This source holds the most upcoming bookings it
--       can (5,000). N new ones were skipped."). A skipped event owns no confirmed booking, so a
--       complete read still removes what the feed no longer has (a re-keyed feed converges).
--       Per location, the booking events the imports emit are counted per clock hour (UTC) in
--       private.import_event_hours; a run that would take the hour past 10,000
--       (private.import_event_budget, at least two full runs' worth so one run always fits in an empty
--       hour) is refused, nothing written: status refused, "This sync would make too many changes at
--       once. It will try again next hour." (refused_removals null, so no waiver can be confirmed for
--       it). An archive counts its booking.cancelled events too (never refused), and cancels at most
--       5,000 bookings (the cap; was 100,000).
--   R2  a booking the feed moved from the future into the past kept its open booking tasks: when the
--       old end is in the future, the new end is in the past and confirmed_event_id is set, the apply
--       emits booking.cancelled with imported: true, moved_to_past: true and the confirmation's id,
--       and clears confirmed_event_id (moved back into the future, it is confirmed again).
--       cancel_booking_tasks accepts such an event for an imported booking (the confirmation must be
--       that booking's booking.confirmed event) and cancels that confirmation's open tasks;
--       match_workflow_rules does not treat it as a cancellation.
--   R3  secrets could reach last_error, runs.error and the audit log: fail_import_run (and the
--       apply's warnings) replace the run's feed link, the link without https://, its host and path,
--       the DaySmart key and the DaySmart secret with [secret] (case ignored, read inside the definer
--       function) before the text is made plain and stored. The audit trigger redacts
--       schedule_import_sources.last_error and schedule_import_runs.error (and warnings, as before).
--   R4  an archived source kept its link or key: archiving deletes its private.schedule_import_secrets
--       row and clears secret_masked and secret_updated_at; a run holding the lock is stopped (failed,
--       "The source was paused or archived during the sync.", not a failure of the source). A restored
--       source needs the link or key again (start_import_run answers no_secret).
--   R5  apply_import_run and fail_import_run locked the run row before the source row, the reverse of
--       start_import_run: both now read the run's source without a lock, lock the source row, then the
--       run row. The rule save and delete functions lock the source row before any space lock.
--   R6  a running sync went on after facility_schedule was switched off at the location or the
--       location was archived: import_run_secret (now volatile) and apply_import_run treat that like a
--       pause. The run fails ("Facility schedule was switched off here, or the location was archived,
--       during the sync."), writes nothing, releases the lock and is not a failure of the source.
--       import_run_secret then answers {"status": "stopped"} instead of the link (also for a paused
--       source, which got 55000 before).
--   R7  the removal waiver was not tied to the refusal: a refusal for removals stores its
--       refused_removals on the source too (schedule_import_sources.last_refused_removals, cleared by any
--       other result), and confirm_import_removal needs it (55000, DETAIL no_refused_removal, "The
--       last sync was not held back for removals, so there is nothing to confirm.") and p_max_removals
--       at most that number (22023, DETAIL removal_waiver_too_big, "The last sync would have removed N
--       bookings. Confirm N or fewer."). Any change to the source (save_import_source,
--       set_import_source_secret, set_import_source_status) or to its place or kind rules clears the
--       waiver, and so does any sync that ends ok.
--   R8  runs were pruned only for the source being started: import_sources_due (now volatile) deletes
--       up to 5,000 finished runs older than 90 days, of any source, on each call (index on started_at).
--   Finding 9 (the source name in the lock message) is accepted as is.

-- ===========================================================================
-- R1: constants and the hourly event count
-- ===========================================================================

-- A source holds at most this many confirmed imported bookings that end in the future.
create function private.max_import_future_bookings()
returns integer language sql immutable set search_path = '' as $$ select 5000 $$;
-- Booking events the imports of one location may emit in one clock hour (UTC). At least two runs'
-- worth (5,000 events and 5,000 removals), so a single run always fits in an empty hour.
create function private.import_event_budget()
returns integer language sql immutable set search_path = '' as $$ select 10000 $$;
revoke all on function private.max_import_future_bookings(), private.import_event_budget()
from public, anon, authenticated;

-- One row per location and clock hour (UTC): how many booking events its imports emitted. Only the
-- definer functions below read or write it; rows older than a day go when a location adds to it.
create table private.import_event_hours (
  location_id uuid not null,
  organization_id uuid not null,
  hour_start timestamptz not null check (isfinite(hour_start)),
  events integer not null default 0 check (events >= 0),
  primary key (location_id, hour_start),
  foreign key (location_id, organization_id) references public.locations (id, organization_id) on delete cascade
);
alter table private.import_event_hours enable row level security;
revoke all on table private.import_event_hours from public, anon, authenticated, service_role;

-- Booking events emitted by the imports of a location in the current clock hour (UTC).
create function private.import_events_used(p_location_id uuid)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((select h.events from private.import_event_hours h
                   where h.location_id = p_location_id and h.hour_start = date_trunc('hour', now(), 'UTC')), 0)
$$;

-- Add p_n booking events to the current clock hour of a location.
create function private.import_events_add(p_organization_id uuid, p_location_id uuid, p_n integer)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  if coalesce(p_n, 0) <= 0 then
    return;
  end if;
  insert into private.import_event_hours as h (location_id, organization_id, hour_start, events)
  values (p_location_id, p_organization_id, date_trunc('hour', now(), 'UTC'), p_n)
  on conflict (location_id, hour_start) do update set events = least(h.events + excluded.events, 1000000000);
  delete from private.import_event_hours h
  where h.location_id = p_location_id and h.hour_start < date_trunc('hour', now(), 'UTC') - interval '1 day';
end;
$$;

-- ===========================================================================
-- R3: secrets out of error texts
-- ===========================================================================

-- p_text with the source's feed link, the link without https://, its host and path, the DaySmart key
-- and the DaySmart secret replaced by [secret] (case ignored; longest first; values under 4
-- characters are left alone). Reads private.schedule_import_secrets with the owner's rights.
create function private.import_redact_secrets(p_source_id uuid, p_text text)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_x private.schedule_import_secrets%rowtype;
  v_out text := p_text;
  v_rest text;
  v_val text;
  v_low text;
  v_pos integer;
  v_i integer;
begin
  if p_text is null or p_text = '' then
    return p_text;
  end if;
  select * into v_x from private.schedule_import_secrets x where x.source_id = p_source_id;
  if not found then
    return p_text;
  end if;
  v_rest := substring(v_x.feed_url from '^[Hh][Tt][Tt][Pp][Ss]://(.*)$');
  for v_val in
    select q.x from (
      select distinct x from unnest(array[v_x.feed_url, v_rest, substring(v_rest from '^[^?#]*'), v_x.api_key, v_x.api_secret]) x
      where x is not null and char_length(x) >= 4) q
    order by char_length(q.x) desc, q.x
  loop
    v_low := lower(v_val);
    v_pos := 1;
    loop
      v_i := strpos(substr(lower(v_out), v_pos), v_low);
      exit when v_i = 0;
      v_i := v_i + v_pos - 1;
      v_out := overlay(v_out placing '[secret]' from v_i for char_length(v_val));
      v_pos := v_i + 8;
    end loop;
  end loop;
  return v_out;
end;
$$;

-- R6: why a running sync of this source must stop, or null when it may go on: the source paused or
-- archived, its location archived, or facility_schedule switched off there.
create function private.import_stop_reason(p_s public.schedule_import_sources)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when p_s.status <> 'active' then 'The source was paused or archived during the sync.'
    when exists (select 1 from public.locations l
                 where l.id = p_s.location_id and l.organization_id = p_s.organization_id and l.archived_at is not null)
         or not private.module_enabled_at(p_s.location_id, 'facility_schedule')
      then 'Facility schedule was switched off here, or the location was archived, during the sync.'
  end
$$;

-- R7: what the source's last refused sync would have removed (null unless its last status is a
-- refusal for removals). confirm_import_removal caps a waiver at it.
alter table public.schedule_import_sources
  add column last_refused_removals integer check (last_refused_removals is null or last_refused_removals >= 1),
  add constraint schedule_import_sources_refused_removals check (last_refused_removals is null or last_status = 'refused');

-- Same as 20261224000100, plus: last_refused_removals is cleared (a refusal for removals sets it
-- again right after, in apply_import_run).
create or replace function private.import_record_failure(p_source_id uuid, p_run_id uuid, p_status text, p_error text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_s public.schedule_import_sources%rowtype;
begin
  update public.schedule_import_sources s
  set last_status = p_status, last_error = p_error, last_refused_removals = null,
      consecutive_failures = least(s.consecutive_failures + 1, 1000000),
      lock_run_id = case when s.lock_run_id = p_run_id then null else s.lock_run_id end,
      lock_expires_at = case when s.lock_run_id = p_run_id then null else s.lock_expires_at end
  where s.id = p_source_id
  returning * into v_s;
  if v_s.id is null or v_s.alerted_at is not null or v_s.status = 'archived' then
    return;
  end if;
  perform private.emit_event(
    v_s.organization_id, v_s.location_id, 'schedule_import.failed', 'schedule_import_sources', v_s.id,
    jsonb_build_object('source_id', v_s.id, 'location_id', v_s.location_id, 'run_id', p_run_id, 'status', p_status));
  update public.schedule_import_sources s set alerted_at = now() where s.id = v_s.id;
end;
$$;

-- R7: clear a source's removal waiver (any change to the source or its rules).
create function private.clear_import_waiver(p_source_id uuid)
returns void
language sql
volatile
security definer
set search_path = ''
as $$
  update public.schedule_import_sources s
  set removal_waiver_max = null, removal_waiver_person_id = null, removal_waiver_expires_at = null
  where s.id = p_source_id and s.removal_waiver_max is not null
$$;

revoke all on function
  private.import_events_used(uuid),
  private.import_events_add(uuid, uuid, integer),
  private.import_redact_secrets(uuid, text),
  private.import_stop_reason(public.schedule_import_sources),
  private.clear_import_waiver(uuid)
from public, anon, authenticated;

-- R3: the audit log never holds an error text of a source or a run.
do $$
begin
  perform private.enable_audit('public.schedule_import_sources', 'id', array['last_error']);
  perform private.enable_audit('public.schedule_import_runs', 'id', array['warnings', 'error']);
end;
$$;

-- R8: the prune across all sources reads by start time.
create index schedule_import_runs_started_idx on public.schedule_import_runs (started_at);

-- ===========================================================================
-- R2: booking tasks of a booking moved into the past
-- ===========================================================================
-- Same signature as 20261211000100. Unchanged for a cancelled booking. Also: a booking.cancelled
-- event with moved_to_past true for an imported booking cancels the open tasks of the confirmation it
-- names (that booking's booking.confirmed event), whatever the booking's status now.
create or replace function public.cancel_booking_tasks(p_event_id uuid)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_e public.outbox_events%rowtype;
  v_b public.bookings%rowtype;
  v_t public.tasks%rowtype;
  v_conf uuid;
  v_from text;
  v_n integer := 0;
begin
  perform private.assert_service_caller();
  select * into v_e from public.outbox_events e where e.id = p_event_id;
  if not found or v_e.type <> 'booking.cancelled' or v_e.entity_table <> 'bookings' then
    return 0;
  end if;
  select * into v_b from public.bookings b
  where b.id = v_e.entity_id and b.organization_id = v_e.organization_id;
  if not found then
    return 0;
  end if;
  if v_b.source = 'imported' and v_e.payload ->> 'moved_to_past' = 'true'
     and jsonb_typeof(v_e.payload -> 'confirmed_event_id') = 'string'
     and (v_e.payload ->> 'confirmed_event_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    v_conf := (v_e.payload ->> 'confirmed_event_id')::uuid;
    if not exists (select 1 from public.outbox_events c
                   where c.id = v_conf and c.organization_id = v_b.organization_id and c.type = 'booking.confirmed'
                     and c.entity_table = 'bookings' and c.entity_id = v_b.id) then
      return 0;
    end if;
  elsif v_b.status = 'cancelled' and v_b.confirmed_event_id is not null then
    v_conf := v_b.confirmed_event_id;
  else
    return 0;
  end if;
  for v_t in
    select * from public.tasks t
    where t.organization_id = v_b.organization_id and t.source_event_id = v_conf
      and t.status in ('open', 'in_progress')
    order by t.id
    for update
  loop
    v_from := v_t.status;
    update public.tasks t set status = 'cancelled', cancelled_at = now() where t.id = v_t.id
    returning * into v_t;
    perform private.record_task_change(v_t, 'cancelled', v_from, null, v_e.id, v_e.correlation_id);
    v_n := v_n + 1;
  end loop;
  return v_n;
end;
$$;

-- Same as 20261112000600, plus: a booking.cancelled event that only says an imported booking moved
-- into the past (moved_to_past) matches no workflow rule (the booking was not cancelled).
create or replace function public.match_workflow_rules(p_event_id uuid)
returns table (rule_id uuid, task_template_id uuid)
language sql
stable
security definer
set search_path = ''
as $$
  select r.id, r.task_template_id
  from public.outbox_events e
  join public.workflow_rules r on r.organization_id = e.organization_id and r.event_type = e.type
  join public.task_templates t on t.id = r.task_template_id and t.organization_id = r.organization_id
  where e.id = p_event_id
    and (select auth.uid()) is null
    and e.causation_depth < private.outbox_max_causation_depth()
    and not (e.entity_table = 'tasks' and exists (
               select 1 from public.tasks st
               where st.id = e.entity_id and st.organization_id = e.organization_id
                 and st.source_rule_id is not null))
    and not (e.type = 'booking.cancelled' and coalesce(e.payload ->> 'moved_to_past', '') = 'true')
    and r.enabled and r.archived_at is null and t.archived_at is null
    and (r.location_id is null or r.location_id = e.location_id)
    and (t.location_id is null or t.location_id = e.location_id)
    and e.location_id is not null
    and private.workflow_condition_matches(r.condition, e.payload)
  order by r.id
$$;

-- ===========================================================================
-- Sources (R4, R7)
-- ===========================================================================

-- Same as 20261224000100, plus: a change clears the removal waiver (R7).
create or replace function public.save_import_source(
  p_source_id uuid, p_location_id uuid, p_name text, p_provider text, p_default_space_id uuid default null,
  p_default_kind text default null, p_window_past_days integer default null, p_window_future_days integer default null,
  p_daysmart_company text default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_s public.schedule_import_sources%rowtype;
  v_name text := btrim(p_name);
  v_kind text := coalesce(p_default_kind, 'other');
  v_past integer := coalesce(p_window_past_days, 7);
  v_future integer := coalesce(p_window_future_days, 180);
  v_company text := nullif(btrim(p_daysmart_company), '');
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'facility_schedule', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_source_id is not null then
    select * into v_s from public.schedule_import_sources s where s.id = p_source_id;
    -- A source of another location (or organization) is refused like an unknown id.
    if not found or v_s.organization_id <> v_l.organization_id or v_s.location_id <> v_l.id then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
  end if;
  perform private.enforce_write_limit('schedule_import_admin');
  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if v_name is null or char_length(v_name) not between 1 and 100 then
    raise exception 'a name needs 1 to 100 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_provider = 'activenet' then
    raise exception 'ACTIVE Net is not available yet' using errcode = 'invalid_parameter_value';
  end if;
  if p_provider is null or p_provider not in ('ical_feed', 'file', 'daysmart') then
    raise exception 'choose where the schedule comes from' using errcode = 'invalid_parameter_value';
  end if;
  if not (v_kind = any (private.booking_kinds())) then
    raise exception 'choose a kind of booking' using errcode = 'invalid_parameter_value';
  end if;
  if v_past not between 0 and 31 then
    raise exception 'look back 0 to 31 days' using errcode = 'invalid_parameter_value';
  end if;
  if v_future not between 1 and 400 then
    raise exception 'look ahead 1 to 400 days' using errcode = 'invalid_parameter_value';
  end if;
  if v_company is not null and p_provider <> 'daysmart' then
    raise exception 'a DaySmart company is only for DaySmart sources' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(v_company) > 100 then
    raise exception 'a DaySmart company has at most 100 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_default_space_id is not null and not exists (
       select 1 from public.spaces s
       where s.id = p_default_space_id and s.organization_id = v_l.organization_id and s.location_id = v_l.id
         and s.archived_at is null) then
    raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('schedule_imports:sources:' || v_l.id::text, 0));
  if p_source_id is not null then
    select * into v_s from public.schedule_import_sources s where s.id = p_source_id for update;
    if v_s.status = 'archived' then
      raise exception 'this source is archived' using errcode = 'invalid_parameter_value';
    end if;
    if p_provider <> v_s.provider then
      raise exception 'the kind of source cannot change' using errcode = 'invalid_parameter_value';
    end if;
    if p_default_space_id is not null and p_default_space_id is distinct from v_s.default_space_id then
      perform private.check_import_space_free(p_default_space_id);
    end if;
    begin
      update public.schedule_import_sources s
      set name = v_name, default_space_id = p_default_space_id, default_kind = v_kind, window_past_days = v_past,
          window_future_days = v_future, daysmart_company = v_company,
          removal_waiver_max = null, removal_waiver_person_id = null, removal_waiver_expires_at = null
      where s.id = v_s.id
        and (s.name, s.default_space_id, s.default_kind, s.window_past_days, s.window_future_days, s.daysmart_company)
            is distinct from (v_name, p_default_space_id, v_kind, v_past, v_future, v_company);
    exception when unique_violation then
      raise exception 'a source with that name already exists here' using errcode = 'invalid_parameter_value';
    end;
    return v_s.id;
  end if;

  if (select count(*) from public.schedule_import_sources s where s.location_id = v_l.id and s.archived_at is null)
     >= private.max_import_sources_per_location() then
    raise exception 'a location has at most 10 schedule sources' using errcode = 'check_violation',
      detail = 'too_many_import_sources';
  end if;
  if p_default_space_id is not null then
    perform private.check_import_space_free(p_default_space_id);
  end if;
  begin
    insert into public.schedule_import_sources (organization_id, location_id, name, provider, default_space_id, default_kind,
                                                window_past_days, window_future_days, daysmart_company, created_by_person_id)
    values (v_l.organization_id, v_l.id, v_name, p_provider, p_default_space_id, v_kind, v_past, v_future, v_company,
            public.current_person_id(v_l.organization_id))
    returning * into v_s;
  exception when unique_violation then
    raise exception 'a source with that name already exists here' using errcode = 'invalid_parameter_value';
  end;
  return v_s.id;
end;
$$;

-- Same as 20261224000100, plus: a new link or key clears the removal waiver (R7).
create or replace function public.set_import_source_secret(
  p_source_id uuid, p_feed_url text default null, p_api_key text default null, p_api_secret text default null)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_s public.schedule_import_sources%rowtype;
  v_problem text;
  v_key text := btrim(p_api_key);
  v_secret text := btrim(p_api_secret);
  v_masked text;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_s from public.schedule_import_sources s where s.id = p_source_id;
  if not found or public.has_permission(v_s.organization_id, v_s.location_id, 'facility_schedule', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('schedule_import_admin');
  select * into v_s from public.schedule_import_sources s where s.id = p_source_id for update;
  if v_s.status = 'archived' then
    raise exception 'this source is archived' using errcode = 'invalid_parameter_value';
  end if;
  if v_s.provider = 'file' then
    raise exception 'a file source has no link or key' using errcode = 'invalid_parameter_value';
  end if;
  if v_s.provider = 'ical_feed' then
    if p_api_key is not null or p_api_secret is not null then
      raise exception 'a calendar feed takes a link only' using errcode = 'invalid_parameter_value';
    end if;
    v_problem := private.import_feed_url_problem(p_feed_url);
    if v_problem is not null then
      raise exception '%', v_problem using errcode = 'invalid_parameter_value';
    end if;
    v_masked := private.mask_feed_url(p_feed_url);
    insert into private.schedule_import_secrets as x (source_id, organization_id, provider, feed_url, api_key, api_secret)
    values (v_s.id, v_s.organization_id, 'ical_feed', p_feed_url, null, null)
    on conflict (source_id) do update set feed_url = excluded.feed_url, api_key = null, api_secret = null, updated_at = now();
  else
    if p_feed_url is not null then
      raise exception 'DaySmart takes a key and a secret, not a link' using errcode = 'invalid_parameter_value';
    end if;
    if v_key is null or v_secret is null or char_length(v_key) not between 1 and 500
       or char_length(v_secret) not between 1 and 500
       or v_key ~ '[[:space:][:cntrl:]]' or v_secret ~ '[[:space:][:cntrl:]]' then
      raise exception 'enter the DaySmart key and secret' using errcode = 'invalid_parameter_value';
    end if;
    v_masked := 'DaySmart key …' || right(v_key, 2);
    insert into private.schedule_import_secrets as x (source_id, organization_id, provider, feed_url, api_key, api_secret)
    values (v_s.id, v_s.organization_id, 'daysmart', null, v_key, v_secret)
    on conflict (source_id) do update set feed_url = null, api_key = excluded.api_key, api_secret = excluded.api_secret,
                                          updated_at = now();
  end if;
  update public.schedule_import_sources s
  set secret_masked = v_masked, secret_updated_at = now(),
      removal_waiver_max = null, removal_waiver_person_id = null, removal_waiver_expires_at = null
  where s.id = v_s.id;
end;
$$;

-- Same as 20261224000100, plus:
--   every status change clears the removal waiver (R7);
--   archived: the run holding the lock is stopped (failed, not a failure of the source), the link or
--     key is deleted and secret_masked cleared (R4), at most 5,000 future bookings are cancelled (the
--     cap) and their booking.cancelled events count against the location's hour (R1).
create or replace function public.set_import_source_status(p_source_id uuid, p_status text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_s public.schedule_import_sources%rowtype;
  v_b public.bookings%rowtype;
  v_me uuid;
  v_prev text;
  v_sp uuid;
  v_n integer := 0;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_s from public.schedule_import_sources s where s.id = p_source_id;
  if not found or public.has_permission(v_s.organization_id, v_s.location_id, 'facility_schedule', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('schedule_import_admin');
  if p_status is null or p_status not in ('active', 'paused', 'archived') then
    raise exception 'choose active, paused or archived' using errcode = 'invalid_parameter_value';
  end if;
  v_me := public.current_person_id(v_s.organization_id);
  perform pg_advisory_xact_lock(hashtextextended('schedule_imports:sources:' || v_s.location_id::text, 0));
  select * into v_s from public.schedule_import_sources s where s.id = p_source_id for update;
  if v_s.status = p_status then
    return;
  end if;

  if p_status = 'archived' then
    -- The same lock an apply holds, so an apply of this location is not halfway through.
    perform pg_advisory_xact_lock(hashtextextended('schedule_imports:apply:' || v_s.location_id::text, 0));
    if v_s.lock_run_id is not null then
      update public.schedule_import_runs r
      set status = 'failed', finished_at = now(), error = 'The source was paused or archived during the sync.'
      where r.id = v_s.lock_run_id and r.source_id = v_s.id and r.status = 'running';
    end if;
    update public.schedule_import_sources s
    set status = 'archived', archived_at = now(), lock_run_id = null, lock_expires_at = null,
        removal_waiver_max = null, removal_waiver_person_id = null, removal_waiver_expires_at = null,
        secret_masked = null, secret_updated_at = null
    where s.id = v_s.id;
    delete from private.schedule_import_secrets x where x.source_id = v_s.id;
    v_prev := private.open_import_lock();
    -- A source holds at most 5,000 upcoming bookings (R1); the cap bounds the loop.
    for v_b in
      select * from public.bookings b
      where b.import_source_id = v_s.id and b.organization_id = v_s.organization_id and b.status = 'confirmed'
        and b.end_at > now()
      order by b.start_at, b.id
      limit private.max_import_future_bookings()
      for update
    loop
      if private.cancel_imported_booking(v_b, v_me) then
        v_n := v_n + 1;
      end if;
    end loop;
    perform private.close_import_lock(v_prev);
    perform private.import_events_add(v_s.organization_id, v_s.location_id, v_n);
    return;
  end if;

  if v_s.status = 'archived' then
    if (select count(*) from public.schedule_import_sources s where s.location_id = v_s.location_id and s.archived_at is null)
       >= private.max_import_sources_per_location() then
      raise exception 'a location has at most 10 schedule sources' using errcode = 'check_violation',
        detail = 'too_many_import_sources';
    end if;
    -- At most 201 spaces (the default space and 200 place rules).
    foreach v_sp in array private.import_source_spaces(v_s.id) loop
      perform private.check_import_space_free(v_sp);
    end loop;
  end if;
  begin
    update public.schedule_import_sources s
    set status = p_status, archived_at = null,
        removal_waiver_max = null, removal_waiver_person_id = null, removal_waiver_expires_at = null
    where s.id = v_s.id;
  exception when unique_violation then
    raise exception 'a source with that name already exists here' using errcode = 'invalid_parameter_value';
  end;
end;
$$;

-- ===========================================================================
-- Rules (R5, R7): the source row is locked before any space lock; a change clears the waiver
-- ===========================================================================

create or replace function public.save_import_place_rule(
  p_rule_id uuid, p_source_id uuid, p_match_type text, p_pattern text, p_space_id uuid, p_priority integer default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_s public.schedule_import_sources%rowtype;
  v_r public.schedule_import_place_rules%rowtype;
  v_pattern text := btrim(p_pattern);
  v_priority integer := coalesce(p_priority, 100);
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_s from public.schedule_import_sources s where s.id = p_source_id;
  if not found or public.has_permission(v_s.organization_id, v_s.location_id, 'facility_schedule', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_rule_id is not null then
    select * into v_r from public.schedule_import_place_rules r where r.id = p_rule_id;
    if not found or v_r.source_id <> v_s.id then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
  end if;
  perform private.enforce_write_limit('schedule_import_admin');
  if v_s.status = 'archived' then
    raise exception 'this source is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_match_type is null or p_match_type not in ('exact', 'prefix', 'contains') then
    raise exception 'choose is, starts with or contains' using errcode = 'invalid_parameter_value';
  end if;
  if v_pattern is null or char_length(v_pattern) not between 1 and 200 then
    raise exception 'a pattern needs 1 to 200 characters' using errcode = 'invalid_parameter_value';
  end if;
  if v_priority not between 0 and 1000 then
    raise exception 'the priority is 0 to 1000' using errcode = 'invalid_parameter_value';
  end if;
  if p_space_id is null or not exists (
       select 1 from public.spaces s
       where s.id = p_space_id and s.organization_id = v_s.organization_id and s.location_id = v_s.location_id
         and s.archived_at is null) then
    raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('schedule_imports:rules:' || v_s.id::text, 0));
  -- The source row before any space lock, as the apply takes them (R5).
  select * into v_s from public.schedule_import_sources s where s.id = v_s.id for update;
  if v_s.status = 'archived' then
    raise exception 'this source is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_rule_id is null or p_space_id is distinct from v_r.space_id then
    perform private.check_import_space_free(p_space_id);
  end if;
  if p_rule_id is not null then
    begin
      update public.schedule_import_place_rules r
      set match_type = p_match_type, pattern = v_pattern, space_id = p_space_id, priority = v_priority
      where r.id = v_r.id
        and (r.match_type, r.pattern, r.space_id, r.priority) is distinct from (p_match_type, v_pattern, p_space_id, v_priority);
    exception when unique_violation then
      raise exception 'a rule like that already exists' using errcode = 'invalid_parameter_value';
    end;
    if found then
      perform private.clear_import_waiver(v_s.id);
    end if;
    return v_r.id;
  end if;
  if (select count(*) from public.schedule_import_place_rules r where r.source_id = v_s.id)
     >= private.max_import_rules_per_source() then
    raise exception 'a source holds at most 200 place rules' using errcode = 'check_violation',
      detail = 'too_many_import_rules';
  end if;
  begin
    insert into public.schedule_import_place_rules (organization_id, location_id, source_id, match_type, pattern, space_id,
                                                    priority, created_by_person_id)
    values (v_s.organization_id, v_s.location_id, v_s.id, p_match_type, v_pattern, p_space_id, v_priority,
            public.current_person_id(v_s.organization_id))
    returning * into v_r;
  exception when unique_violation then
    raise exception 'a rule like that already exists' using errcode = 'invalid_parameter_value';
  end;
  perform private.clear_import_waiver(v_s.id);
  return v_r.id;
end;
$$;

create or replace function public.delete_import_place_rule(p_rule_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_r public.schedule_import_place_rules%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_r from public.schedule_import_place_rules r where r.id = p_rule_id;
  if not found or public.has_permission(v_r.organization_id, v_r.location_id, 'facility_schedule', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('schedule_import_admin');
  perform 1 from public.schedule_import_sources s where s.id = v_r.source_id for update;
  delete from public.schedule_import_place_rules r where r.id = v_r.id;
  if found then
    perform private.clear_import_waiver(v_r.source_id);
  end if;
end;
$$;

create or replace function public.save_import_kind_rule(
  p_rule_id uuid, p_source_id uuid, p_match_type text, p_pattern text, p_kind text, p_priority integer default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_s public.schedule_import_sources%rowtype;
  v_r public.schedule_import_kind_rules%rowtype;
  v_pattern text := btrim(p_pattern);
  v_priority integer := coalesce(p_priority, 100);
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_s from public.schedule_import_sources s where s.id = p_source_id;
  if not found or public.has_permission(v_s.organization_id, v_s.location_id, 'facility_schedule', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_rule_id is not null then
    select * into v_r from public.schedule_import_kind_rules r where r.id = p_rule_id;
    if not found or v_r.source_id <> v_s.id then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
  end if;
  perform private.enforce_write_limit('schedule_import_admin');
  if v_s.status = 'archived' then
    raise exception 'this source is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_match_type is null or p_match_type not in ('exact', 'prefix', 'contains') then
    raise exception 'choose is, starts with or contains' using errcode = 'invalid_parameter_value';
  end if;
  if v_pattern is null or char_length(v_pattern) not between 1 and 200 then
    raise exception 'a pattern needs 1 to 200 characters' using errcode = 'invalid_parameter_value';
  end if;
  if v_priority not between 0 and 1000 then
    raise exception 'the priority is 0 to 1000' using errcode = 'invalid_parameter_value';
  end if;
  if p_kind is null or not (p_kind = any (private.booking_kinds())) then
    raise exception 'choose a kind of booking' using errcode = 'invalid_parameter_value';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('schedule_imports:rules:' || v_s.id::text, 0));
  select * into v_s from public.schedule_import_sources s where s.id = v_s.id for update;
  if v_s.status = 'archived' then
    raise exception 'this source is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_rule_id is not null then
    begin
      update public.schedule_import_kind_rules r
      set match_type = p_match_type, pattern = v_pattern, kind = p_kind, priority = v_priority
      where r.id = v_r.id
        and (r.match_type, r.pattern, r.kind, r.priority) is distinct from (p_match_type, v_pattern, p_kind, v_priority);
    exception when unique_violation then
      raise exception 'a rule like that already exists' using errcode = 'invalid_parameter_value';
    end;
    if found then
      perform private.clear_import_waiver(v_s.id);
    end if;
    return v_r.id;
  end if;
  if (select count(*) from public.schedule_import_kind_rules r where r.source_id = v_s.id)
     >= private.max_import_rules_per_source() then
    raise exception 'a source holds at most 200 kind rules' using errcode = 'check_violation',
      detail = 'too_many_import_rules';
  end if;
  begin
    insert into public.schedule_import_kind_rules (organization_id, location_id, source_id, match_type, pattern, kind,
                                                   priority, created_by_person_id)
    values (v_s.organization_id, v_s.location_id, v_s.id, p_match_type, v_pattern, p_kind, v_priority,
            public.current_person_id(v_s.organization_id))
    returning * into v_r;
  exception when unique_violation then
    raise exception 'a rule like that already exists' using errcode = 'invalid_parameter_value';
  end;
  perform private.clear_import_waiver(v_s.id);
  return v_r.id;
end;
$$;

create or replace function public.delete_import_kind_rule(p_rule_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_r public.schedule_import_kind_rules%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_r from public.schedule_import_kind_rules r where r.id = p_rule_id;
  if not found or public.has_permission(v_r.organization_id, v_r.location_id, 'facility_schedule', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('schedule_import_admin');
  perform 1 from public.schedule_import_sources s where s.id = v_r.source_id for update;
  delete from public.schedule_import_kind_rules r where r.id = v_r.id;
  if found then
    perform private.clear_import_waiver(v_r.source_id);
  end if;
end;
$$;

-- ===========================================================================
-- R7: the waiver answers the last refusal
-- ===========================================================================
-- Same as 20261224000100, plus: the source's last sync must have been refused for removals
-- (last_status refused with last_refused_removals set; 55000, DETAIL no_refused_removal), and
-- p_max_removals is at most last_refused_removals (22023, DETAIL removal_waiver_too_big).
create or replace function public.confirm_import_removal(p_source_id uuid, p_max_removals integer)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_s public.schedule_import_sources%rowtype;
  v_me uuid;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_s from public.schedule_import_sources s where s.id = p_source_id;
  if not found or public.has_permission(v_s.organization_id, v_s.location_id, 'facility_schedule', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_s.organization_id);
  if v_me is null or v_me not in (select private.my_person_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('schedule_import_admin');
  if p_max_removals is null or p_max_removals not between 1 and 5000 then
    raise exception 'choose how many bookings may be removed (1 to 5,000)' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_s from public.schedule_import_sources s where s.id = p_source_id for update;
  if v_s.status = 'archived' then
    raise exception 'this source is archived' using errcode = 'invalid_parameter_value';
  end if;
  if v_s.last_status is distinct from 'refused' or v_s.last_refused_removals is null then
    raise exception 'The last sync was not held back for removals, so there is nothing to confirm.'
      using errcode = 'object_not_in_prerequisite_state', detail = 'no_refused_removal';
  end if;
  if p_max_removals > v_s.last_refused_removals then
    raise exception 'The last sync would have removed % %. Confirm % or fewer.', v_s.last_refused_removals,
      case when v_s.last_refused_removals = 1 then 'booking' else 'bookings' end, v_s.last_refused_removals
      using errcode = 'invalid_parameter_value', detail = 'removal_waiver_too_big';
  end if;
  update public.schedule_import_sources s
  set removal_waiver_max = p_max_removals, removal_waiver_person_id = v_me, removal_waiver_expires_at = now() + interval '15 minutes'
  where s.id = v_s.id;
end;
$$;

-- ===========================================================================
-- The sync (R1, R2, R3, R5, R6)
-- ===========================================================================

-- Same as 20261224000100, plus (R5, R6): the source row is locked before the run row; a source that
-- is paused, or whose location is archived or has facility_schedule off, stops the run (failed with
-- a plain reason, lock released, not a failure of the source) and answers {"status": "stopped"}
-- instead of the link. Now volatile (it may write the run).
create or replace function public.import_run_secret(p_run_id uuid)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_sid uuid;
  v_run public.schedule_import_runs%rowtype;
  v_s public.schedule_import_sources%rowtype;
  v_x private.schedule_import_secrets%rowtype;
  v_stop text;
begin
  perform private.assert_service_caller();
  select r.source_id into v_sid from public.schedule_import_runs r where r.id = p_run_id;
  if not found then
    raise exception 'this import run is not running' using errcode = 'object_not_in_prerequisite_state';
  end if;
  select * into v_s from public.schedule_import_sources s where s.id = v_sid for update;
  select * into v_run from public.schedule_import_runs r where r.id = p_run_id for update;
  if v_run.status <> 'running' or v_s.lock_run_id is distinct from v_run.id or not (v_s.lock_expires_at > now()) then
    raise exception 'this import run is not running' using errcode = 'object_not_in_prerequisite_state';
  end if;
  v_stop := private.import_stop_reason(v_s);
  if v_stop is not null then
    update public.schedule_import_runs r set status = 'failed', finished_at = now(), error = v_stop where r.id = v_run.id;
    update public.schedule_import_sources s set lock_run_id = null, lock_expires_at = null
    where s.id = v_s.id and s.lock_run_id = v_run.id;
    return jsonb_build_object('status', 'stopped');
  end if;
  select * into v_x from private.schedule_import_secrets x where x.source_id = v_run.source_id;
  if not found then
    raise exception 'this source has no link or key' using errcode = 'object_not_in_prerequisite_state';
  end if;
  if v_x.provider = 'ical_feed' then
    return jsonb_build_object('feed_url', v_x.feed_url);
  end if;
  return jsonb_build_object('api_key', v_x.api_key, 'api_secret', v_x.api_secret);
end;
$$;

-- Same contract as 20261224000100 (see its comment), plus:
--   R5  the source row is locked before the run row;
--   R6  a paused source, an archived location or facility_schedule off: failed, nothing written, not a
--       failure of the source;
--   R1  at most 5,000 upcoming bookings per source (past the room: skipped, counted, a warning); a run
--       whose booking events would take the location's hour past 10,000 is refused, nothing written;
--   R2  a booking moved from the future into the past: booking.cancelled (moved_to_past) and its
--       confirmation cleared;
--   R3  warnings have the source's secrets replaced by [secret];
--   R7  a sync that ends ok clears the removal waiver.
create or replace function public.apply_import_run(
  p_run_id uuid, p_events jsonb, p_window_start timestamptz, p_window_end timestamptz, p_complete boolean,
  p_unreadable_uids text[] default '{}', p_skipped integer default 0, p_unmatched_places jsonb default '[]'::jsonb,
  p_warnings text[] default '{}')
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_sid uuid;
  v_run public.schedule_import_runs%rowtype;
  v_s public.schedule_import_sources%rowtype;
  v_now timestamptz := now();
  v_spaces uuid[];
  v_kinds text[] := private.booking_kinds();
  v_max integer := private.max_import_events();
  v_cap integer := private.max_import_future_bookings();
  v_complete boolean := coalesce(p_complete, false);
  v_unreadable text[] := coalesce(p_unreadable_uids, '{}');
  v_total integer;
  v_skipped integer;
  v_ins integer := 0;
  v_upd integer := 0;
  v_rem integer := 0;
  v_clashes integer := 0;
  v_accepted integer := 0;
  v_capped integer := 0;
  v_evn integer := 0;
  v_future_n bigint;
  v_gone_est bigint := 0;
  v_room bigint;
  v_seen uuid[] := '{}';
  v_e jsonb;
  v_uid text;
  v_occ timestamptz;
  v_start timestamptz;
  v_end timestamptz;
  v_title text;
  v_place text;
  v_space uuid;
  v_kind text;
  v_old public.bookings%rowtype;
  v_b public.bookings%rowtype;
  v_moved boolean;
  v_revived boolean;
  v_placed boolean;
  v_ev uuid;
  v_upcoming bigint;
  v_cand uuid[];
  v_cand_n integer;
  v_waiver_used boolean := false;
  v_budget_hit boolean := false;
  v_refusal text;
  v_stop text;
  v_prev text;
  v_unmatched jsonb;
  v_warnings text[];
begin
  perform private.assert_service_caller();
  select r.source_id into v_sid from public.schedule_import_runs r where r.id = p_run_id;
  if not found then
    raise exception 'unknown import run' using errcode = 'invalid_parameter_value';
  end if;
  -- The source row first, then the run row (the order start_import_run takes them in).
  select * into v_s from public.schedule_import_sources s where s.id = v_sid for update;
  select * into v_run from public.schedule_import_runs r where r.id = p_run_id for update;
  if v_run.status <> 'running' then
    return private.import_run_result(v_run);
  end if;
  if v_s.lock_run_id is distinct from v_run.id then
    raise exception 'this import run no longer holds the lock' using errcode = 'object_not_in_prerequisite_state';
  end if;
  if p_window_start is null or p_window_end is null or not isfinite(p_window_start) or not isfinite(p_window_end)
     or p_window_end <= p_window_start or p_window_end - p_window_start > interval '440 days' then
    raise exception 'invalid window' using errcode = 'invalid_parameter_value';
  end if;
  if p_events is null or jsonb_typeof(p_events) <> 'array' then
    raise exception 'events must be a list' using errcode = 'invalid_parameter_value';
  end if;

  -- What the app sent alongside, kept within the table's limits; secrets out of the warnings.
  v_unmatched := coalesce((
    select jsonb_agg(jsonb_build_object('name', left(btrim(e ->> 'name'), 200), 'count', (e ->> 'count')::integer) order by i)
    from (select e, i from jsonb_array_elements(case when jsonb_typeof(p_unmatched_places) = 'array' then p_unmatched_places
                                                    else '[]'::jsonb end) with ordinality x (e, i)
          where jsonb_typeof(e) = 'object' and jsonb_typeof(e -> 'name') = 'string' and btrim(e ->> 'name') <> ''
            and jsonb_typeof(e -> 'count') = 'number' and (e ->> 'count') ~ '^[1-9][0-9]{0,8}$'
          order by i limit 50) q), '[]'::jsonb);
  v_warnings := coalesce((
    select array_agg(w order by i) from (
      select left(btrim(regexp_replace(private.import_redact_secrets(v_s.id, left(w, 2000)), '[[:cntrl:]]+', ' ', 'g')), 200) as w, i
      from unnest(coalesce(p_warnings, '{}')) with ordinality x (w, i)
      where w is not null and btrim(regexp_replace(w, '[[:cntrl:]]+', ' ', 'g')) <> ''
      order by i limit 20) q
    where w <> ''), '{}');
  v_total := jsonb_array_length(p_events);
  v_skipped := least(greatest(coalesce(p_skipped, 0), 0), 1000000);
  if v_total > v_max then
    v_complete := false;
    v_skipped := v_skipped + (v_total - v_max);
    if cardinality(v_warnings) < 20 then
      v_warnings := v_warnings || 'Only the first 5,000 events were read.'::text;
    end if;
  end if;
  if cardinality(v_unreadable) > 5000 then
    v_complete := false;
  end if;

  v_stop := private.import_stop_reason(v_s);
  if v_stop is not null then
    -- Paused, or the location archived or its schedule switched off, while it ran: nothing is
    -- applied, and it is not a failure of the source.
    update public.schedule_import_runs r
    set status = 'failed', finished_at = v_now, events_seen = v_total, skipped = v_skipped,
        error = v_stop, warnings = v_warnings, unmatched_places = v_unmatched
    where r.id = v_run.id
    returning * into v_run;
    update public.schedule_import_sources s set lock_run_id = null, lock_expires_at = null
    where s.id = v_s.id and s.lock_run_id = v_run.id;
    return private.import_run_result(v_run);
  end if;

  -- One apply per location at a time.
  perform pg_advisory_xact_lock(hashtextextended('schedule_imports:apply:' || v_s.location_id::text, 0));
  v_spaces := private.import_source_spaces(v_s.id);
  select count(*) into v_upcoming from public.bookings b
  where b.import_source_id = v_s.id and b.organization_id = v_s.organization_id and b.status = 'confirmed'
    and b.start_at > v_now;
  -- R1: the room under the cap. What the source keeps = its upcoming bookings now, less the ones a
  -- complete read removes (estimated by key: no event of this read has their uid and occurrence; the
  -- real removal set is never smaller, so the cap holds).
  select count(*) into v_future_n from public.bookings b
  where b.import_source_id = v_s.id and b.organization_id = v_s.organization_id and b.status = 'confirmed'
    and b.end_at > v_now;
  if v_complete then
    with k as materialized (
      select distinct x.e ->> 'uid' as u, private.try_timestamptz(x.e ->> 'occurrence_start') as o
      from jsonb_array_elements(p_events) with ordinality x (e, i)
      where x.i <= v_max and jsonb_typeof(x.e) = 'object' and jsonb_typeof(x.e -> 'uid') = 'string'
        and jsonb_typeof(x.e -> 'occurrence_start') = 'string')
    select count(*) into v_gone_est from public.bookings b
    where b.import_source_id = v_s.id and b.organization_id = v_s.organization_id and b.status = 'confirmed'
      and b.start_at >= p_window_start and b.start_at < p_window_end and b.start_at > v_now
      and b.import_uid <> all (v_unreadable)
      and not exists (select 1 from k where k.u = b.import_uid and k.o = b.import_occurrence_start);
  end if;
  v_room := v_cap - (v_future_n - v_gone_est);

  v_prev := private.open_import_lock();
  begin
    -- At most 5,000 events.
    for v_e in
      select x.e from jsonb_array_elements(p_events) with ordinality x (e, i)
      where x.i <= v_max order by x.i
    loop
      if jsonb_typeof(v_e) <> 'object' then
        v_skipped := v_skipped + 1;
        continue;
      end if;
      v_uid := case when jsonb_typeof(v_e -> 'uid') = 'string' then v_e ->> 'uid' end;
      v_occ := private.try_timestamptz(case when jsonb_typeof(v_e -> 'occurrence_start') = 'string' then v_e ->> 'occurrence_start' end);
      v_start := private.try_timestamptz(case when jsonb_typeof(v_e -> 'start_at') = 'string' then v_e ->> 'start_at' end);
      v_end := private.try_timestamptz(case when jsonb_typeof(v_e -> 'end_at') = 'string' then v_e ->> 'end_at' end);
      v_title := case when jsonb_typeof(v_e -> 'title') = 'string' then v_e ->> 'title' end;
      v_place := case when jsonb_typeof(v_e -> 'place') = 'string' then v_e ->> 'place' end;
      v_space := case when jsonb_typeof(v_e -> 'space_id') = 'string'
                           and (v_e ->> 'space_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
                      then (v_e ->> 'space_id')::uuid end;
      v_kind := case when jsonb_typeof(v_e -> 'kind') = 'string' then v_e ->> 'kind'
                     when coalesce(jsonb_typeof(v_e -> 'kind'), 'null') = 'null' then v_s.default_kind end;
      v_title := btrim(left(btrim(regexp_replace(coalesce(v_title, ''), '[[:cntrl:]]+', ' ', 'g')), 200));
      if v_title = '' then
        v_title := 'Imported booking';
      end if;
      v_place := nullif(btrim(left(btrim(regexp_replace(coalesce(v_place, ''), '[[:cntrl:]]+', ' ', 'g')), 200)), '');
      if v_uid is null or char_length(v_uid) not between 1 and 500
         or v_occ is null or v_start is null or v_end is null
         or v_end <= v_start or v_end - v_start > interval '24 hours'
         or v_start < p_window_start or v_start >= p_window_end
         or v_space is null or not (v_space = any (v_spaces))
         or v_kind is null or not (v_kind = any (v_kinds)) then
        v_skipped := v_skipped + 1;
        continue;
      end if;

      select * into v_old from public.bookings b
      where b.import_source_id = v_s.id and b.import_uid = v_uid and b.import_occurrence_start = v_occ
      for update;
      if found and v_old.id = any (v_seen) then
        -- The same key twice in one read.
        v_skipped := v_skipped + 1;
        continue;
      end if;
      v_accepted := v_accepted + 1;

      if not found then
        if v_end > v_now then
          -- R1: a new upcoming booking takes a place under the cap.
          if v_room <= 0 then
            v_capped := v_capped + 1;
            v_skipped := v_skipped + 1;
            continue;
          end if;
          v_room := v_room - 1;
        end if;
        insert into public.bookings (organization_id, location_id, space_id, title, kind, start_at, end_at, status,
                                     source, import_source_id, import_uid, import_occurrence_start, import_place)
        values (v_s.organization_id, v_s.location_id, v_space, v_title, v_kind, v_start, v_end, 'confirmed',
                'imported', v_s.id, v_uid, v_occ, v_place)
        returning * into v_b;
        v_seen := v_seen || v_b.id;
        v_placed := private.place_import_holds(v_b);
        if not v_placed then
          update public.bookings b set import_clash = true where b.id = v_b.id returning * into v_b;
          v_clashes := v_clashes + 1;
        end if;
        if v_b.end_at > v_now then
          v_ev := private.emit_booking_event('booking.confirmed', v_b, jsonb_build_object('imported', true));
          update public.bookings b set confirmed_event_id = v_ev where b.id = v_b.id;
          v_evn := v_evn + 1;
        end if;
        v_ins := v_ins + 1;
        continue;
      end if;

      v_seen := v_seen || v_old.id;
      if v_old.status = 'confirmed'
         and (v_old.space_id, v_old.start_at, v_old.end_at, v_old.title, v_old.import_place)
             is not distinct from (v_space, v_start, v_end, v_title, v_place) then
        -- Nothing changed: nothing is written, unless a clash has cleared since.
        if v_old.import_clash then
          if private.place_import_holds(v_old) then
            update public.bookings b set import_clash = false where b.id = v_old.id;
            v_upd := v_upd + 1;
          else
            v_clashes := v_clashes + 1;
          end if;
        end if;
        continue;
      end if;

      v_moved := (v_old.space_id, v_old.start_at, v_old.end_at) is distinct from (v_space, v_start, v_end);
      v_revived := v_old.status = 'cancelled';
      -- R1: a returning booking, or one moved from the past into the future, takes a place; one moved
      -- into the past gives its place back.
      if v_end > v_now and (v_revived or v_old.end_at <= v_now) then
        if v_room <= 0 then
          v_capped := v_capped + 1;
          v_skipped := v_skipped + 1;
          continue;
        end if;
        v_room := v_room - 1;
      elsif v_end <= v_now and not v_revived and v_old.end_at > v_now then
        v_room := v_room + 1;
      end if;
      update public.bookings b
      set space_id = v_space, start_at = v_start, end_at = v_end, title = v_title, import_place = v_place,
          status = 'confirmed', cancelled_at = null, cancelled_by_person_id = null
      where b.id = v_old.id
      returning * into v_b;
      if v_moved or v_revived or v_old.import_clash then
        -- As update_booking: both spaces' locks in uuid order, then the holds again.
        perform private.lock_spaces(array[v_old.space_id, v_b.space_id]);
        delete from public.booking_space_holds h where h.booking_id = v_b.id;
        v_placed := private.place_import_holds(v_b);
        if v_placed is distinct from not v_b.import_clash then
          update public.bookings b set import_clash = not v_placed where b.id = v_b.id returning * into v_b;
        end if;
        if not v_placed then
          v_clashes := v_clashes + 1;
        end if;
      end if;
      if v_b.end_at > v_now then
        if v_revived or v_b.confirmed_event_id is null then
          v_ev := private.emit_booking_event('booking.confirmed', v_b, jsonb_build_object('imported', true));
          update public.bookings b set confirmed_event_id = v_ev where b.id = v_b.id;
          v_evn := v_evn + 1;
        elsif v_moved then
          perform private.emit_booking_event('booking.rescheduled', v_b,
            jsonb_build_object('previous_space_id', v_old.space_id, 'previous_start_at', v_old.start_at,
                               'previous_end_at', v_old.end_at, 'imported', true));
          v_evn := v_evn + 1;
        end if;
      elsif not v_revived and v_old.end_at > v_now and v_b.confirmed_event_id is not null then
        -- R2: moved from the future into the past. Its booking tasks are cancelled (the booking itself
        -- stays confirmed), and moved back into the future it is confirmed again.
        perform private.emit_booking_event('booking.cancelled', v_b,
          jsonb_build_object('imported', true, 'moved_to_past', true, 'confirmed_event_id', v_b.confirmed_event_id,
                             'previous_space_id', v_old.space_id, 'previous_start_at', v_old.start_at,
                             'previous_end_at', v_old.end_at));
        update public.bookings b set confirmed_event_id = null where b.id = v_b.id;
        v_evn := v_evn + 1;
      end if;
      v_upd := v_upd + 1;
    end loop;

    -- Removals: only after a complete read.
    if v_complete then
      select coalesce(array_agg(b.id order by b.start_at, b.id), '{}') into v_cand
      from public.bookings b
      where b.import_source_id = v_s.id and b.organization_id = v_s.organization_id and b.status = 'confirmed'
        and b.start_at >= p_window_start and b.start_at < p_window_end and b.start_at > v_now
        and b.id <> all (v_seen) and b.import_uid <> all (v_unreadable);
      v_cand_n := cardinality(v_cand);
      if v_cand_n > 0 and (v_accepted = 0 or (v_cand_n > 20 and v_cand_n * 2 > v_upcoming)) then
        if v_s.removal_waiver_max >= v_cand_n and v_s.removal_waiver_expires_at > v_now then
          v_waiver_used := true;
        else
          v_refusal := case
            when v_accepted = 0 then
              format('The schedule came back empty, so its %s upcoming %s were kept. If they really are gone, confirm the removal.',
                     v_cand_n, case when v_cand_n = 1 then 'booking' else 'bookings' end)
            else
              format('This sync would remove %s of %s upcoming bookings, so nothing was changed. If that is right, confirm the removal.',
                     v_cand_n, v_upcoming) end;
          raise exception 'removal refused' using errcode = 'RR002';
        end if;
      end if;
      for v_b in select * from public.bookings b where b.id = any (v_cand) order by b.start_at, b.id for update loop
        if private.cancel_imported_booking(v_b, null) then
          v_rem := v_rem + 1;
          v_evn := v_evn + 1;   -- they all start in the future, so each emitted booking.cancelled
        end if;
      end loop;
    end if;

    -- R1: the location's hourly budget of import booking events.
    if v_evn > 0 and private.import_events_used(v_s.location_id) + v_evn > private.import_event_budget() then
      v_budget_hit := true;
      v_refusal := 'This sync would make too many changes at once. It will try again next hour.';
      raise exception 'event budget' using errcode = 'RR003';
    end if;
  exception when sqlstate 'RR002' or sqlstate 'RR003' then
    -- Everything written in this block (bookings, holds, events) is rolled back.
    v_ins := 0;
    v_upd := 0;
    v_rem := 0;
    v_clashes := 0;
    v_evn := 0;
  end;
  perform private.close_import_lock(v_prev);

  if v_capped > 0 and cardinality(v_warnings) < 20 then
    v_warnings := v_warnings || format('This source holds the most upcoming bookings it can (%s). %s new %s skipped.',
                                       to_char(v_cap, 'FM999,999'), v_capped,
                                       case when v_capped = 1 then 'one was' else 'ones were' end);
  end if;

  if v_refusal is not null then
    update public.schedule_import_runs r
    set status = 'refused', finished_at = now(), events_seen = v_total, skipped = v_skipped, inserted = 0, updated = 0,
        removed = 0, clashes = 0, refused_removals = case when v_budget_hit then null else v_cand_n end,
        error = v_refusal, warnings = v_warnings, unmatched_places = v_unmatched
    where r.id = v_run.id
    returning * into v_run;
    perform private.import_record_failure(v_s.id, v_run.id, 'refused', v_refusal);
    update public.schedule_import_sources s set last_refused_removals = v_run.refused_removals
    where s.id = v_s.id and v_run.refused_removals is not null;
    return private.import_run_result(v_run);
  end if;

  perform private.import_events_add(v_s.organization_id, v_s.location_id, v_evn);
  update public.schedule_import_runs r
  set status = 'ok', finished_at = now(), events_seen = v_total, inserted = v_ins, updated = v_upd, removed = v_rem,
      skipped = v_skipped, clashes = v_clashes, warnings = v_warnings, unmatched_places = v_unmatched
  where r.id = v_run.id
  returning * into v_run;
  -- A sync that ends ok answers any refusal: the waiver goes, used or not (R7).
  update public.schedule_import_sources s
  set last_synced_at = now(), last_status = 'ok', last_error = null, last_refused_removals = null,
      consecutive_failures = 0, alerted_at = null,
      lock_run_id = null, lock_expires_at = null,
      removal_waiver_max = null, removal_waiver_person_id = null, removal_waiver_expires_at = null
  where s.id = v_s.id;
  return private.import_run_result(v_run);
end;
$$;

-- Same as 20261224000100, plus: the source row is locked before the run row (R5), and the error has
-- the source's link, link without https://, host and path, key and secret replaced by [secret]
-- before it is made plain and stored (R3).
create or replace function public.fail_import_run(p_run_id uuid, p_error text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_sid uuid;
  v_run public.schedule_import_runs%rowtype;
  v_err text;
begin
  perform private.assert_service_caller();
  select r.source_id into v_sid from public.schedule_import_runs r where r.id = p_run_id;
  if not found then
    raise exception 'unknown import run' using errcode = 'invalid_parameter_value';
  end if;
  perform 1 from public.schedule_import_sources s where s.id = v_sid for update;
  select * into v_run from public.schedule_import_runs r where r.id = p_run_id for update;
  if v_run.status <> 'running' then
    return;
  end if;
  v_err := private.import_plain_error(private.import_redact_secrets(v_sid, left(p_error, 100000)));
  update public.schedule_import_runs r set status = 'failed', finished_at = now(), error = v_err where r.id = v_run.id;
  perform private.import_record_failure(v_sid, v_run.id, 'failed', v_err);
end;
$$;

-- Same as 20261224000100, plus (R8): first deletes up to 5,000 finished runs older than 90 days, of
-- any source. Now volatile.
create or replace function public.import_sources_due(p_limit integer default 20)
returns setof uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  perform private.assert_service_caller();
  if p_limit is null or p_limit not between 1 and 100 then
    raise exception 'invalid limit' using errcode = 'invalid_parameter_value';
  end if;
  delete from public.schedule_import_runs r
  where r.id in (select x.id from public.schedule_import_runs x
                 where x.started_at < now() - interval '90 days' and x.status <> 'running'
                 order by x.started_at limit 5000);
  return query
  select s.id
  from public.schedule_import_sources s
  join public.locations l on l.id = s.location_id and l.organization_id = s.organization_id
  where s.status = 'active' and s.provider in ('ical_feed', 'daysmart') and l.archived_at is null
    and exists (select 1 from private.schedule_import_secrets x where x.source_id = s.id)
    and (s.lock_run_id is null or s.lock_expires_at <= now())
    and (s.last_attempt_at is null
         or s.last_attempt_at <= now() - case when s.consecutive_failures >= 5 then interval '6 hours'
                                              else interval '55 minutes' end)
    and private.module_enabled_at(s.location_id, 'facility_schedule')
  order by s.last_attempt_at nulls first, s.id
  limit p_limit;
end;
$$;
