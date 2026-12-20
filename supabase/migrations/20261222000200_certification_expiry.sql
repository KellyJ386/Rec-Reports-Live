-- Phase 7 slice 7b: certification expiry (module `certifications`; docs/plans/phase-7-records.md
-- "Slice 7b"). person_qualifications.expires_on exists since Phase 3 (20261113000100); this adds the
-- reminders and the reads around them. Built with the Phase 4 and 5 review lessons:
--   * every read is a SECURITY DEFINER RPC that checks the level in its body; no table here is
--     readable or writable by an API role (the ledger lives in private, RLS on, no grant);
--   * the worker never reads a table directly (20261221000100 revokes service_role table access on
--     the Phase 1 to 3 tables): the sweep and the notification lookups are service_role functions;
--   * events carry ids, dates and the step only; titles name the qualification and the days, never
--     the person;
--   * the sweep is bounded per run and capped per organization per clock hour.
--
-- Module `certifications` (seeded in 20261111000200: staff view / manager admin / admin admin; restated
-- below):
--   view   your own qualifications that expire soon (the home screen), and your own reminders
--   admin  the "Expiring" list of the people you hold it over (organization scope, or a location where
--          the person holds an assignment, the same rule as staff_schedule over a person), and their
--          reminders
--
-- Reminders. Steps 30, 7 and 1 days before, and 0 (the last valid day: expires_on is the last day a
-- qualification is valid). Days are counted in the organization's time zone
-- (organization_settings.default_timezone; qualifications belong to the organization, not a location).
-- The step due today is the smallest step >= the days left (31+ days: none; 8..30: 30; 2..7: 7; 1: 1;
-- 0: 0; past: none). The sweep sends the step due today when it was not sent before for that
-- (person qualification, expires_on, step) (private.qualification_expiry_reminders, unique). So:
--   * a missed day still sends the step it missed (a sweep that did not run 30 days before sends the
--     30-day step at 29 days); a step that has passed entirely is not sent late (at 6 days the 7-day
--     step is sent, not the 30-day one);
--   * a renewed date (set_person_qualification with a new expires_on) starts fresh: the ledger is keyed
--     on the date;
--   * at most private.max_expiry_events_per_hour() (200) qualification.expiring events per organization
--     per clock hour. One the cap holds back is NOT recorded, so a later run sends it (the step still
--     due then).
--
-- Event (schema_version 1; not a workflow trigger):
--   qualification.expiring  entity person_qualifications; payload person_qualification_id, person_id,
--                           qualification_id, expires_on, step. location_id null (organization-wide).
--   Tells (worker_qualification_expiry_recipients) the person (while they have certifications >= view
--   somewhere) and the people with certifications admin over them, while the qualification still has
--   that expiry date.
--
-- The sweep, public.emit_qualification_expiry_reminders, is meant to be called once a day by the
-- records job (/api/cron/records, with the documents sweep of 20261222000300). This migration does not
-- schedule it: the records wiring migration adds the job (docs/plans/phase-7-records.md).

-- ===========================================================================
-- Constants
-- ===========================================================================

-- The reminder steps, in days before the last valid day.
create function private.expiry_reminder_steps()
returns integer[] language sql immutable set search_path = '' as $$ select array[30, 7, 1, 0] $$;
-- The step due when this many days are left (null: none, too early or already past).
create function private.expiry_step_for(p_days_left integer)
returns integer language sql immutable set search_path = '' as $$
  select case when p_days_left is null or p_days_left < 0 or p_days_left > 30 then null
              when p_days_left = 0 then 0
              when p_days_left = 1 then 1
              when p_days_left <= 7 then 7
              else 30 end
$$;
-- At most this many qualification.expiring events per organization per clock hour.
create function private.max_expiry_events_per_hour()
returns integer language sql immutable set search_path = '' as $$ select 200 $$;
-- The "Expiring" list looks at most this many days ahead, and returns at most this many rows.
create function private.max_expiring_rows()
returns integer language sql immutable set search_path = '' as $$ select 2000 $$;
revoke all on function private.expiry_reminder_steps(), private.expiry_step_for(integer),
  private.max_expiry_events_per_hour(), private.max_expiring_rows()
from public, anon, authenticated;

-- The organization's local date today (its default time zone).
create function private.organization_today(p_organization_id uuid)
returns date
language sql
stable
security definer
set search_path = ''
as $$
  select (now() at time zone coalesce(
            (select s.default_timezone from public.organization_settings s where s.organization_id = p_organization_id),
            'UTC'))::date
