# Phase 7 plan (records lane): retention, legal hold, certification expiry, documents, reports, exports, report emails

Dec 20, 2026. Roadmap Phase 7 ("Records every customer needs"), minus timesheets and payroll export (thread "Build timesheets and kiosk clock"). Gate: **a month of mock data exports and purges correctly; a held record survives a purge.** Parity reference: RinkReports Pro (RRP) at `f368d40`, copied as patterns, never as code.

Same rules as Phases 4 and 5 (`docs/plans/phase-5.md`): tenants get SELECT policies only; every write is a SECURITY DEFINER RPC that checks permission in its body; events carry ids, dates and steps only; every new table has `organization_id` (and `location_id` when location-scoped), composite tenant FKs, immutable tenant columns, `finite_` CHECKs, `zz_audit`, RLS on and deny by default, pgTAP allow and deny tests, rows in the isolation allowlists (020, 050, 090, 100), zod on every server mutation, plain short labels.

## Migration block and merge order

This lane owns `20261222xxxxxx`. It merges after "Build timesheets and kiosk clock" (`20261220`) and "Harden security before real data" (`20261221`). The security lane revokes `service_role` table privileges on Phase 1 to 3 tables (including `audit_log`) in `20261221000100`: nothing here may rely on `service_role` reading or writing tables directly. Workers read and write through `worker_*` SECURITY DEFINER functions.

| Migration | Slice |
| --- | --- |
| `20261222000100_retention_and_legal_hold` | 7a |
| `20261222000200_certification_expiry` | 7b |
| `20261222000300_documents` | 7c |
| `20261222000400_reports` | 7d |
| `20261222000500_report_emails` | 7e |
| `20261222000600_records_wiring` | `admin_attention` counts and `private.install_job_schedule()` jobs for all slices (the shared hot spots, written once, last) |
| `20261222000700_records_review_fixes` | security review fixes, if any |

Slices 7a to 7e never change `admin_attention` or `private.install_job_schedule()`; each says in its own section what the wiring migration must add.

## Slice 7a: retention and legal hold (audit log retention included)

Ownership agreed with the security lane (Dec 20, 2026): this lane owns audit log retention, including the narrow bypass in `audit_log`'s append-only trigger. Flag that trigger change for security review.

- **Registry.** `private.retention_registry`: one row per record type (`record_type` text key, the root table, its timestamp column, the module key whose access governs it, `floor_days`, `default_days`, `archivable`). Root types for the pilot: checklist runs, incidents, accidents (with `incident_sensitive_details` as Restricted in the archive), daily log entries, headcounts, tasks, notices, work orders and their history, maintenance requests, bookings, time punches and their edits, notifications, outbox events (done/dead only), and `audit_log`. Children go with their parent; any FK that would block the purge is handled explicitly, never by silently turning the purge off. Floors: accidents, incidents and `audit_log` 2555 days (7 years); time punches 1095 days; everything else 30; outbox and notification delivery rows a fixed window. Later lanes (timesheets, billing) register their own tables.
- **Settings.** `retention_settings` (org, optional location, `record_type`, `keep_days` 0 = forever or >= floor, `auto_purge` default false). A trigger enforces the floor for every role. Organization admins only.
- **Archive before purge.** An archive is a CSV per organization, location, record type and UTC month, stored **in the database** (`private.retention_archives`: covers_from, covers_until, row_count, byte_size, sha256, the CSV text; Postgres compresses it). No Storage, no service-role key, and archive and purge commit in one transaction, so no verify-after-upload step is needed. A watermark (`private.retention_archive_state`) records what is archived; the purge cutoff is `least(now - keep_days, watermark)`, so with no archive nothing is purged (fails closed). Archives are never deleted automatically. Download through a SECURITY DEFINER RPC that checks the record type's module access (accidents: accidents admin only, injury details included only there), writes an audit `view` row and is rate limited.
- **Purge.** `private.run_retention()` (and a `worker_` or cron entry point), bounded per run (rows and time), idempotent, resumable. Each purged batch writes **one** summary audit row (`retention.purge`: record type, count, oldest and newest timestamps), not a row per deleted record: `zz_audit` and the immutability triggers honour a transaction-local purge flag that only the purge function sets, checked together with `current_user`.
- **Audit log.** Default keep 7 years, floor 7 years. Expired `audit_log` rows are archived, then move to pending destruction; destruction needs two different organization admins to approve, and one can cancel (RRP rule).
- **Legal hold.** `legal_holds` (org, optional location, either one record: `record_type` + `record_id`, or a date range with an optional record type, blank = every type; `reason` 3..1000 required; placed by and at; released by, at and a required release reason; at most 500 active per organization). Held rows are skipped by the purge (a BEFORE DELETE guard returns NULL, so a bulk purge keeps going) and still archived. Photos of a held incident cannot be removed. Audit log rows can be held by date range. Place and release: `audit_log` admin at org scope or at the location; a record hold also needs view on the record's module ("Record not found" for both a missing record and one you cannot see).
- **Screens.** `/app/admin/retention` (keep period per type with presets 30d to 10y and "Forever", auto purge, last purge, archive list with download, pending audit destruction with Approve / Cancel) and `/app/admin/legal-hold` ("Place a legal hold", "Date range" / "One record", active and released holds).
- **Wiring needs.** A nightly job (retention), `admin_attention`: `audit_destruction_pending`.
- **Gate tests.** A month of fixture data archives then purges; a second run changes nothing; a held record survives; release then purge deletes it; nothing is purged without an archive; floors hold for every role; one summary audit row per batch.

