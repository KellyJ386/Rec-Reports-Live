import { describe, expect, it } from 'vitest';
import { activeConsoleTab } from './console-tabs';

const tabs = [
  { href: '/app/admin/schedule', label: 'Schedule' },
  { href: '/app/admin/schedule/requests', label: 'Requests' },
  {
    href: '/app/admin/schedule/setup',
    label: 'Setup',
    covers: ['/app/admin/positions', '/app/admin/shift-templates'],
  },
];

describe('activeConsoleTab', () => {
  it('lights the exact tab', () => {
    expect(activeConsoleTab('/app/admin/schedule', tabs)).toBe('/app/admin/schedule');
    expect(activeConsoleTab('/app/admin/schedule/requests', tabs)).toBe(
      '/app/admin/schedule/requests',
    );
  });
  it('lights Setup on the screens it covers', () => {
    expect(activeConsoleTab('/app/admin/positions', tabs)).toBe('/app/admin/schedule/setup');
    expect(activeConsoleTab('/app/admin/shift-templates/abc', tabs)).toBe(
      '/app/admin/schedule/setup',
    );
  });
  it('lights nothing elsewhere', () => {
    expect(activeConsoleTab('/app/admin/people', tabs)).toBeNull();
  });
});
