import { describe, expect, it } from 'vitest';
import { runContractJob, type ContractJobPort } from './job';

function port(results: Record<string, { drafted: number } | { code: string }>, calls: string[]) {
  const p: ContractJobPort = {
    async locations() {
      return Object.keys(results);
    },
    async run(id) {
      calls.push(id);
      return results[id] ?? { drafted: 0 };
    },
  };
  return p;
}

describe('runContractJob (20261223000100 L5)', () => {
  it('calls the database once per location and adds up the drafts', async () => {
    const calls: string[] = [];
    const summary = await runContractJob(port({ a: { drafted: 2 }, b: { drafted: 0 } }, calls), {
      softBudgetMs: 1000,
    });
    expect(calls).toEqual(['a', 'b']);
    expect(summary).toEqual({ drafted: 2, locations: 2, left: 0 });
  });

  it('carries on past a failed location, then fails the run with its code', async () => {
    const calls: string[] = [];
    await expect(
      runContractJob(port({ a: { code: '57014' }, b: { drafted: 1 } }, calls), {
        softBudgetMs: 1000,
      }),
    ).rejects.toMatchObject({ name: 'PortError', code: '57014' });
    expect(calls).toEqual(['a', 'b']);
  });

  it('stops starting locations once the budget is spent', async () => {
    const calls: string[] = [];
    let t = 0;
    const summary = await runContractJob(
      port({ a: { drafted: 1 }, b: { drafted: 1 }, c: { drafted: 1 } }, calls),
      { softBudgetMs: 10, now: () => (t += 6) },
    );
    expect(calls).toEqual(['a']);
    expect(summary).toEqual({ drafted: 1, locations: 1, left: 2 });
  });
});
