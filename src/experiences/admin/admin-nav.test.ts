import { describe, expect, it } from 'vitest';
import { activeAdminHref, adminNavGroups } from './admin-nav';

describe('adminNavGroups', () => {
  it('shows only what the flags allow, and drops empty groups but System', () => {
    const groups = adminNavGroups({ canSchedule: true });
    expect(groups.map((g) => g.label)).toEqual(['Module admin', 'System']);
    expect(groups[0]?.items.map((i) => i.label)).toEqual(['Areas', 'Staff scheduling']);
  });
  it('puts setup first for an organization admin', () => {
    const groups = adminNavGroups({ isOrgAdmin: true, canPeople: true, canLocations: true });
    expect(groups[0]?.label).toBe('Setup');
    expect(groups[0]?.items.map((i) => i.href)).toContain('/app/admin/people');
  });
});

describe('activeAdminHref', () => {
  const groups = adminNavGroups({ canSchedule: true, canScheduleAdmin: true, canTimeClock: true });
  it('maps covered screens to their console', () => {
    expect(activeAdminHref('/app/admin/positions', groups)).toBe('/app/admin/schedule');
    expect(activeAdminHref('/app/admin/schedule/requests', groups)).toBe('/app/admin/schedule');
    expect(activeAdminHref('/app/admin/time/timesheets', groups)).toBe('/app/admin/time');
    expect(activeAdminHref('/app/admin', groups)).toBe('/app/admin');
  });
});
