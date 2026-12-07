import { describe, expect, it } from 'vitest';
import type { FormField } from '@/domains/forms';
import { buildAnswersSchema } from '@/domains/forms';
import {
  answerName,
  answersFromForm,
  canFillIn,
  failedItemLabels,
  formatRunTime,
  runTiming,
} from './logic';

const NOW = new Date('2026-12-07T15:00:00Z');

describe('runTiming', () => {
  const run = (
    over: Partial<{ status: string; opens_at: string | null; due_at: string | null }>,
  ) => ({
    status: 'open',
    opens_at: '2026-12-07T14:00:00Z',
    due_at: '2026-12-07T16:00:00Z',
    ...over,
  });
  it('is open between the opening and the due time', () => {
    expect(runTiming(run({}), NOW)).toBe('open');
    expect(runTiming(run({ opens_at: '2026-12-07T15:00:00Z' }), NOW)).toBe('open');
    expect(runTiming(run({ due_at: '2026-12-07T15:00:00Z' }), NOW)).toBe('open');
  });
  it('is upcoming before it opens', () => {
    expect(runTiming(run({ opens_at: '2026-12-07T15:00:01Z' }), NOW)).toBe('upcoming');
  });
  it('is late for 60 minutes after the due time, then past due', () => {
    expect(runTiming(run({ due_at: '2026-12-07T14:59:59Z' }), NOW)).toBe('late');
    expect(runTiming(run({ due_at: '2026-12-07T14:00:00Z' }), NOW)).toBe('late');
    expect(runTiming(run({ due_at: '2026-12-07T13:59:59Z' }), NOW)).toBe('past_due');
  });
  it('can be filled in when open or late, never otherwise', () => {
    expect(canFillIn('open')).toBe(true);
    expect(canFillIn('late')).toBe(true);
    for (const t of ['upcoming', 'past_due', 'done', 'missed'] as const) {
      expect(canFillIn(t)).toBe(false);
    }
  });
  it('follows the status once it is done or missed', () => {
    expect(runTiming(run({ status: 'completed' }), NOW)).toBe('done');
    expect(runTiming(run({ status: 'missed' }), NOW)).toBe('missed');
  });
});

describe('answersFromForm', () => {
  const fields = [
    { key: 'txt', label: 'Text', type: 'text' },
    { key: 'num', label: 'Number', type: 'number' },
    { key: 'yn', label: 'Yes no', type: 'yes_no' },
    { key: 'pf', label: 'Pass fail', type: 'pass_fail' },
    { key: 'one', label: 'One', type: 'choice', options: ['a', 'b'] },
    { key: 'many', label: 'Many', type: 'multi_choice', options: ['a', 'b'] },
    { key: 'day', label: 'Day', type: 'date' },
  ] as FormField[];
  const data = (entries: [string, string][]) => {
    const f = new FormData();
    for (const [k, v] of entries) f.append(k, v);
    return f;
  };

  it('turns what the browser sends into typed answers that validate', () => {
    const answers = answersFromForm(
      fields,
      data([
        [answerName('txt'), 'hello'],
        [answerName('num'), '4.5'],
        [answerName('yn'), 'yes'],
        [answerName('pf'), 'fail'],
        [answerName('one'), 'b'],
        [answerName('many'), 'a'],
        [answerName('many'), 'b'],
        [answerName('day'), '2026-12-07'],
      ]),
    );
    expect(answers).toEqual({
      txt: 'hello',
      num: 4.5,
      yn: true,
      pf: 'fail',
      one: 'b',
      many: ['a', 'b'],
      day: '2026-12-07',
    });
    expect(buildAnswersSchema(fields).safeParse(answers).success).toBe(true);
  });

  it('leaves untouched fields blank, and a number that is not a number as text', () => {
    const answers = answersFromForm(fields, data([[answerName('num'), 'abc']]));
    expect(answers).toMatchObject({ txt: '', num: 'abc', yn: null, pf: '', many: [] });
    expect(buildAnswersSchema(fields).safeParse(answers).success).toBe(false);
    const blank = answersFromForm(fields, data([[answerName('num'), '  ']]));
    expect(blank.num).toBeNull();
    expect(buildAnswersSchema(fields).safeParse(blank).success).toBe(true);
  });

  it('ignores anything that is not a field of the form', () => {
    const answers = answersFromForm(
      fields,
      data([
        ['a_other', 'x'],
        ['confirm', 'yes'],
      ]),
    );
    expect(Object.keys(answers).sort()).toEqual(['day', 'many', 'num', 'one', 'pf', 'txt', 'yn']);
  });

  it('names failed items by their labels', () => {
    expect(failedItemLabels(fields, ['pf', 'gone'])).toEqual(['Pass fail', 'gone']);
  });
});

describe('formatRunTime', () => {
  it('shows the time in the zone given, so two locations differ', () => {
    expect(formatRunTime('2026-12-07T15:00:00Z', 'America/New_York')).toBe('Mon 10:00 AM');
    expect(formatRunTime('2026-12-07T15:00:00Z', 'America/Los_Angeles')).toBe('Mon 7:00 AM');
  });
  it('keeps the local clock across the daylight saving change', () => {
    expect(formatRunTime('2027-03-14T13:00:00Z', 'America/New_York')).toBe('Sun 9:00 AM');
    expect(formatRunTime('2027-03-13T14:00:00Z', 'America/New_York')).toBe('Sat 9:00 AM');
  });
  it('shows nothing for no time or a bad zone', () => {
    expect(formatRunTime(null, 'UTC')).toBe('');
    expect(formatRunTime('nope', 'UTC')).toBe('');
    expect(formatRunTime('2026-12-07T15:00:00Z', 'Mars/Base')).toBe('');
  });
});
