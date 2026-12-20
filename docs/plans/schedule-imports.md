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
