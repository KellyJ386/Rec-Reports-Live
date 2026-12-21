# Plan: outside schedule imports

Decided in ADR-0008 (Dec 20, 2026). Research read on Dec 20, 2026 from public pages only; no vendor account was used. "Unknown" means no public developer documentation was found, not that a connection is impossible.

## What RinkReports Pro already has

`src/lib/external-schedule/` in RinkReports Pro is a working import engine: a calendar-feed (iCal) reader with a guarded fetch, mapping rules from the other system's location names to rinks and rooms, a single-transaction sync, refusal of an empty feed or a mass removal, a staleness banner, and a DaySmart reader. Copy the pattern (see `REUSE_INVENTORY.md`). Two warnings carry over:

- The DaySmart reader was written from DaySmart's public reference and has never been run against a live DaySmart account.
- A feed URL or an API key is a credential: stored for the service role only, shown masked, never returned, never logged.

## Vendors

| System | Typical customer | How a schedule can be read | Status |
| --- | --- | --- | --- |
| DaySmart Recreation (Dash) | Rinks, sports complexes | API key and secret; events with their resource and type | Pattern exists in RinkReports; unverified live |
| 25Live (CollegeNET) | Campuses | Published calendars offer iCalendar, CSV and JSON feeds | Should work with the feed reader |
| RecTrac (Vermont Systems) | Parks and recreation | "Facility Reservation Interface" exports iCal or text, by file transfer or by hand; firm reservations only | Needs the file upload path, or a hosted file |
| ACTIVE Net | Parks and recreation | REST "facility reservations" read; the customer needs ACTIVE's Public APIs license and one key per organization | Buildable once a customer has the license |
| Xplor Recreation (PerfectMind) | Cities | An official REST API is reported to cover bookings; access is gated | Ask the vendor with a customer |
| Fusion (InnoSoft) | Campus recreation | Unknown. Bookings run through Fusion's calendar; no public developer documentation found | Ask InnoSoft with a customer |
| CivicPlus Recreation (CivicRec) | Local government | Unknown. No official developer documentation found | Ask the vendor with a customer |
| Google, Outlook, Apple calendars | Anyone | Calendar feed (iCal) | Works with the feed reader |

