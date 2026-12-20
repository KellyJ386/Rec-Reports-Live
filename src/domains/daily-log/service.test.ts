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
    from: () => ({
      select: () => {
        const chain: Record<string, unknown> = {};
        for (const m of ['eq', 'is', 'in', 'order']) {
          chain[m] = (...a: unknown[]) => {
            filters.push([m, a]);
            return chain;
          };
        }
        chain.limit = () => chain;
        chain.range = async () => ({ data: rows, error: null, count: rows.length });
        chain.maybeSingle = async () => ({ data: rows[0] ?? null, error: null });
        chain.then = (r: (v: unknown) => unknown) => r({ data: rows, error: null });
        return chain;
      },
    }),
  }),
}));

import {
  archiveCategory,
  findEntryBySubmission,
  listEntries,
  listMyReadEntryIds,
  markHandoffRead,
  postEntry,
  reorderCategories,
  saveCategory,
} from './service';

const ID = '11111111-1111-4111-8111-111111111111';
const ID2 = '22222222-2222-4222-8222-222222222222';

beforeEach(() => {
  calls.length = 0;
  filters.length = 0;
  rows = [];
  rpcResult = { data: null, error: null };
});

describe('daily log service', () => {
  it('post_daily_log_entry passes every argument and trims the body', async () => {
    rpcResult = { data: ID2, error: null };
    const res = await postEntry({
      location_id: ID,
      category_id: ID2,
      body: '  hello  ',
      client_submission_id: ID2,
      is_handoff: true,
      corrects_entry_id: ID,
    });
    expect(res).toEqual({ ok: true, data: ID2 });
    expect(calls[0]).toEqual({
      name: 'post_daily_log_entry',
      args: {
        p_location_id: ID,
        p_category_id: ID2,
        p_body: 'hello',
        p_client_submission_id: ID2,
        p_space_id: null,
        p_is_handoff: true,
        p_corrects_entry_id: ID,
      },
    });
  });

  it('turns a refusal into plain words and logs only a code', async () => {
    const spy = vi.spyOn(console, 'error').mockImplementation(() => {});
    rpcResult = {
      data: null,
      error: { code: '22023', message: 'an entry needs 1 to 2000 characters' },
    };
    const res = await postEntry({
      location_id: ID,
      category_id: ID2,
      body: 'SECRET-BODY',
      client_submission_id: ID2,
    });
    expect(res).toEqual({ ok: false, message: 'An entry needs 1 to 2000 characters.' });
    rpcResult = { data: null, error: { code: 'XX000', message: 'SECRET-BODY' } };
    await postEntry({
      location_id: ID,
      category_id: ID2,
      body: 'SECRET-BODY',
      client_submission_id: ID2,
    });
    expect(JSON.stringify(spy.mock.calls)).not.toContain('SECRET');
    spy.mockRestore();
  });

  it('mark_handoff_read, save and archive category call their RPCs', async () => {
    rpcResult = { data: ID, error: null };
    await markHandoffRead(ID);
    await saveCategory({ organization_id: ID, label: ' Guest ', sort_order: 10, category_id: ID2 });
    await archiveCategory(ID2, true);
    expect(calls.map((c) => c.name)).toEqual([
      'mark_handoff_read',
      'save_daily_log_category',
      'archive_daily_log_category',
    ]);
    expect(calls[1]?.args).toEqual({
      p_organization_id: ID,
      p_label: 'Guest',
      p_sort_order: 10,
      p_category_id: ID2,
    });
    expect(calls[2]?.args).toEqual({ p_category_id: ID2, p_archived: true });
  });

  it('reorder_daily_log_categories sends the whole list in one call', async () => {
    await reorderCategories(ID, [ID2, ID]);
    expect(calls).toEqual([
      { name: 'reorder_daily_log_categories', args: { p_organization_id: ID, p_ids: [ID2, ID] } },
    ]);
    rpcResult = {
      data: null,
      error: { code: '22023', message: 'list every active category once' },
    };
    const res = await reorderCategories(ID, [ID]);
    expect(res).toEqual({
      ok: false,
      message: 'The order is out of date. Reload the page and try again.',
    });
  });

  it('turns a refused correction into plain words', async () => {
    rpcResult = {
      data: null,
      error: { code: '42501', message: 'only the author or a log admin can correct an entry' },
    };
    const res = await postEntry({
      location_id: ID,
      category_id: ID2,
      body: 'x',
      client_submission_id: ID2,
      corrects_entry_id: ID,
    });
    expect(res).toEqual({
      ok: false,
      message: 'Only the person who wrote an entry, or a log admin, can correct it.',
    });
  });

  it('lists one location and one local date, newest first', async () => {
    rows = [{ id: 'e1' }];
    const res = await listEntries(ID, ID2, '2026-12-07', 1);
    expect(res.ok && res.data.rows).toEqual(rows);
    expect(filters).toContainEqual(['eq', ['business_date', '2026-12-07']]);
    expect(filters).toContainEqual(['eq', ['location_id', ID2]]);
    expect(filters).toContainEqual(['order', ['created_at', { ascending: false }]]);
  });

  it('reads my reads only for the entries asked about', async () => {
    const none = await listMyReadEntryIds(ID, ID2, []);
    expect(none.ok && none.data.size).toBe(0);
    rows = [{ entry_id: 'e1' }];
    const res = await listMyReadEntryIds(ID, ID2, ['e1', 'e2']);
    expect(res.ok && [...res.data]).toEqual(['e1']);
    expect(filters).toContainEqual(['eq', ['person_id', ID2]]);
  });
});

describe('findEntryBySubmission (offline replays)', () => {
  it("looks up this person's entry by submission id", async () => {
    rows = [{ id: ID2 }];
    expect(await findEntryBySubmission(ID, ID2, ID)).toEqual({ ok: true, data: ID2 });
    expect(filters).toEqual([
      ['eq', ['organization_id', ID]],
      ['eq', ['author_person_id', ID2]],
      ['eq', ['client_submission_id', ID]],
    ]);
  });
  it('answers null when nothing arrived yet', async () => {
    expect(await findEntryBySubmission(ID, ID2, ID)).toEqual({ ok: true, data: null });
  });
});
