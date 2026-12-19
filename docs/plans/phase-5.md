# Phase 5 plan: facility schedule, equipment and maintenance, time clock

Dec 8, 2026. Roadmap modules 21 (facility schedule), 22 (equipment and maintenance, moved before the pilot by Kelly on Dec 7, 2026), 12 (time clock), plus offline for checklists and incident drafts. Gates: **double-booking is impossible, divided spaces included; a coverage gap against a booking is flagged before the shift; one booking creates its setup and cleanup tasks exactly once; a failed checklist item can open exactly one work order.**

Same rules as Phase 4 (`docs/plans/phase-4.md`): each slice is one migration plus a review-fix migration if needed, pgTAP allow and deny tests, regenerated types, a domain in `src/domains/<x>`, plain screens, and updates to `DATA_MODEL.md` and `SECURITY.md`. Tenants get SELECT policies only; every write is a SECURITY DEFINER RPC that checks permission in its body; events carry ids and times only; every new table has `organization_id`, composite tenant FKs, immutable tenant columns, `finite_` CHECKs, `zz_audit`, and RLS on.

## Slice 5a: facility schedule (module `facility_schedule`, domain `scheduling`)

Levels (staff / manager / admin defaults are already seeded: view / admin / admin): view = see bookings at the location; edit = create, move and cancel bookings; admin = also booking task templates, coverage rules, override space hours.

- `bookings`: location, `space_id` (what was booked), `title` (1..200), `kind` (practice, game, rental, program, event, maintenance, other), `start_at` / `end_at` (`end_at > start_at`, at most 24 hours), `setup_minutes` and `cleanup_minutes` (0..240), `status` confirmed / cancelled, `series_id` null, `contact_name` and `contact_note` (<= 500, no payment data), `program_session_id uuid null` (no FK; room for programs), `created_by_person_id`, `cancelled_at`, `cancelled_by_person_id`, `client_submission_id`.
- `booking_space_holds` exactly as ADR-0006: one hold per reserved space, `held_range tstzrange`, exclusion constraint `(space_id with =, held_range with &&) where (active)`. Written only inside the booking RPCs. The `spaces` RPCs gain the add-a-child and refuse-to-move rules from the ADR.
- `booking_series`: weekly recurrence (`days_of_week int[]`, local `start_time`, `duration_minutes`, `starts_on`, `ends_on`, at most 52 weeks and 400 bookings). `create_booking_series` writes every booking in one transaction; if any date clashes, nothing is written and the clashing dates are returned (`p_skip_conflicts true` writes the rest and returns the skipped dates).
- RPCs: `create_booking`, `update_booking` (move, resize, retitle; rewrites holds), `cancel_booking`, `create_booking_series`, `cancel_booking_series(p_from)`, `find_free_spaces(p_location_id, p_start, p_end)`. A clash returns SQLSTATE `23P01` mapped to plain words ("Court A is already booked 6:00 to 7:00 PM"). Bookings outside `space_hours` or inside a `space_closures` row are refused unless the caller is `facility_schedule` admin and passes `p_override true` (audited).
- `booking_task_templates`: per location and booking `kind`, a task template plus offset (`before_start` / `after_end`, minutes 0..1440). On `booking.confirmed` a workflow rule (existing engine) creates the tasks, keyed on the event id, so each booking creates its setup and cleanup tasks exactly once. Moving a booking emits `booking.rescheduled`; cancelling emits `booking.cancelled`, which cancels the open tasks it created.
- Coverage: `coverage_rules` (location, optional space or space kind, booking kind, position, `min_staff` 1..20). `coverage_gaps(p_location_id, p_from, p_to)` compares each confirmed booking with published shifts in the same window and returns the gaps. A sweep (`/api/cron/coverage`, every 15 minutes, 48 hours ahead) emits `booking.coverage_gap` once per booking and position until it is covered, capped per location per hour; the admin home "Needs attention" gains a count.
- Out-of-service equipment is a warning on the booking, not a hold (ADR-0006), and arrives with 5b.
- Screens: `/app/facility` (day view per location: spaces as columns, bookings as blocks, divided spaces shown under their parent; week view list), booking form (one-off or weekly), cancel, find a free space. Admin: `/app/admin/facility` for booking task templates and coverage rules.
- Gate tests: Gym vs Gym, Gym vs Court A, Court A vs Court B, add-a-child-with-future-bookings, a series with one clash, one `booking.confirmed` creates its tasks exactly once even after a retry, a coverage gap is reported and goes away once a shift covers it.

