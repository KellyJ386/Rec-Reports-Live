# Plan: timesheets, payroll printout, shared kiosk, location check (slice 5e)

Dec 20, 2026. Kelly's decisions of Dec 18, 2026: keep timesheets before the pilot; payroll is a printout only for now, with export to any payroll company left open; the time clock is both phone clock-in and a shared kiosk, with a location check. On Dec 20 Kelly asked to build the remaining work now, in parallel lanes, beside Phase 6 (ADR-0009). This slice pulls "timesheets and payroll export" forward from roadmap Phase 7 and "time clock computers and on-site check" from Phase 15.

Gates: **an approved timesheet cannot change without a reopen that says why; one kiosk tap makes exactly one punch; a wrong PIN can never be guessed by brute force from one kiosk; with the location check on "require", a phone outside the circle cannot clock in.**

Migrations: `20261221000300_timesheets_and_kiosk` (schema) and, if the review finds anything, `20261221000400_timesheets_and_kiosk_review_fixes`. This lane owns `20261220xxxxxx`; the security lane starts at `20261221000100`.

Same rules as Phases 4 and 5: tenants get SELECT policies only; every write is a SECURITY DEFINER RPC (`search_path = ''`) that checks permission in its body through `has_permission` / `person_effective_level`; every new table has `organization_id`, composite tenant FKs, immutable tenant columns, `finite_` CHECKs where there are dates, `zz_audit`, RLS on; `service_role` gets no table privilege (the security lane depends on this); events carry ids and times only; every loop and read is bounded; free-text reasons are redacted in the audit log and never in an event, a notification or a log; refusals are SQLSTATE 22023 in plain words (42501 for access).

## 1. What "location check" means

Location is read **once, at the tap**, from the phone's browser. There is no tracking between punches. Raw coordinates are never stored: the server computes the distance to the location's circle and keeps only the result (`inside`, `outside`, `unavailable`), the distance in metres and the reported accuracy in metres. A phone's location can be faked by a determined person; the check is a deterrent, and the kiosk is the real on-site control. This goes in ADR-0009 and in the admin screen copy.

## 2. Schema

### `time_clock_settings` (one row per organization; no row = the defaults)

| Column | Rule |
| --- | --- |
| `organization_id` | PK, FK organizations |
| `pay_period_kind` | `weekly`, `biweekly`, `semimonthly`, `monthly`; default `biweekly` |
| `pay_period_anchor` | date; the first day of any one period (weekly and biweekly only; ignored otherwise); default `2026-01-04` (a Sunday) |
| `week_starts_on` | 0..6 (0 = Sunday), the workweek for overtime; default 0 |
| `weekly_overtime_minutes` | null (no overtime) or 60..10080; default 2400 (40 hours) |

Semimonthly periods are the 1st to the 15th and the 16th to the end of the month. Monthly is the calendar month. Daily overtime (California) and rounding rules are later; minutes are exact (whole minutes, seconds dropped once per punch).

### `time_clock_location_settings` (one row per location; no row = off)

| Column | Rule |
| --- | --- |
| `location_id`, `organization_id` | PK `location_id`; composite FK to locations |
| `geo_mode` | `off`, `record`, `require`; default `off` |
| `latitude`, `longitude` | `numeric(9,6)`, -90..90 and -180..180; both null or both set; required unless `geo_mode = 'off'` |
| `radius_m` | 25..5000, default 150 |
| `phone_clock_in` | boolean default true; false = this location clocks in at a kiosk only (clock-out from a phone still works, so nobody is stuck open) |

### `time_punches` (new columns; existing rows get the defaults)

- `source` check gains `'kiosk'`. A kiosk punch has `client_submission_id` (required, like `app`) and `kiosk_id`.
- `kiosk_id uuid null` (the kiosk of the clock-in; composite FK with organization and location), `clock_out_kiosk_id uuid null`.
- `clock_in_geo text not null default 'not_checked'` and `clock_out_geo text null`, each in `not_checked`, `inside`, `outside`, `unavailable`, `kiosk`.
- `clock_in_distance_m integer null`, `clock_in_accuracy_m integer null`, `clock_out_distance_m integer null`, `clock_out_accuracy_m integer null` (0..100000).

### `timesheets` (a status row per person, location and pay period; created on first confirm or approve)

