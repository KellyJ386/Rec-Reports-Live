import { beforeEach, describe, expect, it, vi } from 'vitest';

type RpcCall = { name: string; args: Record<string, unknown> };
const calls: RpcCall[] = [];
const selects: [string, string][] = [];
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
        for (const m of ['eq', 'is', 'gte', 'lt', 'order']) chain[m] = () => chain;
        chain.range = async () => ({ data: [], error: null, count: 0 });
        return chain;
      },
    }),
  }),
}));

import {
  listReadingTypes,
  listReadings,
  missedLogsDay,
  readingsDay,
  recordReading,
  saveReadingType,
} from './service';

const ID = '11111111-1111-4111-8111-111111111111';
const ID2 = '22222222-2222-4222-8222-222222222222';

beforeEach(() => {
  calls.length = 0;
  selects.length = 0;
  rpcResult = { data: ID, error: null };
});

describe('readings services', () => {
  it('records with the submission id, a trimmed note, and no time when none is given', async () => {
    expect(
      await recordReading({
        reading_type_id: ID,
        value: 0.5,
        client_submission_id: ID2,
        action_note: '  Added chlorine  ',
      }),
    ).toEqual({ ok: true, data: ID });
    expect(calls[0]).toEqual({
      name: 'record_reading',
      args: {
        p_reading_type_id: ID,
        p_value: 0.5,
        p_client_submission_id: ID2,
        p_taken_at: null,
        p_action_note: 'Added chlorine',
        p_corrects_reading_id: null,
      },
    });
  });

  it('saves times as full times and a blank unit as none', async () => {
    await saveReadingType({
      location_id: ID,
      name: ' Cooler ',
      unit: '  ',
      min_value: null,
      max_value: 41,
      decimals: 0,
      schedule_kind: 'times',
      times: ['08:00', '14:00'],
      every_minutes: null,
      window_start: null,
      window_end: null,
      days: [1, 2, 3, 4, 5, 6, 7],
      grace_minutes: 30,
    });
    expect(calls[0]?.name).toBe('save_reading_type');
    expect(calls[0]?.args).toMatchObject({
      p_name: 'Cooler',
      p_unit: null,
      p_times: ['08:00:00', '14:00:00'],
    });
  });

  it('shows staff readings without a note or a person', async () => {
    await listReadings(ID, ID2, { start: 'a', end: 'b' }, 1);
    await listReadingTypes(ID, ID2);
    const readings = selects.find(([t]) => t === 'readings')?.[1] ?? '';
    expect(readings).not.toMatch(/action_note|person|client_submission/);
    expect(selects.map(([t]) => t)).toEqual(['readings', 'reading_types']);
  });

  it('turns the day views into numbers and name lists', async () => {
    rpcResult = {
      data: [
        {
          reading_id: ID,
          reading_type_id: ID2,
          reading_type_name: 'pH',
          value: '7.9',
          unit: null,
          min_value: '7.0',
          max_value: '7.8',
          out_of_range: true,
          action_note: 'Added acid',
          taken_at: '2026-07-01T12:00:00Z',
          taken_by_name: 'Sam',
          corrects_reading_id: null,
          corrected: false,
          events_capped: false,
        },
      ],
      error: null,
    };
    const day = await readingsDay(ID, '2026-07-01');
    expect(day.ok && day.data[0]).toMatchObject({ value: 7.9, min_value: 7, max_value: 7.8 });
    rpcResult = {
      data: [
        {
          kind: 'reading',
          item_id: ID,
          subject_id: ID2,
          subject_name: 'pH',
          due_at: '2026-07-01T12:00:00Z',
          covered: false,
          flagged: true,
          on_duty_names: null,
        },
        {
          kind: 'checklist',
          item_id: ID2,
          subject_id: ID,
          subject_name: 'Opening',
          due_at: '2026-07-01T13:00:00Z',
          covered: false,
          flagged: false,
          on_duty_names: [],
        },
        { kind: 'other', item_id: ID },
      ],
      error: null,
    };
    const missed = await missedLogsDay(ID, '2026-07-01');
    expect(missed.ok && missed.data).toEqual([
      // Null (no staff_schedule view, review fix L6) stays null: not "No one on the schedule".
      expect.objectContaining({ kind: 'reading', on_duty_names: null }),
      expect.objectContaining({ kind: 'checklist', on_duty_names: [] }),
    ]);
    expect(calls.map((c) => c.name)).toEqual(['readings_day', 'missed_logs_day']);
  });

  it('passes a refusal through as its sentence', async () => {
    rpcResult = {
      data: null,
      error: { code: '22023', message: 'say what was done (1 to 500 characters)' },
    };
    const r = await recordReading({ reading_type_id: ID, value: 99, client_submission_id: ID2 });
    expect(r.ok).toBe(false);
    expect(!r.ok && r.message).toBe('Out of range: say what was done (up to 500 characters).');
  });
});
