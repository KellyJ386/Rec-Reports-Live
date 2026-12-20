# Product spec: pilot

Source: *Rec Reports Enterprise: Master Product & Technical Specification v1.0* (Oct 8, 2026). The pilot scope was first decided on Nov 10, 2026 and widened on Dec 20, 2026 (ADR-0008): full RinkReports Pro parity, a linked RinkReports add-on, and no fixed date. The full scope doc is at https://claude.ai/artifact/Y7kg4K4sfxCLj5hWauXBEr.

## Goal

Two mock recreation facilities run a scripted 30-day scenario of bookings, shifts, checklists, incidents, invoices and an imported schedule. There is no fixed date: the pilot starts when every gate in `docs/ROADMAP.md` has passed. Everything in that scenario must work end to end, with automated proof of tenant isolation.

## Users

| Role | Screen | Does |
| --- | --- | --- |
| Front-line staff | My Shift | Sees their shift, does tasks and checklists, files incidents, acknowledges notices |
| Supervisor | Shift Control | Watches coverage and open tasks, reviews incidents, writes handoffs |
| Facility admin | Admin | Configures spaces, checklists, forms, schedules, and staff |
| Director | Command Center (read-only) | Views activity across locations |

## In scope

| Module | Must do |
| --- | --- |
| Platform | Organizations, locations, spaces, people, roles, RLS, audit log |
| Communications | Staff inbox, notices, required acknowledgments, shift handoffs, safety alerts |
| Tasks and workflows | Event-driven task creation, assignment by role, due dates, escalation |
| Checklists and inspections | Templates per space, opening and closing checklists, recurring inspections, a corrective task when an item fails |
| Incidents and accidents | Configurable forms, supervisor review, restricted injury details, append-only history, PDF export |
| Facility schedule | Spaces, bookings, recurrence, buffers, conflict blocking, closures |
| Staff schedule | Shifts, positions, qualifications, availability, swaps, coverage checks |
| Time clock and payroll | Clock in and out, fixes with a reason, timesheets, payroll export |
| Maintenance and equipment | Problem reports, one-owner work orders, preventive plans, assets, equipment checkout |
| Daily log and headcounts | Entries, handoffs, counts, over-capacity alerts |
| Billing | Customers, rate cards, invoices from bookings, manual payments, aging, season contracts, PDF invoices. No card processing |
| Outside schedule imports | Calendar feeds, file upload, DaySmart, ACTIVE Net; read-only imported bookings (`docs/plans/schedule-imports.md`) |
| Public schedule | Public link, calendar feeds, display boards, booking requests, waitlist |
| Readings logs | Admin-defined readings with safe ranges, out-of-range alerts, missed-log warnings |
| Documents | Files with categories, versions and expiry reminders |
| Reports | Trends, exports, period report emails, compare locations |
| Retention | Keep periods per module, archive before purge, legal hold |
| Admin | Quick setup, push to other locations, training and help cards |
| RinkReports add-on | An admin toggle links a rink in RinkReports Pro to a location: one sign-in, rink tiles, RinkReports numbers in the admin home and reports |

Offline: every staff submission except accident reports, which need a connection and keep no draft.

When the RinkReports add-on is on, Rec Reports owns the staff schedule, time clock, communications, tasks, maintenance, the facility schedule and billing. RinkReports supplies only Refrigeration, Air Quality, Ice Operations, Ice Depth and Dasher Boards.

## Deferred (don't build)

Customer portal and households, program registration, memberships and check-in, card payments, POS, fitness, aquatics, sports and camp programs, public APIs and embeds beyond the public schedule.

## The first demo workflow

Booking confirmed → tasks generated from templates → assigned by role to staff on shift → staff notified (with acknowledgment) → checklist done on My Shift → if an item fails, a corrective task is created and the supervisor alerted → work recorded → shown on Shift Control (readiness and overdue).

## Pilot acceptance

- A manager configures spaces, checklists, forms, and staff without developer help.
- One booking creates its setup, checklist, and cleanup tasks exactly once.
- My Shift works on a phone.
- A failed checklist item creates a corrective task and a supervisor alert.
- An incident goes from filing to supervisor review to PDF export, and injury details are visible only to permitted roles.
- A coverage gap against a booking is flagged before the shift starts.
- An invoice is made from a booking exactly once, and its totals come from the database.
- A second sync of an imported schedule changes nothing.
- With the RinkReports add-on on, staff have one schedule, one inbox and one work order list.
- Zero cross-organization access in automated tests.
- A retried job creates no duplicates.
- A database restore has been demonstrated.