$$;
revoke all on function private.organization_today(uuid) from public, anon, authenticated;

-- ===========================================================================
-- The ledger (private: no API role reads or writes it)
-- ===========================================================================
-- One row per reminder sent: (person qualification, its expiry date, step). The event id is the
-- qualification.expiring event. A row leaves with its person qualification (remove_person_qualification).
create table private.qualification_expiry_reminders (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  person_qualification_id uuid not null references public.person_qualifications (id) on delete cascade,
  expires_on date not null check (isfinite(expires_on)),
  step integer not null check (step in (30, 7, 1, 0)),
  event_id uuid,                       -- the qualification.expiring event (not a reference)
  created_at timestamptz not null default now(),
  unique (person_qualification_id, expires_on, step)
);
create index qualification_expiry_reminders_org_idx on private.qualification_expiry_reminders (organization_id, created_at);
alter table private.qualification_expiry_reminders enable row level security;
revoke all on table private.qualification_expiry_reminders from public, anon, authenticated, service_role;

-- The sweep reads person_qualifications by expiry date.
create index if not exists person_qualifications_expires_idx on public.person_qualifications (expires_on, organization_id)
  where expires_on is not null;

-- ===========================================================================
-- Seeded module defaults (plan): certifications view / admin / admin (already so since
-- 20261111000200; restated so the plan's levels hold whatever happened since)
-- ===========================================================================
update public.role_default_permissions d set level = v.level::public.permission_level
from public.roles r, (values ('staff', 'certifications', 'view'), ('manager', 'certifications', 'admin'),
                             ('admin', 'certifications', 'admin'))
                     v (role_key, module_key, level)
where d.role_id = r.id and r.organization_id is null and r.key = v.role_key and d.module_key = v.module_key
  and d.level is distinct from v.level::public.permission_level;

-- ===========================================================================
-- Helpers
-- ===========================================================================

-- Does this person hold certifications >= level somewhere in the organization: at organization scope,
-- or at a (non-archived) location where they hold an assignment (module switches respected).
create function private.person_has_certifications(p_organization_id uuid, p_person_id uuid,
                                                  p_min_level public.permission_level)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    private.person_effective_level(p_organization_id, p_person_id, null, 'certifications') >= p_min_level
    or exists (
      select 1 from public.role_assignments ra
      join public.locations l on l.id = ra.location_id and l.organization_id = ra.organization_id
      where ra.person_id = p_person_id and ra.organization_id = p_organization_id
        and ra.location_id is not null and l.archived_at is null
        and private.person_effective_level(p_organization_id, p_person_id, ra.location_id, 'certifications') >= p_min_level),
    false)
$$;

-- The people with certifications admin over a person (organization scope, or a location where that
-- person holds an assignment): active, non-archived members, the person excluded.
create function private.certification_admins_over(p_organization_id uuid, p_person_id uuid)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select p.id from public.people p
  where p.organization_id = p_organization_id and p.archived_at is null and p.id <> p_person_id
    and private.person_is_active_member(p_organization_id, p.id)
    and (coalesce(private.person_effective_level(p_organization_id, p.id, null, 'certifications') = 'admin', false)
         or exists (select 1 from public.role_assignments ra
                    join public.locations l on l.id = ra.location_id and l.organization_id = ra.organization_id
                    where ra.person_id = p_person_id and ra.organization_id = p_organization_id
                      and ra.location_id is not null and l.archived_at is null
                      and coalesce(private.person_effective_level(p_organization_id, p.id, ra.location_id,
                                                                  'certifications') = 'admin', false)))
  order by p.id
$$;

revoke all on function
  private.person_has_certifications(uuid, uuid, public.permission_level),
  private.certification_admins_over(uuid, uuid)
from public, anon, authenticated;

-- ===========================================================================
-- Reads (authenticated)
-- ===========================================================================

