import { describe, expect, it } from 'vitest';
import type { HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import {
  BOOKING_EVENT_TYPES,
  CANCEL_TASKS_HANDLER_NAME,
  COVERAGE_HANDLER_NAME,
  COVERAGE_TITLE,
  CREATE_TASKS_HANDLER_NAME,
  MOVE_TASKS_HANDLER_NAME,
  coverageLink,
  coverageTitle,
  createBookingHandlers,
  createCoverageNotifyHandler,
} from './handlers';
import type { BookingNotifier, BookingPlace, BookingPort, CoverageRecipient } from './types';

const ctx: HandlerContext = { checkpoint: async () => {} };
type Note = Parameters<BookingNotifier['createNotifications']>[0];

const PLACE: BookingPlace = {
  bookingId: 'b1',
  locationId: 'loc-1',
  locationName: 'Lakeside',
  timezone: 'America/New_York',
  spaceName: 'Court A',
  startAt: '2026-12-11T23:00:00.000Z',
  endAt: '2026-12-12T00:00:00.000Z',
  status: 'confirmed',
};

function port(over: Partial<BookingPort> = {}): BookingPort & { log: string[] } {
  const log: string[] = [];
  return {
    log,
    createTasks: async (id) => (log.push(`create:${id}`), 2),
    moveTasks: async (id) => (log.push(`move:${id}`), 2),
    cancelTasks: async (id) => (log.push(`cancel:${id}`), 2),
    coverageRecipients: async () => [],
    booking: async () => PLACE,
    emitCoverageGaps: async () => 0,
    ...over,
  };
}

function event(type: string, id = 'evt-1'): OutboxEvent {
  // A hostile payload: nothing in it may reach a notification.
  return {
    id,
    organizationId: 'org-1',
    locationId: 'loc-1',
    type,
    schemaVersion: 1,
    entityTable: 'bookings',
    entityId: 'b1',
    payload: {
      booking_id: 'b1',
      contact_name: 'SECRET-NAME',
      contact_note: 'SECRET-NOTE',
      title: 'SECRET-TITLE',
    },
    correlationId: 'c1',
    attempts: 1,
  } as unknown as OutboxEvent;
}

function notifier() {
  const sent: Note[] = [];
  const seen = new Set<string>();
  const n: BookingNotifier = {
    async createNotifications(input) {
      sent.push(input);
      let made = 0;
      for (const p of input.personIds) {
        const key = `${input.eventId}:${p}:${input.kind}`;
        if (!seen.has(key)) {
          seen.add(key);
          made++;
        }
      }
      return made;
    },
  };
  return { sent, seen, n };
}

describe('booking handlers', () => {
  it('register one handler per booking event type, with their ledger names', () => {
    const pairs = createBookingHandlers({ bookings: port(), notifier: notifier().n });
    expect(pairs.map((p) => p.type)).toEqual([...BOOKING_EVENT_TYPES]);
    expect(pairs.map((p) => p.handler.name)).toEqual([
      CREATE_TASKS_HANDLER_NAME,
      MOVE_TASKS_HANDLER_NAME,
      CANCEL_TASKS_HANDLER_NAME,
      COVERAGE_HANDLER_NAME,
    ]);
    expect(new Set(pairs.map((p) => p.handler.name)).size).toBe(4);
  });

  it('booking.confirmed creates the tasks, rescheduled moves them, cancelled cancels them', async () => {
    const bookings = port();
    const pairs = createBookingHandlers({ bookings, notifier: notifier().n });
    const handler = (type: string) => pairs.find((p) => p.type === type)?.handler;
    await handler('booking.confirmed')?.run(event('booking.confirmed', 'e1'), ctx);
    await handler('booking.rescheduled')?.run(event('booking.rescheduled', 'e2'), ctx);
    await handler('booking.cancelled')?.run(event('booking.cancelled', 'e3'), ctx);
    expect(bookings.log).toEqual(['create:e1', 'move:e2', 'cancel:e3']);
  });

  it('passes the event id to the database each time, so a retry is the same call', async () => {
    const bookings = port();
    const create = createBookingHandlers({ bookings, notifier: notifier().n })[0]?.handler;
    await create?.run(event('booking.confirmed', 'same'), ctx);
    await create?.run(event('booking.confirmed', 'same'), ctx);
    expect(bookings.log).toEqual(['create:same', 'create:same']);
  });

  it('lets a database failure fail the event, so it is retried', async () => {
    const bookings = port({
      createTasks: async () => {
        throw new Error('create_booking_tasks failed (XX000)');
      },
    });
    const create = createBookingHandlers({ bookings, notifier: notifier().n })[0]?.handler;
    await expect(create?.run(event('booking.confirmed'), ctx)).rejects.toThrow(
      /create_booking_tasks/,
    );
  });
});

describe('coverage gap notification', () => {
  const recipients: CoverageRecipient[] = [
    { personId: 'sched', reason: 'scheduler' },
    { personId: 'admin', reason: 'facility_admin' },
    { personId: 'sched', reason: 'scheduler' },
  ];

  it('names the place and the time, with no title, contact or note', async () => {
    const { sent, n } = notifier();
    const handler = createCoverageNotifyHandler({
      bookings: port({ coverageRecipients: async () => recipients }),
      notifier: n,
    });
    await handler.run(event('booking.coverage_gap'), ctx);
    expect(sent).toHaveLength(2);
    for (const note of sent) {
      expect(note.title).toBe('Needs staff: Court A at Lakeside, Fri Dec 11, 6:00 PM to 7:00 PM');
      expect(note.body).toBeNull();
      expect(note.kind).toBe('coverage_gap');
      expect(JSON.stringify(note)).not.toMatch(/SECRET/);
    }
  });

  it('sends schedulers to the staff schedule and facility admins to the facility page, each person once', async () => {
    const { sent, n } = notifier();
    const handler = createCoverageNotifyHandler({
      bookings: port({ coverageRecipients: async () => recipients }),
      notifier: n,
    });
    await handler.run(event('booking.coverage_gap'), ctx);
    const byLink = Object.fromEntries(sent.map((s) => [s.linkPath, s.personIds]));
    expect(byLink).toEqual({
      '/app/admin/schedule?location=loc-1': ['sched'],
      '/app/admin/facility?location=loc-1': ['admin'],
    });
  });

  it('creates nothing new when the event is run again', async () => {
    const { seen, n } = notifier();
    const handler = createCoverageNotifyHandler({
      bookings: port({ coverageRecipients: async () => recipients }),
      notifier: n,
    });
    await handler.run(event('booking.coverage_gap', 'gap-1'), ctx);
    await handler.run(event('booking.coverage_gap', 'gap-1'), ctx);
    expect(seen.size).toBe(2);
  });

  it('tells nobody once the gap is covered, moved or cancelled', async () => {
    const { sent, n } = notifier();
    const handler = createCoverageNotifyHandler({ bookings: port(), notifier: n });
    await handler.run(event('booking.coverage_gap'), ctx);
    expect(sent).toEqual([]);
  });

  it('falls back to a generic title without a booking', async () => {
    const { sent, n } = notifier();
    const handler = createCoverageNotifyHandler({
      bookings: port({ coverageRecipients: async () => recipients, booking: async () => null }),
      notifier: n,
    });
    await handler.run(event('booking.coverage_gap'), ctx);
    expect(sent[0]?.title).toBe(COVERAGE_TITLE);
    expect(coverageTitle(null)).toBe(COVERAGE_TITLE);
    expect(coverageTitle({ ...PLACE, spaceName: ' ', locationName: ' ' })).toBe(COVERAGE_TITLE);
  });

  it('shows the time in the zone of the location and clips a long name', () => {
    expect(coverageTitle({ ...PLACE, timezone: 'America/Los_Angeles' })).toBe(
      'Needs staff: Court A at Lakeside, Fri Dec 11, 3:00 PM to 4:00 PM',
    );
    expect(coverageTitle({ ...PLACE, spaceName: 'x'.repeat(300) }).length).toBeLessThanOrEqual(120);
    expect(coverageLink('scheduler', 'l')).toBe('/app/admin/schedule?location=l');
    expect(coverageLink('facility_admin', 'l')).toBe('/app/admin/facility?location=l');
  });

  it('uses the event location when the database has no booking', async () => {
    const { sent, n } = notifier();
    const handler = createCoverageNotifyHandler({
      bookings: port({
        coverageRecipients: async () => [{ personId: 'a', reason: 'scheduler' }],
        booking: async () => null,
      }),
      notifier: n,
    });
    await handler.run(event('booking.coverage_gap'), ctx);
    expect(sent[0]?.linkPath).toBe('/app/admin/schedule?location=loc-1');
  });
});
