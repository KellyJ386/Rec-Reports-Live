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

import { STARTER_KEYS, STARTER_LABELS, starterApplySchema } from './schemas';
import { applyStarterChecklists } from './service';

const ID = '11111111-1111-4111-8111-111111111111';

beforeEach(() => {
  calls.length = 0;
  rpcResult = { data: null, error: null };
});

describe('starter checklists', () => {
  it('knows the eighteen keys of private.starter_checklist_keys and a name for each', () => {
    expect([...STARTER_KEYS]).toEqual([
      'pool_opening',
      'pool_closing',
      'gym_opening',
      'gym_closing',
      'fitness_floor_walk',
      'building_close',
      'restroom_check',
      'locker_room_check',
      'front_desk_open',
      'front_desk_close',
      'weight_room_check',
      'studio_check',
      'court_changeover',
      'field_inspection',
      'playground_inspection',
      'room_turnover',
      'aed_first_aid_check',
      'fire_safety_walk',
    ]);
    for (const k of STARTER_KEYS) expect(STARTER_LABELS[k].length).toBeGreaterThan(0);
  });

  it('takes 1 to 18 different keys from the list', () => {
    expect(starterApplySchema.safeParse({ location_id: ID, keys: ['pool_opening'] }).success).toBe(
      true,
    );
    expect(starterApplySchema.safeParse({ location_id: ID, keys: [...STARTER_KEYS] }).success).toBe(
      true,
    );
    expect(starterApplySchema.safeParse({ location_id: ID, keys: [] }).success).toBe(false);
    expect(starterApplySchema.safeParse({ location_id: ID, keys: ['sauna_open'] }).success).toBe(
      false,
    );
    expect(
      starterApplySchema.safeParse({ location_id: ID, keys: ['pool_opening', 'pool_opening'] })
        .success,
    ).toBe(false);
    expect(starterApplySchema.safeParse({ keys: ['pool_opening'] }).success).toBe(false);
  });

  it('calls apply_starter_checklists and returns the ids made', async () => {
    rpcResult = { data: [ID], error: null };
    const res = await applyStarterChecklists({ location_id: ID, keys: ['gym_opening'] });
    expect(res).toEqual({ ok: true, data: [ID] });
    expect(calls[0]).toEqual({
      name: 'apply_starter_checklists',
      args: { p_location_id: ID, p_keys: ['gym_opening'] },
    });
    rpcResult = { data: null, error: null };
    expect(await applyStarterChecklists({ location_id: ID, keys: ['gym_opening'] })).toEqual({
      ok: true,
      data: [],
    });
  });

  it('says why when the database refuses', async () => {
    rpcResult = { data: null, error: { code: '42501', message: 'not allowed' } };
    const res = await applyStarterChecklists({ location_id: ID, keys: ['gym_opening'] });
    expect(res.ok).toBe(false);
  });
});
