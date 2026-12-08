# Rec Reports: instructions for Claude and other AI developers

Rec Reports is an operations platform for recreation facilities, built by Max Facility Operations. It is a new codebase. It is related to RinkReports Pro, but it is separate from it.

Read these before changing anything:

| File | What it holds |
| --- | --- |
| `docs/PRODUCT_SPEC.md` | Pilot scope: what is in, what is deferred |
| `docs/ARCHITECTURE.md` | Modular monolith, domains, events, jobs |
| `docs/DATA_MODEL.md` | Tenancy, core tables, naming rules |
| `docs/SECURITY.md` | Roles, RLS, data classes, required tests |
| `docs/ROADMAP.md` | Milestones and their gates |
| `docs/REUSE_INVENTORY.md` | What to copy from RinkReports Pro, and its working rules |
| `docs/adr/` | Architecture decisions. Don't contradict one without writing a new ADR. |

## Pilot scope (target start May 1, 2027)

The pilot covers the operations core only: communications, tasks and workflows, checklists and inspections, incidents and accidents, the facility schedule, and the staff schedule. It runs on two **mock** facilities, with no real customer site.

Registration, memberships, payments, POS, the customer portal, fitness, aquatics, sports, and camps are **deferred**. Don't build them. Leave room for them only where `docs/DATA_MODEL.md` says to.

## Stack

Next.js (App Router) + TypeScript, React, Tailwind, Supabase (Postgres, Auth, Storage), Vercel. Background work goes through a transactional outbox plus a durable job runner (ADR-0003).

Rec Reports has its own Supabase project and its own Vercel project. **Never point this repo at RinkReports Pro's Supabase or Vercel projects.**

## Rules

1. **Tenancy first.** Every business table has `organization_id`. Location-scoped tables also have `location_id`. RLS is on for every table and denies by default.
2. **Domains own their tables.** Code in `src/domains/<x>` must not query another domain's tables directly. Call that domain's exported service functions instead.
3. **Events, not side effects.** A significant business action writes a domain event to `outbox_events` in the same transaction. Notifications and generated tasks come from those events, never from inline calls.
4. **Idempotent jobs.** Every job handler is safe to run twice. Use the event ID as the idempotency key.
5. **Migrations only.** Every schema change is a SQL migration in `supabase/migrations/`. No manual changes to production.
6. **Tests with the change.** A new table ships with RLS allow and deny tests. A new workflow ships with a test proving that one event creates exactly one task.
7. **Server-side validation.** Validate every mutation on the server with zod. Never trust client-side checks.
8. **Sensitive data.** Injury and medical details on incidents are restricted (see `docs/SECURITY.md`). Never log them.
9. **Plain language in the UI.** Front-line staff use this on a phone mid-shift, so keep labels short and concrete.

## Reusing RinkReports Pro

RinkReports Pro (`KellyJ386/Rink-Reports-Pro`) is a reference. It is not a dependency. Copy patterns, not code wholesale: re-check tenancy, naming, and the rules above for anything you bring over. Never modify RinkReports Pro from work in this repo.

## Commands

| Command | What it does |
| --- | --- |
| `npm run lint` / `npm run typecheck` / `npm test` / `npm run build` | App checks. CI runs all four. |
| `supabase test db` | Runs the pgTAP suite in `supabase/tests/database/` on the local Supabase stack. CI runs this. |
| `bash scripts/db/test-local.sh` | Same migrations and pgTAP suite on a plain local Postgres with a small Supabase stand-in, for sandboxes where Docker images can't be pulled. Add `--seed` to load `supabase/seed.sql`. |
| `node scripts/seed-users.mjs` | Creates logins for the seeded mock people. Needs the service-role key; never run it against production. |

After every migration: regenerate `src/lib/supabase/database.types.ts`, add pgTAP allow and deny tests, and update `docs/DATA_MODEL.md` and `docs/SECURITY.md`.

## Status and open items

Built (Phases 1 and 2): scaffold and CI, tenancy and access schema with RLS, audit log, sign-in and password reset, two-step sign-in (TOTP) for the admin tier, 30-minute admin idle sign-out, rate limits on sign-in and password reset, invites, plain admin screens, mock seed, the outbox and job runner, tasks and workflow rules, notices, messages, and notifications by email and web push. See `docs/SECURITY.md` for the access model and the Phase 2 review fixes.

