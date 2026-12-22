import { describe, expect, it } from 'vitest';
import { areaSpaceIds, inArea, localDayRange, parentSpaceIds, shiftsOnDay } from './logic';

const spaces = [
  { id: 'gym', parent_space_id: null },
  { id: 'half-a', parent_space_id: 'gym' },
  { id: 'half-b', parent_space_id: 'gym' },
  { id: 'court-a1', parent_space_id: 'half-a' },
  { id: 'pool', parent_space_id: null },
];

describe('areaSpaceIds', () => {
  it('takes a space with every part of it', () => {
    expect(areaSpaceIds('gym', spaces).sort()).toEqual(['court-a1', 'gym', 'half-a', 'half-b']);
    expect(areaSpaceIds('pool', spaces)).toEqual(['pool']);
  });
  it('survives a loop in bad data', () => {
    const loop = [
      { id: 'a', parent_space_id: 'b' },
      { id: 'b', parent_space_id: 'a' },
    ];
    expect(areaSpaceIds('a', loop).sort()).toEqual(['a', 'b']);
    expect(parentSpaceIds('a', loop)).toEqual(['b', 'a']);
  });
  it('lists parents nearest first', () => {
    expect(parentSpaceIds('court-a1', spaces)).toEqual(['half-a', 'gym']);
  });
});

describe('localDayRange', () => {
  it('is the local midnight to midnight in UTC', () => {
    expect(localDayRange('2026-12-22', 'America/New_York')).toEqual({
      start: '2026-12-22T05:00:00.000Z',
      end: '2026-12-23T05:00:00.000Z',
    });
    expect(localDayRange('nope', 'America/New_York')).toBeNull();
  });
});

describe('inArea and shiftsOnDay', () => {
  it('keeps rows of the area or of its assets', () => {
    const rows = [
      { id: 1, space_id: 'gym', asset_id: null },
      { id: 2, space_id: null, asset_id: 'scoreboard' },
      { id: 3, space_id: 'pool', asset_id: null },
    ];
    expect(inArea(rows, ['gym'], ['scoreboard']).map((r) => r.id)).toEqual([1, 2]);
  });
  it('keeps shifts that touch the day, cancelled ones out', () => {
    const day = { start: '2026-12-22T05:00:00.000Z', end: '2026-12-23T05:00:00.000Z' };
    const s = [
      {
        id: 'b',
        starts_at: '2026-12-22T20:00:00Z',
        ends_at: '2026-12-23T01:00:00Z',
        status: 'scheduled',
      },
      {
        id: 'a',
        starts_at: '2026-12-22T02:00:00Z',
        ends_at: '2026-12-22T06:00:00Z',
        status: 'scheduled',
      },
      {
        id: 'x',
        starts_at: '2026-12-22T14:00:00Z',
        ends_at: '2026-12-22T18:00:00Z',
        status: 'cancelled',
      },
      {
        id: 'y',
        starts_at: '2026-12-23T06:00:00Z',
        ends_at: '2026-12-23T08:00:00Z',
        status: 'scheduled',
      },
    ];
    expect(shiftsOnDay(s, day).map((x) => x.id)).toEqual(['a', 'b']);
  });
});
