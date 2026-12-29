import { beforeEach, describe, expect, it, vi } from 'vitest';

type RpcCall = { name: string; args: Record<string, unknown> };
const calls: RpcCall[] = [];
const selects: [string, string][] = [];
const filters: [string, ...unknown[]][] = [];
let rpcResult: { data: unknown; error: unknown } = { data: null, error: null };

vi.mock('@/lib/supabase/server', () => ({
  createClient: async () => ({
    rpc: async (name: string, args: Record<string, unknown>) => {
      calls.push({ name, args });
      return rpcResult;
    },
    from: (table: string) => ({
      select: (columns: string) => {
        selects.push([table, columns]);
        const chain: Record<string, unknown> = {};
        for (const m of ['eq', 'neq', 'ilike', 'lt', 'order']) {
          chain[m] = (...args: unknown[]) => {
            filters.push([m, ...args]);
            return chain;
          };
        }
        chain.range = async () => ({ data: [], error: null, count: 0 });
        chain.maybeSingle = async () => ({ data: null, error: null });
        return chain;
      },
    }),
  }),
}));

import {
  closedLabel,
  disposalsFor,
  isPastHold,
  parseEarlierClosings,
  searchPattern,
} from './logic';
import { holdDaysSchema, lostItemRecordSchema, lostItemReturnSchema } from './schemas';
import {
  getHoldDays,
  getLostItemDetails,
  listClosedItems,
  listHeldItems,
  recordLostItem,
  returnLostItem,
} from './service';

const ID = '11111111-1111-4111-8111-111111111111';
const ID2 = '22222222-2222-4222-8222-222222222222';
const ITEM = {
  location_id: ID,
  client_submission_id: ID2,
  found_at: null,
  category: 'bottle' as const,
  description: 'Blue bottle',
  space_id: null,
  found_place: '  ',
  kept_at: 'Bin 2',
};

const CLOSING = {
  status: 'returned',
  disposal: null,
  returned_to: 'Pat',
  note: null,
  closed_at: '2026-12-01T12:00:00Z',
  closed_by_name: 'Sam',
};

beforeEach(() => {
  calls.length = 0;
  selects.length = 0;
  filters.length = 0;
  rpcResult = { data: ID, error: null };
});

describe('lost and found input', () => {
  it('needs a kind and a description, and takes no unknown key', () => {
    expect(lostItemRecordSchema.safeParse(ITEM).success).toBe(true);
    expect(lostItemRecordSchema.safeParse({ ...ITEM, description: ' ' }).success).toBe(false);
    expect(lostItemRecordSchema.safeParse({ ...ITEM, category: 'car' }).success).toBe(false);
    expect(lostItemRecordSchema.safeParse({ ...ITEM, status: 'returned' }).success).toBe(false);
  });
  it('needs a name to hand an item back', () => {
    expect(
      lostItemReturnSchema.safeParse({ item_id: ID, returned_to: ' ', note: null }).success,
    ).toBe(false);
  });
  it('keeps items for 1 to 365 whole days', () => {
    const days = (hold_days: string) => holdDaysSchema.safeParse({ location_id: ID, hold_days });
    expect(days('30').success).toBe(true);
    for (const bad of ['0', '366', '1.5', 'x', '']) expect(days(bad).success).toBe(false);
  });
});

describe('lost and found helpers', () => {
  it('treats what someone typed as plain characters', () => {
    expect(searchPattern('  ')).toBeNull();
    expect(searchPattern('50%_\\ off')).toBe('%50\\%\\_\\\\ off%');
  });
  it('is past its holding time only after the last day, like the database', () => {
    const found = '2026-12-01T12:00:00Z';
    const end = Date.parse('2026-12-31T12:00:00Z');
    expect(isPastHold(found, 30, end)).toBe(false);
    expect(isPastHold(found, 30, end + 1)).toBe(true);
  });
  it('lets only the police have an item before its time is over', () => {
    expect(disposalsFor(false)).toEqual(['police']);
    expect(disposalsFor(true)).toEqual(['donated', 'thrown_out', 'police']);
    expect(parseEarlierClosings('x')).toEqual([]);
  });
  it('says what happened to a closed item', () => {
    expect(closedLabel({ status: 'held', disposal: null })).toBeNull();
    expect(closedLabel({ status: 'returned', disposal: null })).toBe('Collected');
    expect(closedLabel({ status: 'disposed', disposal: 'police' })).toBe('Handed to the police');
  });
});

describe('lost and found services', () => {
  it('logs an item with its submission id and blanks as nothing', async () => {
    expect(await recordLostItem(ITEM)).toEqual({ ok: true, data: ID });
    expect(calls).toEqual([
      {
        name: 'record_lost_item',
        args: {
          p_location_id: ID,
          p_category: 'bottle',
          p_description: 'Blue bottle',
          p_client_submission_id: ID2,
          p_space_id: null,
          p_found_place: null,
          p_kept_at: 'Bin 2',
          p_found_at: null,
        },
      },
    ]);
  });
  it('never selects who collected an item or the note from the table', async () => {
    await listHeldItems(ID, ID, { pattern: null, category: null, foundBefore: null }, 1);
    await listClosedItems(ID, ID, 1);
    expect(selects.length).toBeGreaterThan(0);
    for (const [table, columns] of selects) {
      expect(table).toBe('lost_items');
      expect(columns).not.toMatch(
        /returned_to|closing_note|earlier_closings|client_submission_id|\*/,
      );
    }
    rpcResult = {
      data: [
        {
          recorded_by_name: 'A',
          returned_to: 'B',
          closing_note: null,
          closed_by_name: null,
          earlier_closings: [CLOSING, CLOSING],
        },
      ],
      error: null,
    };
    const d = await getLostItemDetails(ID);
    expect(d.ok && d.data?.returned_to).toBe('B');
    expect(d.ok && d.data?.earlier).toEqual([CLOSING, CLOSING]);
    expect(calls).toEqual([{ name: 'lost_item_details', args: { p_item_id: ID } }]);
  });
  it('lists held items of one location, narrowed by what was asked', async () => {
    await listHeldItems(
      ID,
      ID2,
      { pattern: '%blue%', category: 'bottle', foundBefore: '2026-12-01T00:00:00Z' },
      1,
    );
    expect(filters).toEqual(
      expect.arrayContaining([
        ['eq', 'organization_id', ID],
        ['eq', 'location_id', ID2],
        ['eq', 'status', 'held'],
        ['ilike', 'description', '%blue%'],
        ['eq', 'category', 'bottle'],
        ['lt', 'found_at', '2026-12-01T00:00:00Z'],
      ]),
    );
  });
  it('keeps 30 days until someone changes it, and maps a refusal to a plain sentence', async () => {
    expect(await getHoldDays(ID, ID)).toEqual({ ok: true, data: 30 });
    rpcResult = { data: null, error: { code: '22023', message: 'this item is no longer held' } };
    expect(await returnLostItem({ item_id: ID, returned_to: 'Sam', note: '' })).toEqual({
      ok: false,
      message: 'This item is already closed. Reload the page.',
    });
    expect(calls[0]?.args).toEqual({ p_item_id: ID, p_returned_to: 'Sam', p_note: null });
  });
});
