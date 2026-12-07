-- Phase 4c review fixes (daily log, headcounts). 20261210000100 may already be shared, so it is
-- not edited; everything here replaces or adds to it. See docs/SECURITY.md "Phase 4c review fixes
-- (20261210000200)" for the behaviour each item gives.
--
--   L1  a few people could hold back the over-capacity alert of a space: the per-person cap is 1
--       per hour (was 2), and the FIRST headcount.over_capacity of a space in a clock hour is never
--       held back by the per-person cap (only the space cap of 4 applies to it; it still counts
--       against its sender's hourly allowance). A small group can still use up the location's
--       handoff cap (20 per hour, 6 per person): documented as a known gap; capped handoffs stay
--       in admin_attention.handoffs_unread_by_me and the log screen marks them "Alert held back"
--       for daily_log admins.
--   L2  backdated counts raised live alerts: record_headcount emits headcount.over_capacity only
--       when counted_at is at most 2 hours ago. An older count above capacity saves with
--       over_capacity = true, events_capped = false and no event (nothing is held back: it is a
--       late entry, not an alert), and it uses none of the alert caps.
--   L3  the workers trusted the event: worker_over_capacity_recipients answers only for a count
--       with over_capacity and not events_capped; worker_handoff_recipients only for a handoff
--       (is_handoff) without events_capped. Anything else tells nobody.
--   L4  anyone with daily_log edit could "correct" someone else's entry: post_daily_log_entry
--       accepts p_corrects_entry_id only from the author of that entry or a daily_log admin at the
--       location ("only the author or a log admin can correct an entry", 42501). The log screen
--       shows who wrote the correction beside the original.
--   G1  notification titles could not name the place: public.worker_place_for_event(p_event_id)
--       (service_role only) returns the location id and name and the optional space id and name of
--       a handoff.posted or headcount.over_capacity event, nothing for any other type. Names only:
--       never an entry body or a note.
--   G2  moving a log category took several saves: public.reorder_daily_log_categories(
--       p_organization_id, p_ids) sets the order of every active category in one call (like
--       reorder_incident_lookups): daily_log admin at organization scope, the list must name every
--       active category once, sort_order becomes 10, 20, 30 ...
--   G3  (app only) /app/admin/schedule/requests honours ?location=, like the other pages the admin
--       home links to.

-- ===========================================================================
-- L1: the per-person over-capacity cap is 1 per hour
-- ===========================================================================
create or replace function private.max_over_capacity_per_person_per_hour()
returns integer language sql immutable set search_path = '' as $$ select 1 $$;
revoke all on function private.max_over_capacity_per_person_per_hour() from public, anon, authenticated;

-- L2: only a count taken at most this long ago raises an over-capacity alert.
create function private.over_capacity_alert_window()
returns interval language sql immutable set search_path = '' as $$ select interval '2 hours' $$;
revoke all on function private.over_capacity_alert_window() from public, anon, authenticated;

-- ===========================================================================
-- L4: post_daily_log_entry (same signature as 20261210000100). Only the author of an entry or a
-- daily_log admin at the location may correct it. Everything else is unchanged.
-- ===========================================================================
create or replace function public.post_daily_log_entry(
  p_location_id uuid, p_category_id uuid, p_body text, p_client_submission_id uuid,
  p_space_id uuid default null, p_is_handoff boolean default false, p_corrects_entry_id uuid default null)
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
  v_body text := btrim(p_body);
  v_handoff boolean := coalesce(p_is_handoff, false);
  v_emit boolean := false;
  v_orig_author uuid;
  v_e public.daily_log_entries%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'daily_log', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_l.organization_id);
  if v_me is null or v_me not in (select private.my_person_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_client_submission_id is null then
    raise exception 'an entry needs a submission id' using errcode = 'invalid_parameter_value';
  end if;

  v_prev := private.daily_log_submission_replay(v_me, p_client_submission_id, v_l.id);
  if v_prev is not null then
    return v_prev;
  end if;

  perform private.enforce_write_limit('daily_log_post');
  if v_handoff then
    perform private.enforce_write_limit('handoff_post');
  end if;

  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_category_id is null then
    raise exception 'choose a category' using errcode = 'invalid_parameter_value';
  end if;
  if not exists (select 1 from public.daily_log_categories c
                 where c.id = p_category_id and c.organization_id = v_l.organization_id and c.archived_at is null) then
    raise exception 'unknown category' using errcode = 'invalid_parameter_value';
  end if;
  if v_body is null or char_length(v_body) not between 1 and 2000 then
    raise exception 'an entry needs 1 to 2000 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_space_id is not null and not exists (
       select 1 from public.spaces s
       where s.id = p_space_id and s.organization_id = v_l.organization_id and s.location_id = v_l.id
         and s.archived_at is null) then
    raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
  end if;
  if p_corrects_entry_id is not null then
    select e.author_person_id into v_orig_author from public.daily_log_entries e
    where e.id = p_corrects_entry_id and e.organization_id = v_l.organization_id and e.location_id = v_l.id;
    if not found then
      raise exception 'unknown entry at this location' using errcode = 'invalid_parameter_value';
    end if;
    -- L4: the author of the entry, or a daily_log admin at the location.
    if v_orig_author is distinct from v_me
       and public.has_permission(v_l.organization_id, v_l.id, 'daily_log', 'admin') is not true then
      raise exception 'only the author or a log admin can correct an entry' using errcode = 'insufficient_privilege';
    end if;
  end if;

  begin
    if v_handoff then
      v_emit := public.consume_rate_limit('daily_log.handoff_posted', v_l.organization_id::text || ':' || v_l.id::text,
                                          private.max_handoff_posted_per_hour(), 3600);
    end if;
    insert into public.daily_log_entries (organization_id, location_id, business_date, space_id, author_person_id,
                                          category_id, body, is_handoff, corrects_entry_id, client_submission_id,
                                          events_capped)
    values (v_l.organization_id, v_l.id, (now() at time zone v_l.timezone)::date, p_space_id, v_me,
            p_category_id, v_body, v_handoff, p_corrects_entry_id, p_client_submission_id,
            v_handoff and not v_emit)
    returning * into v_e;
  exception when unique_violation then
    v_prev := private.daily_log_submission_replay(v_me, p_client_submission_id, v_l.id);
    if v_prev is not null then
      return v_prev;
    end if;
    raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
  end;

  if v_emit then
    perform private.emit_event(
      v_e.organization_id, v_e.location_id, 'handoff.posted', 'daily_log_entries', v_e.id,
      jsonb_build_object('entry_id', v_e.id, 'location_id', v_e.location_id,
                         'business_date', to_char(v_e.business_date, 'YYYY-MM-DD'), 'anchor_at', v_e.created_at));
  end if;
  return v_e.id;
