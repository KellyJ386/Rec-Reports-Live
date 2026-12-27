import { describe, expect, it } from 'vitest';
import { emptyAttention } from '@/domains/organizations';
import { CSV_BOM } from '@/lib/csv';
import { ATTENTION_FIELDS, attentionHref, attentionItems, visibleFields } from './attention';
import {
  COULD_NOT_LOAD,
  attentionCards,
  attentionViewSchema,
  compareCsv,
  compareSheet,
  compareTable,
  mapLimited,
  type LocationAttention,
} from './attention-compare';

const A = '11111111-1111-4111-8111-111111111111';
const B = '22222222-2222-4222-8222-222222222222';
const C = '33333333-3333-4333-8333-333333333333';

const list: LocationAttention[] = [
  {
    id: A,
    name: 'Arena',
    attention: { ...emptyAttention(), overdue_tasks: 3, no_shows_today: 0 },
    error: null,
  },
  {
    id: B,
    name: '=Pool, "North"',
    attention: { ...emptyAttention(), overdue_tasks: 1, accidents_waiting: 2 },
    error: null,
  },
  { id: C, name: 'Gym', attention: null, error: 'Not allowed.' },
];

describe('shared labels and links', () => {
  it('has one field per count, with the same labels and links as the admin home', () => {
    expect(ATTENTION_FIELDS).toHaveLength(Object.keys(emptyAttention()).length);
    const all = Object.fromEntries(Object.keys(emptyAttention()).map((k) => [k, 1]));
    const items = attentionItems(all as never, A);
    expect(items.map((i) => ({ key: i.key, label: i.label }))).toEqual(ATTENTION_FIELDS);
    for (const i of items) expect(attentionHref(i.key, A)).toBe(i.href);
    expect(attentionHref('overdue_work_orders', B)).toBe(
      `/app/admin/maintenance?tab=orders&overdue=1&location=${B}`,
    );
  });

  it('shows a column only for a count visible at one location at least', () => {
    expect(visibleFields([null, emptyAttention()])).toEqual([]);
    expect(visibleFields(list.map((l) => l.attention)).map((f) => f.key)).toEqual([
      'accidents_waiting',
      'no_shows_today',
      'overdue_tasks',
    ]);
  });
});

describe('compareTable', () => {
  it('keeps null as null (blank), keeps zero, and marks a failed location', () => {
    const t = compareTable(list);
    expect(t.columns.map((c) => c.key)).toEqual([
      'accidents_waiting',
      'no_shows_today',
      'overdue_tasks',
    ]);
    expect(t.rows.map((r) => r.cells)).toEqual([
      [null, 0, 3],
      [2, null, 1],
      [null, null, null],
    ]);
    expect(t.rows[2]?.error).toBe('Not allowed.');
  });
});

describe('attentionCards', () => {
  it('hides null counts on each card and links with the location', () => {
    const cards = attentionCards(list);
    expect(cards[0]?.items.map((i) => [i.key, i.count])).toEqual([
      ['no_shows_today', 0],
      ['overdue_tasks', 3],
    ]);
    expect(cards[0]?.items[1]?.href).toBe(`/app/admin/tasks?location=${A}`);
    expect(cards[2]?.items).toEqual([]);
    expect(cards[2]?.error).toBe('Not allowed.');
  });
});

describe('compareCsv', () => {
  it('writes the BOM, header, quoted and defused names, blanks for null and a note for failures', () => {
    const csv = compareCsv(compareTable(list));
    expect(csv).toBe(
      CSV_BOM +
        'Location,Accident reports waiting for review,No-shows today,Overdue tasks,Note\r\n' +
        'Arena,,0,3,\r\n' +
        `"'=Pool, ""North""",2,,1,\r\n` +
        `Gym,,,,${COULD_NOT_LOAD}\r\n`,
    );
  });

  it('holds no ids and no text beyond names and labels', () => {
    const csv = compareCsv(compareTable(list));
    expect(csv).not.toContain(A);
    expect(csv).not.toContain('Not allowed.');
  });
});

describe('compareSheet', () => {
  it('has the CSV columns with number cells, and null (never 0) for a hidden count', () => {
    const sheet = compareSheet(compareTable(list));
    expect(sheet.columns.map((c) => c.label)).toEqual([
      'Location',
      'Accident reports waiting for review',
      'No-shows today',
      'Overdue tasks',
      'Note',
    ]);
    expect(sheet.columns.map((c) => c.type)).toEqual([
      'text',
      'number',
      'number',
      'number',
      'text',
    ]);
    const values = sheet.rows.map((r) => sheet.columns.map((c) => r[c.key]));
    expect(values[0]).toEqual(['Arena', null, 0, 3, null]);
    expect(values[2]).toEqual(['Gym', null, null, null, COULD_NOT_LOAD]);
  });
});

describe('attentionViewSchema', () => {
  it('accepts cards and compare, anything else is cards', () => {
    expect(attentionViewSchema.parse({ view: 'compare' }).view).toBe('compare');
    expect(attentionViewSchema.parse({ view: undefined }).view).toBe('cards');
    expect(attentionViewSchema.parse({ view: 'x<script>' }).view).toBe('cards');
  });
});

describe('mapLimited', () => {
  it('keeps the order and never runs more than the limit at once', async () => {
    let running = 0;
    let peak = 0;
    const out = await mapLimited([1, 2, 3, 4, 5, 6, 7], 3, async (n) => {
      running++;
      peak = Math.max(peak, running);
      await new Promise((r) => setTimeout(r, 7 - n));
      running--;
      return n * 10;
    });
    expect(out).toEqual([10, 20, 30, 40, 50, 60, 70]);
    expect(peak).toBeLessThanOrEqual(3);
    expect(await mapLimited([], 3, async (n: number) => n)).toEqual([]);
  });
});
