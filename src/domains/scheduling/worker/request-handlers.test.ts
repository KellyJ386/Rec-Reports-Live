import { describe, expect, it } from 'vitest';
import type { HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import {
  REQUEST_HANDLER_NAME,
  REQUEST_KINDS,
  WAITLIST_HANDLER_NAME,
  WAITLIST_KIND,
  createBookingRequestHandlers,
  createRequestNotifyHandler,
  createWaitlistNotifyHandler,
} from './request-handlers';
import type { BookingNotifier } from './types';
import type { RequestPort, WaitlistRecipient } from './request-types';

const ctx: HandlerContext = { checkpoint: async () => {} };
type Note = Parameters<BookingNotifier['createNotifications']>[0];

const PLACE = {
  locationId: 'loc-1',
  locationName: 'Lakeside',
  timezone: 'America/New_York',
  spaceName: 'Court A',
  startAt: '2026-12-21T23:00:00.000Z',
  endAt: '2026-12-22T00:00:00.000Z',
};

function event(type: string, id = 'evt-1'): OutboxEvent {
  // A hostile payload: nothing in it may reach a notification.
  return {
    id,
    organizationId: 'org-1',
    locationId: 'loc-1',
    type,
    schemaVersion: 1,
    entityTable: type.startsWith('booking_request') ? 'booking_requests' : 'bookings',
    entityId: 'r1',
    payload: { title: 'SECRET-TITLE', contact_name: 'SECRET-NAME', reason: 'SECRET-REASON' },
    correlationId: id,
    attempts: 1,
  };
}

/** A notifier that keeps notifications by (event, person, kind), like create_notifications. */
function notifier() {
  const calls: Note[] = [];
  const keys = new Set<string>();
  const n: BookingNotifier = {
    async createNotifications(input) {
      calls.push(input);
      for (const p of input.personIds) keys.add(`${input.eventId}|${p}|${input.kind}`);
      return input.personIds.length;
    },
  };
  return { n, calls, keys };
}

function port(over: Partial<RequestPort> = {}): RequestPort {
  return {
    requestRecipients: async () => [],
    requestPlace: async () => PLACE,
    waitlistRecipients: async () => [],
    ...over,
  };
}

const wait = (personId: string, over: Partial<WaitlistRecipient> = {}): WaitlistRecipient => ({
  personId,
  entryId: `e-${personId}`,
  ...PLACE,
  ...over,
});

describe('request notifications', () => {
  it('tells the editors once about a new request: place and time only', async () => {
    const { n, calls, keys } = notifier();
    const h = createRequestNotifyHandler({
      requests: port({
        requestRecipients: async () => [
          { personId: 'p1', reason: 'editor' },
          { personId: 'p2', reason: 'editor' },
          { personId: 'p1', reason: 'editor' },
        ],
      }),
      notifier: n,
    });
    await h.run(event('booking_request.submitted'), ctx);
    await h.run(event('booking_request.submitted'), ctx); // the drain runs it again
    expect(keys.size).toBe(2);
    expect(calls[0]?.kind).toBe(REQUEST_KINDS.submitted);
    expect(calls[0]?.personIds).toEqual(['p1', 'p2']);
    expect(calls[0]?.title).toMatch(/^Space asked for: Court A, Lakeside, /);
    expect(calls[0]?.linkPath).toBe('/app/admin/facility?location=loc-1');
    expect(calls[0]?.body).toBeNull();
    expect(JSON.stringify(calls)).not.toMatch(/SECRET/);
  });

  it('tells the requester about a decision, never the reason', async () => {
    const { n, calls } = notifier();
    const h = createRequestNotifyHandler({
      requests: port({ requestRecipients: async () => [{ personId: 'p9', reason: 'requester' }] }),
      notifier: n,
    });
    await h.run(event('booking_request.declined'), ctx);
    expect(calls).toHaveLength(1);
    expect(calls[0]?.kind).toBe(REQUEST_KINDS.declined);
    expect(calls[0]?.title).toMatch(/^Request declined: Court A/);
    expect(calls[0]?.linkPath).toBe('/app/facility/requests');
    expect(JSON.stringify(calls)).not.toMatch(/SECRET/);
  });

  it('does nothing when nobody is to be told, or for another event type', async () => {
    const { n, calls } = notifier();
    const h = createRequestNotifyHandler({ requests: port(), notifier: n });
    await h.run(event('booking_request.approved'), ctx);
    await h.run(event('booking.cancelled'), ctx);
    expect(calls).toHaveLength(0);
  });
});

describe('waitlist notifications', () => {
  it('tells each waiting person once per event, with their own window, in join order', async () => {
    const { n, calls, keys } = notifier();
    const h = createWaitlistNotifyHandler({
      requests: port({
        waitlistRecipients: async () => [
          wait('p1'),
          wait('p2'),
          wait('p3', {
            spaceName: 'Gym',
            startAt: '2026-12-22T01:00:00.000Z',
            endAt: '2026-12-22T02:00:00.000Z',
          }),
          wait('p1'),
        ],
      }),
      notifier: n,
    });
    await h.run(event('booking.cancelled'), ctx);
    await h.run(event('booking.cancelled'), ctx);
    expect(keys.size).toBe(3);
    expect(calls.every((c) => c.kind === WAITLIST_KIND && c.body === null)).toBe(true);
    expect(calls[0]?.personIds).toEqual(['p1', 'p2']);
    expect(calls[0]?.title).toMatch(/^A space may be free: Court A, Lakeside, /);
    expect(calls[1]?.personIds).toEqual(['p3']);
    expect(calls[1]?.title).toMatch(/^A space may be free: Gym, Lakeside, /);
    expect(JSON.stringify(calls)).not.toMatch(/SECRET/);
  });

  it('creates nothing when nobody waits', async () => {
    const { n, calls } = notifier();
    await createWaitlistNotifyHandler({ requests: port(), notifier: n }).run(
      event('booking.rescheduled'),
      ctx,
    );
    expect(calls).toHaveLength(0);
  });
});

describe('createBookingRequestHandlers', () => {
  it('registers the request handler for the three request events and the waitlist for cancel and move', () => {
    const { n } = notifier();
    const pairs = createBookingRequestHandlers({ requests: port(), notifier: n }).map(
      (p) => `${p.type}:${p.handler.name}`,
    );
    expect(pairs).toEqual([
      `booking_request.submitted:${REQUEST_HANDLER_NAME}`,
      `booking_request.approved:${REQUEST_HANDLER_NAME}`,
      `booking_request.declined:${REQUEST_HANDLER_NAME}`,
      `booking.cancelled:${WAITLIST_HANDLER_NAME}`,
      `booking.rescheduled:${WAITLIST_HANDLER_NAME}`,
    ]);
  });
});
