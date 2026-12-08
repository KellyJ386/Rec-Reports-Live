import { describe, expect, it } from 'vitest';
import type { HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import {
  ADMIN_OPEN_TITLE,
  MISSED_CLOCK_OUT_HANDLER_NAME,
  NO_SHOW_HANDLER_NAME,
  NO_SHOW_TITLE,
  OWN_PUNCH_TITLE,
  TIME_CLOCK_EVENT_TYPES,
  createTimeClockHandlers,
  missedClockOutTitle,
  noShowTitle,
  timeClockLink,
} from './handlers';
import type { TimeClockNotifier, TimeClockPlace, TimeClockPort, TimeClockRecipient } from './types';

const ctx: HandlerContext = { checkpoint: async () => {} };
type Note = Parameters<TimeClockNotifier['createNotifications']>[0];

const NO_SHOW: TimeClockPlace = {
  kind: 'no_show',
  locationId: 'loc-1',
  locationName: 'Lakeside',
  timezone: 'America/New_York',
  shiftId: 's1',
  punchId: null,
  startsAt: '2026-06-11T02:30:00Z', // 10:30 PM on June 10 in New York
};
const OPEN: TimeClockPlace = {
  kind: 'missed_clock_out',
  locationId: 'loc-1',
  locationName: 'Lakeside',
  timezone: 'America/New_York',
  shiftId: null,
  punchId: 'p1',
  startsAt: '2026-06-10T13:05:00Z',
};

function event(type: string, over: Partial<OutboxEvent> = {}): OutboxEvent {
  return {
    id: 'ev1',
    organizationId: 'org-1',
    locationId: 'loc-1',
    type,
    schemaVersion: 1,
    entityTable: type === 'shift.no_show' ? 'shifts' : 'time_punches',
    entityId: type === 'shift.no_show' ? 's1' : 'p1',
    payload: {},
    correlationId: 'c1',
    attempts: 1,
    ...over,
  };
}

function setup(recipients: TimeClockRecipient[], place: TimeClockPlace | null) {
  const notes: Note[] = [];
  // The database is idempotent on (event, person, kind): count what is new.
  const sent = new Set<string>();
  const notifier: TimeClockNotifier = {
    createNotifications: async (input) => {
      notes.push(input);
      let n = 0;
      for (const p of input.personIds) {
        const key = `${input.eventId}:${p}:${input.kind}`;
        if (!sent.has(key)) {
          sent.add(key);
          n++;
        }
      }
      return n;
    },
  };
  const port: TimeClockPort = {
    flagExceptions: async () => 0,
    recipients: async () => recipients,
    place: async () => place,
  };
  const handlers = createTimeClockHandlers({ timeClock: port, notifier });
  const run = (type: string) =>
    handlers.find((h) => h.type === type)!.handler.run(event(type), ctx);
  return { notes, sent, run, handlers };
}

describe('time clock handlers', () => {
  it('registers one named handler per event type', () => {
    const { handlers } = setup([], null);
    expect(handlers.map((h) => [h.type, h.handler.name])).toEqual([
      ['shift.no_show', NO_SHOW_HANDLER_NAME],
      ['time_punch.missed_clock_out', MISSED_CLOCK_OUT_HANDLER_NAME],
    ]);
    expect([...TIME_CLOCK_EVENT_TYPES]).toEqual(handlers.map((h) => h.type));
  });

  it('a no-show tells the admins once each, with the place and local time, never a name', async () => {
    const { notes, run } = setup(
      [
        { personId: 'a1', reason: 'no_show' },
        { personId: 'a2', reason: 'no_show' },
        { personId: 'a1', reason: 'no_show' },
      ],
      NO_SHOW,
    );
    await run('shift.no_show');
    expect(notes).toEqual([
      {
        eventId: 'ev1',
        personIds: ['a1', 'a2'],
        kind: 'shift_no_show',
        title: 'No-show at Lakeside: shift at Wed, Jun 10, 10:30 PM',
        body: null,
        linkPath: '/app/admin/time?date=2026-06-10&location=loc-1',
      },
    ]);
  });

  it('a missed clock-out tells the person and the admins with their own titles and links', async () => {
    const { notes, run } = setup(
      [
        { personId: 'me', reason: 'own_punch' },
        { personId: 'a1', reason: 'time_clock_admin' },
      ],
      OPEN,
    );
    await run('time_punch.missed_clock_out');
    expect(notes.map((n) => [n.personIds, n.kind, n.title, n.linkPath, n.body])).toEqual([
      [
        ['me'],
        'missed_clock_out',
        'You are still clocked in at Lakeside (since Wed, Jun 10, 9:05 AM)',
        '/app/time',
        null,
      ],
      [
        ['a1'],
        'missed_clock_out',
        'Someone is still clocked in at Lakeside (since Wed, Jun 10, 9:05 AM)',
        '/app/admin/time?view=open&location=loc-1',
        null,
      ],
    ]);
  });

  it('sends nothing when the database names nobody (clocked in or out since), and never reads the place', async () => {
    let asked = 0;
    const notes: Note[] = [];
    const handlers = createTimeClockHandlers({
      timeClock: {
        flagExceptions: async () => 0,
        recipients: async () => [],
        place: async () => (asked++, NO_SHOW),
      },
      notifier: { createNotifications: async (n) => (notes.push(n), 0) },
    });
    for (const h of handlers) await h.handler.run(event(h.type), ctx);
    expect(notes).toEqual([]);
    expect(asked).toBe(0);
  });

  it('is safe to run twice: the second run creates nothing new', async () => {
    const { sent, run } = setup([{ personId: 'a1', reason: 'no_show' }], NO_SHOW);
    await run('shift.no_show');
    await run('shift.no_show');
    expect([...sent]).toEqual(['ev1:a1:shift_no_show']);
  });

  it('falls back to plain titles without a place', async () => {
    const { notes, run } = setup([{ personId: 'a1', reason: 'no_show' }], null);
    await run('shift.no_show');
    expect(notes[0]?.title).toBe(NO_SHOW_TITLE);
    expect(notes[0]?.linkPath).toBe('/app/admin/time?location=loc-1');
  });
});

describe('titles and links', () => {
  it('no-show titles hold the place and time only', () => {
    expect(noShowTitle(null)).toBe(NO_SHOW_TITLE);
    expect(noShowTitle({ ...NO_SHOW, locationName: ' ' })).toBe(
      'No-show: shift at Wed, Jun 10, 10:30 PM',
    );
    expect(noShowTitle({ ...NO_SHOW, startsAt: 'nope' })).toBe('No-show at Lakeside');
    expect(noShowTitle({ ...NO_SHOW, locationName: 'x'.repeat(200) }).length).toBeLessThanOrEqual(
      120,
    );
  });

  it('missed clock-out titles differ for the person and the admins', () => {
    expect(missedClockOutTitle('own_punch', null)).toBe(OWN_PUNCH_TITLE);
    expect(missedClockOutTitle('time_clock_admin', null)).toBe(ADMIN_OPEN_TITLE);
    expect(missedClockOutTitle('time_clock_admin', { ...OPEN, locationName: '' })).toBe(
      'Someone is still clocked in (since Wed, Jun 10, 9:05 AM)',
    );
  });

  it('links lead to "My time" or the admin day view', () => {
    expect(timeClockLink('own_punch', { locationId: 'loc-1' })).toBe('/app/time');
    expect(timeClockLink('time_clock_admin', {})).toBe('/app/admin/time?view=open');
    expect(timeClockLink('no_show', { locationId: null })).toBe('/app/admin/time');
  });
});
