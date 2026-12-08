import { describe, expect, it } from 'vitest';
import {
  ASSET_STATUS_OPTIONS,
  PRIORITY_OPTIONS,
  URGENCY_OPTIONS,
  WORKING_STATUS_OPTIONS,
  assetOptionLabel,
  assetStatusLabel,
  clipText,
  describeInterval,
  describeUpdate,
  formatDateOnly,
  isOverdue,
  isWorking,
  localDate,
  outOfServiceWarning,
  parseDateOnly,
  priorityLabel,
  requestStatusLabel,
  sourceLabel,
  urgencyLabel,
  workOrderStatusLabel,
} from './logic';

describe('labels', () => {
  it('has a plain label for every value and passes an unknown one through', () => {
    for (const o of [
      ...ASSET_STATUS_OPTIONS,
      ...URGENCY_OPTIONS,
      ...PRIORITY_OPTIONS,
      ...WORKING_STATUS_OPTIONS,
    ]) {
      expect(o.label).not.toBe(o.value);
    }
    expect(assetStatusLabel('out_of_service')).toBe('Out of service');
    expect(urgencyLabel('urgent')).toBe('Urgent');
    expect(priorityLabel('high')).toBe('High');
    expect(workOrderStatusLabel('in_progress')).toBe('In progress');
    expect(workOrderStatusLabel('on_hold')).toBe('On hold');
    expect(requestStatusLabel('new')).toBe('Waiting');
    expect(sourceLabel('checklist')).toBe('Failed checklist item');
    expect(sourceLabel('other')).toBe('other');
  });
  it('offers only the four working statuses for a person to choose', () => {
    expect(WORKING_STATUS_OPTIONS.map((o) => o.value)).toEqual([
      'open',
      'in_progress',
      'on_hold',
      'done',
    ]);
  });
});

describe('overdue', () => {
  it('counts a working work order due before today, and nothing else', () => {
    const today = '2026-12-12';
    expect(isOverdue({ status: 'open', due_on: '2026-12-11' }, today)).toBe(true);
    expect(isOverdue({ status: 'on_hold', due_on: '2026-12-01' }, today)).toBe(true);
    expect(isOverdue({ status: 'open', due_on: '2026-12-12' }, today)).toBe(false);
    expect(isOverdue({ status: 'open', due_on: null }, today)).toBe(false);
    expect(isOverdue({ status: 'done', due_on: '2026-01-01' }, today)).toBe(false);
    expect(isOverdue({ status: 'cancelled', due_on: '2026-01-01' }, today)).toBe(false);
    expect(isWorking('in_progress')).toBe(true);
    expect(isWorking('done')).toBe(false);
  });
});

describe('dates', () => {
  it('reads the local date in the zone of the location', () => {
    const ms = Date.parse('2026-12-12T03:30:00Z');
    expect(localDate(ms, 'America/New_York')).toBe('2026-12-11');
    expect(localDate(ms, 'UTC')).toBe('2026-12-12');
    expect(localDate(ms, 'Not/AZone')).toBe('2026-12-12');
  });
  it('shows a calendar date as written, with no zone shift', () => {
    expect(formatDateOnly('2026-12-11')).toBe('Fri, Dec 11, 2026');
    expect(formatDateOnly('nonsense')).toBe('nonsense');
    expect(formatDateOnly(null)).toBe('');
    expect(parseDateOnly('2026-02-30')).toBeNull();
    expect(parseDateOnly('2026-02-28')).toBe('2026-02-28');
    expect(parseDateOnly(undefined)).toBeNull();
  });
  it('describes an interval', () => {
    expect(describeInterval(1, 'week')).toBe('Every week');
    expect(describeInterval(3, 'month')).toBe('Every 3 months');
    expect(describeInterval(14, 'day')).toBe('Every 14 days');
  });
});

describe('history and warnings', () => {
  it('describes each kind of history row', () => {
    expect(
      describeUpdate({
        kind: 'created',
        from_status: null,
        to_status: 'open',
        assigned_person_id: null,
      }),
    ).toBe('Work order made');
    expect(
      describeUpdate({
        kind: 'assigned',
        from_status: null,
        to_status: null,
        assigned_person_id: 'p',
      }),
    ).toBe('Owner changed');
    expect(
      describeUpdate({
        kind: 'assigned',
        from_status: null,
        to_status: null,
        assigned_person_id: null,
      }),
    ).toBe('Owner removed');
    expect(
      describeUpdate({
        kind: 'update',
        from_status: 'open',
        to_status: 'done',
        assigned_person_id: null,
      }),
    ).toBe('Status: Open to Done');
    expect(
      describeUpdate({
        kind: 'update',
        from_status: null,
        to_status: null,
        assigned_person_id: null,
      }),
    ).toBe('Note');
  });
  it('words the booking warning and the asset label', () => {
    expect(outOfServiceWarning(' Dehumidifier 2 ')).toBe('Out of service: Dehumidifier 2');
    expect(outOfServiceWarning(' ')).toBe('Out of service: An asset');
    expect(assetOptionLabel({ name: 'Pump', tag: 'P-1' })).toBe('Pump (P-1)');
    expect(assetOptionLabel({ name: 'Pump', tag: null })).toBe('Pump');
  });
});

describe('clipText', () => {
  it('flattens white space and cuts with an ellipsis', () => {
    expect(clipText('  a\n b  ', 80)).toBe('a b');
    expect(clipText('x'.repeat(100), 10)).toBe(`${'x'.repeat(9)}…`);
  });
});
