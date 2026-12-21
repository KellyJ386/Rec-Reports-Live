import { describe, expect, it } from 'vitest';
import type { HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import {
  IMPORT_ALERT_HANDLER_NAME,
  IMPORT_ALERT_KIND,
  IMPORT_ALERT_TITLE,
  IMPORT_EVENT_TYPES,
  NOTIFY_CHUNK,
  createImportHandlers,
  importAlertLink,
  importAlertTitle,
} from './handlers';
import type { ImportAlertNotifier, ImportAlertPlace, ImportAlertPort } from './types';

type Note = Parameters<ImportAlertNotifier['createNotifications']>[0];

const PLACE: ImportAlertPlace = {
  sourceId: 's1',
  locationId: 'loc-1',
  locationName: 'Lakeside Arena',
  sourceName: 'Town calendar',
};

function event(over: Partial<OutboxEvent> = {}): OutboxEvent {
  return {
    id: 'e1',
    organizationId: 'org',
    locationId: 'loc-1',
    type: 'schedule_import.failed',
    schemaVersion: 1,
    entityTable: 'schedule_import_sources',
    entityId: 's1',
    payload: { source_id: 's1', location_id: 'loc-1', run_id: 'r1', status: 'failed' },
    correlationId: 'c',
    attempts: 1,
    ...over,
  };
}

function setup(
  over: Partial<ImportAlertPort> = {},
  checkpoint: HandlerContext['checkpoint'] = async () => {},
) {
  const notes: Note[] = [];
  const notifier: ImportAlertNotifier = {
    createNotifications: async (n) => (notes.push(n), n.personIds.length),
  };
  const imports: ImportAlertPort = {
    recipients: async () => [
      { personId: 'p1', reason: 'facility_admin' },
      { personId: 'p2', reason: 'facility_admin' },
    ],
    place: async () => PLACE,
    ...over,
  };
  const handler = createImportHandlers({ imports, notifier })[0]!.handler;
  return { notes, run: (e: OutboxEvent = event()) => handler.run(e, { checkpoint }) };
}

describe('schedule import alert title and link', () => {
  it('names the location only', () => {
    expect(importAlertTitle(PLACE)).toBe('Schedule import needs attention (Lakeside Arena)');
    expect(importAlertTitle(PLACE)).not.toContain('Town calendar');
  });
  it('falls back to a nameless title', () => {
    expect(importAlertTitle(null)).toBe(IMPORT_ALERT_TITLE);
    expect(importAlertTitle({ ...PLACE, locationName: '  ' })).toBe(IMPORT_ALERT_TITLE);
  });
  it('links to the imports screen of the location', () => {
    expect(importAlertLink('loc-1')).toBe('/app/admin/facility/imports?location=loc-1');
    expect(importAlertLink(null)).toBe('/app/admin/facility/imports');
  });
});

describe('the schedule_import.failed handler', () => {
  it('registers one handler for the one event type', () => {
    const handlers = createImportHandlers({
      imports: { recipients: async () => [], place: async () => null },
      notifier: { createNotifications: async () => 0 },
    });
    expect(IMPORT_EVENT_TYPES).toEqual(['schedule_import.failed']);
    expect(handlers.map((h) => h.type)).toEqual(['schedule_import.failed']);
    expect(handlers[0]?.handler.name).toBe(IMPORT_ALERT_HANDLER_NAME);
  });

  it('notifies each admin once with the place-only title and no body', async () => {
    const { notes, run } = setup();
    await run();
    expect(notes).toEqual([
      {
        eventId: 'e1',
        personIds: ['p1', 'p2'],
        kind: IMPORT_ALERT_KIND,
        title: 'Schedule import needs attention (Lakeside Arena)',
        body: null,
        linkPath: '/app/admin/facility/imports?location=loc-1',
      },
    ]);
  });

  it('never puts the source name, an error or a link in the notification', async () => {
    const { notes, run } = setup();
    await run();
    const text = JSON.stringify(notes);
    expect(text).not.toContain('Town calendar');
    expect(text).not.toMatch(/https?:/);
    expect(text).not.toMatch(/failed to|error/i);
  });

  it('does nothing when the database names no recipient (the source works again, or is paused)', async () => {
    let placeAsked = false;
    const { notes, run } = setup({
      recipients: async () => [],
      place: async () => ((placeAsked = true), PLACE),
    });
    await run();
    expect(notes).toEqual([]);
    expect(placeAsked).toBe(false);
  });

  it('lists a person once however many rows name them', async () => {
    const { notes, run } = setup({
      recipients: async () => [
        { personId: 'p1', reason: 'facility_admin' },
        { personId: 'p1', reason: 'facility_admin' },
      ],
    });
    await run();
    expect(notes).toHaveLength(1);
    expect(notes[0]?.personIds).toEqual(['p1']);
  });

  it('falls back to a nameless title and the event location when the place is gone', async () => {
    const { notes, run } = setup({ place: async () => null });
    await run();
    expect(notes[0]?.title).toBe(IMPORT_ALERT_TITLE);
    expect(notes[0]?.linkPath).toBe('/app/admin/facility/imports?location=loc-1');
  });

  it('sends in chunks and checks the deadline before each', async () => {
    const people = Array.from({ length: NOTIFY_CHUNK + 1 }, (_, i) => ({
      personId: `p${i}`,
      reason: 'facility_admin',
    }));
    let checks = 0;
    const { notes, run } = setup({ recipients: async () => people }, async () => void checks++);
    await run();
    expect(notes.map((n) => n.personIds.length)).toEqual([NOTIFY_CHUNK, 1]);
    expect(checks).toBe(2);
  });

  it('is safe to run twice: the same event and people give the same notifications', async () => {
    const { notes, run } = setup();
    await run();
    await run();
    expect(notes).toHaveLength(2);
    expect(notes[0]).toEqual(notes[1]);
  });
});