## Slice 7b: certification expiry (module `certifications`)

`person_qualifications.expires_on` exists (Phase 3). No RRP reminder exists; use the RRP document rule for steps.

- A daily sweep finds active people whose qualification expires in 30, 7 or 1 days, or today, in the organization's time zone, and emits `qualification.expiring` (ids, `expires_on`, `step`) once per (person qualification, expires_on, step): a missed day still sends the step it missed; a renewed date starts fresh. Capped per location per hour like the other sweeps.
- Notifications: the person ("Your <qualification> expires in 7 days") and the people with `certifications` admin over them. Titles name the qualification and the days only.
- `/app/admin/qualifications` gains an "Expiring" view (next 60 days and expired); `/app` shows the person their own soon-to-expire qualifications.
- Wiring needs: a daily job, `admin_attention`: `qualifications_expiring_30d`.

## Slice 7c: documents (module `documents`)

- `document_categories` (org, seeded: emergency action plan, employee handbook, staff manual, policy, safety, SOP, permit, inspection certificate, insurance, warranty, other).
- `documents` (org, optional location = organization-wide when null, category, title, description, `audience` everyone / admins, `expires_on` null, `current_version_no`, archived_at) and `document_versions` (append-only: version_no, storage path, file name, mime, size, eTag, uploaded by and at). Replacing a file adds a version; old versions stay, readable by documents admins only.
- Storage: private bucket `documents`, 25 MB, PDF, Word, Excel, PowerPoint, text, CSV, PNG, JPEG. Same life cycle as photos (`docs/SECURITY.md`, "Photos and the report PDF"): reserve with a submission id, upload to the exact path with the person's session, finish checks size, type and eTag, no UPDATE policy, never a signed or public URL, never the service-role key; files leave Storage only through an app route that checks the person. Update `src/lib/photos/photos-guard.test.ts` so it names the documents storage file too, and keep its signed-URL rule for everyone.
- Levels: view = open documents for your location and the organization; admin = add, replace, set expiry, archive.
- Expiry reminders 30 / 7 / 1 days and on the day, to documents admins, once per (document, expires_on, step), event `document.expiring`.
- Screens: `/app/documents` (list by category, "Expires in N days" / "Expired"), `/app/admin/documents` (add, replace file, versions, expiry, archive).
- Wiring needs: the daily job (shared with 7b), `admin_attention`: `documents_expiring_30d`.

## Slice 7d: reports, trends and exports (module `reports`)

- Read-only SECURITY DEFINER report RPCs per module and location over a date range (<= 400 days), each checking `reports` view **and** view on the source module: checklists (on time, late, missed per day), incidents and accidents (counts by type and severity; never injury details), daily log entries, headcounts (average and peak per space per day), tasks (done on time, overdue), bookings (hours booked per space), work orders (opened, done, overdue), time clock (hours worked per day; no names unless the caller has `time_clock` admin). Counts and dates only.
- `/app/reports` with a tab per module, date range (default last 30 days), location picker, simple SVG line and bar charts (no chart library), and the numbers in a table beside each chart.
- Exports: row-level lists per module for the same range, CSV (RFC 4180, formula-injection guard on a leading `= + - @`, tab or CR), Excel (typed cells, never formulas; `exceljs`) and PDF (`pdf-lib`, already used). Limits: 2,000 rows newest first and 366 days; a cut export says so in the file and in an `X-Export-Truncated` header. Each export writes an audit `view` row through the existing `report_export` write limit. Incident exports never include injury details; accident exports only for accidents admins and without injury details (the per-report PDF stays the way to get those).
- Wiring needs: none.

## Slice 7e: report emails

- `period_report_recipients` (org, location, person, period week / month / quarter / year, enabled): only differences from the default are stored; the default is the location's admins (`reports` admin) get every period, everyone else none.
- `period_report_runs` (org, location, period, start_date, end_date, recipient_count, sent_at; unique on location, period, start_date: the idempotency key).
- A daily sweep, per location in its time zone: weekly on the organization's `week_starts_on`, monthly on the 1st, quarterly on Jan, Apr, Jul, Oct 1, year-end on Jan 1; a 2-day catch-up window. It emits `period_report.due` (location, period, dates); the handler builds the summary from the 7d report RPCs (counts only) and sends an email through the existing notification email channel to each recipient: subject "Weekly report for <location>: <dates>", an "At a glance" list, a link to `/app/reports`.
- `/app/admin/report-emails`: who gets which period, per location.
- Wiring needs: the daily job.

## Order

7a, 7b + 7c and 7d + 7e are built in parallel by three agents on separate branches, each with its own migration and tests; the orchestrator merges them, writes the wiring migration, regenerates `database.types.ts`, runs every check, and starts a read-only security review before the draft PR.