Built (Phase 3): staff scheduling. Positions, qualifications, weekly schedules with draft and publish, shifts, shift templates, availability, time off, swaps, drops and open shift claims, with staff and admin screens and an uncovered-shift sweep. See `docs/SECURITY.md` ("Staff scheduling" and "Review fixes (20261113000200)").

Built (Phase 4a): module switches per location (only an organization admin can turn one off), the form builder with versioned published forms, checklist assignments and runs with a 15-minute generator and missed sweep (`/api/cron/checklists`), late submissions up to 60 minutes after the due time, and `checklist.item_failed` events that workflow rules turn into corrective tasks. See `docs/SECURITY.md` ("Phase 4a" and its review fixes) and `docs/plans/phase-4.md`.

Built (Phase 4b): incidents and accidents. Incident and accident reports with witnesses, per-organization choices (types, severity, activities), optional incident forms, status review and notes, injury details in the Restricted `incident_sensitive_details`, `incident.*` events that workflow rules can follow (never `accident.*`), per-location hourly event caps and per-person hourly report limits, staff and admin screens. See `docs/SECURITY.md` ("Incidents and accidents" and "Phase 4b review fixes (20261209000200)").

Built (Phase 4c): the daily log (`/app/log`: entries by category and space, handoffs with "Mark read", corrections as new entries), headcounts (`/app/headcounts`: counts by space or counting point, "Over capacity" marks), the admin home (`/app/admin`: a "Needs attention" block per location from the one `admin_attention` RPC, null counts hidden), log categories, counting points and starter checklists (a section on `/app/admin/forms`; they arrive as drafts). Domains `src/domains/daily-log` and `src/domains/headcounts`; `handoff.posted` and `headcount.over_capacity` notify through `worker_handoff_recipients` and `worker_over_capacity_recipients` (only for rows that are not `events_capped`), with titles that name the place from `worker_place_for_event` (no body, no person's name). Review fixes (20261210000200): 1 over-capacity alert per person per hour (the first of a space each hour is never held back by it), no alert for counts taken more than 2 hours ago, corrections only by the author or a log admin, `reorder_daily_log_categories`, `?location=` on schedule requests. See `docs/SECURITY.md` ("Daily log, headcounts, admin home" and "Phase 4c review fixes (20261210000200)").

Built (Phase 5a): the facility schedule. Database (migration `20261211000100_facility_schedule`): bookings with ADR-0006 holds (a booked parent holds its active children; a clash is 23P01 in plain words), weekly series (all or nothing, or skip), opening hours and closures with an admin override, booking task templates (`booking.confirmed` makes the tasks once, through `create_booking_tasks`; moves and cancels follow), coverage rules with `coverage_gaps`, the `booking.coverage_gap` sweep (the sixth job of `private.install_job_schedule()`), and `coverage_gaps_48h` on `admin_attention`. App: domain `src/domains/scheduling` (zod schemas, pure day-view layout and time text in `logic.ts`, services over every 5a RPC, drain handlers in `worker/`: `booking.confirmed` -> `create_booking_tasks`, `booking.rescheduled` -> `move_booking_tasks`, `booking.cancelled` -> `cancel_booking_tasks`, `booking.coverage_gap` -> a notification to `worker_coverage_gap_recipients` titled from `worker_booking_for_event` with the space, location and local time only), `/api/cron/coverage` (daily backup entry in `vercel.json` at 14:00; Supabase Cron runs it every 15 minutes), 23P01 and the space-move 23514 shown as the database wrote them in `src/lib/db-errors.ts`, and `coverage_gaps_48h` in the admin "Needs attention" block (hidden when null, links to `/app/admin/facility`). Screens: `/app/facility` (day view with spaces as columns and sub-spaces after their parent, or a week list; `?location=&date=&view=day|week`), `/app/facility/book` (one time, or `?mode=weekly`: days, start time, length, first and last day, "skip dates that clash" with the skipped and closed dates listed afterward; the override box shows only for `facility_schedule` admins), `/app/facility/free` (find a free space, with a "Book it" link), `/app/facility/bookings/[id]` (details, edit, cancel, and "cancel this and later" for a series), and `/app/admin/facility` (booking task templates per kind, coverage rules, bookings short of staff in the next 48 hours). Nav links are gated by `facility_schedule` view (staff, `access.facility`) and admin (`canFacility`). A contact name and note are read only on the booking detail page and never logged. Review fixes (20261211000200): a space with future bookings cannot be archived, a workflow-rule task on `booking.confirmed` follows the booking as it is now (none once cancelled), contacts only through `booking_contact()` for editors, closures checked against setup and cleanup, sorted space locks in `update_booking`, clock-change dates left out of a weekly booking and listed ("book these by hand"), and `booking_volume` (1,000 booked occurrences per person per hour). See `docs/SECURITY.md` ("Facility schedule" and "Phase 5a review fixes (20261211000200)") and `docs/plans/phase-5.md`.

Built (Phase 5b): equipment and maintenance. Database (migration `20261212000100_equipment_and_maintenance`): asset categories (seeded for every organization), assets (tags unique per organization, out of service with a reason, `asset.*` events), problem reports (`report_maintenance_problem`: maintenance edit, required submission id, `maintenance.requested` capped at 30 per location per hour), triage (decline with a reason, or accept with `create_work_order_from_request`), work orders with one owner (an active member with maintenance edit at the location) and an append-only history, preventive plans and the hourly sweep `open_preventive_work_orders` (the seventh job of `private.install_job_schedule()`), `fail_creates_work_order` on checklist pass/fail fields (`checklist.item_failed_maintenance` -> `create_work_order_from_checklist_event`, one work order per run and item), `booking_space_warnings`, two maintenance counts at the end of `admin_attention`, and worker functions for recipients and titles. App: domain `src/domains/maintenance` (zod schemas mirroring the database limits, pure labels, dates and overdue test in `logic.ts`, services over every 5b RPC, drain handlers in `worker/`: `checklist.item_failed_maintenance` -> `create_work_order_from_checklist`, `maintenance.requested` -> a notification to `worker_maintenance_request_recipients` (urgent only, the maintenance admins), `work_order.assigned` -> the owner, `work_order.completed` -> whoever reported the request; titles name the location and the asset or space, or the work order title, never a summary, a note or a person; no handler for `asset.out_of_service` because the database has no recipients for it), `/api/cron/maintenance` (calls `open_preventive_work_orders`; daily backup entry in `vercel.json` at 15:00; Supabase Cron runs it hourly), every 5b refusal text and DETAIL code in `src/lib/db-errors.ts`, and `open_urgent_requests` and `overdue_work_orders` in the admin "Needs attention" block (hidden when null, link to `/app/admin/maintenance`). Screens: `/app/report/problem` (location, optional space, optional asset of that location, what is wrong, urgency; linked from `/app/report`), `/app/maintenance` (my problem reports with their status and decline reason, my work orders), `/app/maintenance/orders/[id]` (history, a note, status open / in progress / on hold / done, parts used), `/app/admin/maintenance` (`?tab=requests|orders|plans`: the queue with accept into a work order or decline with a reason, work orders filtered by status, owner and overdue, preventive plans), `/app/admin/maintenance/orders/[id]` (edit, note, cancel), `/app/admin/equipment` (assets per location filtered by category, status and space; add), `/app/admin/equipment/[id]` (edit, out of service with a reason, back in service, retire, archive, its work orders) and `/app/admin/equipment/categories` (organization admins). The form builder (`/app/admin/forms/[id]`) shows "Open a work order if failed" and an asset picker on pass/fail fields of a checklist beside "Make a task"; the form-field zod schema accepts `fail_creates_work_order` and `asset_id`. `/app/facility/book` (with `?space=`) and a booking detail show "Out of service: <asset>" from `booking_space_warnings` (a warning only). Nav links are gated by `equipment` view (`canEquipment`), `maintenance` admin (`canMaintenance`) and `maintenance` edit (`access.maintenanceEdit`, which also shows Report). The wall (incidents and accidents never create, link to or show a request or work order) is enforced in vitest by `src/lib/incident-accident-wall.test.ts` (no walled file mentions maintenance, work orders or assets) and in pgTAP by test 490. Review fixes (20261212000200): out-of-service reasons redacted in the audit log and shown in booking warnings only to equipment viewers (no warnings while equipment is off), 15 work order events per person per hour below the location's 60 with `open_missed_checklist_work_orders` (hourly, last 48 hours) opening what a cap held back, `maintenance.requested` for urgent requests only, a submission id on work order notes, monthly plans counted from `anchor_on` (Jan 31 -> Feb 28 -> Mar 31), "Your problem report was fixed (<location>)" without the title, no asset on a form for every location. See `docs/SECURITY.md` ("Equipment and maintenance" and "Phase 5b review fixes (20261212000200)") and `docs/DATA_MODEL.md` ("Phase 5b schema (built)").

GitHub CI runs the app checks and the pgTAP suite on a Supabase stack. The 15 Phase 1 to 3 migrations and the mock seed are loaded on the hosted Supabase project (Dec 7, 2026). The Vercel project is not configured yet, so real sign-in, MFA, invites, email, push and the job schedule are untested ground.

Design decisions since Phase 3: divided spaces in bookings (ADR-0006, `booking_space_holds`, before Phase 5) and background jobs on the free Vercel plan (ADR-0007: Supabase Cron calls `/api/cron/*`; `vercel.json` keeps only daily backups, because the free plan refuses anything more frequent). Equipment and maintenance is built before the pilot, in Phase 5 (Kelly, Dec 7, 2026).

Open items:

- Retention for the audit log (required by `docs/SECURITY.md` before any real data).
- Never add a `vercel.json` cron that runs more than once a day: the project is on the free plan and the deployment would fail (ADR-0007). Frequent jobs go through `private.install_job_schedule()`. It schedules seven jobs since `20261212000100` (the seventh, `/api/cron/maintenance`, hourly: the preventive sweep, then `open_missed_checklist_work_orders`); run it again on the hosted project after that migration.
- Incidents and accidents never create, link to or show maintenance requests or work orders (pgTAP `490` checks the catalog). Request summaries, decline reasons, work order descriptions, notes, parts used and out-of-service reasons never go in an event, a notification or a log; the reporter's "fixed" notification names the place only.
- Booking contact names and notes never go in an event, a notification or a log; holds are written only by the booking functions and the `spaces` triggers.
- `authenticated` cannot select `contact_name` / `contact_note` on `bookings` or `booking_series`, so never `select *` there. Read a booking's contact only through `booking_contact()` (`facility_schedule` edit), and only for people who can edit it.
- Revoke `service_role` direct reads on tables now that the worker uses the `worker_*` functions (done for the Phase 4a tables; Phase 1 to 3 tables still open).
- Hosted Supabase Auth settings must be set by hand to match `supabase/config.toml`: sign-ups off, 12-character passwords, the exact redirect URL, Auth rate limits, 15-minute JWT, email templates.
- Writes can be refused with SQLSTATE `PT429` (per-person write limits). Map it through `src/lib/db-errors.ts`.
- Private messages and their metadata are hidden from every admin, platform admins included. Keep message content out of the outbox, notifications and the audit log.
- Never create a custom range type: hosted Supabase leaves its constructor functions callable by `anon`. Use `tsrange`, `tstzrange` or `daterange`.
- Injury details are read only through `get_accident_details(p_incident_id)`, which writes a "viewed" audit row on every call: never select `incident_sensitive_details` directly (no API role can), and call it once per page view. An accident's status change takes no note (its reporter would read it); admin commentary goes in a note.
- `authenticated` cannot select the override columns on `shifts`, so never `select *` there. Read overrides through `shift_overrides()`.
- A schedule admin cannot override assignment rules for themself. A schedule holds at most 2,000 shifts. Publishing emits one `schedule.published` event; `shift.opened` is capped at 20 per location per hour.
- Staff scheduling known gaps: losing a qualification or membership does not unassign future shifts; availability is informational only; pick lists cap at 200 people.
