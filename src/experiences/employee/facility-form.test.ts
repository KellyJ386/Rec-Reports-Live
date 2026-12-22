import { describe, expect, it, vi } from 'vitest';

// The scheduling index reaches the public schedule service, whose anon client is server-only.
vi.mock('server-only', () => ({}));
import {
  blankToNull,
  parseDays,
  parseMinutes,
  readCommon,
  readId,
  readOneOff,
  readPublicTitle,
  readSearchRange,
  readWeekly,
  type Fields,
} from './facility-form';

function fields(values: Record<string, string | string[]>): Fields {
  return {
    get: (name) => {
      const v = values[name];
      return Array.isArray(v) ? (v[0] ?? '') : (v ?? '');
    },
    all: (name) => {
      const v = values[name];
      return Array.isArray(v) ? v : v === undefined ? [] : [v];
    },
  };
}

const TZ = 'America/New_York';

describe('parseMinutes and parseDays', () => {
  it('reads whole numbers, blank as the default, and refuses the rest', () => {
    expect(parseMinutes('15')).toBe(15);
    expect(parseMinutes(' 0 ')).toBe(0);
    expect(parseMinutes('')).toBe(0);
    expect(parseMinutes('', 60)).toBe(60);
    expect(Number.isNaN(parseMinutes('', Number.NaN))).toBe(true);
    for (const bad of ['-5', '1.5', '1e3', 'ten', '123456']) {
      expect(Number.isNaN(parseMinutes(bad)), bad).toBe(true);
    }
  });

  it('sorts and de-duplicates days and refuses a value that is not a day', () => {
    expect(parseDays(['3', '1', '3'])).toEqual([1, 3]);
    expect(parseDays([])).toEqual([]);
    expect(parseDays(['0'])).toBeNull();
    expect(parseDays(['8'])).toBeNull();
    expect(parseDays(['mon'])).toBeNull();
  });

  it('turns a blank box into none', () => {
    expect(blankToNull('  ')).toBeNull();
    expect(blankToNull(' Pat ')).toBe('Pat');
  });
});

describe('readCommon', () => {
  it('reads the shared fields, blank contact as none, the override box as a boolean', () => {
    const common = readCommon(
      fields({
        title: 'Youth practice',
        space_id: ' abc ',
        setup_minutes: '10',
        cleanup_minutes: '',
        contact_name: '',
        contact_note: ' Call first ',
        override: 'yes',
      }),
    );
    expect(common).toEqual({
      title: 'Youth practice',
      space_id: 'abc',
      setup_minutes: 10,
      cleanup_minutes: 0,
      contact_name: null,
      contact_note: 'Call first',
      override: true,
    });
    expect(readCommon(fields({})).override).toBe(false);
  });
});

describe('readOneOff', () => {
  it('turns local times into UTC in the zone of the location', () => {
    const r = readOneOff(fields({ start: '2026-12-11T18:00', end: '2026-12-11T19:30' }), TZ);
    expect(r).toEqual({
      ok: true,
      value: { start_at: '2026-12-11T23:00:00.000Z', end_at: '2026-12-12T00:30:00.000Z' },
    });
    const summer = readOneOff(fields({ start: '2026-07-11T18:00', end: '2026-07-11T19:00' }), TZ);
    expect(summer.ok && summer.value.start_at).toBe('2026-07-11T22:00:00.000Z');
  });

  it('says which time is missing or not real', () => {
    expect(readOneOff(fields({ end: '2026-12-11T19:00' }), TZ)).toEqual({
      ok: false,
      message: 'Enter when it starts.',
    });
    expect(readOneOff(fields({ start: '2026-12-11T18:00' }), TZ)).toEqual({
      ok: false,
      message: 'Enter when it ends.',
    });
    expect(readOneOff(fields({ start: '2026-02-30T18:00', end: '2026-02-30T19:00' }), TZ).ok).toBe(
      false,
    );
  });
});

describe('readWeekly', () => {
  const good = {
    day: ['3', '1'],
    start_time: '18:00',
    duration_minutes: '60',
    starts_on: '2026-12-14',
    ends_on: '2027-02-22',
  };

  it('reads days, a local time with seconds, the length and the dates', () => {
    expect(readWeekly(fields(good))).toEqual({
      ok: true,
      value: {
        days_of_week: [1, 3],
        start_time: '18:00:00',
        duration_minutes: 60,
        starts_on: '2026-12-14',
        ends_on: '2027-02-22',
        skip_conflicts: false,
      },
    });
    const skip = readWeekly(fields({ ...good, skip_conflicts: 'yes' }));
    expect(skip.ok && skip.value.skip_conflicts).toBe(true);
  });

  it('asks for days and a start time first', () => {
    expect(readWeekly(fields({ ...good, day: [] }))).toEqual({
      ok: false,
      message: 'Choose one or more days of the week.',
    });
    expect(readWeekly(fields({ ...good, day: ['9'] })).ok).toBe(false);
    expect(readWeekly(fields({ ...good, start_time: '' }))).toEqual({
      ok: false,
      message: 'Choose a start time.',
    });
  });

  it('leaves a bad length as NaN for the schema to refuse', () => {
    const r = readWeekly(fields({ ...good, duration_minutes: 'an hour' }));
    expect(r.ok && Number.isNaN(r.value.duration_minutes)).toBe(true);
  });
});

describe('readSearchRange and readId', () => {
  it('reads the window and the buffers of a free-space search', () => {
    const r = readSearchRange(
      fields({ start: '2026-12-11T18:00', end: '2026-12-11T19:00', setup_minutes: '15' }),
      TZ,
    );
    expect(r).toEqual({
      ok: true,
      value: {
        start_at: '2026-12-11T23:00:00.000Z',
        end_at: '2026-12-12T00:00:00.000Z',
        setup_minutes: 15,
        cleanup_minutes: 0,
      },
    });
    expect(readSearchRange(fields({}), TZ).ok).toBe(false);
  });

  it('reads an id or nothing', () => {
    expect(readId(fields({ id: '11111111-1111-4111-8111-111111111111' }), 'id')).toBe(
      '11111111-1111-4111-8111-111111111111',
    );
    expect(readId(fields({ id: 'nope' }), 'id')).toBeNull();
  });
});

describe('readPublicTitle', () => {
  it('blank is none, trimmed otherwise, refuses long names and card numbers', () => {
    expect(readPublicTitle(fields({}))).toEqual({ ok: true, value: null });
    expect(readPublicTitle(fields({ public_title: '  ' }))).toEqual({ ok: true, value: null });
    expect(readPublicTitle(fields({ public_title: ' Open gym ' }))).toEqual({
      ok: true,
      value: 'Open gym',
    });
    expect(readPublicTitle(fields({ public_title: 'x'.repeat(81) })).ok).toBe(false);
    expect(readPublicTitle(fields({ public_title: '4111 1111 1111 1111' })).ok).toBe(false);
  });
});
