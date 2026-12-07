import { beforeEach, describe, expect, it, vi } from 'vitest';

const calls: { name: string; args: Record<string, unknown> }[] = [];
const writes: string[] = [];
let error: unknown = null;
let rows: { module_key: string }[] = [];

vi.mock('@/lib/supabase/server', () => ({
  createClient: async () => ({
    rpc: async (name: string, args: Record<string, unknown>) => {
      calls.push({ name, args });
      return { data: null, error };
    },
    from: () => ({
      insert: () => {
        writes.push('insert');
        return {};
      },
      update: () => {
        writes.push('update');
        return {};
      },
      select: () => {
        const chain: Record<string, unknown> = {};
        const self = () => chain;
        for (const m of ['eq', 'order']) chain[m] = self;
        chain.range = async () => ({ data: rows, error: null });
        return chain;
      },
    }),
  }),
}));

import { listDisabledModules, setLocationModule } from './service';

const LOC = '11111111-1111-4111-8111-111111111111';

beforeEach(() => {
  calls.length = 0;
  writes.length = 0;
  error = null;
  rows = [];
});

describe('module switches', () => {
  it('turn a module on or off through set_location_module and never write the table', async () => {
    expect(
      await setLocationModule({ location_id: LOC, module_key: 'checklists', enabled: false }),
    ).toEqual({
      ok: true,
      data: null,
    });
    expect(calls).toEqual([
      {
        name: 'set_location_module',
        args: { p_location_id: LOC, p_module_key: 'checklists', p_enabled: false },
      },
    ]);
    expect(writes).toEqual([]);
  });

  it('say so in plain words when the database refuses', async () => {
    error = { code: '22023', message: 'this module cannot be turned off' };
    const res = await setLocationModule({
      location_id: LOC,
      module_key: 'audit_log',
      enabled: false,
    });
    expect(res).toEqual({ ok: false, message: 'That module is always on.' });
    error = { code: '42501', message: 'not allowed' };
    expect(
      await setLocationModule({ location_id: LOC, module_key: 'forms', enabled: false }),
    ).toEqual({
      ok: false,
      message: 'You are not allowed to do that.',
    });
    error = { code: 'PT429', message: 'slow down' };
    const slow = await setLocationModule({ location_id: LOC, module_key: 'forms', enabled: false });
    expect(slow.ok).toBe(false);
  });

  it('lists the modules that are off', async () => {
    rows = [{ module_key: 'checklists' }, { module_key: 'forms' }];
    expect(await listDisabledModules('o', LOC)).toEqual({
      ok: true,
      data: ['checklists', 'forms'],
    });
  });
});