-- The "Expiring" list: qualifications of the people the caller holds certifications admin over that
-- expire within p_within_days (0 to 366) of the organization's today, and every one that has already
-- expired, soonest (most overdue) first. Archived people and archived qualifications are left out.
-- At most 2000 rows. Ids and dates only (the app reads names under RLS). Refusals: 42501 not signed in
-- / not allowed (no certifications admin anywhere in the organization); 22023 invalid days.
create function public.expiring_qualifications(p_organization_id uuid, p_within_days integer default 60)
returns table (person_qualification_id uuid, person_id uuid, qualification_id uuid, qualification_name text,
               expires_on date, days_left integer)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_today date;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if p_organization_id is null
     or private.has_permission_anywhere(p_organization_id, 'certifications', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_within_days is null or p_within_days not between 0 and 366 then
    raise exception 'invalid days' using errcode = 'invalid_parameter_value';
  end if;
  v_today := private.organization_today(p_organization_id);
  return query
  select x.id, x.person_id, q.id, q.name, x.expires_on, (x.expires_on - v_today)::integer
  from public.person_qualifications x
  join public.qualifications q on q.id = x.qualification_id and q.organization_id = x.organization_id
  join public.people p on p.id = x.person_id and p.organization_id = x.organization_id
  where x.organization_id = p_organization_id
    and x.expires_on is not null and x.expires_on <= v_today + p_within_days
    and q.archived_at is null and p.archived_at is null
    and private.has_permission_over_person(x.organization_id, x.person_id, 'certifications', 'admin')
  order by x.expires_on, q.name, x.id
  limit private.max_expiring_rows();
end;
$$;

-- The caller's own qualifications in that organization that expire within 60 days or expired in the
-- last 30, soonest first (the home screen). Empty without a person there or without certifications
-- >= view somewhere in the organization. Refusal: 42501 not signed in.
create function public.my_expiring_qualifications(p_organization_id uuid)
returns table (person_qualification_id uuid, qualification_id uuid, qualification_name text,
               expires_on date, days_left integer)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_me uuid;
  v_today date;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(p_organization_id);
  if v_me is null or v_me not in (select private.my_person_ids())
     or private.has_permission_anywhere(p_organization_id, 'certifications', 'view') is not true then
    return;
  end if;
  v_today := private.organization_today(p_organization_id);
  return query
  select x.id, q.id, q.name, x.expires_on, (x.expires_on - v_today)::integer
  from public.person_qualifications x
  join public.qualifications q on q.id = x.qualification_id and q.organization_id = x.organization_id
  where x.organization_id = p_organization_id and x.person_id = v_me
    and x.expires_on is not null and x.expires_on between v_today - 30 and v_today + 60
    and q.archived_at is null
  order by x.expires_on, q.name, x.id
  limit 50;
end;
$$;

revoke all on function
  public.expiring_qualifications(uuid, integer),
  public.my_expiring_qualifications(uuid)
from public, anon, authenticated, service_role;
grant execute on function
  public.expiring_qualifications(uuid, integer),
  public.my_expiring_qualifications(uuid)
to authenticated;

-- ===========================================================================
-- Worker functions (service_role only; each refuses a JWT with a sub)
-- ===========================================================================

-- The daily qualification reminder sweep (/api/cron/records). Idempotent: a second run the same day
-- sends nothing new; concurrent runs share the work through the unique ledger. Every person
-- qualification of an active, non-archived member with a non-archived qualification whose step is due
-- today (see the header) and not yet in the ledger gets one ledger row and one qualification.expiring
-- event, within the organization's hourly cap of 200 (held back: no row, so a later run sends it).
-- At most p_limit (1 to 5000) per run, soonest expiry first. Returns the number of events emitted.
create function public.emit_qualification_expiry_reminders(p_limit integer default 500)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_r record;
  v_row uuid;
  v_ev uuid;
  v_n integer := 0;
begin
  perform private.assert_service_caller();
  if p_limit is null or p_limit not between 1 and 5000 then
    raise exception 'invalid limit' using errcode = 'invalid_parameter_value';
  end if;
  for v_r in
    with due as (
      select x.id, x.organization_id, x.person_id, x.qualification_id, x.expires_on,
             private.expiry_step_for((x.expires_on - private.organization_today(x.organization_id))::integer) as step
      from public.person_qualifications x
      join public.qualifications q on q.id = x.qualification_id and q.organization_id = x.organization_id
      join public.people p on p.id = x.person_id and p.organization_id = x.organization_id
      where x.expires_on is not null
        -- every organization's today is within a day of UTC's; the step check below is exact
        and x.expires_on between (now() at time zone 'UTC')::date - 2 and (now() at time zone 'UTC')::date + 32
        and q.archived_at is null and p.archived_at is null
    )
    select d.* from due d
    where d.step is not null
      and not exists (select 1 from private.qualification_expiry_reminders r
                      where r.person_qualification_id = d.id and r.expires_on = d.expires_on and r.step = d.step)
      and private.person_is_active_member(d.organization_id, d.person_id)
    order by d.expires_on, d.id
    limit p_limit
  loop
    -- The hourly cap first, so a held-back reminder leaves no row and is sent by a later run.
    continue when not public.consume_rate_limit('qualification.expiring', v_r.organization_id::text,
                                                private.max_expiry_events_per_hour(), 3600);
    v_row := null;
    insert into private.qualification_expiry_reminders (organization_id, person_qualification_id, expires_on, step)
    values (v_r.organization_id, v_r.id, v_r.expires_on, v_r.step)
    on conflict (person_qualification_id, expires_on, step) do nothing
    returning id into v_row;
    -- A concurrent run recorded it first.
    continue when v_row is null;
    v_ev := private.emit_event(
      v_r.organization_id, null, 'qualification.expiring', 'person_qualifications', v_r.id,
      jsonb_build_object('person_qualification_id', v_r.id, 'person_id', v_r.person_id,
                         'qualification_id', v_r.qualification_id, 'expires_on', v_r.expires_on, 'step', v_r.step));
    update private.qualification_expiry_reminders set event_id = v_ev where id = v_row;
    v_n := v_n + 1;
  end loop;
  return v_n;
end;
$$;

-- What a qualification.expiring event is about, as it is now: the qualification's name, the expiry
-- date and step of the event, the days left today (organization time zone) and that zone. Nothing
-- when the event is of another type or another organization's row. Never the person's name.
create function public.worker_qualification_for_event(p_event_id uuid)
returns table (person_qualification_id uuid, qualification_name text, expires_on date, step integer,
               days_left integer, timezone text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  perform private.assert_service_caller();
  return query
  select x.id, q.name, (e.payload ->> 'expires_on')::date, (e.payload ->> 'step')::integer,
         ((e.payload ->> 'expires_on')::date - private.organization_today(e.organization_id))::integer,
         coalesce((select s.default_timezone from public.organization_settings s where s.organization_id = e.organization_id), 'UTC')
  from public.outbox_events e
  join public.person_qualifications x on x.id = e.entity_id and x.organization_id = e.organization_id
  join public.qualifications q on q.id = x.qualification_id and q.organization_id = x.organization_id
  where e.id = p_event_id and e.type = 'qualification.expiring' and e.entity_table = 'person_qualifications';
end;
$$;

-- Who to tell about a qualification.expiring event (one row per person), from the current state:
--   'own'                   the person, while they have certifications >= view somewhere in the organization
--   'certifications_admin'  the people with certifications admin over the person (the person excluded)
-- Nobody when the qualification is gone or archived, its date changed since (renewed), the person is
-- archived or no longer an active member, or the event is of another type.
create function public.worker_qualification_expiry_recipients(p_event_id uuid)
returns table (person_id uuid, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_ev public.outbox_events%rowtype;
  v_x public.person_qualifications%rowtype;
begin
  perform private.assert_service_caller();
  select * into v_ev from public.outbox_events e where e.id = p_event_id;
  if not found or v_ev.type <> 'qualification.expiring' or v_ev.entity_table <> 'person_qualifications' then
    return;
  end if;
  select * into v_x from public.person_qualifications x
  where x.id = v_ev.entity_id and x.organization_id = v_ev.organization_id;
  if not found or v_x.expires_on is null or v_x.expires_on::text is distinct from (v_ev.payload ->> 'expires_on')
     or not exists (select 1 from public.qualifications q
                    where q.id = v_x.qualification_id and q.organization_id = v_x.organization_id and q.archived_at is null)
     or not exists (select 1 from public.people p
                    where p.id = v_x.person_id and p.organization_id = v_x.organization_id and p.archived_at is null)
     or not private.person_is_active_member(v_x.organization_id, v_x.person_id) then
    return;
  end if;
  return query
  select r.person_id, r.reason
  from (select v_x.person_id as person_id, 'own'::text as reason
        where private.person_has_certifications(v_x.organization_id, v_x.person_id, 'view')
        union all
        select a, 'certifications_admin'::text
        from private.certification_admins_over(v_x.organization_id, v_x.person_id) a) r
  order by r.reason desc, r.person_id;
end;
$$;

revoke all on function
  public.emit_qualification_expiry_reminders(integer),
  public.worker_qualification_for_event(uuid),
  public.worker_qualification_expiry_recipients(uuid)
from public, anon, authenticated;
grant execute on function
  public.emit_qualification_expiry_reminders(integer),
  public.worker_qualification_for_event(uuid),
  public.worker_qualification_expiry_recipients(uuid)
to service_role;
