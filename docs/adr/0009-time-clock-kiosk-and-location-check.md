# ADR-0009: Timesheets, a shared kiosk and a location check, built beside Phase 6

Status: Accepted (Dec 20, 2026). Decided by Kelly on Dec 18, 2026 (timesheets, payroll printout, phone and kiosk clock-in "with geo-tracking") and Dec 20, 2026 (build the remaining work now, in parallel lanes). Amends ADR-0008 item 9 and the order in `docs/ROADMAP.md`.

## Context

ADR-0008 put "prove the live copy" before any new module, with timesheets and payroll export in Phase 7 and "time clock computers and on-site check" in Phase 15. Kelly asked on Dec 20 to build the remaining work now with as many agents as possible. The time clock (5c) has no kiosk and no location check.

## Decision

1. **Built now, beside Phase 6.** Timesheets, the printable payroll report, the shared kiosk and the location check are slice 5e (`docs/plans/timesheets-and-kiosk.md`). Phase 6 still gates the pilot.
2. **Location is read once, at the tap.** No tracking between punches. Raw coordinates are never stored: only `inside` / `outside` / `unavailable`, the distance and the reported accuracy in whole metres. Each location chooses off, record, or require. A phone's location can be faked; the check is a deterrent, and the kiosk is the on-site control. Clock-out is never refused for location, so nobody is stuck clocked in.
3. **The kiosk is a device, not a user.** An admin turns a tablet into a kiosk; a random 256-bit token goes into an httpOnly cookie and only its sha256 is kept. Kiosk functions are granted to `anon` only, check the token first, and refuse a signed-in caller. No service-role key is used. Staff pick their name and enter a PIN (4 to 8 digits, bcrypt). A wrong PIN is a returned result, so the counts survive: 5 wrong in a row lock the person for 15 minutes, 10 in a day delete the PIN, 20 on one kiosk in an hour lock the kiosk.
4. **Timesheets are per person, location and pay period.** Overtime is weekly, per person across every location of the organization. An approved timesheet freezes its punches; changing one needs a reopen with a reason.
5. **Payroll is a printout.** `payroll_report` is the stable row shape for a later export to any payroll company (a formatter plus an `employee_number` mapping, no schema change).

## Consequences

- Migration `20261221000300_timesheets_and_kiosk` runs after the security lane's `20261221000200`.
- The Permissions-Policy header allows `geolocation=(self)`.
- Daily overtime (California), rounding rules, pay rates and a payroll file export are later.
- Not proven on a real phone or tablet yet: the location prompt, the kiosk flow, the print layout.