## Slice 5b: equipment and maintenance (modules `equipment` and `maintenance`, domain `maintenance`)

One asset list for checklists, maintenance and (later) checkout. Rink Reports had five equipment tables and rebuilt maintenance twice; this avoids both.

- `asset_categories` (org; seeded: HVAC, pool mechanical, fitness equipment, scoreboards and AV, vehicles, building, other).
- `assets`: location, optional space, category, `name`, `tag` (unique per org among active), `make`, `model`, `serial`, `installed_on`, `status` in service / out of service / retired, `out_of_service_reason`, `archived_at`. Equipment levels (view / admin / admin): view = see assets; admin = add, edit, retire, mark out of service.
- `maintenance_requests`: staff report a problem (location, optional space, optional asset, `summary` <= 2000, `urgency` low / normal / urgent, `client_submission_id`). Maintenance levels (edit / admin / admin): edit = report and read your own; admin = see all, triage, turn into a work order, decline with a reason.
- `work_orders`: one owner (`assigned_person_id`), location, optional asset and space, `source` request / checklist / preventive / manual, `source_request_id`, `source_checklist_run_id` + `source_item_key`, `title`, `priority`, `due_on`, `status` open / in progress / on hold / done / cancelled, `completed_at`, cost fields left for later. `work_order_updates` is the append-only history (notes, status changes, parts used as text).
- Preventive maintenance: `maintenance_plans` (asset, every N days / weeks / months, next due date). A daily sweep opens one work order per plan per due date (unique on plan and due date).
- Failed checklist → work order: a `pass_fail` field may carry `fail_creates_work_order` (and an optional `asset_id`). `submit_checklist_run` then emits `checklist.item_failed_maintenance`, and a job opens exactly one work order (unique on run and item key). This sits beside `fail_creates_task`; a field may carry both.
- Wall (Rink Reports rule, Dec 2, 2026): incidents and accidents never create, link to or show a request or work order. A pgTAP test and a vitest scan enforce it.
- Out of service asset in a booked space: the booking form shows a warning; `booking.confirmed` does not change.
- Events: `maintenance.requested`, `work_order.assigned`, `work_order.completed`, `asset.out_of_service`, all ids and times only.
- Screens: `/app/report` gains "Report a problem"; `/app/maintenance` (my requests, my work orders); `/app/admin/maintenance` (requests queue, work orders board, plans); `/app/admin/equipment` (asset list and detail with its history).

## Slice 5c: time clock (module `time_clock`)

Levels (edit / admin / admin): edit = clock yourself in and out; admin = see everyone at the location, fix punches with a reason.

- `time_punches`: person, location, optional `shift_id`, `clock_in_at`, `clock_out_at`, `break_minutes`, `source` app / admin_fix, `client_submission_id`. One open punch per person (partial unique index). Times are server time, not phone time.
- `time_punch_edits`: append-only fix history (old and new times, reason, who).
- Flags computed on read against the person's published shift: late (in more than 5 minutes after start), early out, no show (no punch 15 minutes after start, sweep emits `shift.no_show` once), missed clock-out (open after 16 hours, sweep closes nothing and flags it).
- No location check in the pilot (no GPS). Timesheets and payroll export stay in Phase 6.
- Screens: a clock button on `/app` and My Shift; `/app/admin/time` for the day's punches and fixes.

## Slice 5d: offline for checklists and incident drafts

A service worker caches the app shell and the person's open checklist runs; submissions made offline queue in IndexedDB and replay with their `client_submission_id` (already idempotent in the database). Incident drafts live only on the device until sent. Accidents never keep a draft. Injury details are never stored on the device.

Built (Dec 8, 2026): see `docs/ARCHITECTURE.md` ("Offline") and `docs/SECURITY.md` ("Offline on the phone"). No migration.

## Order and size

5a, then 5b, then 5c, then 5d, each its own commit series with a security review before the next starts. Photos and the incident PDF (slice 4d) follow 5d.
