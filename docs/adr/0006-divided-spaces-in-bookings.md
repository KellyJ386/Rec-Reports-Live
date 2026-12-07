# ADR-0006: Divided spaces in bookings

Status: Accepted (Dec 7, 2026)

## Context
Rec facilities divide spaces. A gym is booked whole for a tournament, or as Court A and Court B for two practices. A field splits into halves, a pool into lanes. `spaces` already models this with one level of nesting (`parent_space_id`, built in Phase 1).

`DATA_MODEL.md` planned one exclusion constraint on `bookings (space_id, time range)`. That only stops two bookings of the same space. It lets the whole gym and Court A be booked at the same time, because they are different rows. Rink Reports never hit this: a sheet of ice is not divided.

## Decision
A booking reserves the space it names and, when that space is a parent, every active child of it. Each reserved space is a row in `booking_space_holds`, and the exclusion constraint lives there, not on `bookings`.

- `bookings` keeps `space_id` (what the person booked) and the setup and cleanup buffers.
- `booking_space_holds (booking_id, space_id, organization_id, location_id, held_range tstzrange)`, written only by the booking functions, never by a tenant.
- Booking a parent (the gym) writes a hold for the gym and one for each active child (Court A, Court B).
- Booking a child (Court A) writes one hold, for Court A only.
- Exclusion constraint on holds: `(space_id with =, held_range with &&) where active`. Results:
  - Gym vs Gym: both hold the gym, so they clash.
  - Gym vs Court A: both hold Court A, so they clash.
  - Court A vs Court B: no shared hold, so both are allowed.
- `held_range` is `tstzrange(start_at - setup_buffer, end_at + cleanup_buffer, '[)')`, so back-to-back bookings with no buffer are fine.
- Cancelling or rescheduling a booking marks or rewrites its holds in the same transaction.
- Adding a child to a parent that has future bookings adds holds for those bookings in the same transaction (no clash is possible: the new child has no bookings yet).
- Moving an existing space under a different parent, or out from under one, is refused while that space or either parent has a future active booking.
- Archiving a child leaves its holds; history stays as it was.

Range types: built-in `tstzrange` only (no custom range type, see CLAUDE.md). Needs `btree_gist`, already in use for `space_hours_no_overlap`.

## Consequences
- Double-booking stays impossible in the database, including across divided spaces. The Phase 5 gate tests all three cases above plus the add-a-child case.
- Finding free time and the coverage check read `booking_space_holds`, not `bookings`.
- One booking of a gym with two courts writes three hold rows. A schedule of 2,000 bookings writes at most a few thousand holds; that is fine for the pilot.
- Out-of-service equipment (module #22, equipment and maintenance) is a warning on booking, not a hold.
- Nested divisions (a lane inside a half pool) are out of scope: `spaces` allows one level only. Lifting that would need holds for every descendant.
