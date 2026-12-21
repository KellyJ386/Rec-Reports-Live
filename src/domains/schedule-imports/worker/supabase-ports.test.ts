import { describe, expect, it } from 'vitest';
import type { SupabaseClient } from '@supabase/supabase-js';
import type { Database } from '@/lib/supabase/database.types';
import { PortError } from '@/lib/cron/error-class';
import { createImportAlertPort } from './supabase-ports';

function client(results: Record<string, { data: unknown; error: { code: string } | null }>) {
  const calls: { name: string; args: unknown }[] = [];
  const c = {
    rpc: async (name: string, args: unknown) => {
      calls.push({ name, args });
      return results[name] ?? { data: null, error: null };
    },
  } as unknown as SupabaseClient<Database>;
  return { c, calls };
}

describe('createImportAlertPort', () => {
  it('calls only the two worker functions and converts the rows', async () => {
    const { c, calls } = client({
      worker_import_alert_recipients: {
        data: [{ person_id: 'p1', reason: 'facility_admin' }],
        error: null,
      },
      worker_import_alert_for_event: {
        data: [
          {
            source_id: 's1',
            organization_id: 'o',
            location_id: 'l1',
            location_name: 'Lakeside',
            source_name: 'Town',
            last_status: 'failed',
          },
        ],
        error: null,
      },
    });
    const port = createImportAlertPort(c);
    expect(await port.recipients('e1')).toEqual([{ personId: 'p1', reason: 'facility_admin' }]);
    expect(await port.place('e1')).toEqual({
      sourceId: 's1',
      locationId: 'l1',
      locationName: 'Lakeside',
      sourceName: 'Town',
    });
    expect(calls.map((x) => x.name)).toEqual([
      'worker_import_alert_recipients',
      'worker_import_alert_for_event',
    ]);
  });

  it('an empty answer is no place; an error carries the code only', async () => {
    const { c } = client({
      worker_import_alert_for_event: { data: [], error: null },
      worker_import_alert_recipients: { data: null, error: { code: '42501' } },
    });
    const port = createImportAlertPort(c);
    expect(await port.place('e1')).toBeNull();
    await expect(port.recipients('e1')).rejects.toBeInstanceOf(PortError);
    await expect(port.recipients('e1')).rejects.toMatchObject({ code: '42501' });
  });
});
