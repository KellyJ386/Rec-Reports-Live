import 'server-only';
// Loads admin_attention for every location the caller can list (the same list as the admin home,
// read with their own session, so RLS decides), at most MAX_ATTENTION_LOCATIONS, a few calls at a
// time. Through the organizations domain service only; the database does the counting.
import { getAdminAttention, listAllLocations } from '@/domains/organizations';
import { MAX_ATTENTION_LOCATIONS, mapLimited, type LocationAttention } from './attention-compare';

const PARALLEL = 8;

export type AllAttention =
  | { ok: true; data: LocationAttention[]; total: number; truncated: boolean }
  | { ok: false; message: string };

export async function loadAllAttention(orgId: string): Promise<AllAttention> {
  const locations = await listAllLocations(orgId);
  if (!locations.ok) return locations;
  const total = locations.data.length;
  const places = locations.data.slice(0, MAX_ATTENTION_LOCATIONS);
  const data = await mapLimited(places, PARALLEL, async (l): Promise<LocationAttention> => {
    const r = await getAdminAttention(l.id);
    return r.ok
      ? { id: l.id, name: l.name, attention: r.data, error: null }
      : { id: l.id, name: l.name, attention: null, error: r.message };
  });
  return { ok: true, data, total, truncated: total > places.length };
}
