import { beforeEach, describe, expect, it, vi } from 'vitest';

type RpcCall = { name: string; args: Record<string, unknown> };
const calls: RpcCall[] = [];
const filters: [string, unknown][] = [];
let rpcResult: { data: unknown; error: unknown } = { data: null, error: null };
let rows: unknown[] = [];

vi.mock('@/lib/supabase/server', () => ({
  createClient: async () => ({
    rpc: async (name: string, args: Record<string, unknown>) => {
      calls.push({ name, args });
      return rpcResult;
    },
    from: (table: string) => ({
      select: (columns: string) => {
        filters.push(['from', [table, columns]]);
        const chain: Record<string, unknown> = {};
        for (const m of ['eq', 'is', 'not', 'order']) {
          chain[m] = (...a: unknown[]) => {
            filters.push([m, a]);
            return chain;
          };
        }
        chain.limit = async (n: number) => {
          filters.push(['limit', [n]]);
          return { data: rows, error: null };
        };
        chain.maybeSingle = async () => ({ data: rows[0] ?? null, error: null });
        return chain;
      },
    }),
  }),
}));

import {
  HOLD_LIST_LIMIT,
  approveAuditDestruction,
  downloadRetentionArchive,
  listLegalHolds,
  placeLegalHold,
  releaseLegalHold,
  setRetentionSetting,
} from './service';

const ORG = '11111111-1111-4111-8111-111111111111';
const ID = '22222222-2222-4222-8222-222222222222';

beforeEach(() => {
  calls.length = 0;
  filters.length = 0;
  rpcResult = { data: ID, error: null };
  rows = [];
});

describe('retention writes', () => {
  it('sets a keep period with every argument named', async () => {
    await setRetentionSetting({
      organization_id: ORG,
      location_id: null,
      record_type: 'tasks',
      keep_days: null,
      auto_purge: false,
    });
    expect(calls).toEqual([
      {
        name: 'set_retention_setting',
        args: {
          p_organization_id: ORG,
          p_location_id: null,
          p_record_type: 'tasks',
          p_keep_days: null,
          p_auto_purge: false,
        },
      },
    ]);
  });

  it('places a record hold without dates and a range hold without an id, reasons trimmed', async () => {
    await placeLegalHold({
      scope: 'record',
      organization_id: ORG,
      record_type: 'incidents',
      record_id: ID,
      reason: '  Claim 42 ',
    });
    await placeLegalHold({
      scope: 'range',
      organization_id: ORG,
      location_id: null,
      record_type: null,
      from_date: '2026-01-01',
      until_date: '2026-01-31',
      reason: 'Inspection',
    });
    expect(calls[0]?.args).toMatchObject({
      p_record_id: ID,
      p_from_date: null,
      p_until_date: null,
      p_location_id: null,
      p_reason: 'Claim 42',
    });
    expect(calls[1]?.args).toMatchObject({
      p_record_id: null,
      p_record_type: null,
      p_from_date: '2026-01-01',
      p_until_date: '2026-01-31',
    });
  });

  it('maps a refusal to plain words', async () => {
    rpcResult = {
      data: null,
      error: { code: '22023', message: 'this hold was released already' },
    };
    expect(await releaseLegalHold({ hold_id: ID, reason: 'Done' })).toEqual({
      ok: false,
      message: 'This hold was released already. Reload the page.',
    });
    rpcResult = { data: null, error: { code: '22023', message: 'a second admin must approve' } };
    const r = await approveAuditDestruction(ID);
    expect(r.ok).toBe(false);
  });
});

describe('retention reads', () => {
  it('returns the first download row, or null', async () => {
    rpcResult = {
      data: [{ file_name: 'tasks-2020-03-abcdef12.csv', csv: 'x', sha256: 'y' }],
      error: null,
    };
    const r = await downloadRetentionArchive(ID);
    expect(r).toEqual({
      ok: true,
      data: { file_name: 'tasks-2020-03-abcdef12.csv', csv: 'x', sha256: 'y' },
    });
    rpcResult = { data: [], error: null };
    expect(await downloadRetentionArchive(ID)).toEqual({ ok: true, data: null });
  });

  it('lists active holds of the organization only, bounded', async () => {
    await listLegalHolds(ORG, 'active');
    expect(filters).toContainEqual(['eq', ['organization_id', ORG]]);
    expect(filters).toContainEqual(['is', ['released_at', null]]);
    expect(filters).toContainEqual(['limit', [HOLD_LIST_LIMIT]]);
  });

  it('lists released holds newest release first', async () => {
    await listLegalHolds(ORG, 'released');
    expect(filters).toContainEqual(['not', ['released_at', 'is', null]]);
    expect(filters).toContainEqual(['order', ['released_at', { ascending: false }]]);
  });
});
