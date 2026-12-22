import { describe, expect, it } from 'vitest';
import {
  readingRecordSchema,
  readingTypeSaveSchema,
  readingTypeStatusSchema,
  startersApplySchema,
} from './schemas';

const LOC = '11111111-1111-4111-8111-111111111111';
const TYPE = '22222222-2222-4222-8222-222222222222';
const SUB = '33333333-3333-4333-8333-333333333333';

const base = {
  location_id: LOC,
  name: 'Pool free chlorine',
  unit: 'ppm',
  min_value: 1,
  max_value: 10,
  decimals: 1,
  schedule_kind: 'times',
  times: ['08:00', '14:00'],
  every_minutes: null,
  window_start: null,
  window_end: null,
  days: [1, 2, 3, 4, 5, 6, 7],
  grace_minutes: 30,
  space_id: null,
  reading_type_id: null,
};
const issues = (r: { success: boolean; error?: { issues: { message: string }[] } }) =>
  r.success ? [] : (r.error?.issues ?? []).map((i) => i.message);

describe('readingTypeSaveSchema (mirrors private.check_reading_type)', () => {
  it('accepts fixed times, a repeat and no schedule', () => {
    expect(readingTypeSaveSchema.safeParse(base).success).toBe(true);
    expect(
      readingTypeSaveSchema.safeParse({
        ...base,
        schedule_kind: 'every',
        times: null,
        every_minutes: 240,
        window_start: '08:00',
        window_end: '20:00',
      }).success,
    ).toBe(true);
    expect(
      readingTypeSaveSchema.safeParse({ ...base, schedule_kind: 'none', times: null, days: null })
        .success,
    ).toBe(true);
  });

  it('refuses each bad shape with its own sentence', () => {
    const cases: [Record<string, unknown>, string][] = [
      [{ name: '  ' }, 'A name needs 1 to 100 characters'],
      [{ unit: 'x'.repeat(21) }, 'A unit has at most 20 characters'],
      [{ min_value: 11 }, 'The lowest safe value is above the highest'],
      [{ decimals: 4 }, 'Decimals are 0 to 3'],
      [{ grace_minutes: 4 }, 'The grace time is 5 to 240 minutes'],
      [{ days: null }, 'Choose 1 to 7 different days'],
      [{ days: [1, 1] }, 'Choose 1 to 7 different days'],
      [{ times: [] }, 'Times are 1 to 24 different times of day'],
      [{ times: ['08:00', '08:00:00'] }, 'Times are 1 to 24 different times of day'],
      [{ times: ['8am'] }, 'Enter times like 09:00'],
      [{ every_minutes: 60 }, 'Fixed times have no repeat'],
      [{ schedule_kind: 'none' }, 'With no schedule, leave the times and days empty'],
      [
        {
          schedule_kind: 'every',
          times: null,
          every_minutes: 10,
          window_start: '08:00',
          window_end: '20:00',
        },
        'Repeat every 15 minutes to 12 hours',
      ],
      [
        {
          schedule_kind: 'every',
          times: null,
          every_minutes: 60,
          window_start: '20:00',
          window_end: '08:00',
        },
        'The first time must be before the last',
      ],
      [
        { schedule_kind: 'every', every_minutes: 60, window_start: '08:00', window_end: '20:00' },
        'A repeat has no fixed times',
      ],
    ];
    for (const [over, message] of cases) {
      expect(issues(readingTypeSaveSchema.safeParse({ ...base, ...over })), message).toContain(
        message,
      );
    }
  });

  it('refuses unknown fields', () => {
    expect(readingTypeSaveSchema.safeParse({ ...base, status: 'active' }).success).toBe(false);
  });
});

describe('readingRecordSchema', () => {
  const ok = { reading_type_id: TYPE, value: 2.5, client_submission_id: SUB };

  it('takes a value and a submission id, with an optional time, note and correction', () => {
    expect(readingRecordSchema.safeParse(ok).success).toBe(true);
    expect(
      readingRecordSchema.safeParse({
        ...ok,
        taken_at: new Date(Date.now() - 3600000).toISOString(),
        action_note: 'Added chlorine',
        corrects_reading_id: TYPE,
      }).success,
    ).toBe(true);
  });

  it('refuses a missing number, a missing submission id, a future time or one over 4 hours back', () => {
    expect(issues(readingRecordSchema.safeParse({ ...ok, value: null }))).toContain(
      'Enter a number',
    );
    expect(issues(readingRecordSchema.safeParse({ ...ok, value: Number.NaN }))).toContain(
      'Enter a number',
    );
    expect(readingRecordSchema.safeParse({ ...ok, client_submission_id: '' }).success).toBe(false);
    expect(
      issues(
        readingRecordSchema.safeParse({
          ...ok,
          taken_at: new Date(Date.now() + 5 * 60000).toISOString(),
        }),
      ),
    ).toContain('The reading time cannot be in the future.');
    expect(
      issues(
        readingRecordSchema.safeParse({
          ...ok,
          taken_at: new Date(Date.now() - 5 * 3600000).toISOString(),
        }),
      ),
    ).toContain('The reading time is more than 4 hours ago.');
    expect(issues(readingRecordSchema.safeParse({ ...ok, taken_at: 'invalid' }))).toContain(
      'That time is not valid',
    );
    expect(
      issues(readingRecordSchema.safeParse({ ...ok, action_note: 'x'.repeat(501) })),
    ).toContain('A note can have at most 500 characters');
  });
});

describe('status and starters', () => {
  it('takes in use or draft only', () => {
    expect(
      readingTypeStatusSchema.safeParse({ reading_type_id: TYPE, status: 'active' }).success,
    ).toBe(true);
    expect(
      readingTypeStatusSchema.safeParse({ reading_type_id: TYPE, status: 'archived' }).success,
    ).toBe(false);
  });

  it('takes known starters once each', () => {
    expect(startersApplySchema.safeParse({ location_id: LOC, keys: ['pool_ph'] }).success).toBe(
      true,
    );
    for (const keys of [[], ['pool_ph', 'pool_ph'], ['ice_depth']]) {
      expect(startersApplySchema.safeParse({ location_id: LOC, keys }).success, keys.join()).toBe(
        false,
      );
    }
  });
});
