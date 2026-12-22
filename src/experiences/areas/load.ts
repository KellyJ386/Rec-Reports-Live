import 'server-only';
// What the Area pages need from other domains, only through their exported services (rule 2).
import { requireAdminArea } from '@/experiences/admin/access';
import { listAllLocations } from '@/domains/organizations';
import { listSpaces } from '@/domains/resources';

/** Admins who run any module tied to a space see the areas; everyone else gets a 404. */
export async function requireAreaAdmin() {
  const ctx = await requireAdminArea();
  const a = ctx.access;
  const any =
    a.canSpaces ||
    a.canFacility ||
    a.canSchedule ||
    a.canTasks ||
    a.canChecklists ||
    a.canMaintenance ||
    a.canEquipment;
  return { ...ctx, allowed: Boolean(any) };
}

export async function loadAreaPlaces(orgId: string) {
  const res = await listAllLocations(orgId);
  return res.ok ? res.data.map((l) => ({ id: l.id, name: l.name, timezone: l.timezone })) : [];
}

export async function loadAreaSpaces(orgId: string, locationId: string) {
  const res = await listSpaces(orgId, locationId);
  return res.ok ? res.data.filter((s) => !s.archived_at) : [];
}
