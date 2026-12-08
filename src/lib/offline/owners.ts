// Who owns what on this phone (slice 5d review fixes). Pure, so vitest tests it; store.ts applies
// the plans to IndexedDB and public/sw.js mirrors the few rules it needs.
//
// The rules:
// - Everything kept on the phone is partitioned by owner (the auth user id). A page of one person
//   never deletes another person's data: a person's queue and drafts are deleted only by their
//   own sign-out (the button), by the server (sent, or Discard on a refused item), by age (drafts
//   and kept forms after 7 days, everything of a person not seen for 30 days), never because
//   someone else loaded a page.
// - At most MAX_OWNERS people keep data on one phone. Someone new can keep nothing offline until
//   a place frees up (sign-out or the 30-day rule); they never push out someone else's work.
// - "Seen" and "verified" are written only after the server confirmed the session
//   (GET /api/offline-sync, or the worker reading the owner of a page the server just rendered).
//   A page served from the worker's cache can never mark anyone as seen or verified.
// - An offline submission is queued only when the worker's current owner is the page's owner and
//   that person's session was verified online in the last VERIFIED_MAX_AGE_MS.
import { isExpired, type Draft, type KeptRun, type QueueItem } from './queue-logic';

/** At most this many people keep offline data on one phone. */
export const MAX_OWNERS = 3;

/** Everything of a person who has not been seen online for this long is dropped. */
export const OWNER_STALE_MS = 30 * 24 * 60 * 60 * 1000;

/** An offline submission needs a session verified online at most this long ago. */
export const VERIFIED_MAX_AGE_MS = 12 * 60 * 60 * 1000;

/** A verified mark this far in the future (a clock moved back) does not count. */
const FUTURE_SKEW_MS = 5 * 60 * 1000;

/** IndexedDB `meta` keys. public/sw.js uses the same ones. */
export const META_OWNER = 'owner';
export const metaSeenKey = (owner: string) => `seen:${owner}`;
export const metaVerifiedKey = (owner: string) => `verified:${owner}`;

export type PhoneRecords = {
  queue: readonly QueueItem[];
  drafts: readonly Draft[];
  runs: readonly KeptRun[];
  /** Last time each owner was seen online (server-confirmed), from the `seen:<owner>` keys. */
  seen: ReadonlyMap<string, number>;
};

export type DeletePlan = {
  queue: string[];
  drafts: string[];
  runs: string[];
  /** Owners whose seen and verified marks go too. */
  owners: string[];
};

const emptyPlan = (): DeletePlan => ({ queue: [], drafts: [], runs: [], owners: [] });

/** Every owner with a record on the phone, with the last time they were seen (or saved). */
export function ownersOnPhone(r: PhoneRecords): Map<string, number> {
  const out = new Map<string, number>();
  const note = (owner: string, at: number) => out.set(owner, Math.max(out.get(owner) ?? 0, at));
  for (const q of r.queue) note(q.owner, q.savedAt);
  for (const d of r.drafts) note(d.owner, d.savedAt);
  for (const k of r.runs) note(k.owner, k.savedAt);
  for (const [owner, at] of r.seen) if (out.has(owner)) note(owner, at);
  return out;
}

/**
 * What to delete when `owner`'s session has just been confirmed online: that person's own expired
 * drafts and kept forms, and everything of anyone not seen for OWNER_STALE_MS. Nothing else of
 * another person, whatever is on the phone.
 */
export function prunePlan(r: PhoneRecords, owner: string, now: number): DeletePlan {
  const stale = new Set<string>();
  for (const [o, at] of ownersOnPhone(r)) {
    if (o !== owner && isExpired(at, now, OWNER_STALE_MS)) stale.add(o);
  }
  const plan = emptyPlan();
  plan.owners = [...stale];
  for (const q of r.queue) if (stale.has(q.owner)) plan.queue.push(q.clientSubmissionId);
  for (const d of r.drafts) {
    if (stale.has(d.owner) || (d.owner === owner && isExpired(d.savedAt, now)))
      plan.drafts.push(d.id);
  }
  for (const k of r.runs) {
    if (stale.has(k.owner) || (k.owner === owner && isExpired(k.savedAt, now)))
      plan.runs.push(k.key);
  }
  return plan;
}

/** What the person's own sign-out deletes: their records and marks, never anyone else's. */
export function signOutPlan(r: PhoneRecords, owner: string): DeletePlan {
  return {
    queue: r.queue.filter((q) => q.owner === owner).map((q) => q.clientSubmissionId),
    drafts: r.drafts.filter((d) => d.owner === owner).map((d) => d.id),
    runs: r.runs.filter((k) => k.owner === owner).map((k) => k.key),
    owners: [owner],
  };
}

/**
 * Whether `owner` may keep something new: yes when they already keep something, or when fewer
 * than MAX_OWNERS other people (seen in the last 30 days) keep anything.
 */
export function hasRoomFor(r: PhoneRecords, owner: string, now: number): boolean {
  const owners = ownersOnPhone(r);
  if (owners.has(owner)) return true;
  let others = 0;
  for (const [o, at] of owners) if (o !== owner && !isExpired(at, now, OWNER_STALE_MS)) others++;
  return others < MAX_OWNERS;
}

/** A verified mark counts when it is at most VERIFIED_MAX_AGE_MS old (and not from the future). */
export function isVerifiedRecently(verifiedAt: number | null | undefined, now: number): boolean {
  if (typeof verifiedAt !== 'number' || !Number.isFinite(verifiedAt)) return false;
  return now - verifiedAt <= VERIFIED_MAX_AGE_MS && verifiedAt - now <= FUTURE_SKEW_MS;
}

export type QueueGate = 'ok' | 'sign_in' | 'full';

/**
 * Whether a form on a page rendered for `pageOwner` may be kept on the phone now. The page may
 * have come from the worker's cache, so its owner alone proves nothing: the worker's current owner
 * must be the same person and their session must have been verified online recently.
 */
export function queueGate(input: {
  pageOwner: string;
  currentOwner: string | null;
  verifiedAt: number | null;
  room: boolean;
  now: number;
}): QueueGate {
  if (!input.currentOwner || input.currentOwner !== input.pageOwner) return 'sign_in';
  if (!isVerifiedRecently(input.verifiedAt, input.now)) return 'sign_in';
  return input.room ? 'ok' : 'full';
}

export const SIGN_IN_AGAIN = 'Sign in again to fill this in.';
export const PHONE_FULL =
  'This phone already keeps offline work for 3 people. Send it when you are back online.';

export type SessionAnswer =
  { kind: 'signed_in'; owner: string } | { kind: 'signed_out' } | { kind: 'unknown' };

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/**
 * Reads the answer of GET /api/offline-sync (fetched with redirect: 'manual'). 200 with a uuid is
 * the signed-in account; a redirect (to /sign-in) or 401 (second step pending) means nobody is
 * fully signed in; anything else (a server error, a captive portal) proves nothing.
 */
export function sessionAnswer(res: { type: string; status: number; body: unknown }): SessionAnswer {
  if (
    res.type === 'opaqueredirect' ||
    res.status === 401 ||
    (res.status >= 300 && res.status < 400)
  )
    return { kind: 'signed_out' };
  if (res.status !== 200) return { kind: 'unknown' };
  const owner =
    typeof res.body === 'object' && res.body !== null
      ? (res.body as { owner?: unknown }).owner
      : undefined;
  return typeof owner === 'string' && UUID.test(owner)
    ? { kind: 'signed_in', owner: owner.toLowerCase() }
    : { kind: 'unknown' };
}
