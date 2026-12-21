# Billing plan (roadmap phase 9)

Dec 20, 2026. ADR-0008 item 5: customers, rate cards, invoices from bookings, manual payments, aging, season contracts with automatic monthly invoices, PDF invoices. **No card processing, no payment provider, no money moves.** Gates (`docs/ROADMAP.md`): **the database owns every total; an invoice is made from a booking exactly once.**

Migration block: `20261223xxxxxx` (lane 4 of the Dec 20 parallel build). Must merge after lanes 1 to 3 (`20261220`, `20261221`, `20261222`): they also touch `admin_attention`, `private.install_job_schedule`, `database.types.ts` and pgTAP 020/050/090/100.

Reuse: RinkReports Pro billing (`docs/architecture/rink-billing.md` and `.claude/rules/rink-billing.md` there, migrations 306 to 418) is the pattern, not the code. Kept from it: billing is its own permission module, money columns change only in database functions, integer cents, numbers allocated at issue, `draft / issued / partially_paid / paid / void`, idempotent payments, overpayment refused, a reversal needs a reason, the contract job makes drafts only, an unpriced booking never becomes a $0.00 line, aging from the due date in local time. Dropped: ice makes, chargebacks and internal customers (later, if asked), void and reissue credit (void, then make a new invoice), the payment provider interface (manual only; a later provider gets its own ADR and Kelly's decision).

## Module and levels

New module `billing` (sort 230), its own module so that facility schedule access never reaches money. Defaults: staff none, manager none, admin admin. Granted per person like every module.

- view: customers, rate cards, invoices, payments, aging, contracts at the location (an organization-scope grant sees every location)
- edit: also create and edit customers, attach a customer to a booking or series, make, edit and issue invoices, record and reverse payments, make and edit contracts
- admin: also rate cards, billing settings, void an invoice, cancel a contract

## Tables (all `organization_id`; location tables also `location_id`; composite tenant FKs; RLS SELECT-only for tenants; every write a SECURITY DEFINER RPC)

- `billing_settings` (one per organization): `invoice_prefix` (default `INV`), `payment_terms_days` (default 30, 0..120), `tax_rate_bp` (basis points, 0..2500, default 0 = no tax), `tax_label`, `remit_to` (<= 500), `footer_note` (<= 500).
- `customers` (organization): `name` (1..200), `contact_name`, `email`, `phone`, `billing_address` (<= 500), `notes` (<= 1000), `archived_at`. Unique active name per organization (case-insensitive). No card data (`private.no_card_number`).
- `rate_cards` (location): `name`, `space_id` null (any space), `booking_kind` null (any kind), `hourly_cents` (0..10,000,000), optional prime time `prime_days smallint[]`, `prime_start time`, `prime_end time` (end may be 24:00, never crosses midnight), `prime_hourly_cents`, `flat_cents` (per booking, default 0), `active_from`, `active_to`, `archived_at`. Most specific card wins: space and kind, then space, then kind, then neither; ties refused at write time.
- `booking_charges` (location, billing-owned, one per booking): `booking_id` unique, `customer_id`, `contract_id` null, `rate_card_id` null, `amount_cents` null (null = unpriced), `price_source` (`rate_card` / `contract` / `manual`), `priced_at`. Written only by billing functions. Scheduling tables are not changed; scheduling never reads billing tables.
- `booking_series_customers` (location): `series_id` unique, `customer_id`, `contract_id` null. Attaching a series writes a charge for each of its confirmed bookings.
- `season_contracts` (location): `customer_id`, `name`, `starts_on`, `ends_on` (<= 366 days), `hourly_cents` (the contract rate), `bill_day` (1..28), `status` `draft / active / completed / cancelled`, `last_invoiced_month date` (the cursor). A contract's customer never changes once a booking, series or invoice names it.
- `invoices` (location): `customer_id`, `contract_id` null, `period_month date` null (contract invoices), `number` null until issued (unique per organization), `status`, `issued_on`, `due_on`, `subtotal_cents`, `tax_cents`, `total_cents`, `amount_paid_cents`, `balance_cents` (generated), `notes` (<= 1000), `voided_at`, `void_reason`, `client_submission_id`. One live invoice per contract and month (partial unique index).
- `invoice_lines`: `invoice_id`, `line_type` (`booking` / `manual`), `booking_id` null, `description` (1..300), `quantity_milli` (1/1000 hours or units), `unit_cents`, `amount_cents` (set by the database). **A booking is on at most one live invoice**: partial unique index on `booking_id` where the line is live (invoice not void), kept by a `live` flag the void function clears.
- `payments`: `invoice_id`, `amount_cents` (> 0, or the exact negative of one payment for a reversal), `paid_on` (not in the future), `method` (`check / cash / bank_transfer / card_outside / other`), `reference` (<= 100, no card numbers), `reverses_payment_id` null, `reversal_reason` (required on a reversal), `client_payment_key` (unique per organization for ordinary payments: an exact retry returns the first payment, a different one is refused).
- `billing_job_runs`: one row per location per contract-invoice run (`succeeded / skipped / failed`, counts, a short note); kept 180 days.

## Database functions

Settings and lists: `save_billing_settings`, `save_customer`, `archive_customer`, `save_rate_card`, `archive_rate_card`, `quote_booking(p_booking_id)` (returns cents and the card used; read only).

Bookings: `set_booking_customer(p_booking_id, p_customer_id | null)`, `set_series_customer(p_series_id, p_customer_id | null)`, `set_booking_price(p_booking_id, p_amount_cents)` (manual price, edit). Pricing is done in the database when a customer is attached, and again when the booking moves or is cancelled, by a billing-owned AFTER UPDATE trigger on `bookings` (SECURITY DEFINER, same transaction, no event needed). A booking on a draft invoice has its line refreshed; a booking on an issued invoice keeps its line and the invoice is marked `out_of_sync` for a billing editor to look at.

Invoices: `create_invoice_from_bookings(p_location_id, p_customer_id, p_booking_ids uuid[], p_client_submission_id)` (draft; every booking must be the customer's, confirmed, priced and not on a live invoice, or nothing is written and the reason names it), `create_manual_invoice`, `add_invoice_line`, `update_invoice_line`, `remove_invoice_line` (draft only), `update_invoice_notes`, `issue_invoice` (allocates `{prefix}-{YYYY}-{NNNN}` per organization and local year, sets due date, freezes lines, works out tax), `void_invoice(p_reason)` (admin; frees its bookings), `delete_draft_invoice`.

Payments: `record_payment(p_invoice_id, p_amount_cents, p_paid_on, p_method, p_reference, p_client_payment_key)`, `reverse_payment(p_payment_id, p_reason)`. Status follows the payments: issued, partially paid, paid.

Contracts: `save_season_contract`, `activate_season_contract`, `cancel_season_contract`, `attach_contract_bookings` (bookings and series of the contract's customer in the season), `make_contract_invoices(p_today)` (the job: per location, draft for each active contract month whose bill day has come, draft first then cursor, at most 200 per location per run, one `billing_job_runs` row per location), and `generate_contract_invoice_now(p_contract_id)`.

Reads: `invoice_detail(p_invoice_id)`, `billing_aging(p_location_id | null, p_as_of)` (current, 1-30, 31-60, 61-90, over 90 days past due, per customer), `uninvoiced_bookings(p_location_id, p_customer_id)`, and two counts on `admin_attention`: `overdue_invoices`, `unpriced_bookings`.

Events (ids and amounts only, never a customer name, address or note): `invoice.issued`, `invoice.voided`, `payment.recorded`, `contract.invoice_drafted`. Not workflow triggers in this phase; nothing is emailed by a job.

Job: the ninth job of `private.install_job_schedule()`, `/api/cron/billing`, daily at 07:10 UTC, plus a daily Vercel backup entry. Re-running on the same local day does nothing new.

## App

Domain `src/domains/billing`: zod schemas mirroring the database limits, pure logic in `logic.ts` (money text, cents parsing, aging buckets, invoice labels, quote explanation), services over every RPC, the `/api/cron/billing` route.

Screens (in the design system on main), nav gated by `billing` view:

- `/app/admin/billing` home: totals owed, overdue, collected this month, last contract run, links
- `/app/admin/billing/customers` and `/[id]` (details, bookings, invoices, contracts)
- `/app/admin/billing/rates` (rate cards per location; admin)
- `/app/admin/billing/invoices` (filter by status and customer), `/new` (pick a customer, tick uninvoiced bookings, or a manual invoice), `/[id]` (lines, issue, record payment, reverse, void, PDF)
- `/app/admin/billing/invoices/[id]/pdf` (pdf-lib, as the incident PDF)
- `/app/admin/billing/aging` (and a CSV download with formula-safe cells)
- `/app/admin/billing/contracts` and `/[id]`
- `/app/admin/billing/settings` (admin)
- On a booking detail page, for billing editors only: a "Customer" box (attach, price, "On invoice INV-2027-0004").

Emailing an invoice to a customer is a later step: RinkReports Pro removed invoice emails and is PDF only; Rec Reports starts the same way.

## Tests

pgTAP: allow and deny per role for every table and function, cross-organization isolation, the two gates (a booking on two live invoices is impossible, even when two sessions race on one transaction each; every total equals the sum of its lines and payments, and no client can write a money column), overpayment refused, payment retry idempotent, number allocation per year, voiding frees bookings, contract job run twice makes one invoice, unpriced booking refused, DST month boundaries.

Vitest: money and aging logic, zod schemas, the billing-wall scan (no billing table named in `src/domains/scheduling`), CSV formula guard.

## Deviations (database, migration `20261223000100_billing`)

Every table, column, function and parameter name above is kept. Where the built schema differs or adds to it:

- `invoices.balance_cents` is a stored column held to `total_cents - amount_paid_cents` by a CHECK, not a `GENERATED` column (the catalog tests copy every column into fixtures, and a generated column cannot be written). Only `private.refresh_invoice_totals` writes it.
- Extra columns: `billing_settings.updated_by_person_id`; `customers.created_by_person_id`; `rate_cards.created_by_person_id`; `season_contracts.activated_at`, `cancelled_at`, `created_by_person_id`; `booking_charges.created_by_person_id`; `booking_series_customers.created_by_person_id`; `invoices.tax_rate_bp` (the rate frozen at issue), `out_of_sync`, `issued_by_person_id`, `voided_by_person_id`, `created_by_person_id`; `invoice_lines.location_id`, `live`, `sort_order`; `payments.location_id`, `recorded_by_person_id`; `billing_job_runs.run_on`, `contracts_seen`, `drafted_count`, `started_at`, `finished_at`. New private table `private.invoice_number_counters (organization_id, year, last_number)` for gap-free numbers.
- Full signatures (defaults are trailing): `save_billing_settings(p_organization_id, p_invoice_prefix, p_payment_terms_days, p_tax_rate_bp, p_tax_label, p_remit_to, p_footer_note)`; `save_customer(p_organization_id, p_name, p_contact_name, p_email, p_phone, p_billing_address, p_notes, p_customer_id)`; `archive_customer(p_customer_id, p_archived default true)`; `save_rate_card(p_location_id, p_name, p_hourly_cents, p_space_id, p_booking_kind, p_flat_cents, p_prime_days, p_prime_start, p_prime_end, p_prime_hourly_cents, p_active_from, p_active_to, p_rate_card_id)`; `archive_rate_card(p_rate_card_id, p_archived default true)`; `create_manual_invoice(p_location_id, p_customer_id, p_client_submission_id, p_notes default null)`; `add_invoice_line(p_invoice_id, p_description, p_quantity_milli, p_unit_cents, p_booking_id default null)` (with `p_booking_id` it adds that booking's line); `update_invoice_line(p_line_id, p_description, p_quantity_milli, p_unit_cents)`; `remove_invoice_line(p_line_id)`; `update_invoice_notes(p_invoice_id, p_notes)`; `delete_draft_invoice(p_invoice_id)`; `save_season_contract(p_location_id, p_customer_id, p_name, p_starts_on, p_ends_on, p_hourly_cents, p_bill_day, p_contract_id default null)`; `activate_season_contract(p_contract_id)`; `cancel_season_contract(p_contract_id)`; `attach_contract_bookings(p_contract_id, p_booking_ids default '{}', p_series_ids default '{}')`; `make_contract_invoices(p_today default null)` (service_role only). `docs/SECURITY.md` ("Billing") has the return shapes.
- Arguments without a default (for example `p_reference` of `record_payment`, `p_notes` of `update_invoice_notes`, `p_customer_id` of `set_booking_customer`) must be sent, as `null` when empty: PostgREST drops an `undefined` argument and then finds no function.
- `update_invoice_notes` works on drafts only (notes print on the invoice and freeze at issue).
- `void_invoice` refuses an invoice with payments (`reverse them first`), so a void invoice never holds money; `reverse_payment` asked again returns the existing reversal.
- A contract month with no priced, confirmed bookings makes no invoice, and the cursor waits there (review fix L1), so a booking attached to it later is drafted in that month's invoice; `generate_contract_invoice_now` drafts the current month early without closing it. Bookings attached to a month that already has its invoice go on one catch-up draft (`period_month` null). Each booking is drafted by the job once (`booking_charges.contract_drafted_at`), so a contract draft that is deleted is not made again; a voided one frees its bookings for an invoice by hand, as before.
- Review fixes (in place, Dec 20, 2026; `docs/SECURITY.md` "Billing review fixes"): the bookings trigger syncs at commit (`bookings_billing_sync`, `private.billing_booking_changes`) with one lock order; `attach_contract_bookings` returns `(attached, remaining)` (1,000 bookings a call); `make_contract_invoices(p_today, p_location_id)` and `billing_job_locations(p_limit)` (one call per location from the route); `billing_job_runs.failed_count`; billing writes need a person in the organization; customers and settings need billing on at one of the organization's locations.
- `out_of_sync` is set by the trigger and cleared only by voiding; there is no RPC to clear it.
- `billing_aging(null, ...)` covers every location where the caller has billing view (across organizations for a platform admin).
- The daily Vercel backup entry for `/api/cron/billing` is app work (`vercel.json`), not in the migration.
- The race gate is proven in pgTAP by the index definition and an owner-level second insert (pgTAP runs in one transaction, so two live sessions are not exercised).
- Lanes 1 to 3 (`20261220`, `20261221`, `20261222`) were not in this branch: `admin_attention`, `private.install_job_schedule()`, `private.write_limits()`, the types file and pgTAP 020/050/090/100/180/300/420 are restated from `20261213000100` / `20261214000100` and must be rebased onto those lanes at merge (keep their changes, add billing's at the end).
- Merged with lane 2 (`20261221000100_service_role_lockdown`, `20261221000200_definer_review_fixes`) on Dec 20, 2026: `private.write_limits()` restates the 20261221000200 list (`profile_edit`, `person_create`) before the billing rows; billing already gave service_role no table privilege and checks before it locks (L1). The billing pgTAP files were renumbered 800 / 810 / 820 / 830 because lane 2 took 580 and 590.
