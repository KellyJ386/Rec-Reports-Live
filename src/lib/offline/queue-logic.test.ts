import { describe, expect, it } from 'vitest';
import {
  MAX_AGE_MS,
  MAX_ENTRIES,
  MAX_VALUE,
  QUEUE_KINDS,
  QUEUE_LABELS,
  SYNC_BATCH,
  applyResults,
  batchesToSend,
  draftLabel,
  enqueue,
  entriesFrom,
  isExpired,
  partyNumbers,
  syncBody,
  type QueueItem,
} from './queue-logic';

const ME = '11111111-1111-4111-8111-111111111111';
const OTHER = '22222222-2222-4222-8222-222222222222';
const ORG = '33333333-3333-4333-8333-333333333333';
const RUN = '44444444-4444-4444-8444-444444444444';

function item(id: string, extra: Partial<QueueItem> = {}): QueueItem {
  return {
    clientSubmissionId: id,
    owner: ME,
    orgId: ORG,
    kind: 'checklist',
    runId: RUN,
    label: 'Opening check',
    answers: [['a_temp', '4']],
    savedAt: 1000,
    status: 'waiting',
    message: null,
    ...extra,
  };
}

describe('entriesFrom', () => {
  it('keeps typed text, drops React action fields, the submission id and files', () => {
    const form = new FormData();
    form.append('$ACTION_ID_abc', 'x');
    form.append('$ACTION_REF_1', 'y');
    form.append('client_submission_id', 'z');
    form.append('a_temp', '4');
    form.append('a_multi', 'one');
    form.append('a_multi', 'two');
    form.append('photo', new Blob(['x']));
    expect(entriesFrom(form.entries())).toEqual([
      ['a_temp', '4'],
      ['a_multi', 'one'],
      ['a_multi', 'two'],
    ]);
  });

  it('cuts long values and stops at the entry limit', () => {
    const form = new FormData();
    form.append('a_long', 'x'.repeat(MAX_VALUE + 10));
    for (let i = 0; i < MAX_ENTRIES + 5; i++) form.append(`a_${i}`, 'v');
    const out = entriesFrom(form.entries());
    expect(out).toHaveLength(MAX_ENTRIES);
    expect(out[0]?.[1]).toHaveLength(MAX_VALUE);
  });
});

describe('enqueue', () => {
  it('adds a new item', () => {
    expect(enqueue([item('a')], item('b')).map((i) => i.clientSubmissionId)).toEqual(['a', 'b']);
  });

  it('replaces the item with the same submission id (a second Submit of one form)', () => {
    const next = enqueue([item('a'), item('b')], item('a', { answers: [['a_temp', '5']] }));
    expect(next).toHaveLength(2);
    expect(next.find((i) => i.clientSubmissionId === 'a')?.answers).toEqual([['a_temp', '5']]);
  });
});

describe('isExpired', () => {
  const now = 10 * MAX_AGE_MS;
  it('drops what is older than 7 days, keeps the rest', () => {
    expect(MAX_AGE_MS).toBe(7 * 24 * 60 * 60 * 1000);
    expect(isExpired(now - MAX_AGE_MS - 1, now)).toBe(true);
    expect(isExpired(now - MAX_AGE_MS, now)).toBe(false);
    expect(isExpired(now - 1000, now)).toBe(false);
  });
  it('drops something saved more than a day in the future (a wrong clock)', () => {
    expect(isExpired(now + 2 * 24 * 60 * 60 * 1000, now)).toBe(true);
  });
});

describe('batchesToSend', () => {
  it("sends only this person's waiting items, oldest first, in batches", () => {
    const items = [
      item('late', { savedAt: 3 }),
      item('early', { savedAt: 1 }),
      item('refused', { status: 'refused', message: 'no' }),
      item('theirs', { owner: OTHER }),
    ];
    expect(batchesToSend(items, ME).map((b) => b.map((i) => i.clientSubmissionId))).toEqual([
      ['early', 'late'],
    ]);
  });

  it('cuts at the batch size', () => {
    const many = Array.from({ length: SYNC_BATCH + 1 }, (_, i) => item(`i${i}`, { savedAt: i }));
    const batches = batchesToSend(many, ME);
    expect(batches.map((b) => b.length)).toEqual([SYNC_BATCH, 1]);
  });
});

const SENT = Date.parse('2026-12-20T11:00:00Z');

