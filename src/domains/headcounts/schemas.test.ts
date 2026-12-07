import { describe, expect, it } from 'vitest';
import {
  countRecordSchema,
  countTimesSchema,
  normalizeTime,
  pointArchiveSchema,
  pointSaveSchema,
} from './schemas';

const ID = '11111111-1111-4111-8111-111111111111';
const ID2 = '22222222-2222-4222-8222-222222222222';
const count = { location_id: ID, space_id: ID, count: 12, client_submission_id: ID2 };

describe('countRecordSchema', () => {
  it('accepts a whole number from 0 to 100000', () => {
    for (const n of [0, 1, 100000]) {
      expect(countRecordSchema.safeParse({ ...count, count: n }).success).toBe(true);
    }
    for (const n of [-1, 100001, 1.5, Number.NaN]) {
      expect(countRecordSchema.safeParse({ ...count, count: n }).success).toBe(false);
    }
    expect(countRecordSchema.safeParse({ ...count, count: '12' }).success).toBe(false);
  });

  it('keeps the count time within 5 minutes ahead and 7 days back', () => {
    const at = (ms: number) => new Date(Date.now() + ms).toISOString();
    expect(countRecordSchema.safeParse({ ...count, counted_at: at(60_000) }).success).toBe(true);
    expect(countRecordSchema.safeParse({ ...count, counted_at: at(10 * 60_000) }).success).toBe(
      false,
    );
    expect(countRecordSchema.safeParse({ ...count, counted_at: at(-6 * 86400000) }).success).toBe(
      true,
    );
    expect(countRecordSchema.safeParse({ ...count, counted_at: at(-8 * 86400000) }).success).toBe(
      false,
    );
    expect(countRecordSchema.safeParse({ ...count, counted_at: 'soon' }).success).toBe(false);
    expect(countRecordSchema.safeParse({ ...count, counted_at: null }).success).toBe(true);
  });

  it('limits the note to 500 characters and needs a submission id', () => {
    expect(countRecordSchema.safeParse({ ...count, note: 'a'.repeat(500) }).success).toBe(true);
    expect(countRecordSchema.safeParse({ ...count, note: 'a'.repeat(501) }).success).toBe(false);
    expect(countRecordSchema.safeParse({ ...count, client_submission_id: 'x' }).success).toBe(
      false,
    );
    expect(countRecordSchema.safeParse({ ...count, extra: 1 }).success).toBe(false);
  });
});

describe('point schemas', () => {
  const point = { location_id: ID, space_id: ID, label: 'Lap pool' };
  it('limits the label and the times', () => {
    expect(pointSaveSchema.safeParse(point).success).toBe(true);
    expect(pointSaveSchema.safeParse({ ...point, label: ' ' }).success).toBe(false);
    expect(pointSaveSchema.safeParse({ ...point, label: 'a'.repeat(101) }).success).toBe(false);
    expect(pointSaveSchema.safeParse({ ...point, times: ['09:00', '12:30'] }).success).toBe(true);
    expect(pointSaveSchema.safeParse({ ...point, times: null }).success).toBe(true);
    expect(pointSaveSchema.safeParse({ ...point, times: [] }).success).toBe(false);
  });

  it('refuses more than 24 times, duplicates and bad times', () => {
    const many = Array.from({ length: 25 }, (_, i) => `${String(i % 24).padStart(2, '0')}:00`);
    expect(countTimesSchema.safeParse(many.slice(0, 24)).success).toBe(true);
    expect(countTimesSchema.safeParse([...many.slice(0, 24), '00:30']).success).toBe(false);
    expect(countTimesSchema.safeParse(['09:00', '09:00:00']).success).toBe(false);
    expect(countTimesSchema.safeParse(['24:00']).success).toBe(false);
    expect(countTimesSchema.safeParse(['9:00']).success).toBe(false);
    expect(normalizeTime('09:00')).toBe('09:00:00');
  });

  it('archive takes an id and a flag', () => {
    expect(pointArchiveSchema.safeParse({ point_id: ID, archived: false }).success).toBe(true);
    expect(pointArchiveSchema.safeParse({ point_id: ID }).success).toBe(false);
  });
});
