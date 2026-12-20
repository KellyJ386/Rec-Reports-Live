import { describe, expect, it } from 'vitest';
import { activeKey, type NavLink } from './shell-nav';

const items: NavLink[] = [
  { key: 'home', href: '/app', label: 'Home', icon: 'home' },
  { key: 'report', href: '/app/report', label: 'Report', icon: 'alert' },
  { key: 'schedule', href: '/app/schedule', label: 'Schedule', icon: 'calendar' },
  { key: 'admin', href: '/app/admin', label: 'Admin', icon: 'settings' },
];

describe('activeKey', () => {
  it('matches Home only exactly', () => {
    expect(activeKey('/app', items)).toBe('home');
    expect(activeKey('/app/security', items)).toBeNull();
  });
  it('matches a screen and the screens under it', () => {
    expect(activeKey('/app/schedule', items)).toBe('schedule');
    expect(activeKey('/app/schedule/requests', items)).toBe('schedule');
    expect(activeKey('/app/admin/people/1', items)).toBe('admin');
    expect(activeKey('/app/schedulex', items)).toBeNull();
  });
  it('puts incident and accident screens under Report', () => {
    expect(activeKey('/app/incidents/new', items)).toBe('report');
    expect(activeKey('/app/accidents/1', items)).toBe('report');
  });
});
