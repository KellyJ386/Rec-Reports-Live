import { describe, expect, it } from 'vitest';
import type { HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import {
  ADMIN_QUALIFICATION_FALLBACK,
  OWN_QUALIFICATION_FALLBACK,
  QUALIFICATION_EXPIRY_HANDLER_NAME,
  createQualificationExpiryHandlers,
  qualificationExpiryLink,
  qualificationExpiryTitle,
  type QualificationExpiryPlace,
  type QualificationExpiryRecipient,
} from './qualification-expiry';
import type { StaffingNotifier } from './types';

const ctx: HandlerContext = { checkpoint: async () => {} };
type Note = Parameters<StaffingNotifier['createNotifications']>[0];

const PLACE: QualificationExpiryPlace = {
  personQualificationId: 'pq1',
  qualificationName: 'CPR',
  expiresOn: '2026-12-27',
  step: 7,
  daysLeft: 7,
};

const EVENT: OutboxEvent = {
  id: 'ev1',
  organizationId: 'org-1',
  locationId: null,
  type: 'qualification.expiring',
  schemaVersion: 1,
  entityTable: 'person_qualifications',
  entityId: 'pq1',
  payload: { step: 7 },
  correlationId: 'c1',
  attempts: 1,
};

function setup(recipients: QualificationExpiryRecipient[], place: QualificationExpiryPlace | null) {
  const notes: Note[] = [];
  const sent = new Set<string>();
  let placeReads = 0;
  const notifier: StaffingNotifier = {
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
  const handlers = createQualificationExpiryHandlers({
    expiry: {
      emitReminders: async () => 0,
      recipients: async () => recipients,
      place: async () => (placeReads++, place),
    },
    notifier,
  });
  const run = () => handlers[0]!.handler.run(EVENT, ctx);
  return { notes, sent, run, handlers, placeReads: () => placeReads };
}

describe('qualification expiry handler', () => {
  it('registers one named handler for qualification.expiring', () => {
    const { handlers } = setup([], null);
    expect(handlers.map((h) => [h.type, h.handler.name])).toEqual([
      ['qualification.expiring', QUALIFICATION_EXPIRY_HANDLER_NAME],
    ]);
  });

  it('tells the person and the admins with their own titles and links, never a name', async () => {
    const { notes, run } = setup(
      [
        { personId: 'me', reason: 'own' },
        { personId: 'a1', reason: 'certifications_admin' },
        { personId: 'a2', reason: 'certifications_admin' },
        { personId: 'a1', reason: 'certifications_admin' },
      ],
      PLACE,
    );
    await run();
    expect(notes).toEqual([
      {
        eventId: 'ev1',
        personIds: ['me'],
        kind: 'qualification_expiring',
        title: 'Your CPR expires in 7 days',
        body: null,
        linkPath: '/app',
      },
      {
        eventId: 'ev1',
        personIds: ['a1', 'a2'],
        kind: 'qualification_expiring',
        title: "Someone's CPR expires in 7 days",
        body: null,
        linkPath: '/app/admin/qualifications?view=expiring',
      },
    ]);
  });

  it('sends nothing (and reads no place) when the database names nobody, e.g. after a renewal', async () => {
    const { notes, run, placeReads } = setup([], PLACE);
    await run();
    expect(notes).toEqual([]);
    expect(placeReads()).toBe(0);
  });

  it('is safe to run twice', async () => {
    const { sent, run } = setup([{ personId: 'me', reason: 'own' }], PLACE);
    await run();
    await run();
    expect([...sent]).toEqual(['ev1:me:qualification_expiring']);
  });
});

describe('qualification expiry titles', () => {
  it('name the qualification and the days only', () => {
    expect(qualificationExpiryTitle('own', { ...PLACE, daysLeft: 0 })).toBe(
      'Your CPR expires today',
    );
    expect(qualificationExpiryTitle('own', { ...PLACE, daysLeft: 1 })).toBe(
      'Your CPR expires tomorrow',
    );
    expect(qualificationExpiryTitle('certifications_admin', { ...PLACE, daysLeft: -2 })).toBe(
      "Someone's CPR expired 2 days ago",
    );
    expect(qualificationExpiryTitle('own', null)).toBe(OWN_QUALIFICATION_FALLBACK);
    expect(
      qualificationExpiryTitle('certifications_admin', { ...PLACE, qualificationName: ' ' }),
    ).toBe(ADMIN_QUALIFICATION_FALLBACK);
    expect(
      qualificationExpiryTitle('own', { ...PLACE, qualificationName: 'x'.repeat(300) }).length,
    ).toBeLessThanOrEqual(120);
  });

  it('link the person home and the admins to the expiring view', () => {
    expect(qualificationExpiryLink('own')).toBe('/app');
    expect(qualificationExpiryLink('certifications_admin')).toBe(
      '/app/admin/qualifications?view=expiring',
    );
  });
});
