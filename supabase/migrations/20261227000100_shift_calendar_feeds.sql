-- Phase 8 (facility schedule parity), last piece: staff calendar sync. Each person can turn on a
-- private calendar address that shows their own published shifts in Google Calendar, Outlook or
-- Apple Calendar.
--
-- This adds the second kind of link a visitor with no sign-in can read (a calendar app cannot sign
-- in), so it follows the public links of 20261225000100 line by line:
--   * anon gets EXECUTE on ONE more function, public.staff_shift_feed(p_token), and still no
--     privilege on any table, column or sequence (000_catalog_guards allows exactly this one);
--   * the token is 32 random bytes, shown once; only its SHA-256 is stored, no API role can select
--     that column, and it is redacted in the audit log;
--   * the answer holds only the person's OWN shifts: the position, the area, the location name, the
--     start and the end, and an opaque uid. Never a note, an override, a coworker, an open shift, a
--     draft week, a cancelled shift, the person's name or any id;
--   * a wrong, replaced or turned-off token, an archived person, a disabled account and a person
--     with no role left all answer the same null, checked on every read, so a person who leaves
--     loses the feed at once. A login that is disabled, removed or replaced also turns the feed off
--     for good (a trigger on accounts), so an old address never comes back to life;
--   * a shift at an archived location, or at one where staff_schedule is switched off, is left out;
--   * the window is fixed here (14 days back, 120 days ahead) and at most 500 shifts come back;
--   * at most private.shift_feed_rate() answers (60 a minute) per token, then PT429. A calendar app
--     reads about once an hour. Only a working token is counted, so guesses write nothing.
--
--   shift_calendar_feeds (new)   One row per person and organization: whether the feed is on
--                       (token_hash), when it was made and turned off. The person reads their own
--                       row, without token_hash. Written only by the two RPCs. Nobody else, admins
--                       included, sees or controls another person's feed.
--
-- RPCs (security definer, search_path '', authenticated and service_role; the server key without a
-- user gets "not signed in"):
--   issue_my_shift_feed(p_organization_id) -> the token, once (turn on, or replace)
--   turn_off_my_shift_feed(p_organization_id)
-- anon only:
--   staff_shift_feed(p_token) -> jsonb or null
--
-- Write limit: the existing profile_edit (a person's own settings, 30 per 10 minutes), so
-- private.write_limits() is not restated here. No new event, no new job.

-- ===========================================================================
-- Constants
-- ===========================================================================
-- Per token: at most this many answers of staff_shift_feed in this many seconds.
create function private.shift_feed_rate()
returns table (max_hits integer, window_seconds integer) language sql immutable set search_path = ''
as $$ values (60, 60) $$;
-- At most this many shifts in one answer.
create function private.max_feed_shifts()
returns integer language sql immutable set search_path = '' as $$ select 500 $$;
revoke all on function private.shift_feed_rate(), private.max_feed_shifts() from public, anon, authenticated;

-- ===========================================================================
-- shift_calendar_feeds
-- ===========================================================================
create table public.shift_calendar_feeds (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  person_id uuid not null,
  turned_on boolean not null default false,
  token_hash bytea check (token_hash is null or octet_length(token_hash) = 32),   -- sha256 of the token
  issued_at timestamptz,
  turned_off_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (person_id, organization_id),
  constraint shift_calendar_feeds_on check (turned_on = (token_hash is not null)),
  constraint shift_calendar_feeds_issued check (token_hash is null or issued_at is not null),
  foreign key (person_id, organization_id) references public.people (id, organization_id)
);
create unique index shift_calendar_feeds_token_key on public.shift_calendar_feeds (token_hash)
  where token_hash is not null;
create index shift_calendar_feeds_org_idx on public.shift_calendar_feeds (organization_id);

-- No timestamp column accepts +/-infinity (000600 rule).
alter table public.shift_calendar_feeds
  add constraint finite_issued_at check (issued_at is null or isfinite(issued_at)),
  add constraint finite_turned_off_at check (turned_off_at is null or isfinite(turned_off_at)),
  add constraint finite_created_at check (created_at is null or isfinite(created_at)),
  add constraint finite_updated_at check (updated_at is null or isfinite(updated_at));

create trigger shift_calendar_feeds_timestamps before insert or update on public.shift_calendar_feeds
  for each row execute function private.tg_set_timestamps();
create trigger shift_calendar_feeds_immutable before update on public.shift_calendar_feeds
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'person_id');

