import { describe, expect, it } from 'vitest';
import {
  HOLD_RECORD_TYPES,
  approvalsNeeded,
  canReleaseHold,
  destructionStatusLabel,
  formatBytes,
  holdSummary,
  keepChoices,
  keepLabel,
  secondApprovalOpensAt,
} from './logic';

describe('keep periods', () => {
  it('names presets, forever and other counts', () => {
    expect(keepLabel(0)).toBe('Forever');
    expect(keepLabel(2555)).toBe('7 years');
    expect(keepLabel(1)).toBe('1 day');
    expect(keepLabel(1234)).toBe('1,234 days');
  });
  it('offers only choices at or above the floor, always forever', () => {
    const days = keepChoices(2555, 2555).map((c) => c.days);
    expect(days).toEqual([2555, 3650, 0]);
  });
  it('keeps a current value that is not a preset, in order', () => {
    const days = keepChoices(30, 400).map((c) => c.days);
    expect(days).toContain(400);
    expect(days.indexOf(400)).toBe(days.indexOf(365) + 1);
    expect(days.at(-1)).toBe(0);
  });
});

describe('labels', () => {
  it('formats sizes', () => {
    expect(formatBytes(512)).toBe('512 B');
    expect(formatBytes(2048)).toBe('2.0 KB');
    expect(formatBytes(3 * 1024 * 1024)).toBe('3.0 MB');
  });
  it('counts approvals still needed', () => {
    const none = { first_approved_by_person_id: null, second_approved_by_person_id: null };
    expect(approvalsNeeded(none)).toBe(2);
    expect(approvalsNeeded({ ...none, first_approved_by_person_id: 'a' })).toBe(1);
    expect(destructionStatusLabel('pending')).toBe('Waiting for approval');
  });
  it('summarizes holds without the reason', () => {
    expect(
      holdSummary({
        scope: 'range',
        record_type: null,
        record_id: null,
        from_date: '2026-01-01',
        until_date: '2026-01-31',
      }),
    ).toBe('Every kind of record from 2026-01-01 to 2026-01-31');
    expect(
      holdSummary({
        scope: 'record',
        record_type: 'work_orders',
        record_id: '0123456789abcdef',
        from_date: null,
        until_date: null,
      }),
    ).toBe('One record: Work orders (01234567)');
  });
  it('holds the audit log by range only', () => {
    expect(HOLD_RECORD_TYPES.find((t) => t.key === 'audit_log')?.byRecord).toBe(false);
    expect(HOLD_RECORD_TYPES.filter((t) => t.byRecord)).toHaveLength(13);
  });
});

describe('the hold kinds match the database registry', () => {
  it('lists every archivable record type of the migration, with its label', async () => {
    const { readFileSync } = await import('node:fs');
    const path = await import('node:path');
    const sql = [
      '20261222000100_retention_and_legal_hold.sql',
      '20261227000400_lost_found_and_checkout.sql',
    ]
      .map((f) => readFileSync(path.join(process.cwd(), 'supabase/migrations', f), 'utf8'))
      .join('\n');
    const row =
      /^\s+\('([a-z_]+)', '([^']+)', '[a-z_]+', '[a-z_]+', (?:'[a-z_]+'|null), \d+, \d+, (true|false),/gm;
    const archivable = [...sql.matchAll(row)]
      .filter((m) => m[3] === 'true')
      .map((m) => [m[1], m[2]]);
    expect(archivable.length).toBeGreaterThan(5);
    expect(HOLD_RECORD_TYPES.map((t) => [t.key, t.label]).sort()).toEqual(archivable.sort());
  });
});

describe('the second approval and hold release (20261222000700)', () => {
  it('opens 24 hours after the first approval', () => {
    expect(secondApprovalOpensAt(null)).toBeNull();
    expect(secondApprovalOpensAt('not a date')).toBeNull();
    expect(secondApprovalOpensAt('2026-12-20T10:00:00Z')?.toISOString()).toBe(
      '2026-12-21T10:00:00.000Z',
    );
  });

  it('lets a location admin release only holds placed at location scope', () => {
    expect(canReleaseHold('organization', true)).toBe(true);
    expect(canReleaseHold('location', true)).toBe(true);
    expect(canReleaseHold('location', false)).toBe(true);
    expect(canReleaseHold('organization', false)).toBe(false);
  });
});