end;
$$;

-- ===========================================================================
-- L1, L2: record_headcount (same signature as 20261210000100)
-- ===========================================================================
-- An over-capacity count raises headcount.over_capacity only when it was counted at most 2 hours
-- ago (L2). Then: the first alert of the space this clock hour goes out whatever its sender's
-- allowance (it still uses one of it); every later one needs the sender's allowance (1 per hour)
-- and the space's (4 per hour). Over either cap the count saves with events_capped (L1).
create or replace function public.record_headcount(
  p_location_id uuid, p_space_id uuid, p_count integer, p_client_submission_id uuid,
  p_counted_at timestamptz default null, p_point_id uuid default null, p_note text default null)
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
  v_capacity integer;
  v_counted timestamptz := coalesce(p_counted_at, now());
  v_note text := nullif(btrim(p_note), '');
  v_over boolean;
  v_alert boolean;
  v_emit boolean := false;
  v_h public.headcounts%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'headcounts', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_l.organization_id);
  if v_me is null or v_me not in (select private.my_person_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_client_submission_id is null then
    raise exception 'a count needs a submission id' using errcode = 'invalid_parameter_value';
  end if;

  v_prev := private.headcount_submission_replay(v_me, p_client_submission_id, v_l.id);
  if v_prev is not null then
    return v_prev;
  end if;

  perform private.enforce_write_limit('headcount_record');

  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  select s.capacity into v_capacity from public.spaces s
  where s.id = p_space_id and s.organization_id = v_l.organization_id and s.location_id = v_l.id and s.archived_at is null;
  if not found then
    raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
  end if;
  if p_count is null or p_count not between 0 and 100000 then
    raise exception 'a count is a whole number from 0 to 100000' using errcode = 'invalid_parameter_value';
  end if;
  if not isfinite(v_counted) then
    raise exception 'invalid time' using errcode = 'invalid_parameter_value';
  end if;
  if v_counted > now() + interval '5 minutes' then
    raise exception 'the count time is in the future' using errcode = 'invalid_parameter_value';
  end if;
  if v_counted < now() - interval '7 days' then
    raise exception 'the count time is more than 7 days ago' using errcode = 'invalid_parameter_value';
  end if;
  if p_point_id is not null then
    if not exists (select 1 from public.headcount_points p
                   where p.id = p_point_id and p.organization_id = v_l.organization_id and p.location_id = v_l.id
                     and p.archived_at is null) then
      raise exception 'unknown counting point at this location' using errcode = 'invalid_parameter_value';
    end if;
    if not exists (select 1 from public.headcount_points p where p.id = p_point_id and p.space_id = p_space_id) then
      raise exception 'that counting point belongs to another space' using errcode = 'invalid_parameter_value';
    end if;
  end if;
  if v_note is not null and char_length(v_note) > 500 then
    raise exception 'a note can have at most 500 characters' using errcode = 'invalid_parameter_value';
  end if;
  v_over := v_capacity is not null and p_count > v_capacity;
  -- L2: a late entry (counted more than 2 hours ago) is never an alert.
  v_alert := v_over and v_counted >= now() - private.over_capacity_alert_window();

  begin
    if v_alert then
      -- All counted with the write (a failed write rolls them back).
      if public.consume_rate_limit('headcounts.over_capacity_first', p_space_id::text, 1, 3600) then
        -- L1: the first alert of the space this clock hour: only the space cap applies. It still
        -- uses the sender's allowance.
        perform public.consume_rate_limit('headcounts.over_capacity_person', v_me::text,
                                          private.max_over_capacity_per_person_per_hour(), 3600);
        v_emit := public.consume_rate_limit('headcounts.over_capacity', p_space_id::text,
                                            private.max_over_capacity_per_space_per_hour(), 3600);
      elsif public.consume_rate_limit('headcounts.over_capacity_person', v_me::text,
                                      private.max_over_capacity_per_person_per_hour(), 3600) then
        -- The sender's allowance first, so a held-back count does not use up the space's.
        v_emit := public.consume_rate_limit('headcounts.over_capacity', p_space_id::text,
                                            private.max_over_capacity_per_space_per_hour(), 3600);
      end if;
    end if;
    insert into public.headcounts (organization_id, location_id, space_id, point_id, counted_at, count, capacity,
                                   over_capacity, entered_by_person_id, note, client_submission_id, events_capped)
    values (v_l.organization_id, v_l.id, p_space_id, p_point_id, v_counted, p_count, v_capacity,
            v_over, v_me, v_note, p_client_submission_id, v_alert and not v_emit)
    returning * into v_h;
  exception when unique_violation then
    v_prev := private.headcount_submission_replay(v_me, p_client_submission_id, v_l.id);
    if v_prev is not null then
      return v_prev;
    end if;
    raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
  end;

  if v_emit then
    perform private.emit_event(
      v_h.organization_id, v_h.location_id, 'headcount.over_capacity', 'headcounts', v_h.id,
      jsonb_build_object('headcount_id', v_h.id, 'location_id', v_h.location_id, 'space_id', v_h.space_id,
                         'count', v_h.count, 'capacity', v_h.capacity, 'anchor_at', v_h.counted_at));
  end if;
  return v_h.id;
end;
$$;

-- ===========================================================================
-- G2: reorder_daily_log_categories
-- ===========================================================================
-- Put the active categories of an organization in this order (sort_order 10, 20, ...). daily_log
-- admin at organization scope. The list must name every active category exactly once.
create function public.reorder_daily_log_categories(p_organization_id uuid, p_ids uuid[])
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
  if p_organization_id is null or public.has_permission(p_organization_id, null, 'daily_log', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('daily_log_config');
  -- The same lock as save / archive, so the active list cannot change under the check.
  perform pg_advisory_xact_lock(hashtextextended('daily_log:categories:' || p_organization_id::text, 0));
  if p_ids is null or cardinality(p_ids) > private.max_daily_log_categories()
     or array_position(p_ids, null) is not null
     or cardinality(p_ids) <> (select count(distinct x) from unnest(p_ids) x)
     or (select array_agg(x order by x) from unnest(p_ids) x)
        is distinct from (select array_agg(c.id order by c.id) from public.daily_log_categories c
                          where c.organization_id = p_organization_id and c.archived_at is null) then
    raise exception 'list every active category once' using errcode = 'invalid_parameter_value';
  end if;
  update public.daily_log_categories c set sort_order = (o.n * 10)::integer
  from unnest(p_ids) with ordinality o (id, n)
  where c.id = o.id and c.organization_id = p_organization_id and c.sort_order <> (o.n * 10)::integer;
end;
$$;

revoke all on function public.reorder_daily_log_categories(uuid, uuid[]) from public, anon, authenticated;
grant execute on function public.reorder_daily_log_categories(uuid, uuid[]) to authenticated, service_role;

-- ===========================================================================
-- L3: the worker functions re-check the row (same signatures as 20261210000100)
-- ===========================================================================

-- Who to tell about a handoff.posted event: as in 20261210000100, and only for a handoff whose
-- alert was not held back (events_capped = false).
create or replace function public.worker_handoff_recipients(p_event_id uuid)
returns table (person_id uuid, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_ev public.outbox_events%rowtype;
  v_e public.daily_log_entries%rowtype;
begin
  perform private.assert_service_caller();
  select * into v_ev from public.outbox_events e where e.id = p_event_id;
  if not found or v_ev.type <> 'handoff.posted'
     or v_ev.payload ->> 'entry_id' !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    return;
  end if;
  select * into v_e from public.daily_log_entries e
  where e.id = (v_ev.payload ->> 'entry_id')::uuid and e.organization_id = v_ev.organization_id
    and e.is_handoff and not e.events_capped;
  if not found then
    return;
  end if;
  return query
  with on_shift as (
    select distinct s.assigned_person_id as pid
    from public.shifts s
    join public.schedules sc on sc.id = s.schedule_id and sc.organization_id = s.organization_id
    where s.organization_id = v_e.organization_id and s.location_id = v_e.location_id
      and s.status = 'scheduled' and sc.status = 'published' and s.assigned_person_id is not null
      and s.starts_at >= now() and s.starts_at <= now() + interval '12 hours'),
  candidates as (
    select o.pid, 'next_shift'::text as why, 1 as rank from on_shift o
    union all
    select x, 'daily_log_admin', 2
    from private.staffing_location_people(v_e.organization_id, v_e.location_id, 'daily_log', 'admin') x)
  select distinct on (c.pid) c.pid, c.why
  from candidates c
  join public.people p on p.id = c.pid and p.organization_id = v_e.organization_id and p.archived_at is null
  where c.pid <> v_e.author_person_id
    and private.person_is_active_member(v_e.organization_id, c.pid)
    and coalesce(private.person_effective_level(v_e.organization_id, c.pid, v_e.location_id, 'daily_log') >= 'view', false)
  order by c.pid, c.rank;
end;
$$;

-- Who to tell about a headcount.over_capacity event: as in 20261210000100, and only for a count
-- that is over capacity and whose alert was not held back.
create or replace function public.worker_over_capacity_recipients(p_event_id uuid)
returns table (person_id uuid, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_ev public.outbox_events%rowtype;
  v_h public.headcounts%rowtype;
begin
  perform private.assert_service_caller();
  select * into v_ev from public.outbox_events e where e.id = p_event_id;
  if not found or v_ev.type <> 'headcount.over_capacity'
     or v_ev.payload ->> 'headcount_id' !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    return;
  end if;
  select * into v_h from public.headcounts h
  where h.id = (v_ev.payload ->> 'headcount_id')::uuid and h.organization_id = v_ev.organization_id
    and h.over_capacity and not h.events_capped;
  if not found then
    return;
  end if;
  return query
  select distinct s.assigned_person_id, 'manager_on_shift'::text
  from public.shifts s
  join public.schedules sc on sc.id = s.schedule_id and sc.organization_id = s.organization_id
  join public.people p on p.id = s.assigned_person_id and p.organization_id = s.organization_id and p.archived_at is null
  where s.organization_id = v_h.organization_id and s.location_id = v_h.location_id
    and s.status = 'scheduled' and sc.status = 'published'
    and s.starts_at <= now() and s.ends_at > now()
    and s.assigned_person_id <> v_h.entered_by_person_id
    and private.person_is_active_member(v_h.organization_id, s.assigned_person_id)
    and coalesce(private.person_effective_level(v_h.organization_id, s.assigned_person_id, v_h.location_id, 'headcounts')
                 = 'admin', false);
  if found then
    return;
  end if;
  return query
  select x, 'headcounts_admin'::text
  from private.staffing_location_people(v_h.organization_id, v_h.location_id, 'headcounts', 'admin') x
  join public.people p on p.id = x and p.organization_id = v_h.organization_id and p.archived_at is null
  where x <> v_h.entered_by_person_id
  order by x;
end;
$$;

-- ===========================================================================
-- G1: worker_place_for_event
-- ===========================================================================
-- The place a handoff.posted or headcount.over_capacity event is about: the location (id, name)
-- and the space (id, name; null when the entry names none). One row, or none for any other event
-- type, an unknown event, or a row of another organization. Names only: never an entry body or a
-- headcount note.
create function public.worker_place_for_event(p_event_id uuid)
returns table (location_id uuid, location_name text, space_id uuid, space_name text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_ev public.outbox_events%rowtype;
  v_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
begin
  perform private.assert_service_caller();
  select * into v_ev from public.outbox_events e where e.id = p_event_id;
  if not found then
    return;
  end if;
  if v_ev.type = 'handoff.posted' and v_ev.payload ->> 'entry_id' ~* v_uuid then
    return query
    select l.id, l.name, s.id, s.name
    from public.daily_log_entries e
    join public.locations l on l.id = e.location_id and l.organization_id = e.organization_id
    left join public.spaces s on s.id = e.space_id and s.organization_id = e.organization_id
    where e.id = (v_ev.payload ->> 'entry_id')::uuid and e.organization_id = v_ev.organization_id;
  elsif v_ev.type = 'headcount.over_capacity' and v_ev.payload ->> 'headcount_id' ~* v_uuid then
    return query
    select l.id, l.name, s.id, s.name
    from public.headcounts h
    join public.locations l on l.id = h.location_id and l.organization_id = h.organization_id
    join public.spaces s on s.id = h.space_id and s.organization_id = h.organization_id
    where h.id = (v_ev.payload ->> 'headcount_id')::uuid and h.organization_id = v_ev.organization_id;
  end if;
end;
$$;

revoke all on function public.worker_place_for_event(uuid) from public, anon, authenticated;
grant execute on function public.worker_place_for_event(uuid) to service_role;
