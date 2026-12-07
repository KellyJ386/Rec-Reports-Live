import { describe, expect, it } from 'vitest';
import {
  assignmentArchiveSchema,
  assignmentSaveSchema,
  clientSubmissionIdSchema,
  runTargetSchema,
} from './schemas';

const ID = '11111111-1111-4111-8111-111111111111';
const ID2 = '22222222-2222-4222-8222-222222222222';
const ok = (s: { safeParse: (v: unknown) => { success: boolean } }, v: unknown) =>
  s.safeParse(v).success;

describe('assignmentSaveSchema', () => {
  const base = {
    organization_id: ID,
    location_id: ID,
    template_id: ID2,
    days_of_week: [1, 3, 5],
    due_time: '09:00',
    window_minutes: 60,
    space_id: null,
    job_title_id: null,
  };

  it('accepts a normal assignment', () => {
    expect(ok(assignmentSaveSchema, base)).toBe(true);
    expect(
      ok(assignmentSaveSchema, { ...base, space_id: ID2, job_title_id: ID2, assignment_id: ID2 }),
    ).toBe(true);
  });

  it('sorts days and drops repeats, as the database does', () => {
    expect(
      assignmentSaveSchema.parse({ ...base, days_of_week: [5, 1, 5, 3] }).days_of_week,
    ).toEqual([1, 3, 5]);
  });

  it('needs 1 to 7 days, each 1 (Monday) to 7 (Sunday)', () => {
    expect(ok(assignmentSaveSchema, { ...base, days_of_week: [] })).toBe(false);
    expect(ok(assignmentSaveSchema, { ...base, days_of_week: [0] })).toBe(false);
    expect(ok(assignmentSaveSchema, { ...base, days_of_week: [8] })).toBe(false);
    expect(ok(assignmentSaveSchema, { ...base, days_of_week: [1.5] })).toBe(false);
    expect(ok(assignmentSaveSchema, { ...base, days_of_week: [1, 2, 3, 4, 5, 6, 7] })).toBe(true);
    expect(ok(assignmentSaveSchema, { ...base, days_of_week: '1' })).toBe(false);
  });

  it('takes the due time as HH:MM or HH:MM:SS and nothing else', () => {
    for (const due_time of ['00:00', '23:59', '09:00:30']) {
      expect(ok(assignmentSaveSchema, { ...base, due_time })).toBe(true);
    }
    for (const due_time of ['', '24:00', '9:00', '09:60', '9 AM', 900]) {
      expect(ok(assignmentSaveSchema, { ...base, due_time })).toBe(false);
    }
  });

  it('takes a window of 15 to 1440 whole minutes', () => {
    expect(ok(assignmentSaveSchema, { ...base, window_minutes: 15 })).toBe(true);
    expect(ok(assignmentSaveSchema, { ...base, window_minutes: 1440 })).toBe(true);
    expect(ok(assignmentSaveSchema, { ...base, window_minutes: 14 })).toBe(false);
    expect(ok(assignmentSaveSchema, { ...base, window_minutes: 1441 })).toBe(false);
    expect(ok(assignmentSaveSchema, { ...base, window_minutes: 30.5 })).toBe(false);
    expect(ok(assignmentSaveSchema, { ...base, window_minutes: '60' })).toBe(false);
  });

  it('refuses unknown keys, so an archived_at cannot be slipped in', () => {
    expect(ok(assignmentSaveSchema, { ...base, archived_at: '2026-12-07T00:00:00Z' })).toBe(false);
    expect(ok(assignmentSaveSchema, { ...base, location_id: 'x' })).toBe(false);
  });
});

describe('run schemas', () => {
  it('archive takes an id and a boolean', () => {
    expect(ok(assignmentArchiveSchema, { assignment_id: ID, archived: true })).toBe(true);
    expect(ok(assignmentArchiveSchema, { assignment_id: ID, archived: 'yes' })).toBe(false);
  });

  it('a target is a scheduled run or a form at a location, never both', () => {
    expect(ok(runTargetSchema, { run_id: ID })).toBe(true);
    expect(ok(runTargetSchema, { template_id: ID, location_id: ID2, space_id: null })).toBe(true);
    expect(ok(runTargetSchema, { template_id: ID, location_id: ID2, space_id: ID })).toBe(true);
    expect(
      ok(runTargetSchema, { run_id: ID, template_id: ID, location_id: ID2, space_id: null }),
    ).toBe(false);
    expect(ok(runTargetSchema, { template_id: ID })).toBe(false);
    expect(ok(runTargetSchema, {})).toBe(false);
  });

  it('a submission id is a uuid', () => {
    expect(ok(clientSubmissionIdSchema, ID)).toBe(true);
    expect(ok(clientSubmissionIdSchema, 'abc')).toBe(false);
  });
});
