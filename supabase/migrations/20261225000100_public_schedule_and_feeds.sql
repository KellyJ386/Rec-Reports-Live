-- Phase 8 (facility schedule parity): drag moves through one RPC, public titles, and the three
-- public views of a location's schedule (a schedule link, a calendar feed, a lobby display board).
-- Roadmap gate: "A public feed never shows a contact or a private title; a double booking is still
-- impossible."
--
-- This is the first migration that lets anon (a visitor with no sign-in) call anything. It is kept to
-- ONE function, public.public_facility_schedule(p_token, p_kind, p_space_id), and every rule below
-- leans the conservative way:
--   * anon gets EXECUTE on that one function and no privilege on any table, column or sequence
--     (000_catalog_guards checks the catalog for exactly that);
--   * the function reads one link row by the SHA-256 of the token (the token itself is never
--     stored), and returns only: the location name and time zone, the names of its active spaces,
--     and per confirmed booking an opaque uid, the space name, start, end and the public title or
--     "Booked". Never a private title, a contact name or note, a kind, an id, a series, a person or
--     a cancelled booking;
--   * the window is fixed per kind of link on the server (the caller cannot widen it) and at most
--     1,000 bookings come back (with "truncated");
--   * a wrong, rotated or turned-off token, a token of another kind of link, an archived location,
--     the facility_schedule module switched off at the location, or a space filter that is not an
--     active space of that location all answer null, the same null, so nothing tells them apart;
--   * each token is rate-limited: at most private.public_link_rate() answers (1,200 a minute) per
--     token, shared by everyone who holds it, then PT429 'slow down' until the minute ends. This is
--     only a backstop: the app serves every answer from a short shared server cache (30 s, at most
--     60 s old; src/domains/scheduling/public-cache.ts), so cached traffic never comes near it.
--     Only an answer for a link that works is counted: an unknown token, a link at an archived
--     location or with the module off, and a space filter that is not the location's cost a few
--     index lookups and write nothing (so random guesses cannot fill the counter table, and a link
--     holder cannot spend the link's budget with made-up space ids; a 256-bit token cannot be
--     guessed);
--   * the token is compared by its SHA-256 through a unique index. That comparison is not
--     constant-time, and need not be: the caller chooses the input and only learns about the hash of
--     a 256-bit random value, which gives nothing toward a token (the same model as API keys stored
--     hashed). The raw token is never stored or logged;
--   * an imported booking (the imports lane's bookings.source = 'imported') always shows "Booked",
--     read through to_jsonb so this migration does not need that column to exist yet;
--   * without a space filter (schedule and board links), a space held by its booked parent
--     (ADR-0006, booking_space_holds) gets a row of its own with held_by = the parent's space name,
--     so the board never shows it as free. The whole-location feed lists each booking once (its
--     own space only); a per-space feed already lists the parent's booking that holds it.
--
--   bookings.public_title, booking_series.public_title (new)
--                       Optional name shown on the public views (1 to 80 characters, no card
--                       number). Null = shown as "Booked". Written only by set_booking_public_title /
--                       set_booking_series_public_title; create_booking, update_booking and
--                       move_booking never change it. Selectable by authenticated (Internal, like
--                       the title); not redacted in the audit log: it is meant to be public.
--   facility_public_links (new)
--                       One row per location and kind of link (schedule / feed / board): whether
--                       it is on (token_hash, the SHA-256 of a 32-byte random token, never the
--                       token), whether public titles are shown, and how many days the schedule
--                       link shows. Written only by the RPCs below; facility_schedule admins read
--                       it, without token_hash (no API role can select that column; it is redacted
--                       in the audit log too).
--
-- RPCs (security definer, search_path '', revoked from public and anon, granted to authenticated and
-- service_role; the server key without a user gets "not signed in"):
--   move_booking(p_booking_id, p_space_id, p_start_at, p_end_at)
--                       The day view's drag: the new space and time, everything else (title, kind,
--                       setup, cleanup, contact, public title) kept from the row locked in the same
--                       transaction, then exactly update_booking (so every booking rule applies,
--                       and booking.rescheduled is emitted by it). Never an override.
--   set_booking_public_title(p_booking_id, p_public_title)
--   set_booking_series_public_title(p_series_id, p_public_title)
--   issue_public_link(p_location_id, p_kind) -> the token, once (turn on, or rotate)
--   turn_off_public_link(p_location_id, p_kind)
--   set_public_link_options(p_location_id, p_kind, p_show_public_titles, p_days_ahead)
-- anon only:
--   public_facility_schedule(p_token, p_kind, p_space_id default null) -> jsonb or null
--
-- Write limits: the existing booking_edit (move_booking through update_booking, and the public
-- titles) and facility_config (the link RPCs). private.write_limits() is NOT redefined here (easy
-- to merge with the security lane's 20261221000200). The per-token limit of the anon function is a
-- separate bucket, 'public_link', with its own constants in private.public_link_rate(). No new
-- event, no new job.

-- ===========================================================================
-- Constants
-- ===========================================================================
create function private.public_link_kinds()
returns text[] language sql immutable set search_path = ''
as $$ select array['schedule', 'feed', 'board'] $$;
-- At most this many bookings in one answer of public_facility_schedule.
create function private.max_public_bookings()
returns integer language sql immutable set search_path = '' as $$ select 1000 $$;
-- Per token: at most this many answers of public_facility_schedule in this many seconds.
create function private.public_link_rate()
returns table (max_hits integer, window_seconds integer) language sql immutable set search_path = ''
as $$ values (1200, 60) $$;
-- A public title has at most this many characters.
create function private.max_public_title()
returns integer language sql immutable set search_path = '' as $$ select 80 $$;
-- A public title: null, or 1 to 80 characters, trimmed, no card or account number.
create function private.valid_public_title(p_text text)
returns boolean language sql immutable set search_path = ''
as $$
  select p_text is null
      or (char_length(p_text) between 1 and private.max_public_title() and p_text = btrim(p_text)
          and private.no_card_number(p_text))
$$;
revoke all on function
  private.public_link_kinds(),
  private.max_public_bookings(),
  private.public_link_rate(),
  private.max_public_title(),
  private.valid_public_title(text)
from public, anon, authenticated;

-- ===========================================================================
-- Public titles
-- ===========================================================================
alter table public.bookings add column public_title text
  constraint bookings_public_title_check check (private.valid_public_title(public_title));
alter table public.booking_series add column public_title text
  constraint booking_series_public_title_check check (private.valid_public_title(public_title));
-- authenticated reads columns one by one on these tables (20261211000200): add the new one. Still
-- never contact_name or contact_note.
grant select (public_title) on table public.bookings to authenticated;
grant select (public_title) on table public.booking_series to authenticated;

-- ===========================================================================
-- facility_public_links
-- ===========================================================================
create table public.facility_public_links (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  kind text not null check (kind = any (private.public_link_kinds())),
  turned_on boolean not null default false,
  token_hash bytea check (token_hash is null or octet_length(token_hash) = 32),   -- sha256 of the token
  show_public_titles boolean not null default false,   -- an admin opts in to public names
  days_ahead integer not null default 14 check (days_ahead between 1 and 31),     -- the schedule link only
  issued_at timestamptz,                    -- the last time a token was made (turned on or rotated)
  issued_by_person_id uuid,
  turned_off_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (location_id, kind),
  constraint facility_public_links_on check (turned_on = (token_hash is not null)),
  constraint facility_public_links_issued check (token_hash is null or issued_at is not null),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (issued_by_person_id, organization_id) references public.people (id, organization_id)
);
create unique index facility_public_links_token_key on public.facility_public_links (token_hash)
  where token_hash is not null;
create index facility_public_links_location_idx on public.facility_public_links (organization_id, location_id);
create index facility_public_links_issued_by_idx on public.facility_public_links (issued_by_person_id, organization_id)
  where issued_by_person_id is not null;

-- No timestamp column accepts +/-infinity (000600 rule).
do $$
declare
  r record;
begin
  for r in
    select c.relname, a.attname
    from pg_catalog.pg_attribute a
    join pg_catalog.pg_class c on c.oid = a.attrelid
    where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p')
      and c.relname = 'facility_public_links'
      and a.attnum > 0 and not a.attisdropped
      and a.atttypid in ('timestamptz'::regtype, 'timestamp'::regtype, 'date'::regtype)
    order by a.attnum
  loop
    execute format('alter table public.%I add constraint %I check (%I is null or isfinite(%I))',
                   r.relname, left('finite_' || r.attname, 63), r.attname, r.attname);
  end loop;
end;
$$;

create trigger facility_public_links_timestamps before insert or update on public.facility_public_links
  for each row execute function private.tg_set_timestamps();
create trigger facility_public_links_immutable before update on public.facility_public_links
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'kind');

