import { describe, expect, it } from 'vitest';
import { readingFromForm, readingTypeFromForm, type FormLike } from './form';

function form(fields: Record<string, string | string[]>): FormLike {
  return {
    get: (n) => {
      const v = fields[n];
      return v === undefined ? null : Array.isArray(v) ? (v[0] ?? null) : v;
    },
    getAll: (n) => {
      const v = fields[n];
      return v === undefined ? [] : Array.isArray(v) ? v : [v];
    },
  };
}

const IDS = { locationId: 'loc', readingTypeId: null, spaceId: null };
const NY = 'America/New_York';

describe('readingTypeFromForm', () => {
  it('keeps only the fields of the chosen schedule', () => {
    const fields = {
      name: 'Cooler',
      unit: '°F',
      min_value: '',
      max_value: '41',
      decimals: '0',
      times: '8:00, 14:00',
      every_minutes: '240',
      window_start: '08:00',
      window_end: '20:00',
      days: ['1', '2'],
      grace_minutes: '30',
    };
    expect(readingTypeFromForm(form({ ...fields, schedule_kind: 'times' }), IDS)).toMatchObject({
      min_value: null,
      max_value: 41,
      times: ['08:00', '14:00'],
      every_minutes: null,
      window_start: null,
      days: [1, 2],
    });
    expect(readingTypeFromForm(form({ ...fields, schedule_kind: 'every' }), IDS)).toMatchObject({
      times: null,
      every_minutes: 240,
      window_start: '08:00',
      window_end: '20:00',
    });
    expect(readingTypeFromForm(form({ ...fields, schedule_kind: 'none' }), IDS)).toMatchObject({
      times: null,
      every_minutes: null,
      days: null,
    });
  });

  it('keeps junk numbers as NaN for the schema to refuse, and a blank unit as none', () => {
    const r = readingTypeFromForm(
      form({ name: 'x', unit: ' ', min_value: 'low', schedule_kind: 'none' }),
      IDS,
    );
    expect(r.unit).toBeNull();
    expect(r.min_value).toBeNaN();
    expect(r.grace_minutes).toBe(30);
  });
});

describe('readingFromForm', () => {
  // 2026-07-01 00:10 in New York.
  const ctx = {
    nowMs: Date.parse('2026-07-01T04:10:00Z'),
    timeZone: NY,
    today: '2026-07-01',
    yesterday: '2026-06-30',
  };

  it('is now (no time) unless an earlier time is given', () => {
    const r = readingFromForm(
      form({ reading_type_id: ' t ', value: '7,4', client_submission_id: 's', action_note: '  ' }),
      ctx,
    );
    expect(r).toEqual({
      reading_type_id: 't',
      value: 7.4,
      client_submission_id: 's',
      taken_at: null,
      action_note: null,
      corrects_reading_id: null,
    });
  });

  it('reads a time later than now as yesterday, so 23:50 entered at 00:10 works', () => {
    const late = readingFromForm(form({ taken_time: '23:50' }), ctx);
    expect(late.taken_at).toBe('2026-07-01T03:50:00.000Z');
    const early = readingFromForm(form({ taken_time: '00:05' }), ctx);
    expect(early.taken_at).toBe('2026-07-01T04:05:00.000Z');
  });

  it('marks a time that is not a time as invalid', () => {
    expect(readingFromForm(form({ taken_time: 'soon' }), ctx).taken_at).toBe('invalid');
  });
});
