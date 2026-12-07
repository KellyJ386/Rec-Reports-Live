import { describe, expect, it } from 'vitest';
import type { SupabaseClient } from '@supabase/supabase-js';
import type { Database } from '@/lib/supabase/database.types';
import { createChecklistPort } from './supabase-ports';

function client(results: Record<string, { data: unknown; error: { code: string } | null }>) {
  const calls: { name: string; args: unknown }[] = [];
  const c = {
    rpc: async (name: string, args?: unknown) => {
      calls.push({ name, args });
      return results[name] ?? { data: null, error: null };
    },
  } as unknown as SupabaseClient<Database>;
  return { c, calls };
}

describe('checklist worker port', () => {
  it('calls only the two worker functions, with the horizon', async () => {
    const { c, calls } = client({
      generate_checklist_runs: { data: 4, error: null },
      mark_missed_checklist_runs: { data: 1, error: null },
    });
    const port = createChecklistPort(c);
    expect(await port.generateRuns(24)).toBe(4);
    expect(await port.markMissed()).toBe(1);
    expect(calls).toEqual([
      { name: 'generate_checklist_runs', args: { p_horizon_hours: 24 } },
      { name: 'mark_missed_checklist_runs', args: undefined },
    ]);
  });

  it('throws an error that carries the code and never the database message', async () => {
    const { c } = client({
      generate_checklist_runs: { data: null, error: { code: '42501' } },
    });
    const error = await createChecklistPort(c)
      .generateRuns(24)
      .catch((e: unknown) => e);
    expect(error).toMatchObject({ name: 'PortError', code: '42501' });
  });
});
