# ADR-0010: How the RinkReports add-on connects

Status: **Accepted** (Kelly, Dec 29, 2026; proposed Dec 27). Kelly said yes to 1, 2 and 3 below and set the price (4). The Rec Reports half is built (migration `20261228000100_rink_link`, contract in `docs/plans/rink-link.md`); the RinkReports Pro half waits for Kelly's go. Carries out ADR-0008 items 2 to 4 (roadmap Phase 12), and amends items 3 and 4 and its "read-only connection" consequence: section 5 adds alerts, and section 2 adds a pass check into Rec Reports and a message that ends sessions.

## Context

ADR-0008 decided what the add-on does: an admin switch links one RinkReports Pro rink to one Rec Reports location, one sign-in covers both apps, rink tiles open the matching RinkReports screen (Stage 1), and RinkReports' counts show in the Rec Reports admin home and reports (Stage 2). The five rink modules stay in RinkReports. Rec Reports never reads RinkReports' database.

The two apps have separate databases, separate accounts and separate customers. Many RinkReports customers may never use Rec Reports. So the main risk is not the screens: it is that a mistake in one app opens accounts in the other.

This design was written from this repository's documents only. The RinkReports side was not read or changed. What has to be checked there is listed at the end.

## Decision

### 1. Turning it on

- Two locks. A platform admin (Max Facility) allows the add-on for an organization, because it is paid. Then an organization admin with two-step sign-in links a location. Neither can do it alone.
- **Pairing needs both sides to say yes.** A manager of the rink makes a pairing code in RinkReports (random, at least 80 bits, one use, 15 minutes, only its hash stored, tries limited). The Rec Reports admin types it at the location and sees the rink's name before going on. The link stays pending until a RinkReports manager with two-step sign-in sees the organization's and location's names and confirms. So a code read out over the phone is not enough to get in.
- One rink links to one location, and one location to one rink. Both databases enforce it.
- Two secrets, one for each direction, so a leak on one side does not open the other. Each side keeps only a hash of the one it checks. The one it sends lives in a `private` table that no app role can read, like `private.schedule_import_secrets`. Neither is ever shown, logged or audited, and an admin on either side can replace them.

### 2. One sign-in: a one-time pass, not shared accounts

Tapping a rink tile:

1. The phone opens RinkReports, which puts a one-time value in a cookie on that phone and sends the browser to Rec Reports with it.
2. Rec Reports checks that the person is signed in and their `rink_modules` level at that location, now, in the database. It makes a one-time pass: random, 256 bits, valid 60 seconds, one use, only its hash stored, tied to that link, person, tile and one-time value.
3. The browser returns to RinkReports with the pass. RinkReports takes it only from the phone that holds the matching cookie, so a pass sent to someone else is useless.
4. RinkReports' server swaps it with Rec Reports' server for: a person reference made for this link, their name, their rink level, whether they passed two-step sign-in, and the tile. Nothing else. Access is checked again at the swap, which marks the pass used in the same step.
5. RinkReports signs in the account that belongs to that link and person reference, replacing whoever was signed in on that phone, and goes to a clean address. The pass is kept out of logs, error reports and the page that is shown.

Rules that keep the two customer lists apart:

- **Never matched by email.** The first time, RinkReports makes a new account that can reach only the linked rink. It has no password, no email sign-in and no recovery, and it is switched off when the link ends. Records keep the person's name.
- A person who already has a RinkReports account can join it. That needs a fresh sign-in there, two-step sign-in included, and a page naming both people to confirm. It never happens from a session that was already open. A pass still reaches only the linked rink.
- **Two-step sign-in is not skipped.** The highest rink level needs it in Rec Reports before a pass is made. RinkReports never counts a pass as its own second step, and asks for it wherever its rules do.
- A pass can never open a RinkReports account above rink manager, or any account outside the linked rink.
- The tile comes from a fixed list of names, never a web address, so a link cannot send anyone elsewhere.
- Losing access in Rec Reports ends rink access: no new pass is given, and Rec Reports tells RinkReports to end that person's sessions. The same happens at a lower rink level, a disabled account, a sign-out, a location that is archived or has the module off, and an add-on that a platform admin withdraws. In case that message is lost, a session made from a pass lasts at most 12 hours, and RinkReports ends all of a link's sessions when Rec Reports has not confirmed the link for an hour.

**The other way considered: Supabase's own OAuth server** in Rec Reports, with Rec Reports added to RinkReports as a sign-in provider. Both exist in Supabase today and there would be less code of our own. Not chosen for now, for two reasons from Supabase's documentation:

- It joins accounts that share an email address automatically. A mistake or a break-in at Rec Reports could then reach any RinkReports customer's account with that email, linked or not.
- The access token it gives RinkReports also works against Rec Reports' database as that person, so every access rule here would need a second look.

Look at it again if a customer asks to sign in with their own company accounts.

### 3. Who does what when it is on

| Job | Lives in |
| --- | --- |
| Staff schedule, time clock, messages, tasks, work orders, facility schedule, billing | Rec Reports |
| Refrigeration, Air Quality, Ice Operations, Ice Depth, Dasher Boards | RinkReports, opened from a tile |
| Records and history of the five rink modules | RinkReports, with its keep periods |

RinkReports gets a **rink-modules-only mode** for a linked rink: the screens that Rec Reports owns are hidden there. What was already in them must stay and be readable by a manager.

An ice make after a booking is an ordinary Rec Reports task from a workflow rule. The task opens the Ice Operations tile.

### 4. Numbers (Stage 2)

