import { describe, expect, it } from 'vitest';
import type { HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import {
  CHECKLIST_MISSED_HANDLER_NAME,
  CHECKLIST_MISSED_KIND,
  NOTIFY_CHUNK,
  OUT_OF_RANGE_HANDLER_NAME,
  OUT_OF_RANGE_KIND,
  OUT_OF_RANGE_TITLE,
  READINGS_EVENT_TYPES,
  READING_MISSED_HANDLER_NAME,
  READING_MISSED_KIND,
  checklistMissedTitle,
  createReadingsHandlers,
  outOfRangeTitle,
  readingMissedTitle,
  readingsLink,
} from './handlers';
import type { ReadingPlace, ReadingRecipient, ReadingsNotifier, ReadingsPort } from './types';

const ctx: HandlerContext = { checkpoint: async () => {} };
type Note = Parameters<ReadingsNotifier['createNotifications']>[0];

const OUT: ReadingPlace = {
  kind: 'out_of_range',
  locationId: 'loc-1',
  locationName: 'Lakeside',
  timezone: 'America/New_York',
  subjectName: 'Pool free chlorine',
  at: '2026-06-11T02:30:00Z', // 10:30 PM on June 10 in New York
};

function event(type: string, over: Partial<OutboxEvent> = {}): OutboxEvent {
  return {
    id: 'ev1',
    organizationId: 'org-1',
    locationId: 'loc-1',
    type,
    schemaVersion: 1,
    entityTable: 'readings',
    entityId: 'r1',
    payload: {},
    correlationId: 'c1',
    attempts: 1,
    ...over,
  };
}

function setup(recipients: ReadingRecipient[], place: ReadingPlace | null) {
  const notes: Note[] = [];
  // The database is idempotent on (event, person, kind): count what is new.
  const sent = new Set<string>();
  const notifier: ReadingsNotifier = {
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
  let placeCalls = 0;
  const port: ReadingsPort = {
    flagMissed: async () => 0,
    recipients: async () => recipients,
    place: async () => {
      placeCalls++;
      return place;
    },
  };
  const handlers = createReadingsHandlers({ readings: port, notifier });
  const run = (type: string) =>
    handlers.find((h) => h.type === type)!.handler.run(event(type), ctx);
  return { notes, sent, handlers, run, placeCalls: () => placeCalls };
}

describe('readings handlers', () => {
  it('registers one handler per event type with fixed ledger names', () => {
    const { handlers } = setup([], null);
    expect(handlers.map((h) => h.type)).toEqual([...READINGS_EVENT_TYPES]);
    expect(handlers.map((h) => h.handler.name)).toEqual([
      OUT_OF_RANGE_HANDLER_NAME,
      READING_MISSED_HANDLER_NAME,
      CHECKLIST_MISSED_HANDLER_NAME,
    ]);
  });

  it('one out-of-range event makes exactly one notification per admin, and a re-run adds none', async () => {
    const { notes, sent, run } = setup(
      [
        { personId: 'p1', reason: 'readings_admin' },
        { personId: 'p2', reason: 'readings_admin' },
        { personId: 'p1', reason: 'readings_admin' },
      ],
      OUT,
    );
    await run('reading.out_of_range');
    expect(sent.size).toBe(2);
    expect(notes).toHaveLength(1);
    expect(notes[0]).toMatchObject({
      eventId: 'ev1',
      personIds: ['p1', 'p2'],
      kind: OUT_OF_RANGE_KIND,
      title: 'Out of range: Pool free chlorine, Lakeside, Wed, Jun 10, 10:30 PM',
      body: null,
      linkPath: '/app/admin/readings?location=loc-1&date=2026-06-10',
    });
    await run('reading.out_of_range');
    expect(sent.size).toBe(2);
  });

  it('sends nothing when nobody is to be told (a late reading covered the slot)', async () => {
    const { notes, run, placeCalls } = setup([], { ...OUT, kind: 'missed' });
    await run('reading.missed');
    expect(notes).toHaveLength(0);
    expect(placeCalls()).toBe(0);
  });

  it('uses each kind for missed readings and missed checklists', async () => {
    const r = setup([{ personId: 'p1', reason: 'readings_admin' }], { ...OUT, kind: 'missed' });
    await r.run('reading.missed');
    expect(r.notes[0]?.kind).toBe(READING_MISSED_KIND);
    expect(r.notes[0]?.title).toMatch(/^Missed reading: Pool free chlorine, Lakeside, /);
    const c = setup([{ personId: 'p9', reason: 'checklists_admin' }], {
      ...OUT,
      kind: 'checklist_missed',
      subjectName: 'Opening checks',
    });
    await c.run('checklist.missed');
    expect(c.notes[0]?.kind).toBe(CHECKLIST_MISSED_KIND);
    expect(c.notes[0]?.title).toMatch(/^Missed checklist: Opening checks, Lakeside, /);
  });

  it('sends in chunks for a large location', async () => {
    const many = Array.from({ length: NOTIFY_CHUNK + 5 }, (_, i) => ({
      personId: `p${i}`,
      reason: 'readings_admin',
    }));
    const { notes, sent, run } = setup(many, OUT);
    await run('reading.out_of_range');
    expect(notes.map((n) => n.personIds.length)).toEqual([NOTIFY_CHUNK, 5]);
    expect(sent.size).toBe(NOTIFY_CHUNK + 5);
  });
});

describe('titles and links', () => {
  it('never names a value, a note or a person, and falls back without a place', () => {
    expect(outOfRangeTitle(null)).toBe(OUT_OF_RANGE_TITLE);
    expect(readingMissedTitle(null)).toBe('A reading was missed');
    expect(checklistMissedTitle(null)).toBe('A checklist was missed');
    const title = outOfRangeTitle(OUT);
    expect(title).not.toMatch(/\d+\.\d/);
  });

  it('clips a long title to 120 characters', () => {
    expect(outOfRangeTitle({ ...OUT, subjectName: 'x'.repeat(200) }).length).toBeLessThanOrEqual(
      120,
    );
  });

  it('links to the location and its local day, or the plain screen', () => {
    expect(readingsLink(null, null)).toBe('/app/admin/readings');
    expect(readingsLink(null, 'loc-2')).toBe('/app/admin/readings?location=loc-2');
    expect(readingsLink(OUT, 'other')).toBe('/app/admin/readings?location=loc-1&date=2026-06-10');
  });
});
