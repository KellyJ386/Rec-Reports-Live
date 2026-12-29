# Roadmap

Revised Dec 20, 2026 (ADR-0008). The earlier version (Nov 10, 2026) with the agent task lists: https://claude.ai/artifact/JBBmXYigu3DS1csF5B3dAn

**There is no fixed date.** The May 1, 2027 target is withdrawn. Phases are ordered by gates. The pilot starts when every gate has passed.

**The bar:** everything RinkReports Pro does that is not rink-specific is in Rec Reports, plus the SubItUp and Connect2 feature target (ADR-0005). The five rink modules come through a linked RinkReports add-on (ADR-0008).

Build order stays: infrastructure and working features first on plain standard components; visual design late.

## Built

| Phase | Built | What |
| --- | --- | --- |
| 0. Product and architecture | Nov 10, 2026 | Docs, ADRs, reuse inventory |
| 1. Platform foundation | Nov 2026 | Auth, organizations, locations, spaces, people, roles, permissions, audit log, two mock facilities |
| 2. Events, tasks, communications | Nov 2026 | Outbox and jobs, notifications, notices, messages, tasks and workflow rules |
| 3. Staff scheduling | Nov 2026 | Shifts, templates, availability, time off, swaps, drops, open shifts |
| 4. Facility operations | Dec 2026 | Form builder, checklists, incidents and accidents, daily log, headcounts, photos, report PDF |
| 5. Facility schedule, maintenance, time clock, offline | Dec 2026 | Bookings with divided spaces, coverage check, equipment, problem reports, work orders, preventive plans, time clock, offline for checklists and incident drafts |
| 5e. Timesheets and kiosk (ADR-0009) | Dec 2026 | Pay periods and weekly overtime, timesheets with confirm, approve and reopen, the printable payroll report, the shared kiosk with PINs, the location check at phone clock-in |

"Built" means the checks and database tests pass in CI. Checked on Dec 20, 2026: the app is deployed at `rec-reports-live.vercel.app` from `main`, all 29 migrations are on the hosted Supabase project, the eight scheduled jobs are installed and running, and one login has signed in with two-step sign-in. Not yet proven on the live copy: invites, email, push alerts, what each job does when it runs, offline on a phone, and the demo workflow end to end.

## Next, in order

| Phase | Builds | Gate |
| --- | --- | --- |
| 6. Prove the live copy | Walk the two mock facilities through the app that is already deployed, fix what breaks, match the hosted Auth settings to `supabase/config.toml` | On a real phone: an invite, an email, a push alert, each of the eight jobs doing its work, one offline checklist, and the first demo workflow end to end |
| 7. Records every customer needs | Reports and trends, Excel, CSV and PDF exports, weekly, monthly, quarterly and year-end report emails, documents with expiry reminders and versions, retention with archive before purge, legal hold, audit log retention, payroll file export (timesheets and the payroll printout are built, ADR-0009), certification expiry | A month of mock data exports and purges correctly; a held record survives a purge |
| 8. Facility schedule parity | Drag-and-drop calendar with resize and month view, booking requests, waitlist, public schedule link, calendar feeds for Google, Outlook and Apple, display boards, staff calendar sync, team schedule view | A public feed never shows a contact or a private title; a double booking is still impossible |
| 9. Billing | Customers, rate cards, invoices from bookings, manual payments, aging report, season contracts with automatic monthly invoices, PDF invoices. No card processing | The database owns every total; an invoice is made from a booking exactly once |
| 10. Outside schedule imports | The import engine, calendar-feed reader, file upload, DaySmart, ACTIVE Net (`docs/plans/schedule-imports.md`) | A second sync changes nothing; an incomplete read removes nothing; one real DaySmart account tested |
| 11. Readings logs and missed-log watch | Admin-defined readings with safe ranges, an alert when out of range, a "what was done" note, a warning when a reading or checklist is missed, naming who was on duty. Covers pool chemistry and food temperatures | An out-of-range reading alerts once; a missed log is flagged once |
| 12. RinkReports add-on | Stage 1: admin toggle, a rink linked to a location, one sign-in, rink tiles that open RinkReports. Stage 2: read-only RinkReports numbers in the admin home and reports. ADR-0010 accepted Dec 29, 2026; Rec Reports half built (`20261228000100`, `docs/plans/rink-link.md`); the RinkReports Pro half waits for Kelly's go | With the add-on on, staff have one schedule, one inbox and one work order list; with it off, nothing rink-related shows |
| 13. Multi-location tools | Push a form, checklist or workflow rule to other locations with a preview, "all my locations" attention view, compare locations with an Excel download | Isolation tests pass across three organizations |
| 14. Offline everywhere | Every staff submission except accident reports: daily log, headcounts, problem reports, readings, the schedule to read | Verified on an iPhone and an Android phone; accidents keep nothing on the phone |
| 15. Admin parity and quick setup | Quick setup with a checklist library, recurring reminders, equipment checkout (the time clock kiosk and on-site check are built, ADR-0009), lost and found | A new organization is set up with no developer help |
| 16. Design pass | One visual system on every screen | Phone, tablet and desktop, light and dark |
| 17. Training and help | Training manual, how-to cards for staff and for managers, in-app Help | A test fails when a card or PDF is stale |
| Hardening | Security review, restore drill, scripted 30-day scenario | Pilot starts |