`id`, `organization_id`, `location_id`, `person_id`, `period_start date`, `period_end date` (inclusive), `status` `open`, `confirmed` or `approved` (no row also means open), `confirmed_at`, `approved_at`, `approved_by_person_id`, snapshot at approval: `worked_minutes`, `break_minutes`, `regular_minutes`, `overtime_minutes`, `punch_count`. Unique (`person_id`, `location_id`, `period_start`); exclusion: one person's timesheets at a location never overlap (`daterange(period_start, period_end, '[]')`, so a pay period change cannot double-count). Reopening deletes nothing: status goes back to `open` and the confirmation, approval and snapshot columns are cleared; history is in `timesheet_events`.

### `timesheet_events` (append-only, like `time_punch_edits`)

`timesheet_id`, `organization_id`, `location_id`, `kind` `confirmed`, `approved`, `reopened`, `unconfirmed` (a fix changed a confirmed timesheet), `reason` (1..500, required for `reopened`, null otherwise; redacted in audit), `actor_person_id` (for `unconfirmed`, the admin whose fix changed it), `at`.

### `time_clock_pins`

`organization_id`, `person_id` (unique together; composite FK people), `pin_hash text` (`extensions.crypt(pin, extensions.gen_salt('bf', 8))`), `failed_count` (consecutive), `locked_until`, `day_failed_count`, `day_window_start`, `set_at`. Not readable by any API role (RLS on, **no** policy; status only through the functions below). Audit: do not audit this table (a hash in the audit log is still a hash); record a `pin_set` / `pin_cleared` audit row by hand without the hash.

### `time_clock_kiosks`

`id`, `organization_id`, `location_id`, `name` (1..100, trimmed), `token_hash bytea` unique (`extensions.digest(token, 'sha256')`), `created_by_person_id`, `last_used_at`, `failed_pins_window_start`, `failed_pins_count`, `locked_until`, `revoked_at`, timestamps. SELECT policy: `time_clock` admin at the location, and `token_hash` is not granted (column grants, like `bookings.contact_name`); list through `time_clock_kiosks_list`.

## 3. Pay periods and overtime (private helpers, one source of truth)

- `private.time_clock_settings_for(org)` returns the settings or the defaults.
- `public.pay_period_for(p_organization_id uuid, p_date date)` → `(starts_on date, ends_on date)`. Any active member of the organization. 22023 `invalid date` for null or infinite.
- `public.pay_periods_near(p_organization_id uuid, p_date date)` → up to 6 periods before, the one holding `p_date`, and 1 after, newest first: `(starts_on, ends_on, is_current boolean)`.
- A punch belongs to the period holding the **local date of its clock-in** at the punch's location (same rule as `my_punches`).
- Overtime is per person, across all their locations in the organization, per workweek (`week_starts_on`, the workweek's local dates by each punch's location zone): order the person's closed punches in the workweek by `clock_in_at`, running sum of worked minutes; the minutes past `weekly_overtime_minutes` are overtime, attributed to the punch (and so to its location and period) where they fall. A workweek that crosses a period boundary is computed over the whole week. Open punches count as 0 and are reported as `open_punches`.
- Worked minutes of a punch = `floor(extract(epoch from clock_out_at - clock_in_at) / 60) - break_minutes`.

## 4. RPCs (authenticated unless noted)

Write limits (per person, PT429), added to `private.write_limits()`: `time_clock_settings` 30 / 10 min, `timesheet_review` 600 / 10 min (approve, bulk approve counts once, reopen, confirm), `time_clock_pin` 10 / hour, `time_clock_kiosk_admin` 30 / hour.