do $$
begin
  perform private.enable_audit('public.shift_calendar_feeds', 'id', array['token_hash']);
end;
$$;

alter table public.shift_calendar_feeds enable row level security;
create policy shift_calendar_feeds_select on public.shift_calendar_feeds for select to authenticated
  using (person_id in (select private.my_person_ids()));
revoke all on table public.shift_calendar_feeds from public, anon, authenticated, service_role;
-- Every column except token_hash. Every write is an RPC.
grant select (id, organization_id, person_id, turned_on, issued_at, turned_off_at, created_at, updated_at)
  on table public.shift_calendar_feeds to authenticated;

-- An address belongs to the login that made it. When that login is disabled, removed or replaced, the
-- feed is turned off, so an old address can never come back to life for a person whose login changed
-- (for example a first invite sent to the wrong email). The person turns it on again themselves.
create function private.tg_accounts_end_shift_feed()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.shift_calendar_feeds f
  set turned_on = false, token_hash = null, turned_off_at = now()
  where f.person_id = old.person_id and f.organization_id = old.organization_id and f.turned_on;
  return null;
end;
$$;
revoke all on function private.tg_accounts_end_shift_feed() from public, anon, authenticated;
create trigger accounts_end_shift_feed_delete after delete on public.accounts
  for each row execute function private.tg_accounts_end_shift_feed();
create trigger accounts_end_shift_feed_update after update on public.accounts
  for each row when ((new.disabled_at is not null and old.disabled_at is null)
                     or new.user_id is distinct from old.user_id or new.person_id is distinct from old.person_id)
  execute function private.tg_accounts_end_shift_feed();

