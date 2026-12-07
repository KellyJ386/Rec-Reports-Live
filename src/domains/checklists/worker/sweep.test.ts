import { describe, expect, it } from 'vitest';
import { runChecklistSweep } from './sweep';
import type { ChecklistPort } from './types';

function port(over: Partial<ChecklistPort> = {}) {
  const calls: string[] = [];
  const p: ChecklistPort = {
    generateRuns: async (h) => {
      calls.push(`generate:${h}`);
      return 3;
    },
    markMissed: async () => {
      calls.push('missed');
      return 2;
    },
    ...over,
  };
  return { p, calls };
}

describe('runChecklistSweep', () => {
  it('generates with the horizon, then marks missed runs, and reports both counts', async () => {
    const { p, calls } = port();
    expect(await runChecklistSweep(p, 24)).toEqual({ generated: 3, missed: 2 });
    expect(calls).toEqual(['generate:24', 'missed']);
  });

  it('still marks missed runs when generating fails, then fails the job', async () => {
    const boom = Object.assign(new Error('x'), { code: '57014' });
    const { p, calls } = port({
      generateRuns: async () => {
        calls.push('generate');
        throw boom;
      },
    });
    await expect(runChecklistSweep(p, 24)).rejects.toBe(boom);
    expect(calls).toEqual(['generate', 'missed']);
  });

  it('fails the job when the sweep fails, and keeps the first error when both fail', async () => {
    const first = new Error('first');
    const second = new Error('second');
    await expect(
      runChecklistSweep(port({ markMissed: async () => Promise.reject(second) }).p, 24),
    ).rejects.toBe(second);
    await expect(
      runChecklistSweep(
        port({
          generateRuns: async () => Promise.reject(first),
          markMissed: async () => Promise.reject(second),
        }).p,
        24,
      ),
    ).rejects.toBe(first);
  });

  it('is safe to run twice: a repeat only adds what the port reports', async () => {
    let made = 3;
    const { p } = port({
      generateRuns: async () => {
        const n = made;
        made = 0;
        return n;
      },
      markMissed: async () => 0,
    });
    expect(await runChecklistSweep(p, 24)).toEqual({ generated: 3, missed: 0 });
    expect(await runChecklistSweep(p, 24)).toEqual({ generated: 0, missed: 0 });
  });
});
