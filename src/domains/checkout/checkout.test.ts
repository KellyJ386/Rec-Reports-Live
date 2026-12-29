import { beforeEach, describe, expect, it, vi } from 'vitest';

type RpcCall = { name: string; args: Record<string, unknown> };
const calls: RpcCall[] = [];
let rpcResult: { data: unknown; error: unknown } = { data: null, error: null };

vi.mock('@/lib/supabase/server', () => ({
  createClient: async () => ({
    rpc: async (name: string, args: Record<string, unknown>) => {
      calls.push({ name, args });
      return rpcResult;
    },
  }),
}));

import { LOAN_CHOICES, loanText, splitDesk, type DeskRow } from './logic';
import { MAX_LOAN_MINUTES, MIN_LOAN_MINUTES, checkOutSchema, lendingSchema } from './schemas';
import { checkOutAsset, checkoutDesk, returnAsset, setAssetLending } from './service';

const ID = '11111111-1111-4111-8111-111111111111';
const ID2 = '22222222-2222-4222-8222-222222222222';
const LOAN = {
  asset_id: ID,
  borrower_kind: 'guest' as const,
  borrower_name: 'Sam',
  borrower_contact: '',
  due_at: null,
  client_submission_id: ID2,
};
const row = (over: Partial<DeskRow>): DeskRow => ({
  asset_id: ID,
  asset_name: 'Basketball',
  tag: null,
  category_name: 'Balls',
  space_name: null,
  asset_status: 'in_service',
  lendable: true,
  loan_minutes: 120,
  checkout_id: null,
  borrower_kind: null,
  borrower_name: null,
  borrower_contact: null,
  checked_out_at: null,
  due_at: null,
  overdue: false,
  ...over,
});

beforeEach(() => {
  calls.length = 0;
  rpcResult = { data: ID, error: null };
});

describe('checkout input', () => {
  it('needs a borrower and takes no unknown key', () => {
    expect(checkOutSchema.safeParse(LOAN).success).toBe(true);
    expect(checkOutSchema.safeParse({ ...LOAN, borrower_name: ' ' }).success).toBe(false);
    expect(checkOutSchema.safeParse({ ...LOAN, borrower_kind: 'dog' }).success).toBe(false);
    expect(checkOutSchema.safeParse({ ...LOAN, returned_at: 'now' }).success).toBe(false);
  });
  it('lends for 15 minutes to 30 days, and every choice on the screen fits', () => {
    const ok = (m: number | null) =>
      lendingSchema.safeParse({ asset_id: ID, lendable: true, loan_minutes: m }).success;
    expect([14, 15, 43200, 43201, 20.5].map(ok)).toEqual([false, true, true, false, false]);
    expect(ok(null)).toBe(true);
    for (const c of LOAN_CHOICES) {
      expect(c.minutes).toBeGreaterThanOrEqual(MIN_LOAN_MINUTES);
      expect(c.minutes).toBeLessThanOrEqual(MAX_LOAN_MINUTES);
    }
  });
});

describe('checkout helpers', () => {
  it('writes a loan time in whole units', () => {
    expect([30, 60, 90, 120, 1440, 10080].map(loanText)).toEqual([
      '30 minutes',
      '1 hour',
      '90 minutes',
      '2 hours',
      '1 day',
      '7 days',
    ]);
  });
  it('sorts the desk into out, ready and out of service, each row once', () => {
    const out = row({ checkout_id: ID2, lendable: true });
    const outBroken = row({ checkout_id: ID2, lendable: false });
    const ready = row({});
    const broken = row({ lendable: false, asset_status: 'out_of_service' });
    expect(splitDesk([out, outBroken, ready, broken])).toEqual({
      out: [out, outBroken],
      ready: [ready],
      unavailable: [broken],
    });
  });
});

describe('checkout services', () => {
  it('calls one database function each', async () => {
    await checkOutAsset(LOAN);
    await returnAsset({ checkout_id: ID, condition: 'damaged', note: '' });
    await setAssetLending({ asset_id: ID, lendable: false, loan_minutes: null });
    expect(calls).toEqual([
      {
        name: 'check_out_asset',
        args: {
          p_asset_id: ID,
          p_borrower_kind: 'guest',
          p_borrower_name: 'Sam',
          p_client_submission_id: ID2,
          p_borrower_contact: null,
          p_due_at: null,
        },
      },
      {
        name: 'return_asset',
        args: { p_checkout_id: ID, p_condition: 'damaged', p_note: null },
      },
      {
        name: 'set_asset_lending',
        args: { p_asset_id: ID, p_lendable: false, p_loan_minutes: null },
      },
    ]);
  });
  it('says plainly when someone has it already', async () => {
    rpcResult = { data: null, error: { code: '22023', message: 'this is already out on loan' } };
    expect(await checkOutAsset(LOAN)).toEqual({
      ok: false,
      message: 'Someone has this out already. Reload the page.',
    });
    rpcResult = { data: null, error: null };
    expect(await checkoutDesk(ID)).toEqual({ ok: true, data: [] });
  });
});