-- ===========================================================================
-- Turn on / replace, turn off: the caller's own feed
-- ===========================================================================
-- The caller's active person in this organization, or 42501 (the same for an unknown organization).
create function private.my_feed_person(p_organization_id uuid)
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
  v_me := public.current_person_id(p_organization_id);
  if v_me is null or v_me not in (select private.my_person_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  return v_me;
end;
$$;
revoke all on function private.my_feed_person(uuid) from public, anon, authenticated;

-- Makes a new token and turns the feed on. An earlier address stops working at once. Returns the
-- token: the only time it is ever shown. 43 characters of base64url (32 random bytes).
create function public.issue_my_shift_feed(p_organization_id uuid)
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_me uuid;
  v_token text;
begin
  v_me := private.my_feed_person(p_organization_id);
  perform private.enforce_write_limit('profile_edit');
  v_token := rtrim(translate(encode(extensions.gen_random_bytes(32), 'base64'), '+/', '-_'), '=');
  insert into public.shift_calendar_feeds as f (organization_id, person_id, turned_on, token_hash, issued_at, turned_off_at)
  values (p_organization_id, v_me, true, pg_catalog.sha256(convert_to(v_token, 'UTF8')), now(), null)
  on conflict (person_id, organization_id) do update
    set turned_on = true, token_hash = excluded.token_hash, issued_at = excluded.issued_at, turned_off_at = null;
  return v_token;
end;
$$;

-- Turns the caller's feed off: its token is forgotten, so it never works again.
create function public.turn_off_my_shift_feed(p_organization_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_me uuid;
begin
  v_me := private.my_feed_person(p_organization_id);
  perform private.enforce_write_limit('profile_edit');
  update public.shift_calendar_feeds f
  set turned_on = false, token_hash = null, turned_off_at = now()
  where f.person_id = v_me and f.organization_id = p_organization_id and f.turned_on;
end;
$$;

-- ===========================================================================
-- staff_shift_feed: what a calendar app reads (anon only)
-- ===========================================================================
-- Null (always the same null) when the token is malformed, wrong, replaced or turned off, or when
-- the person is no longer an active member. Otherwise:
--   {"generated_at": ts, "truncated": bool,
--    "shifts": [{"uid": hex, "position": text, "area": text or null, "location": text,
--                "start_at": ts, "end_at": ts}]}
-- uid is the hex SHA-256 of a fixed prefix and the shift id: stable for a shift, and it does not
-- give the id away.
create function public.staff_shift_feed(p_token text)
returns jsonb
language plpgsql
volatile   -- it counts each answer against the token's rate limit
security definer
set search_path = ''
as $$
declare
  v_feed public.shift_calendar_feeds%rowtype;
  v_rate record;
  v_max integer := private.max_feed_shifts();
  v_rows jsonb;
  v_count integer;
begin
  if p_token is null or char_length(p_token) <> 43 or p_token !~ '^[A-Za-z0-9_-]{43}$' then
    return null;
  end if;
  select * into v_feed from public.shift_calendar_feeds f
  where f.token_hash = pg_catalog.sha256(convert_to(p_token, 'UTF8')) and f.turned_on;
  if not found or not private.person_is_active_member(v_feed.organization_id, v_feed.person_id) then
    return null;
  end if;
  select * into v_rate from private.shift_feed_rate();
  if not public.consume_rate_limit('shift_feed', encode(v_feed.token_hash, 'hex'), v_rate.max_hits,
                                   v_rate.window_seconds) then
    raise exception 'slow down' using errcode = 'PT429',
      hint = 'Too many requests for this link. Wait a minute and try again.';
  end if;

  with mine as (
    select s.id, s.starts_at, s.ends_at, p.name as position_name, sp.name as area_name, l.name as location_name,
           row_number() over (order by s.starts_at, s.id) as rn
    from public.shifts s
    join public.schedules sc on sc.id = s.schedule_id and sc.organization_id = s.organization_id
                            and sc.location_id = s.location_id and sc.status = 'published'
    join public.locations l on l.id = s.location_id and l.organization_id = s.organization_id and l.archived_at is null
    join public.positions p on p.id = s.position_id and p.organization_id = s.organization_id
    left join public.spaces sp on sp.id = s.space_id and sp.organization_id = s.organization_id
                              and sp.location_id = s.location_id
    where s.assigned_person_id = v_feed.person_id and s.organization_id = v_feed.organization_id
      and s.status = 'scheduled'
      and s.starts_at >= now() - interval '14 days' and s.starts_at < now() + interval '120 days'
      and private.module_enabled_at(s.location_id, 'staff_schedule')
    order by s.starts_at, s.id
    limit v_max + 1
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'uid', encode(pg_catalog.sha256(convert_to('rec-reports-shift:' || m.id::text, 'UTF8')), 'hex'),
           'position', m.position_name, 'area', m.area_name, 'location', m.location_name,
           'start_at', m.starts_at, 'end_at', m.ends_at)
           order by m.starts_at, m.id) filter (where m.rn <= v_max), '[]'::jsonb),
         count(*)::integer
  into v_rows, v_count
  from mine m;

  return jsonb_build_object('generated_at', now(), 'truncated', v_count > v_max, 'shifts', v_rows);
end;
$$;

-- ===========================================================================
-- Grants
-- ===========================================================================
revoke all on function
  public.issue_my_shift_feed(uuid),
  public.turn_off_my_shift_feed(uuid),
  public.staff_shift_feed(text)
from public, anon, authenticated, service_role;
grant execute on function
  public.issue_my_shift_feed(uuid),
  public.turn_off_my_shift_feed(uuid)
to authenticated, service_role;
-- The second function anon may call beside the kiosk's (000_catalog_guards lists them all).
grant execute on function public.staff_shift_feed(text) to anon;
