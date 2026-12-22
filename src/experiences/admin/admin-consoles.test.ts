import { describe, expect, it } from 'vitest';
import { moduleConsole } from './admin-consoles';

describe('moduleConsole', () => {
  it('leaves out tabs the person may not open', () => {
    const c = moduleConsole('billing', { canBilling: true });
    expect(c.tabs.map((t) => t.label)).not.toContain('Settings');
    expect(
      moduleConsole('billing', { canBilling: true, canBillingAdmin: true }).tabs.at(-1)?.label,
    ).toBe('Settings');
  });
  it('names its group and title', () => {
    expect(moduleConsole('time', {})).toMatchObject({
      group: 'Module admin',
      title: 'Time clock and payroll',
    });
  });
});