Phase 7 status (Dec 22, 2026): retention with archive before purge, legal hold, audit log retention, certification expiry, documents with versions and expiry reminders, reports with CSV, Excel and PDF exports, and the report emails are built (migrations `20261222000100` to `000700`, and `20261224900100_records_rewire`, which restates the functions it shares with the timesheets, billing and schedule import lanes as their union; `docs/plans/phase-7-records.md`), with the app checks and database tests passing in CI. They are on the hosted project (checked Dec 22, 2026), and the Phase 7 gate has not been run. Timesheets and payroll export belong to another thread.

The payroll file (CSV or Excel for a payroll company) was the last Phase 7 build item; it is built (Dec 27, 2026, migration `20261227000200`).

Phase 10 status (Dec 22, 2026): the import engine, the calendar-feed reader, file upload and the DaySmart reader are built and on the hosted project (`docs/plans/schedule-imports.md`). Two of the three gate checks pass in the database tests: a second sync changes nothing, and an incomplete read removes nothing. The third, one real DaySmart account, waits on an account from Kelly. ACTIVE Net is not built: it needs the customer's paid API license.

Phase 8 status (Dec 27, 2026): the last piece, staff calendar sync (each person's own shifts as a private calendar feed), is built (migration `20261227000100`), so every Phase 8 item is built.

Phase 13 status (Dec 27, 2026): built. All my locations, compare locations (Excel and CSV) and push a form, checklist or workflow rule to other locations with a preview (migration `20261227000300`). Its gate (isolation across three organizations) is covered for two organizations in the database tests.

Phase 14 status (Dec 27, 2026): built. The daily log, headcounts, problem reports, readings and found items are kept and sent later, and a person's own shifts open without a connection. Its gate (verified on an iPhone and an Android phone) is still open. Lending equipment, clocking in and handing back an item stay online: each needs to know what is true right now.

Phase 15 status (Dec 27, 2026): built. Quick setup with 18 starter checklists, a platform admin's "Add a customer", recurring reminders, equipment checkout, lost and found (migrations `20261227000400` to `000600`). Its gate (a new organization set up with no developer help) still has to be walked through once on the live site, invite email included.

Assigning to staff on shift (Dec 27, 2026): built (migration `20261227000700`). The corrective task of the demo workflow goes to one person who is on shift, or waits for the next one. Still to be walked through on the live site.

Still deferred (ADR-0004, unchanged): program registration, memberships and check-in, card payments and POS, the customer portal and households, fitness, aquatics, sports and camp programs.

## Open, for Kelly

- The price of Rec Reports. The RinkReports add-on is $599, negotiable (Kelly, Dec 29, 2026); its billing period and unit are open.
- The first real building for the pilot.

## Agent team

| Agent | Model | Does |
| --- | --- | --- |
| Orchestrator | Fable 5.2 | Plans phases, splits tasks, reviews, integrates, keeps docs current |
| Database engineer | Opus 5.5 | Migrations, RLS, database functions, scheduling rules |
| Security reviewer | Opus 5.5 | Read-only review of every migration, policy and server action |
| Feature builder | Sonnet 5.5 | Server actions, domain services, screens |
| Test writer | Sonnet 5.5 | Isolation, unit and end-to-end tests |
| Scout and boilerplate | Haiku 5.5 | Search, types, schemas, seed data, lint and typecheck |
