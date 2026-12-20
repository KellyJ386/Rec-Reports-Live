# ADR-0008: Full RinkReports parity, a linked rink add-on, and no fixed pilot date

Status: Accepted (Dec 20, 2026, decided by Kelly). Amends ADR-0004 and ADR-0005. Replaces the "Leave" and "Deferred" verdicts named below.

## Context

A comparison of Rec Reports (`b917d4e`) with RinkReports Pro (`f368d40`) on Dec 20, 2026 found that Rec Reports covers the shared operations core (staff schedule, time clock, communications, tasks, checklists, incidents and accidents, maintenance, admin) but has nothing for billing, outside schedule imports, public schedules and calendar feeds, documents, reports and exports, retention, quick setup, training or help, and only narrow offline. The five rink modules were marked "Leave" in `REUSE_INVENTORY.md`, and "RinkReports integration" was deferred in `PRODUCT_SPEC.md`.

Kelly's decision: every RinkReports capability must be a full "yes" in Rec Reports before it goes in front of a customer. There is no rush. It is to be done right from the start.

## Decision

1. **Parity is the bar.** Everything RinkReports Pro does that is not rink-specific is built in Rec Reports before the pilot: billing, outside schedule imports, public schedule and calendar feeds, display boards, booking requests and waitlist, a drag-and-drop calendar, documents with expiry, reports, trends and exports, retention and legal hold, payroll export, quick setup, training and help cards, wider offline, and the multi-location tools (push to other locations, compare locations). The module list is in `docs/ROADMAP.md`.
2. **The rink modules are linked, not rebuilt.** Refrigeration, Air Quality, Ice Operations, Ice Depth and Dasher Boards stay in RinkReports Pro. A Rec Reports organization with an ice facility turns on a **RinkReports add-on** in the admin area. It is a paid add-on.
3. **One owner per job when the add-on is on.** Rec Reports owns the staff schedule, time clock, communications, tasks, maintenance and work orders, the facility schedule and billing. RinkReports supplies only its five rink modules for the linked rink. Staff never get two inboxes, two schedules or two work order lists.
4. **The link has two stages.**
   - Stage 1: an organization admin links one RinkReports rink to one Rec Reports location; one sign-in covers both apps; rink tiles in Rec Reports open the matching RinkReports screen.
   - Stage 2: RinkReports sends read-only numbers (needs-attention counts, missed logs, period report totals) that Rec Reports shows in the admin home and in its reports. Rink readings are never copied into Rec Reports tables.
5. **Billing is in scope, card processing is not.** Customers, rate cards, invoices from bookings, manual payment recording, aging, season contracts and PDF invoices. No card payments, POS, registration or memberships.
6. **Outside schedule imports are in scope.** One import engine with a calendar-feed reader, a file upload, and vendor connections. When a location imports its schedule, its imported bookings are read-only and billing for them is off, because the other system bills. Research and build order: `docs/plans/schedule-imports.md`.
7. **Offline covers every staff submission except accident reports.** Accident reports stay online-only with no draft (unchanged).
8. **No fixed pilot date.** The May 1, 2027 target is withdrawn. The roadmap is ordered by gates, not dates. The pilot starts when every gate has passed.
9. **Prove the live copy before building more.** The app is deployed and a first sign-in works (checked Dec 20, 2026), but invites, email, push, the jobs, offline and the demo workflow have not been walked through on it. That walk-through is the next phase.

## Consequences

- `docs/PRODUCT_SPEC.md`, `docs/ROADMAP.md` and `docs/REUSE_INVENTORY.md` are rewritten to match (same PR).
- The rule "never point this repo at RinkReports Pro's Supabase or Vercel projects" stays. The link is a narrow, authenticated, read-only connection that RinkReports offers; Rec Reports never reads RinkReports' database. Its design gets its own ADR before any code.
- The link needs work in the RinkReports Pro repository too (a rink-modules-only mode, the shared sign-in, the read-only numbers). That work is planned and released there under that repository's rules. RinkReports' roadmap listed a public connection and shared sign-in as "later, only when a paying customer asks"; this decision brings them forward.
- Divided spaces, per-booking contacts and organization-first tenancy mean the RinkReports billing and import code is copied as a pattern, not as code (`REUSE_INVENTORY.md`).
- More scope before the pilot means a later pilot. That is accepted.

## Open, for Kelly

- The price of Rec Reports and of the RinkReports add-on.
- The first real building for the pilot (still two mock facilities until then).