- Rec Reports asks RinkReports every 15 minutes, with its link secret, at one fixed address. RinkReports never reads Rec Reports' data; the only thing it can ask is to swap a pass.
- The answer is counts and dates only: items that need attention and missed logs, per rink module, and period totals for a report. No readings, names, notes or typed text. Anything else in the answer is refused.
- Rec Reports keeps the latest counts with their "as of" time. After an hour without an answer it says "No answer from RinkReports since ..." and never shows an old number as current.
- Accident and incident reports are not part of the link in either direction.

### 5. Rink alerts: the piece ADR-0008 does not cover

ADR-0008 promises one inbox and one work order list, but lets only numbers cross. A failed ice resurfacer check or an out-of-range refrigeration reading happens inside RinkReports. With RinkReports' messages and work orders hidden, that alert would have nowhere to go. Counts on an admin page do not wake anyone up.

Proposed: a third, narrow answer from RinkReports, **alerts**, read every 5 minutes. Each has an id, a kind from a fixed list, the rink module, a time and the tile to open. No typed text. Each new one writes one outbox event, and the message to the people who hold that alert, or the work order for the kinds an admin chose, comes from that event, once. There is a limit per hour, so a fault on one side cannot flood the other.

**Safety alerts do not wait for this.** An air quality or refrigeration alarm must also go straight out of RinkReports to managers, because a five-minute delay, or a broken link, must never be the reason nobody heard about it. That is the one exception to "one inbox".

### 6. Turning it off

Either side can unlink. In Rec Reports it takes effect at once: tiles and numbers disappear and no pass is made or swapped. Rec Reports then tells RinkReports, which ends the sessions made from passes and switches off the accounts it made for the link. If RinkReports does not answer, Rec Reports keeps only the secret it needs to try again, and RinkReports ends the sessions by itself within the hour. Both sides delete their secrets once the other has confirmed.

Nothing is deleted in RinkReports, and the rink can go on as an ordinary RinkReports customer. With the add-on off, no tile, number or setting about rinks shows in Rec Reports. Messages and work orders that alerts already made stay, as records.

## In Rec Reports

- Tables: `rink_links` (organization, location, state, linked by, last answer), `rink_link_counts` (latest counts), `rink_alerts` (id from RinkReports unique per link, so none is handled twice), `private.rink_link_secrets`, `private.rink_passes`. Row-level security on all, composite foreign keys with `organization_id`, writes only through database functions, audit triggers without secrets.
- One new permission module, `rink_modules`: view, edit, admin. Off at a location hides everything.
- Pages: a "RinkReports" card in the location's admin area, rink tiles on Home, counts in the admin home and reports.
- One route that RinkReports calls, to swap a pass. It uses one database function open to `anon`, as the kiosk does, which checks the link secret first and is rate limited. No service-role key in a request.
- One job that calls RinkReports for counts and alerts. The guarded fetch in `src/lib/net` needs an addition first: POST, and no redirects at all, so the secret can never follow one to another address.
- Tests: another organization can never read, use or link a rink; a pass fails when used twice, late, for another link, on another phone or after access is lost; the job refuses anything but counts and known kinds; everything disappears when off.
- Offline: tiles need a connection. RinkReports has its own offline handling once open.

## In RinkReports Pro

Separate work, in its own repository and under its rules, only after a yes: pairing codes, swapping a pass for a session, accounts tied to a link, the rink-modules-only mode, the counts and alerts answers, ending sessions, unlinking. Rec Reports' half can be built and tested first against a stand-in, but the add-on cannot be switched on for a real customer until both halves are live.

To check before building, there: how a server can start a session for one account; whether a session can be capped at 12 hours; which screens and jobs the five rink modules rely on that rink-only mode would hide; how an alert is recorded; that its offline copies are cleared when a session from a pass ends or someone else opens a tile; that its safety alarms and old records behave as sections 3 and 5 need.

To check on an iPhone and an Android phone, first of all: Rec Reports added to the home screen may open RinkReports in a separate browser that does not share its sign-in. If so, the round trip in section 2 would ask the person to sign in again, and this step needs another way.

## Consequences

- We own a small piece of sign-in code. It is the riskiest part, so it gets its own security review in both repositories before use.
- Two apps must agree on one contract. It carries a version number, and each side refuses a version it does not know.
- If RinkReports is down, the tiles do not open and the counts say so. The rest of Rec Reports is not affected.

## For Kelly to decide

1. **Alerts (section 5).** Recommended: yes, rink alerts and rink work orders come into Rec Reports, and safety alarms also go straight out of RinkReports. Without it, a linked rink either has two inboxes or misses alerts.
2. **Sign-in (section 2).** Recommended: the one-time pass.
3. **Changing RinkReports Pro.** The add-on needs new work there. Recommended: build the Rec Reports half first, then the RinkReports half when you say so.
4. **The price of the add-on.** Not needed to build; needed before a customer can turn it on.

Kelly's answers (Dec 29, 2026): 1 yes ("If it is going to be connected to rec reports, then yes, it should"), 2 yes, 3 yes, 4 **$599, negotiable**. The billing period and whether the price is per facility or per customer are still open.

## Sources

Read Dec 27, 2026: Supabase Auth documentation on [OAuth flows](https://github.com/supabase/supabase/blob/master/apps/docs/content/guides/auth/oauth-server/oauth-flows.mdx), [custom providers](https://github.com/supabase/supabase/blob/master/apps/docs/content/guides/auth/custom-oauth-providers.mdx) and [identity linking](https://github.com/supabase/supabase/blob/master/apps/docs/content/guides/auth/auth-identity-linking.mdx), and Supabase's [announcement of the OAuth server](https://github.com/supabase/supabase/blob/master/apps/www/_blog/2025-12-04-oauth2-provider.mdx).
