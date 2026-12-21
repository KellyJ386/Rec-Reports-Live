import { describe, expect, it } from 'vitest';
import type { HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import {
  DOCUMENT_EXPIRY_FALLBACK,
  createDocumentExpiryHandlers,
  documentExpiryLink,
  documentExpiryTitle,
  type DocumentExpiryPlace,
  type DocumentNotifier,
} from './expiry';

const ctx: HandlerContext = { checkpoint: async () => {} };
type Note = Parameters<DocumentNotifier['createNotifications']>[0];

const PLACE: DocumentExpiryPlace = {
  documentId: 'd1',
  locationId: 'loc-1',
  title: 'Pool permit',
  categoryLabel: 'Permit',
  locationName: 'Lakeside',
  expiresOn: '2026-12-21',
  step: 1,
  daysLeft: 1,
};

const EVENT: OutboxEvent = {
  id: 'ev1',
  organizationId: 'org-1',
  locationId: 'loc-1',
  type: 'document.expiring',
  schemaVersion: 1,
  entityTable: 'documents',
  entityId: 'd1',
  payload: {},
  correlationId: 'c1',
  attempts: 1,
};

function setup(
  recipients: { personId: string; reason: string }[],
  place: DocumentExpiryPlace | null,
) {
  const notes: Note[] = [];
  const sent = new Set<string>();
  let placeReads = 0;
  const handlers = createDocumentExpiryHandlers({
    expiry: {
      emitReminders: async () => 0,
      recipients: async () => recipients,
      place: async () => (placeReads++, place),
    },
    notifier: {
      createNotifications: async (input) => {
        notes.push(input);
        for (const p of input.personIds) sent.add(`${input.eventId}:${p}:${input.kind}`);
        return input.personIds.length;
      },
    },
  });
  return {
    notes,
    sent,
    handlers,
    run: () => handlers[0]!.handler.run(EVENT, ctx),
    placeReads: () => placeReads,
  };
}

describe('document expiry handler', () => {
  it('tells each documents admin once, with the title, days and place', async () => {
    const { notes, run } = setup(
      [
        { personId: 'a1', reason: 'documents_admin' },
        { personId: 'a2', reason: 'documents_admin' },
        { personId: 'a1', reason: 'documents_admin' },
      ],
      PLACE,
    );
    await run();
    expect(notes).toEqual([
      {
        eventId: 'ev1',
        personIds: ['a1', 'a2'],
        kind: 'document_expiring',
        title: 'Pool permit expires tomorrow (Lakeside)',
        body: null,
        linkPath: '/app/admin/documents/d1',
      },
    ]);
  });

  it('sends nothing when nobody is named (archived, or the date changed)', async () => {
    const { notes, run, placeReads } = setup([], PLACE);
    await run();
    expect(notes).toEqual([]);
    expect(placeReads()).toBe(0);
  });

  it('is safe to run twice', async () => {
    const { sent, run } = setup([{ personId: 'a1', reason: 'documents_admin' }], PLACE);
    await run();
    await run();
    expect([...sent]).toEqual(['ev1:a1:document_expiring']);
  });
});

describe('document expiry titles', () => {
  it('falls back to the category, then a plain sentence', () => {
    expect(documentExpiryTitle({ ...PLACE, title: ' ', locationName: null, daysLeft: 0 })).toBe(
      'Permit expires today',
    );
    expect(documentExpiryTitle({ ...PLACE, title: '', categoryLabel: '' })).toBe(
      DOCUMENT_EXPIRY_FALLBACK,
    );
    expect(documentExpiryTitle(null)).toBe(DOCUMENT_EXPIRY_FALLBACK);
    expect(documentExpiryTitle({ ...PLACE, title: 'x'.repeat(300) }).length).toBeLessThanOrEqual(
      120,
    );
    expect(documentExpiryLink(null)).toBe('/app/admin/documents?view=expiring');
  });
});
