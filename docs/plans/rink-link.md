# RinkReports add-on: the link contract, version 1

ADR-0010 decides how the add-on works. This page is the contract both apps build to. The Rec Reports half is built (migration `20261228000100_rink_link`). The RinkReports Pro half is **not started**: Kelly decides when (Dec 29, 2026). Until it exists, `RINKREPORTS_URL` stays empty and nothing here calls out.

## Kelly's answers (Dec 29, 2026)

1. Rink alerts and rink work orders come into Rec Reports: **yes**.
2. One sign-in through the one-time pass: **yes**.
3. Build the Rec Reports half first; RinkReports Pro is not touched until Kelly says go: **yes**.
4. Price: **$599, negotiable**. The billing period and whether it is per facility or per customer are not decided yet. Nothing in the code depends on the price.

## Rules for both sides

- Every message is JSON with `"version": 1`. A side refuses a version it does not know.
- Every answer is parsed strictly: an unknown key, kind, module or tile is refused. No typed text, reading value, person's name (except the swap answer below) or note ever crosses.
- Tokens (secrets and passes) are 43 characters of base64url (32 random bytes). The phone's one-time value is 22 to 128 base64url characters. A rink id or alert id is 1 to 64 of `A-Z a-z 0-9 _ -`.
- Tiles and modules come from one list: `refrigeration`, `air_quality`, `ice_operations`, `ice_depth`, `dasher_boards`. A tile is never an address.
- Alert kinds: `reading_out_of_range`, `log_missed`, `check_failed`, `alarm`, `equipment_problem`.
- No redirect is followed for any call that carries a secret. Secrets, passes and one-time values are never logged, shown or put in an error report.

## Calls from Rec Reports to RinkReports

Base address: `RINKREPORTS_URL` (an https origin on port 443, set in Vercel). Paths are fixed. Each call is a POST with `Content-Type: application/json`, an 8-second budget and an answer of at most 256 KB, through `src/lib/net/pinned-fetch`.

### `POST /api/rec-link/v1/pair/preview`

Body `{ version, code }`. The code is the pairing code a rink manager made in RinkReports (upper-case letters and digits, 8 to 32). Answer `{ version, rink_name }`. Uses up one try of the code at RinkReports.

### `POST /api/rec-link/v1/pair/claim`

Body `{ version, code, rec_link_id, rec_secret, organization_name, location_name }`. `rec_link_id` is a UUID made by Rec Reports. `rec_secret` is the secret Rec Reports will send in every poll (RinkReports keeps only its hash). Answer `{ version, rink_ref, rink_name, rink_secret }`: RinkReports' id for the rink and the secret it will send when it swaps a pass (Rec Reports keeps only its sha256). The link is then pending on both sides until a RinkReports manager with two-step sign-in confirms it there, seeing both names. RinkReports should drop a claimed link it never hears about within 7 days; Rec Reports ends a pending link after 7 days.

### `POST /api/rec-link/v1/poll` (every 5 minutes)

Header `Authorization: Bearer <rec_secret>`. Body `{ version, rec_link_id, rink_ref, state, want_counts, end_sessions }`:

- `state`: `pending`, `active` or `ended` as Rec Reports sees it. On `ended`, RinkReports ends every session made from a pass for this link, switches off the accounts it made for it, and answers `link_state: "ended"`. Rec Reports then deletes both secrets.
- `want_counts`: true about every 15 minutes.
- `end_sessions`: `[{ person_ref, before }]`. End that person's sessions made from passes that started before `before` (a time). Sent for 13 hours after a sign-out, a lost permission, a disabled member or a withdrawn add-on.

Answer `{ version, link_state, counts?, counts_as_of?, alerts? }`:

- `link_state`: `waiting` (not confirmed yet), `confirmed`, or `ended` (unlinked in RinkReports).
- `counts`: up to five `{ module, needs_attention, missed_logs }`, whole numbers 0 to 100,000, one per module, with `counts_as_of`.
- `alerts`: up to 200 new `{ id, kind, module, at, tile }` since the last answer. `at` is an ISO time with at most 6 decimals, within the last 7 days. Sending an alert twice is harmless: Rec Reports keeps one per id.

If RinkReports has not been polled for an hour, it ends all sessions of that link by itself.

## Calls from RinkReports to Rec Reports

### `POST /api/rink-link/v1/swap`

Header `Authorization: Bearer <rink_secret>`. Body `{ version, rec_link_id, pass, nonce }`, at most 2 KB. Answer 200 `{ version, person_ref, name, level, aal2, tile }`; `level` is `view`, `edit` or `admin` (admin only when the person finished two-step sign-in before the pass was made). Every refusal (wrong secret, unknown, used or expired pass, wrong one-time value, access lost) is the same 404. 429 means slow down (60 swaps per 10 minutes per link). The pass is used up by its first presentation, right or wrong.

## The tile round trip (browser)

1. A Rec Reports tile links to `RINKREPORTS_URL/rec-link/v1/open?link=<rec_link_id>&tile=<tile>`.
2. RinkReports sets a one-time value in an httpOnly cookie on that phone and sends the browser to `<Rec Reports>/app/rink/pass?link=&tile=&nonce=<value>`.
3. Rec Reports checks the person's `rink_modules` level at the location now, makes a 60-second pass bound to the link, person, tile and the sha256 of the value, and answers 303 to `RINKREPORTS_URL/rec-link/v1/return?link=&pass=` with `Referrer-Policy: no-referrer`.
4. RinkReports takes the pass only with the matching cookie, swaps it, signs in the account tied to `(rec_link_id, person_ref)` (never matched by email), caps the session at 12 hours, and goes to a clean address for the tile.

## Still to do

- The whole RinkReports Pro half, when Kelly says go, under that repository's rules, with its own security review.
- Test the round trip on an iPhone and an Android phone with Rec Reports added to the home screen (ADR-0010, "To check on a phone").
- Rink counts in the admin home and reports (Stage 2 in ADR-0008). The counts are stored and shown on `/app/admin/rink` and `/app/rink`; `admin_attention` is not changed yet.