-- Audit: the token hash is redacted (the audit log is read more widely than this table).
do $$
begin
  perform private.enable_audit('public.facility_public_links', 'id', array['token_hash']);
end;
$$;

alter table public.facility_public_links enable row level security;
create policy facility_public_links_select on public.facility_public_links for select to authenticated
  using (public.has_permission(organization_id, location_id, 'facility_schedule', 'admin'));
revoke all on table public.facility_public_links from public, anon, authenticated, service_role;
-- Every column except token_hash. Every write is an RPC. service_role reads nothing here.
grant select (id, organization_id, location_id, kind, turned_on, show_public_titles, days_ahead, issued_at,
              issued_by_person_id, turned_off_at, created_at, updated_at)
  on table public.facility_public_links to authenticated;

-- ===========================================================================
-- move_booking: the drag in the day view
-- ===========================================================================
-- The new space, start and end; everything else as the booking has it now, read from the row
-- locked FOR UPDATE in this transaction (so a contact edit cannot slip in between the read and the
-- write, which the app's read-then-replace allowed). Then update_booking with those values: every
-- rule it enforces (permission, the write limit, a confirmed booking that has not ended, its space
-- not archived, an active space of the same location, fields, opening hours and closures with no
-- override, holds and the 23P01 clash, the lock order) applies unchanged, and it emits
-- booking.rescheduled when the space or the time changes. The public title is not touched.
create function public.move_booking(p_booking_id uuid, p_space_id uuid, p_start_at timestamptz, p_end_at timestamptz)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_b public.bookings%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  -- Permission before the row lock, so a caller who cannot edit never holds it.
  select * into v_b from public.bookings b where b.id = p_booking_id;
  if not found or public.has_permission(v_b.organization_id, v_b.location_id, 'facility_schedule', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  select * into v_b from public.bookings b where b.id = p_booking_id for update;
  perform public.update_booking(v_b.id, p_space_id, v_b.title, p_start_at, p_end_at, v_b.setup_minutes,
                                v_b.cleanup_minutes, v_b.contact_name, v_b.contact_note, false);
end;
$$;

-- ===========================================================================
-- Public titles
-- ===========================================================================
-- Null or blank clears it (the booking shows as "Booked"). facility_schedule >= edit at the
-- booking's location; only a confirmed booking that has not ended.
create function public.set_booking_public_title(p_booking_id uuid, p_public_title text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_b public.bookings%rowtype;
  v_title text := nullif(btrim(p_public_title), '');
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_b from public.bookings b where b.id = p_booking_id;
  if not found or public.has_permission(v_b.organization_id, v_b.location_id, 'facility_schedule', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('booking_edit');
  if v_title is not null and char_length(v_title) > private.max_public_title() then
    raise exception 'a public name has at most 80 characters' using errcode = 'invalid_parameter_value';
  end if;
  if not private.no_card_number(v_title) then
    raise exception 'do not enter card or account numbers' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_b from public.bookings b where b.id = p_booking_id for update;
  if v_b.status <> 'confirmed' then
    raise exception 'this booking is cancelled' using errcode = 'invalid_parameter_value';
  end if;
  if v_b.end_at <= now() then
    raise exception 'a booking that has ended cannot change' using errcode = 'invalid_parameter_value';
  end if;
  update public.bookings b set public_title = v_title
  where b.id = v_b.id and b.public_title is distinct from v_title;
end;
$$;

-- The series and each of its confirmed bookings that has not ended. Returns how many bookings
-- changed. facility_schedule >= edit at the series' location. At most 400 bookings (a series' cap).
create function public.set_booking_series_public_title(p_series_id uuid, p_public_title text)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_s public.booking_series%rowtype;
  v_title text := nullif(btrim(p_public_title), '');
  v_n integer;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_s from public.booking_series s where s.id = p_series_id;
  if not found or public.has_permission(v_s.organization_id, v_s.location_id, 'facility_schedule', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('booking_edit');
  if v_title is not null and char_length(v_title) > private.max_public_title() then
    raise exception 'a public name has at most 80 characters' using errcode = 'invalid_parameter_value';
  end if;
  if not private.no_card_number(v_title) then
    raise exception 'do not enter card or account numbers' using errcode = 'invalid_parameter_value';
  end if;
  update public.booking_series s set public_title = v_title
  where s.id = v_s.id and s.public_title is distinct from v_title;
  with changed as (
    update public.bookings b set public_title = v_title
    where b.series_id = v_s.id and b.organization_id = v_s.organization_id and b.location_id = v_s.location_id
      and b.status = 'confirmed' and b.end_at > now() and b.public_title is distinct from v_title
    returning 1)
  select count(*) into v_n from changed;
  return v_n;
end;
$$;

-- ===========================================================================
-- Public links: turn on / rotate, turn off, options (facility_schedule = admin)
-- ===========================================================================
-- The caller's location and person, checked: facility_schedule admin at an active location.
create function private.public_link_location(p_location_id uuid, p_kind text)
returns public.locations
language plpgsql
stable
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
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'facility_schedule', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_kind is null or not (p_kind = any (private.public_link_kinds())) then
    raise exception 'choose a kind of public link' using errcode = 'invalid_parameter_value';
  end if;
  return v_l;
end;
$$;
revoke all on function private.public_link_location(uuid, text) from public, anon, authenticated;

-- Makes a new token for the location's link of that kind and turns the link on. Any earlier token
-- of that link stops working at once. Returns the token: the only time it is ever shown (only its
-- SHA-256 is stored). 43 characters of base64url (32 random bytes).
create function public.issue_public_link(p_location_id uuid, p_kind text)
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_me uuid;
  v_token text;
begin
  v_l := private.public_link_location(p_location_id, p_kind);
  v_me := public.current_person_id(v_l.organization_id);
  if v_me is not null and v_me not in (select private.my_person_ids()) then
    v_me := null;
  end if;
  perform private.enforce_write_limit('facility_config');
  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  v_token := rtrim(translate(encode(extensions.gen_random_bytes(32), 'base64'), '+/', '-_'), '=');
  insert into public.facility_public_links as l (organization_id, location_id, kind, turned_on, token_hash, issued_at,
                                                 issued_by_person_id, turned_off_at)
  values (v_l.organization_id, v_l.id, p_kind, true, pg_catalog.sha256(convert_to(v_token, 'UTF8')), now(), v_me, null)
  on conflict (location_id, kind) do update
    set turned_on = true, token_hash = excluded.token_hash, issued_at = excluded.issued_at,
        issued_by_person_id = excluded.issued_by_person_id, turned_off_at = null;
  return v_token;
end;
$$;

-- Turns the link off: its token is forgotten, so it never works again (turning it on makes a new one).
create function public.turn_off_public_link(p_location_id uuid, p_kind text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
begin
  v_l := private.public_link_location(p_location_id, p_kind);
  perform private.enforce_write_limit('facility_config');
  update public.facility_public_links l
  set turned_on = false, token_hash = null, turned_off_at = now()
  where l.location_id = v_l.id and l.organization_id = v_l.organization_id and l.kind = p_kind and l.turned_on;
end;
$$;

-- What the link shows: public titles or "Booked" for everything, and (schedule link) how many days
-- ahead, 1 to 31. Creates the row (turned off) when the link was never turned on.
create function public.set_public_link_options(p_location_id uuid, p_kind text, p_show_public_titles boolean,
                                               p_days_ahead integer default 14)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
begin
  v_l := private.public_link_location(p_location_id, p_kind);
  perform private.enforce_write_limit('facility_config');
  if p_show_public_titles is null then
    raise exception 'choose whether public names show' using errcode = 'invalid_parameter_value';
  end if;
  if p_days_ahead is null or p_days_ahead not between 1 and 31 then
    raise exception 'show 1 to 31 days' using errcode = 'invalid_parameter_value';
  end if;
  insert into public.facility_public_links as l (organization_id, location_id, kind, show_public_titles, days_ahead)
  values (v_l.organization_id, v_l.id, p_kind, p_show_public_titles, p_days_ahead)
  on conflict (location_id, kind) do update
    set show_public_titles = excluded.show_public_titles, days_ahead = excluded.days_ahead
    where (l.show_public_titles, l.days_ahead) is distinct from (excluded.show_public_titles, excluded.days_ahead);
end;
$$;

-- ===========================================================================
-- public_facility_schedule: the one function anon can call
-- ===========================================================================
-- p_token: the token from the link (43 characters of base64url); p_kind: the kind of link it was
-- made for (a board token does not read the feed, and so on); p_space_id: feeds only, one space of
-- the location (its own bookings and the bookings of its parent that hold it, ADR-0006).
-- Windows, in the location's time zone, fixed here:
--   schedule  today to today + days_ahead (1 to 31)
--   board     today to today + 7
--   feed      today - 7 to today + 90
-- Answers null (always the same null) when the token or the kind is wrong, the link is off or was
-- rotated, the location is archived, facility_schedule is off there, or the space filter is not an
-- active space of that location (or is given for a schedule or board link). Otherwise:
--   {"location": name, "time_zone": tz, "kind": kind, "from": ts, "to": ts, "generated_at": ts,
--    "truncated": bool, "spaces": [{"key": n, "name": text}],
--    "bookings": [{"uid": hex, "space_key": n or null, "space": name, "start_at": ts, "end_at": ts,
--                  "title": public title or "Booked", "held_by": null or the parent space's name}]}
-- space_key is a number local to this answer (no id leaves); uid is the hex SHA-256 of a fixed
-- prefix and the booking id (for a held space's row: the booking id, ':' and the held space id):
-- stable for a booking, and it does not give the id away. held_by is set only on the row of a space
-- held by its booked parent (schedule and board links, no space filter; ADR-0006).
create function public.public_facility_schedule(p_token text, p_kind text, p_space_id uuid default null)
returns jsonb
language plpgsql
volatile   -- it counts each answer against the token's rate limit
security definer
set search_path = ''
as $$
declare
  v_link public.facility_public_links%rowtype;
  v_rate record;
  v_l public.locations%rowtype;
  v_today date;
  v_from timestamptz;
  v_to timestamptz;
  v_max integer := private.max_public_bookings();
  v_spaces jsonb;
  v_rows jsonb;
  v_count integer;
begin
  if p_token is null or p_kind is null or char_length(p_token) <> 43 or p_token !~ '^[A-Za-z0-9_-]{43}$'
     or not (p_kind = any (private.public_link_kinds())) then
    return null;
  end if;
  select * into v_link from public.facility_public_links l
  where l.token_hash = pg_catalog.sha256(convert_to(p_token, 'UTF8')) and l.turned_on and l.kind = p_kind;
  if not found then
    return null;
  end if;
  select * into v_l from public.locations l
  where l.id = v_link.location_id and l.organization_id = v_link.organization_id and l.archived_at is null;
  if not found or not private.module_enabled_at(v_l.id, 'facility_schedule') then
    return null;
  end if;
  if p_space_id is not null and (p_kind <> 'feed' or not exists (
       select 1 from public.spaces s
       where s.id = p_space_id and s.organization_id = v_l.organization_id and s.location_id = v_l.id
         and s.archived_at is null)) then
    return null;
  end if;
  -- Counted per token (its hash, so a rotate starts afresh), once the link is known to work and
  -- before any booking is read. Every null above is uncounted, so a made-up space id costs the
  -- link's budget nothing.
  select * into v_rate from private.public_link_rate();
  if not public.consume_rate_limit('public_link', encode(v_link.token_hash, 'hex'), v_rate.max_hits,
                                   v_rate.window_seconds) then
    raise exception 'slow down' using errcode = 'PT429',
      hint = 'Too many requests for this link. Wait a minute and try again.';
  end if;

  v_today := (now() at time zone v_l.timezone)::date;
  if p_kind = 'schedule' then
    v_from := v_today::timestamp at time zone v_l.timezone;
    v_to := (v_today + v_link.days_ahead)::timestamp at time zone v_l.timezone;
  elsif p_kind = 'board' then
    v_from := v_today::timestamp at time zone v_l.timezone;
    v_to := (v_today + 7)::timestamp at time zone v_l.timezone;
  else
    v_from := (v_today - 7)::timestamp at time zone v_l.timezone;
    v_to := (v_today + 90)::timestamp at time zone v_l.timezone;
  end if;

  with sp as (
    select s.id, s.name, (row_number() over (order by s.sort_order, s.name, s.id))::integer as k
    from public.spaces s
    where s.organization_id = v_l.organization_id and s.location_id = v_l.id and s.archived_at is null
      and (p_space_id is null or s.id = p_space_id)
  ),
  bk as (
    -- TODO(imports 20261224000100): once bookings.source exists, this can read b.source directly.
    -- u_key: the booking id, or for a held space the booking id and the held space id (the uid is its hash).
    select u.* from (
      select b.id::text as u_key, b.id, b.start_at, b.end_at,
             case when (to_jsonb(b) ->> 'source') is distinct from 'imported' then b.public_title end as public_title,
             s.name as space_name, sp.k, null::text as held_by
      from public.bookings b
      join public.spaces s on s.id = b.space_id and s.organization_id = b.organization_id and s.location_id = b.location_id
      left join sp on sp.id = b.space_id
      where b.organization_id = v_l.organization_id and b.location_id = v_l.id and b.status = 'confirmed'
        and b.start_at < v_to and b.end_at > v_from
        and (p_space_id is null or b.space_id = p_space_id
             or exists (select 1 from public.booking_space_holds h
                        where h.booking_id = b.id and h.space_id = p_space_id and h.active))
      union all
      -- ADR-0006: with no space filter (schedule and board links), each active space held by a
      -- booked parent gets its own row, so it never shows as free. Not in the feed (one event per
      -- booking there; a per-space feed already lists the parent's booking above).
      select b.id::text || ':' || hs.id::text, b.id, b.start_at, b.end_at,
             case when (to_jsonb(b) ->> 'source') is distinct from 'imported' then b.public_title end,
             hs.name, sp.k, s.name
      from public.booking_space_holds h
      join public.bookings b on b.id = h.booking_id and b.organization_id = h.organization_id and b.location_id = h.location_id
      join public.spaces s on s.id = b.space_id and s.organization_id = b.organization_id and s.location_id = b.location_id
      join public.spaces hs on hs.id = h.space_id and hs.organization_id = h.organization_id and hs.location_id = h.location_id
                           and hs.archived_at is null
      left join sp on sp.id = h.space_id
      where p_space_id is null and p_kind <> 'feed'
        and h.organization_id = v_l.organization_id and h.location_id = v_l.id and h.active and h.space_id <> b.space_id
        and b.status = 'confirmed' and b.start_at < v_to and b.end_at > v_from
    ) u
    order by u.start_at, u.space_name, u.u_key
    limit v_max + 1
  )
  select
    (select coalesce(jsonb_agg(jsonb_build_object('key', sp.k, 'name', sp.name) order by sp.k), '[]'::jsonb) from sp),
    coalesce(jsonb_agg(jsonb_build_object(
      'uid', encode(pg_catalog.sha256(convert_to('rec-reports-booking:' || x.u_key, 'UTF8')), 'hex'),
      'space_key', x.k, 'space', x.space_name, 'start_at', x.start_at, 'end_at', x.end_at,
      'title', case when v_link.show_public_titles and x.public_title is not null then x.public_title else 'Booked' end,
      'held_by', x.held_by)
      order by x.start_at, x.space_name, x.u_key) filter (where x.rn <= v_max), '[]'::jsonb),
    count(x.u_key)::integer
  into v_spaces, v_rows, v_count
  from (select bk.*, row_number() over (order by bk.start_at, bk.space_name, bk.u_key) as rn from bk) x;

  return jsonb_build_object(
    'location', v_l.name, 'time_zone', v_l.timezone, 'kind', p_kind, 'from', v_from, 'to', v_to,
    'generated_at', now(), 'truncated', v_count > v_max, 'spaces', v_spaces, 'bookings', v_rows);
end;
$$;

-- ===========================================================================
-- Grants
-- ===========================================================================
revoke all on function
  public.move_booking(uuid, uuid, timestamptz, timestamptz),
  public.set_booking_public_title(uuid, text),
  public.set_booking_series_public_title(uuid, text),
  public.issue_public_link(uuid, text),
  public.turn_off_public_link(uuid, text),
  public.set_public_link_options(uuid, text, boolean, integer),
  public.public_facility_schedule(text, text, uuid)
from public, anon, authenticated, service_role;
grant execute on function
  public.move_booking(uuid, uuid, timestamptz, timestamptz),
  public.set_booking_public_title(uuid, text),
  public.set_booking_series_public_title(uuid, text),
  public.issue_public_link(uuid, text),
  public.turn_off_public_link(uuid, text),
  public.set_public_link_options(uuid, text, boolean, integer)
to authenticated, service_role;
-- The only grant to anon anywhere (000_catalog_guards allows exactly this one).
grant execute on function public.public_facility_schedule(text, text, uuid) to anon;
