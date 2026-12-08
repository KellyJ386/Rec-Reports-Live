import { describe, expect, it } from 'vitest';
import {
  MAX_OWNERS,
  OWNER_STALE_MS,
  VERIFIED_MAX_AGE_MS,
  hasRoomFor,
  isVerifiedRecently,
  prunePlan,
  queueGate,
  sessionAnswer,
  signOutPlan,
  type PhoneRecords,
} from './owners';
import { MAX_AGE_MS, type Draft, type KeptRun, type QueueItem } from './queue-logic';

const A = '11111111-1111-4111-8111-111111111111';
const B = '22222222-2222-4222-8222-222222222222';
const C = '33333333-3333-4333-8333-333333333333';
const D = '44444444-4444-4444-8444-444444444444';
const ORG = '55555555-5555-4555-8555-555555555555';
const NOW = 1_800_000_000_000;
const HOUR = 60 * 60 * 1000;

const q = (id: string, owner: string, savedAt = NOW - HOUR): QueueItem => ({
  clientSubmissionId: id,
  owner,
  orgId: ORG,
  kind: 'checklist',
  runId: null,
  label: 'Opening check',
  answers: [],
  savedAt,
  status: 'waiting',
  message: null,
});
const d = (id: string, owner: string, savedAt = NOW - HOUR): Draft => ({
  id,
  owner,
  orgId: ORG,
  locationId: ORG,
  label: 'Wet floor',
  answers: [],
  savedAt,
});
const r = (owner: string, savedAt = NOW - HOUR): KeptRun => ({
  key: `${owner}:run`,
  owner,
  orgId: ORG,
  runId: 'run',
  templateName: 'Opening check',
  fields: [],
  savedAt,
});

function records(over: Partial<PhoneRecords> = {}): PhoneRecords {
  return { queue: [], drafts: [], runs: [], seen: new Map(), ...over };
}

describe("a page for one person never deletes another person's data", () => {
  const phone = records({
    queue: [q('a1', A), q('b1', B)],
    drafts: [d('a-old', A, NOW - MAX_AGE_MS - HOUR), d('b-old', B, NOW - MAX_AGE_MS - HOUR)],
    runs: [r(A, NOW - MAX_AGE_MS - HOUR), r(B, NOW - MAX_AGE_MS - HOUR)],
    seen: new Map([
      [A, NOW - HOUR],
      [B, NOW - HOUR],
    ]),
  });

  it("A's load drops only A's own expired drafts and forms, never B's queue or drafts", () => {
    expect(prunePlan(phone, A, NOW)).toEqual({
      queue: [],
      drafts: ['a-old'],
      runs: [`${A}:run`],
      owners: [],
    });
  });

  it('B loading drops only B’s expired records', () => {
    expect(prunePlan(phone, B, NOW)).toEqual({
      queue: [],
      drafts: ['b-old'],
      runs: [`${B}:run`],
      owners: [],
    });
  });

  it('drops everything of someone not seen for 30 days, whoever loads the page', () => {
    const stale = NOW - OWNER_STALE_MS - HOUR;
    const old = records({
      queue: [q('a1', A), q('b1', B, stale)],
      drafts: [d('b-d', B, stale)],
      seen: new Map([[B, stale]]),
    });
    expect(prunePlan(old, A, NOW)).toEqual({
      queue: ['b1'],
      drafts: ['b-d'],
      runs: [],
      owners: [B],
    });
    // Seen recently (signed in again), nothing of theirs goes.
    expect(prunePlan({ ...old, seen: new Map([[B, NOW - HOUR]]) }, A, NOW).queue).toEqual([]);
  });
});

describe('sign-out', () => {
  it("deletes only the signing-out person's records", () => {
    const phone = records({
      queue: [q('a1', A), q('b1', B)],
      drafts: [d('a-d', A), d('b-d', B)],
      runs: [r(A), r(B)],
    });
    expect(signOutPlan(phone, A)).toEqual({
      queue: ['a1'],
      drafts: ['a-d'],
      runs: [`${A}:run`],
      owners: [A],
    });
  });
});

describe('at most 3 people keep data on a phone', () => {
  const three = records({ queue: [q('a', A), q('b', B)], drafts: [d('c', C)] });

  it('someone who already keeps data always has room', () => {
    expect(MAX_OWNERS).toBe(3);
    expect(hasRoomFor(three, A, NOW)).toBe(true);
  });

  it('a fourth person gets no room and pushes nobody out', () => {
    expect(hasRoomFor(three, D, NOW)).toBe(false);
    expect(prunePlan(three, D, NOW)).toEqual({ queue: [], drafts: [], runs: [], owners: [] });
  });

  it('a person not seen for 30 days does not take a place', () => {
    const stale = NOW - OWNER_STALE_MS - HOUR;
    const phone = records({
      queue: [q('a', A), q('b', B)],
      drafts: [d('c', C, stale)],
      seen: new Map([[C, stale]]),
    });
    expect(hasRoomFor(phone, D, NOW)).toBe(true);
  });
});

describe('the 12-hour verified session', () => {
  const base = { pageOwner: A, currentOwner: A, verifiedAt: NOW - HOUR, room: true, now: NOW };

  it('queues for the current owner verified in the last 12 hours', () => {
    expect(queueGate(base)).toBe('ok');
    expect(queueGate({ ...base, verifiedAt: NOW - VERIFIED_MAX_AGE_MS })).toBe('ok');
  });

  it('asks to sign in again after 12 hours, without a mark, or with a mark from the future', () => {
    expect(queueGate({ ...base, verifiedAt: NOW - VERIFIED_MAX_AGE_MS - 1 })).toBe('sign_in');
    expect(queueGate({ ...base, verifiedAt: null })).toBe('sign_in');
    expect(isVerifiedRecently(NOW + HOUR, NOW)).toBe(false);
    expect(isVerifiedRecently(Number.NaN, NOW)).toBe(false);
  });

  it("a cached page of A cannot queue when the phone's owner is someone else or nobody", () => {
    expect(queueGate({ ...base, currentOwner: B })).toBe('sign_in');
    expect(queueGate({ ...base, currentOwner: null })).toBe('sign_in');
  });

  it('says the phone is full when there is no room', () => {
    expect(queueGate({ ...base, room: false })).toBe('full');
  });
});

describe('sessionAnswer', () => {
  it('reads the GET /api/offline-sync answer', () => {
    expect(sessionAnswer({ type: 'basic', status: 200, body: { owner: A.toUpperCase() } })).toEqual(
      { kind: 'signed_in', owner: A },
    );
    expect(sessionAnswer({ type: 'opaqueredirect', status: 0, body: null })).toEqual({
      kind: 'signed_out',
    });
    expect(sessionAnswer({ type: 'basic', status: 401, body: null })).toEqual({
      kind: 'signed_out',
    });
    expect(sessionAnswer({ type: 'basic', status: 503, body: null })).toEqual({ kind: 'unknown' });
    expect(sessionAnswer({ type: 'basic', status: 200, body: { owner: 'x' } })).toEqual({
      kind: 'unknown',
    });
  });
});