describe('syncBody', () => {
  it('builds the request items by kind', () => {
    const body = syncBody(
      ME,
      [
        item('c'),
        item('i', { kind: 'incident', runId: null, answers: [['summary', 'Wet floor']] }),
      ],
      SENT,
    );
    expect(body).toEqual({
      owner: ME,
      sent_at: '2026-12-20T11:00:00.000Z',
      items: [
        {
          kind: 'checklist',
          client_submission_id: 'c',
          org_id: ORG,
          run_id: RUN,
          answers: [['a_temp', '4']],
        },
        {
          kind: 'incident',
          client_submission_id: 'i',
          org_id: ORG,
          answers: [['summary', 'Wet floor']],
        },
      ],
    });
  });
});

describe('Phase 14 kinds', () => {
  const at = Date.parse('2026-12-20T10:15:00.000Z');

  it('builds log entry, headcount and problem report items; a headcount carries its time', () => {
    const body = syncBody(
      ME,
      [
        item('l', { kind: 'log_entry', runId: null, answers: [['body', 'Door sticks']] }),
        item('h', { kind: 'headcount', runId: null, savedAt: at, answers: [['count', '4']] }),
        item('p', { kind: 'problem_report', runId: null, answers: [['summary', 'Light out']] }),
      ],
      SENT,
    );
    expect(body.items).toEqual([
      {
        kind: 'log_entry',
        client_submission_id: 'l',
        org_id: ORG,
        answers: [['body', 'Door sticks']],
      },
      {
        kind: 'headcount',
        client_submission_id: 'h',
        org_id: ORG,
        counted_at: '2026-12-20T10:15:00.000Z',
        answers: [['count', '4']],
      },
      {
        kind: 'problem_report',
        client_submission_id: 'p',
        org_id: ORG,
        answers: [['summary', 'Light out']],
      },
    ]);
  });

  it('sends a reading and a found item with the time they were saved', () => {
    const body = syncBody(
      ME,
      [
        item('r', { kind: 'reading', runId: null, savedAt: at, answers: [['value', '7.4']] }),
        item('f', { kind: 'lost_item', runId: null, savedAt: at, answers: [['category', 'keys']] }),
      ],
      SENT,
    );
    expect(body.items.map((i) => [i.kind, 'saved_at' in i && i.saved_at])).toEqual([
      ['reading', '2026-12-20T10:15:00.000Z'],
      ['lost_item', '2026-12-20T10:15:00.000Z'],
    ]);
  });

  it('sends every known kind and leaves an unknown one alone', () => {
    const items = [
      ...QUEUE_KINDS.map((kind, n) => item(`k${n}`, { kind, savedAt: n })),
      item('x', { kind: 'accident' as QueueItem['kind'] }),
    ];
    expect(
      batchesToSend(items, ME)
        .flat()
        .map((i) => i.kind),
    ).toEqual([...QUEUE_KINDS]);
  });

  it('labels the new kinds with fixed words, never what was typed', () => {
    expect(Object.values(QUEUE_LABELS)).toEqual([
      'Log entry',
      'Headcount',
      'Problem report',
      'Reading',
      'Found item',
    ]);
  });
});

describe('applyResults', () => {
  it('removes ok and replayed, marks refused with the message, keeps retry and unanswered', () => {
    const items = [item('ok'), item('again'), item('no'), item('later'), item('silent')];
    const change = applyResults(items, [
      { client_submission_id: 'ok', status: 'ok', id: RUN },
      { client_submission_id: 'again', status: 'replayed', id: RUN },
      { client_submission_id: 'no', status: 'refused', message: 'This checklist is closed.' },
      { client_submission_id: 'later', status: 'retry', message: 'Try again.' },
      { client_submission_id: 'stranger', status: 'ok' },
    ]);
    expect(change.remove).toEqual(['ok', 'again']);
    expect(change.update).toEqual([
      { ...item('no'), status: 'refused', message: 'This checklist is closed.' },
    ]);
  });

  it('gives a refusal without a message a plain sentence', () => {
    const change = applyResults([item('no')], [{ client_submission_id: 'no', status: 'refused' }]);
    expect(change.update[0]?.message).toBe('This could not be sent.');
  });
});

describe('labels', () => {
  it('labels a draft by the start of its summary', () => {
    expect(draftLabel([['summary', '  Wet   floor by the door ']])).toBe('Wet floor by the door');
    expect(draftLabel([['summary', 'x'.repeat(80)]])).toHaveLength(60);
    expect(draftLabel([])).toBe('Incident report');
  });

  it('finds the witness rows of a saved form', () => {
    expect(
      partyNumbers([
        ['party_name_3', 'A'],
        ['party_role_3', 'witness'],
        ['party_name_1', 'B'],
        ['summary', 'x'],
      ]),
    ).toEqual([1, 3]);
  });
});