| RPC | Who | Does |
| --- | --- | --- |
| `time_clock_settings_get(p_organization_id)` | active member | the settings row or defaults, plus `is_default boolean` |
| `set_time_clock_settings(p_organization_id, p_pay_period_kind, p_pay_period_anchor, p_week_starts_on, p_weekly_overtime_minutes)` | `has_permission(org, null, 'time_clock', 'admin')` (organization scope) | upsert; refusals `choose a pay period`, `choose the first day of a pay period`, `choose a week start`, `overtime is 1 to 168 hours a week, or none` |
| `time_clock_location_settings_get(p_location_id)` | `time_clock` >= `edit` at the location | `geo_mode`, `radius_m`, `phone_clock_in`; `latitude` / `longitude` only for a `time_clock` admin there (null otherwise) |
| `set_time_clock_location_settings(p_location_id, p_geo_mode, p_latitude, p_longitude, p_radius_m, p_phone_clock_in)` | `time_clock` admin at the location | upsert; `set the location's map point first`, `the circle is 25 to 5000 metres`, `invalid location` |
| `clock_in(p_location_id, p_shift_id default null, p_client_submission_id default null, p_latitude double precision default null, p_longitude double precision default null, p_accuracy_m double precision default null)` (dropped and created again, same grants) | as now | as now, plus: `phone_clock_in` false → `clock in at the kiosk here`; geo per §5; stores the geo columns |
| `clock_out(p_punch_id, p_break_minutes default 0, p_client_submission_id default null, p_latitude default null, p_longitude default null, p_accuracy_m default null)` (dropped and created again) | as now | as now, plus `clock_out_geo` per §5 (recorded, never refused) |
| `time_clock_day`, `my_punches` (dropped and created again, same grants, every column kept) | as now | new last columns `clock_in_geo`, `clock_out_geo`, `off_site boolean` (either is `outside`), `kiosk_name text` |
| `timesheet_summary(p_location_id, p_period_start)` | `time_clock` admin at the location | 22023 `that is not the start of a pay period`. One row per person with a punch in the period at the location, or with a timesheet row: `person_id`, `first_name`, `last_name`, `preferred_name`, `employee_number`, `punch_count`, `open_punches`, `worked_minutes`, `break_minutes`, `regular_minutes`, `overtime_minutes` (live, or the snapshot when approved), `edited_count`, `off_site_count`, `status` (`open`, `confirmed`, `approved`), `confirmed_at`, `approved_at`, `approved_by_name`, `changed_since_approval boolean` (always false while approved, because fixes are refused; reserved). At most 2000 rows |
| `timesheet_detail(p_location_id, p_person_id, p_period_start)` | `time_clock` admin at the location, or the caller's own person with `time_clock` >= `view` there | header (status, totals, period) as JSON plus rows: one per punch with local date, clock in and out, break, worked minutes, overtime minutes, `source`, `edited`, geo columns, `kiosk_name`, flags. Return shape: `returns table` of punch rows plus a separate `timesheet_status(p_location_id, p_person_id, p_period_start)` for the header (simpler typing) |
| `my_timesheets(p_period_start)` | signed in with a person | one row per location where the caller has punches in the period or a timesheet: location id and name, totals, status, `can_confirm` |
| `confirm_timesheet(p_location_id, p_period_start)` | the caller, own timesheet, `time_clock` >= `edit` there | the period has ended (local date at the location is after `period_end`), no open punch in it, at least one punch; status open → confirmed (approved: `this timesheet is already approved`); replay of confirm on confirmed is a no-op |
| `approve_timesheet(p_location_id, p_person_id, p_period_start)` | `time_clock` admin there; never your own (`you cannot approve your own hours`, 42501); tier rule through `private.time_clock_outranks` (`you can only approve the hours of people below you`) | period ended (`this pay period has not ended`), no open punch (`clock out the open punch first`); writes snapshot, status approved, event `approved`, outbox `timesheet.approved` (ids only: timesheet_id, location_id, person_id, period_start, period_end) |
| `approve_timesheets(p_location_id, p_period_start, p_person_ids uuid[])` | same | 1..500 ids; approves each that passes, returns `(person_id, result text)` where result is `approved`, `already_approved`, or the plain refusal text; one write-limit hit |
| `reopen_timesheet(p_location_id, p_person_id, p_period_start, p_reason)` | same rules as approve | approved → open; reason 1..500 (`say why (1 to 500 characters)`); event `reopened`; outbox `timesheet.reopened` (ids only) |
| `admin_fix_punch`, `admin_add_punch` (changed, same signatures) | as now | refused when the punch's (old or new) local date is in an approved timesheet of that person at that location: `this timesheet is approved; reopen it first`. A fix in a confirmed timesheet sets it back to open and writes an `unconfirmed` event |
| `payroll_report(p_organization_id, p_location_id, p_period_start)` | `p_location_id` given: `time_clock` admin there; null: organization-scope `time_clock` admin | one row per person and location: `location_name`, names, `employee_number`, `regular_minutes`, `overtime_minutes`, `break_minutes`, `worked_minutes`, `status`, `approved_by_name`, `approved_at`, `open_punches`. The stable shape for a later export (CSV or a payroll company's file) |
| `set_my_time_clock_pin(p_organization_id, p_pin text)` | caller with a person in the organization | 4..8 digits (`a PIN is 4 to 8 digits`); not one digit repeated and not a straight run like 1234 or 9876 (`choose a harder PIN`); resets failures and locks |
| `my_time_clock_pin(p_organization_id)` | same | `has_pin`, `locked_until`, `set_at` |
| `clear_time_clock_pin(p_person_id)` | `time_clock` admin at a location where the person is an active member; never your own; tier rule | deletes the PIN; audit row |
| `time_clock_pin_people(p_location_id)` | `time_clock` admin there | people who may use the time clock there: id, names, `has_pin`, `locked_until` (at most 2000) |
| `create_time_clock_kiosk(p_location_id, p_name)` | `time_clock` admin there | returns `(kiosk_id uuid, token text)`; token = 32 random bytes as hex, returned once and never again; only the sha256 is kept |
| `time_clock_kiosks_list(p_location_id)` | `time_clock` admin there | id, name, created by name, created_at, last_used_at, locked_until, revoked_at |
| `revoke_time_clock_kiosk(p_kiosk_id)`, `unlock_time_clock_kiosk(p_kiosk_id)` | `time_clock` admin at its location | revoke is final |

### Kiosk RPCs (granted to **anon only**, revoked from everyone else)

The kiosk has no signed-in user. Its credential is the 256-bit device token in an httpOnly cookie; the Next server sends it to these functions with the plain anon key (no service-role key, so `src/lib/admin-client-usage.test.ts` is unchanged). The first statement of each looks up `sha256(token)` among unrevoked kiosks; unknown or revoked → 42501 `this kiosk is not set up`. Each refuses a JWT with a `sub` (a signed-in caller never reaches them). The module must be on at the kiosk's location (`not allowed` otherwise).

**PIN failures must survive the call:** a raised error rolls back the failure count, so a wrong PIN is a **returned result**, never a raise. Every kiosk function that takes a PIN returns `result text` first: `ok`, `wrong_pin`, `person_locked` (with `locked_until`), `pin_turned_off`, `kiosk_locked` (with `locked_until`). Other refusals (overlap, already clocked in, write limit) raise as usual (nothing to keep).

- Per person: 5 wrong in a row → locked 15 minutes; 10 wrong in 24 hours → the PIN is deleted (`pin_turned_off`; the person sets a new one on their phone).
- Per kiosk: 20 wrong PINs in an hour → kiosk locked for an hour (an admin can unlock).
- A person who is not on this kiosk's roster or has no PIN gets `wrong_pin` after a bcrypt check against a fixed dummy hash (same time, same answer; counts against the kiosk only).
- A correct PIN resets the person's consecutive count.

| RPC | Does |
| --- | --- |
| `kiosk_roster(p_token text)` | kiosk name, location name and zone, `locked_until`; and people: `person_id`, `display_name` (preferred name or first name, plus last initial and a period), active members with `time_clock` >= `edit` at the location who have a PIN. No clocked-in state. At most 1000. Updates `last_used_at` at most once a minute. Returns one row per person with the kiosk columns repeated (or JSON; pick one and document) |
| `kiosk_check(p_token, p_person_id, p_pin)` | result; on `ok`: `open_punch_id`, `open_clock_in_at`, `open_location_name`, `open_here boolean`, the person's display name |
| `kiosk_clock_in(p_token, p_person_id, p_pin, p_client_submission_id uuid)` | result; on `ok`: `punch_id`, `clock_in_at`. Same rules as `clock_in` at the kiosk's location (shared private function), `source 'kiosk'`, `kiosk_id`, `clock_in_geo 'kiosk'`, `phone_clock_in` ignored. Replay of the same id returns the first punch |
| `kiosk_clock_out(p_token, p_person_id, p_pin, p_punch_id, p_break_minutes, p_client_submission_id uuid)` | result; on `ok`: `clock_out_at`, `worked_minutes`. Only a punch at this kiosk's location (`you are clocked in at <location>; clock out there`); `clock_out_kiosk_id`, `clock_out_geo 'kiosk'` |

Refactor: move the body of `clock_in` / `clock_out` into `private.time_clock_do_in(person, location, shift, submission, source, kiosk, geo...)` and `private.time_clock_do_out(...)`; the public and kiosk functions only resolve the person and call them, so every rule stays in one place.

## 5. The geo rule

For `clock_in` (and recorded on `clock_out`) at a location with settings:

- `geo_mode off` (or no row): `not_checked`; coordinates ignored and not stored.
- Coordinates missing, out of range, or accuracy null or > 1000 m: `unavailable`.
- Distance (haversine, earth radius 6371008.8 m) `<= radius_m + least(accuracy_m, 100)`: `inside`; else `outside`.
- `record`: store and never refuse. `require` on clock-in: `unavailable` → 22023 `turn on location to clock in here`; `outside` → 22023 `you need to be at <location> to clock in`. Clock-out is never refused for location.
- Store `round(distance)` and `round(accuracy)` as integers; never the coordinates.

## 6. App (domain `src/domains/time-clock`)

- Schemas (zod) and services for every RPC above; `src/lib/db-errors.ts` maps every new refusal; logic for minutes as hours ("7 h 30 min" and decimal "7.50" on the payroll printout), pay period labels, the kiosk result texts.
- Phone clock card: reads `time_clock_location_settings_get`; when `geo_mode` is not `off`, asks the browser for one position at the tap (high accuracy, 10 s timeout) and sends latitude, longitude and accuracy as hidden fields; if `phone_clock_in` is false shows "Clock in at the kiosk." Never stores the position anywhere on the phone.
- `/app/time` ("My time"): a Timesheet section (pay period picker, hours by day, totals, status, "These hours are right" after the period ends) and a "Kiosk PIN" section (set or change, status).
- Admin: `/app/admin/time/timesheets?location=&period=` (one row per person, totals, status, select and "Approve selected"), `/app/admin/time/timesheets/[personId]?location=&period=` (punches, approve, reopen with a reason, "Fix" links to the day view), `/app/admin/time/payroll?location=&period=` (printable: print CSS, a Print button, an "All locations" choice for organization admins, "Not approved" marked on each row that is not), `/app/admin/time/settings` (pay period and overtime for organization admins; per location: the map point with "Use this device's location", radius, check off / record / require, "Phones can clock in"), `/app/admin/time/kiosks` (list, add a kiosk on this device, revoke, unlock, who has no PIN yet, clear a PIN).
- Kiosk: `/kiosk` (outside `/app`; no session needed). Setup: on the tablet, an admin opens `/app/admin/time/kiosks`, names the kiosk and taps "Make this device a kiosk"; the Server Action calls `create_time_clock_kiosk`, sets cookie `rr_kiosk` (httpOnly, Secure, SameSite=Strict, path `/kiosk`, 400 days), signs the admin out on that device and redirects to `/kiosk`. The kiosk page: big name tiles with a search box, then a PIN pad, then Clock in or Clock out (break minutes), then "Clocked in at 9:02 AM" and back to the names after 5 seconds. Server Actions in `src/app/kiosk/` read the cookie and call the kiosk RPCs with a cookie-less anon client (`src/lib/supabase/anon.ts`, guarded by a test so only `src/app/kiosk/**` and the kiosk service import it). IP rate limit through `src/lib/rate-limit.ts`. The PIN is never logged, never put in a URL, cleared from state on reset. `/kiosk` is never cached by the service worker (not in its list; `Cache-Control: no-store`).
- Nav: Timesheets and Payroll under the Time admin menu (`canTimeClock`).

## 7. Docs and tests

- pgTAP `600_time_clock_settings_geo`, `610_timesheets`, `620_payroll_report`, `630_kiosk_and_pins`; allowlists 000 (/rpc, anon), 020, 050, 090, 100 adjusted. Gate tests: approved timesheet refuses a fix and an added punch, reopen then fix works; one kiosk call with a replayed id makes one punch; 5 wrong PINs lock the person, 10 in a day turn the PIN off, 20 on a kiosk lock the kiosk, and the counts survive (they are not rolled back); `require` refuses outside and unavailable, `record` stores and allows; overtime across a period boundary and across two locations.
- Unit tests for schemas, logic, the anon client guard, kiosk cookie options.
- `docs/DATA_MODEL.md` ("Slice 5e schema (built)"), `docs/SECURITY.md` ("Timesheets, kiosk and location check"), `docs/ARCHITECTURE.md` (the kiosk path), `CLAUDE.md` status, ADR-0009, `docs/ROADMAP.md`.
- Export later: `payroll_report` is the seam. A CSV or a payroll company's format is a formatter over its rows, plus a per-organization mapping of `employee_number`; no schema change.
