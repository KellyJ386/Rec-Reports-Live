import { describe, expect, it } from 'vitest';
import { canCorrectEntry, localDateAt, moveCategoryOrder, unreadHandoffIds } from './logic';

describe('unreadHandoffIds', () => {
  const entries = [
    { id: 'a', is_handoff: true, author_person_id: 'p1' },
    { id: 'b', is_handoff: true, author_person_id: 'me' },
    { id: 'c', is_handoff: false, author_person_id: 'p1' },
    { id: 'd', is_handoff: true, author_person_id: 'p2' },
  ];
  it('keeps handoffs by others that are not read', () => {
    expect([...unreadHandoffIds(entries, new Set(['d']), 'me')]).toEqual(['a']);
    expect([...unreadHandoffIds(entries, new Set(), null)].sort()).toEqual(['a', 'b', 'd']);
  });
});

describe('localDateAt', () => {
  it('uses the zone of the location, not UTC', () => {
    const t = Date.parse('2026-12-08T03:30:00Z');
    expect(localDateAt(t, 'America/New_York')).toBe('2026-12-07');
    expect(localDateAt(t, 'Asia/Tokyo')).toBe('2026-12-08');
  });
});

describe('moveCategoryOrder', () => {
  const rows = [
    { id: 'a', label: 'A', sort_order: 10 },
    { id: 'b', label: 'B', sort_order: 20 },
    { id: 'c', label: 'C', sort_order: 30 },
  ];
  it('swaps neighbours and returns the whole list', () => {
    expect(moveCategoryOrder(rows, 'b', 'up')).toEqual(['b', 'a', 'c']);
    expect(moveCategoryOrder(rows, 'b', 'down')).toEqual(['a', 'c', 'b']);
  });
  it('does nothing at the ends or for an unknown id', () => {
    expect(moveCategoryOrder(rows, 'a', 'up')).toBeNull();
    expect(moveCategoryOrder(rows, 'c', 'down')).toBeNull();
    expect(moveCategoryOrder(rows, 'zzz', 'down')).toBeNull();
  });
  it('still moves when sort orders are equal (label decides)', () => {
    const same = [
      { id: 'b', label: 'B', sort_order: 0 },
      { id: 'a', label: 'A', sort_order: 0 },
    ];
    expect(moveCategoryOrder(same, 'b', 'up')).toEqual(['b', 'a']);
  });
});

describe('canCorrectEntry', () => {
  it('lets the author or a log admin correct, nobody else', () => {
    expect(canCorrectEntry({ author_person_id: 'me' }, 'me', false)).toBe(true);
    expect(canCorrectEntry({ author_person_id: 'p1' }, 'me', false)).toBe(false);
    expect(canCorrectEntry({ author_person_id: 'p1' }, 'me', true)).toBe(true);
    expect(canCorrectEntry({ author_person_id: 'p1' }, null, false)).toBe(false);
  });
});