Sources: `docs.api.dashplatform.com` (through RinkReports' reader), `25livepub.collegenet.com/help/api/customfeeds`, `vermont-systems.helpjuice.com` (Facility Reservation Interface), `help.aw.active.com/ActiveNet` (Insights Data Facility APIs, authentication), `innosoftfusion.com/fusion.html`.

## Build order

1. **Import engine and the calendar-feed reader.** Sources per location, mapping rules from the other system's place names to spaces (parents and children, ADR-0006), read-only imported bookings, the sync with its refusals, staleness, "Test connection" that saves nothing.
2. **File upload** (iCal or CSV) for systems that export a file but publish no feed.
3. **DaySmart.** First step is "Test connection" against a real DaySmart account.
4. **ACTIVE Net.**
5. **Xplor, Fusion, CivicPlus:** each only when a customer on that system is ready, because each needs the vendor to grant access.

## Rules

- Imported bookings are ordinary bookings marked as imported. They still create booking tasks, coverage checks and space holds; a clash is flagged, never refused.
- A location that imports its schedule cannot add its own bookings for the imported spaces, and billing is off for imported bookings.
- Never `fetch()` a typed URL directly. Port RinkReports' pinned fetch (https only, no private addresses, checked on every redirect, time and size caps) first.
- An import never removes bookings on an incomplete read.
- Every new table ships with RLS allow and deny tests; the sync ships with a test that a second run changes nothing.

## Design (lane 10, migration block 20261224xxxxxx)

Built in one migration, `supabase/migrations/20261224000100_schedule_imports.sql`, plus a review-fixes migration if the review finds anything (`20261224000200_...`). Domain `src/domains/schedule-imports` owns the new tables. It writes bookings only through the database functions below, never by querying `bookings` from TypeScript.

Who can do what: everything here needs `facility_schedule` **admin** at the source's location (no new module key). Imported bookings are read by anyone with `facility_schedule` view, like any booking.

### Tables

- `schedule_import_sources` (organization, location). `name` 1-100 (unique among non-archived per location, case-insensitive), `provider` `ical_feed` / `file` / `daysmart` (fixed at creation; `activenet` reserved for later, refused for now), `status` `active` / `paused` / `archived` (`archived_at`), `default_space_id` (nullable, a space of this location), `default_kind` (a booking kind, default `other`), `window_past_days` 0-31 (default 7), `window_future_days` 1-400 (default 180), `daysmart_company` (nullable, 1-100, DaySmart only), `secret_masked` (display only, e.g. `https://calendar.google.com/…a1b2` or `DaySmart key …xy`), `secret_updated_at`, `last_attempt_at`, `last_synced_at` (last success), `last_status` `ok` / `failed` / `refused` (null = never run), `last_error` (plain words, never a URL, at most 300), `consecutive_failures`, `alerted_at` (the start of the current failure episode that was announced), `removal_waiver_max` / `removal_waiver_person_id` / `removal_waiver_expires_at` (one-time mass-removal waiver), `lock_run_id` / `lock_expires_at`, `created_by_person_id`. At most 10 non-archived sources per location.
- `private.schedule_import_secrets` (not in `public`, no API role can reach it). `source_id` primary key, `organization_id`, `feed_url` text, `api_key`, `api_secret`. Check: `ical_feed` has a URL and no keys; `daysmart` has both keys and no URL; `file` has no row. Read only by `import_run_secret(p_run_id)` (service role, only while that run is `running`). Never audited by content, never returned to a tenant, never logged.
- `schedule_import_place_rules` (organization, location, `source_id`). `match_type` `exact` / `prefix` / `contains` (no regex), `pattern` 1-200 (compared case-insensitively, trimmed), `space_id` (a non-archived space of the source's location), `priority` 0-1000. At most 200 per source. Maps the other system's place name (iCal LOCATION, DaySmart resource, CSV `location` column) to a space.
- `schedule_import_kind_rules` (same shape, `kind` instead of `space_id`): maps an event title to a booking kind. At most 200 per source.
- `schedule_import_runs` (organization, location, `source_id`). `trigger` `cron` / `manual` / `file`, `started_by_person_id` (null for cron), `status` `running` / `ok` / `failed` / `refused`, `started_at`, `finished_at`, `events_seen`, `inserted`, `updated`, `removed`, `skipped`, `clashes`, `unmatched_places` jsonb (at most 50 `{name, count}`), `warnings` text[] (at most 20, each at most 200), `error` (plain, at most 300). Runs older than 90 days are deleted by `start_import_run` and, across all sources, by `import_sources_due`.
- `bookings` (changed). New columns: `source` `native` / `imported` (default `native`), `import_source_id`, `import_uid` (at most 500), `import_occurrence_start`, `import_place` (the other system's place name, at most 200), `import_clash` boolean (default false). Unique `(import_source_id, import_uid, import_occurrence_start)`. `created_by_person_id` becomes nullable: required for `native`, null for `imported`. For `imported`: `series_id`, `client_submission_id`, `contact_name`, `contact_note` null, `hours_override` false, all three `import_*` keys set. `bookings_one_off_or_series` applies to `native` rows only. The billing lane reads `source` and never invoices an `imported` booking.

### The write lock (trigger `bookings_00_import_lock`, before insert or update on `bookings`)

- A row that is or was `imported` is written only while the transaction-local setting `rec.import_apply` is `on`, which only the apply and archive functions set. Everything else (`update_booking`, `cancel_booking`, series cancel, a direct write) is refused: "This booking comes from an outside schedule. Change it there." (42501, DETAIL `imported_booking`).
- A `native` insert, or a native update that changes the space or the time, is refused when the space, its parent or any of its children is the default space or a place-rule space of a non-archived source at that location: "<space> gets its schedule from <source name>. Book it there." (42501, DETAIL `imported_space`).
- Saving a place rule or a default space, or reactivating a source, is refused while that space, its parent or a child has a future confirmed native booking: "<space> has N bookings made here. Cancel or move them first." (23514, DETAIL `native_bookings_on_space`).

### Functions

Tenant RPCs (SECURITY DEFINER, `search_path ''`, `facility_schedule` admin at the location, per-person write limit `schedule_import_admin` 120 / 10 min):
`save_import_source(p_source_id, p_location_id, p_name, p_provider, p_default_space_id, p_default_kind, p_window_past_days, p_window_future_days, p_daysmart_company) -> uuid`,
`set_import_source_secret(p_source_id, p_feed_url, p_api_key, p_api_secret)` (the URL: `https://` only, at most 2,000 characters, no spaces or control characters, no user name or password; the app turns `webcal://` into `https://` first; sets `secret_masked`, `secret_updated_at`),
`set_import_source_status(p_source_id, p_status)` (archive cancels the source's future imported bookings with `booking.cancelled` events and unlocks its spaces),
`save_import_place_rule(p_rule_id, p_source_id, p_match_type, p_pattern, p_space_id, p_priority) -> uuid`, `delete_import_place_rule(p_rule_id)`,
`save_import_kind_rule(p_rule_id, p_source_id, p_match_type, p_pattern, p_kind, p_priority) -> uuid`, `delete_import_kind_rule(p_rule_id)`,
`confirm_import_removal(p_source_id, p_max_removals)` (a one-time waiver for 15 minutes, audited),
`start_import_run(p_source_id, p_trigger)` — authenticated with `manual` or `file` (admin with a person at the organization, at most one manual or file run per source per 2 minutes, else `{status: 'rate_limited'}`; the person's write limit can still answer PT429), or service role with `cron`. Returns jsonb `{status: 'started', run_id, config}` where `config` has the source's provider, time zone, window, default space and kind, DaySmart company, and its place and kind rules (no secret); or `{status: 'locked' | 'inactive' | 'no_secret' | 'not_found' | 'rate_limited', retry_after_seconds?}` (`not_found` for the server key only; a person gets 42501 for an unknown source, like for another organization's). Takes the source lock for 10 minutes.

Service-role only (the sync, never granted to `authenticated`):
`import_run_secret(p_run_id) -> jsonb` (`{feed_url}` or `{api_key, api_secret}`; only while the run is `running`),
`apply_import_run(p_run_id, p_events jsonb, p_window_start, p_window_end, p_complete, p_unreadable_uids text[], p_skipped integer, p_unmatched_places jsonb, p_warnings text[]) -> jsonb` (counts),
`fail_import_run(p_run_id, p_error)`,
`import_sources_due(p_limit) -> setof uuid` (active `ical_feed` and `daysmart` sources not attempted in the last 55 minutes, backing off to every 6 hours after 5 failures in a row).
`file` runs are started by a person, so their apply is called by the app with the service role right after the person's `start_import_run`.

`apply_import_run` in one transaction, holding a per-location advisory lock:
- Each event: `uid` (1-500), `occurrence_start`, `start_at`, `end_at` (after start, at most 24 hours), `title` (trimmed and cut to 200; empty becomes "Imported booking"), `place` (0-200), `space_id` (must be the default space or a place-rule space of this source), `kind`. At most 5,000 events. An event that fails these checks is skipped and counted, never raised.
- New key: insert an imported confirmed booking. Same key, same space, times, title and place: **no write at all** (the kind is fixed when the booking is first imported: `bookings.kind` is immutable) (a second sync changes nothing). Changed: update it. A key cancelled by an earlier import that comes back: confirm it again.
- Holds: an imported booking takes its holds like any booking (ADR-0006). When they would clash, it is kept with `import_clash = true` and no active holds, never refused. Clashes are counted.
- Removals: only when `p_complete`; only rows of this source whose start is inside the window and in the future, not seen in this run, and whose uid is not in `p_unreadable_uids`. They are cancelled, never deleted. Refused (status `refused`, nothing written): a complete read with no events that would cancel any booking; or a sync that would cancel more than half and more than 20 of the source's upcoming bookings, unless a waiver from `confirm_import_removal` covers that count (it is then used up). The waiver covers either refusal, the empty read included.
- Events: `booking.confirmed`, `booking.rescheduled`, `booking.cancelled` as for native bookings, plus `imported: true` in the payload, only for bookings that end in the future (past rows inside the window are kept quietly). So booking tasks, workflow rules and coverage checks work on imported bookings unchanged.
- Updates the run and the source (`last_synced_at`, `last_status`, counts, clears `consecutive_failures` and `alerted_at`).
`fail_import_run` and a refusal: `last_status`, `last_error`, `consecutive_failures + 1`; the first failure of an episode (`alerted_at` null) emits `schedule_import.failed` (source_id, location_id, run_id, status; ids only) and sets `alerted_at`.

Reads: tables through RLS (admins only for sources, rules and runs). `import_schedule_status(p_location_id)` for `facility_schedule` viewers: per non-archived source its name, provider, `last_synced_at`, `last_status`, and `stale` (no success in the last 6 hours for a feed or DaySmart source). Drives the banner on `/app/facility`.

Worker: `worker_import_alert_for_event(p_event_id)` (location name and source name) and `worker_import_alert_recipients(p_event_id)` (`facility_schedule` admins of the location). The notification title is "Schedule import needs attention (<location>)", no body, never a URL or an error text.

Admin home: `import_sources_failing` at the end of `admin_attention` (non-archived sources whose last status is `failed` or `refused`, or stale), for `facility_schedule` admins; hidden when null; links to `/app/admin/facility/imports`.

Job: the ninth job of `private.install_job_schedule()`, `/api/cron/schedule-imports`, hourly at minute 37 (`import_sources_due`, at most 20 sources a run, within the route's time budget). Daily backup entry in `vercel.json` at 17:00.

### As built (20261224000100)

Where the migration differs from, or adds to, the design above:

- An imported booking keeps the kind it was first imported with (`bookings.kind` was already immutable); a kind rule change applies to new bookings only.
- `start_import_run` also answers `{status: 'no_secret'}` (a feed or DaySmart source with no link or key yet); `not_found` only for the server key. A manual or file start within 2 minutes answers `rate_limited` rather than raising PT429. A lock that expired fails the run that held it ("The last sync stopped before it finished.") and counts as a failure of the source.
- `schedule_import_runs.refused_removals`: on a refused run, how many bookings it would have removed (the screen's "confirm the removal" uses it). `apply_import_run` returns `{status, run_id, events_seen, inserted, updated, removed, skipped, clashes, refused_removals, error}`; an already finished run returns its stored answer and writes nothing.
- A source paused or archived while its sync runs: the apply writes nothing, the run is `failed` ("The source was paused or archived during the sync.") and it is not a failure of the source.
- A clashing imported booking is retried on every sync; when its clash has cleared it takes its holds (counted as `updated`).
- `private.schedule_import_secrets` also has `provider` and `updated_at`; `set_import_source_secret` refuses a link on a DaySmart source and a key on a feed.
- The `vercel.json` daily backup at 17:00 belongs with the app's `/api/cron/schedule-imports` route (not part of the migration).

Review fixes (`20261224000200_schedule_imports_review_fixes`; details in `docs/SECURITY.md`, "Schedule imports review fixes (20261224000200)"):

- At most 5,000 confirmed upcoming imported bookings per source: past the room, new and returning bookings are skipped, counted and named in a warning; a complete read still removes what the feed no longer lists, so a re-keyed feed converges. At most 10,000 import booking events per location per clock hour: a run that would go past it is refused, nothing written, "This sync would make too many changes at once. It will try again next hour." (`refused_removals` null). An archive cancels at most 5,000 and counts its events.
- A booking moved into the past emits `booking.cancelled` with `moved_to_past: true` and its confirmation's id, and its tasks are cancelled; workflow rules ignore that event.
- Errors and warnings have the source's link (three shapes), key and secret replaced by `[secret]`; the audit log redacts `last_error` and runs' `error`.
- Archive deletes the link or key (a restore needs it again) and stops a running sync.
- `import_run_secret` answers `{"status": "stopped"}` (and fails the run, not counted) when the source is paused, the location archived or `facility_schedule` off; the apply does the same.
- `confirm_import_removal` needs the last sync to have been refused for removals (`last_refused_removals`) and at most that many; any change to the source or its rules, and every ok sync, clears the waiver.
- `import_sources_due` prunes runs older than 90 days of every source (5,000 a call).

### App

- `src/lib/net/` (ported from RinkReports): `ip-guard.ts`, `pinned-fetch-core.ts` (pure, injectable), `pinned-fetch.ts` (sockets). https only, port 443, no credentials, refuse when any resolved address is private or reserved, connect to the checked address, re-check on each of at most 3 redirects, 10-second and 5 MB caps.
- `src/domains/schedule-imports/`: `readers/ics.ts` (ical.js; RRULE, EXDATE, RECURRENCE-ID, cancelled events, all-day in the location's zone, caps; `complete` and `unreadableUids`), `readers/csv.ts` (columns `id` optional, `title`, `start`, `end`, `location`; local times in the location's zone; no `id` means the key is a hash of title, start and location), `readers/daysmart-core.ts` (fixed host `api.dashplatform.com`, injected http, paging caps), `mapping.ts` (place and kind rules: highest priority first, then exact before prefix before contains, then pattern length), `logic.ts` (masking, staleness, removal wording, error wording without URLs), `schemas.ts` (zod mirroring the database limits), `sync-core.ts` (pure orchestration with injected ports), `sync.ts` (wiring), `service.ts`, `worker/` (the `schedule_import.failed` handler).
- Screens: `/app/admin/facility/imports` (sources per location: add, name, provider, the feed link or DaySmart keys (shown masked), default space and kind, window, pause, archive; "Test connection" reads a typed link and shows the first events and the place names it found, saving nothing; "Sync now"; the last runs with counts; confirm a refused removal), `/app/admin/facility/imports/[id]` (place rules and kind rules, upload an iCal or CSV file for a `file` source). `/app/facility` shows "Imported" on imported bookings, a clash mark, and a banner when a source is stale or failing. A booking detail page shows "From <source name>. Change it there." with no edit or cancel.


Billing (20261224000300): `private.booking_billable()` answers false for an imported booking, so billing refuses it with DETAIL `not_billable`; the booking page shows "Billed elsewhere" (pgTAP 760).
