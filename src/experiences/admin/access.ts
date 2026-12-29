import 'server-only';
// What the signed-in user may open under /app/admin. Used to choose which links to show and
// to guard each page. These checks ask the database (has_role / has_permission) through the
// user's own session, the same questions the require* guards in src/lib/auth ask, but answer
// true/false so a link can be hidden. Every Server Action still calls a require* guard and
// the database (RLS) has the final say.
import { cache } from 'react';
import { notFound, redirect } from 'next/navigation';
import { createClient } from '@/lib/supabase/server';
import {
  getActiveOrganization,
  getSessionContext,
  redirectIfMfaPending,
  requireOrgMember,
} from '@/lib/auth';
import type { PermissionLevel } from '@/domains/identity';
import { listAllLocations, type Location } from '@/domains/organizations';
import { rinkAddonAllowed } from '@/domains/rink-link';

export type AdminAccess = {
  /** Admin role at organization scope (or platform admin). */
  isOrgAdmin: boolean;
  /** Admin of the organization or of at least one location. */
  canLocations: boolean;
  /** locations_spaces >= edit at organization scope or some location. */
  canSpaces: boolean;
  /** locations_spaces >= edit at organization scope (space kinds). */
  canSpaceKinds: boolean;
  /** people_roles >= edit somewhere (can see people; assign job titles). */
  canPeople: boolean;
  /** people_roles = admin somewhere (add people, change roles and overrides). */
  canPeopleAdmin: boolean;
  /** audit_log >= view somewhere. */
  canAudit: boolean;
  /** tasks = admin somewhere (task board, templates, rules). */
  canTasks: boolean;
  /** communications = admin somewhere (write and manage notices). */
  canNotices: boolean;
  /** staff_schedule >= edit somewhere (build and publish schedules, templates). */
  canSchedule: boolean;
  /** staff_schedule = admin somewhere (positions, qualifications, override rules). */
  canScheduleAdmin: boolean;
  /** shift_swaps = admin or availability_time_off = admin somewhere (decide requests). */
  canScheduleRequests: boolean;
  /** forms >= view somewhere (see forms; edit them only with admin). */
  canForms: boolean;
  /** checklists = admin somewhere (assignments). */
  canChecklists: boolean;
  /** incidents = admin somewhere (review incident reports). */
  canIncidents: boolean;
  /** accidents >= view somewhere (see that accidents happened; details need admin). */
  canAccidents: boolean;
  /** incidents = admin at organization scope (the choices on the report forms). */
  canIncidentChoices: boolean;
  /** daily_log = admin at organization scope (the log categories). */
  canLogCategories: boolean;
  /** headcounts = admin somewhere (counting points). */
  canHeadcountPoints: boolean;
  /** facility_schedule = admin somewhere (booking tasks, coverage rules, coverage gaps). */
  canFacility: boolean;
  /** equipment >= view somewhere (the asset list; changes need admin at that location). */
  canEquipment: boolean;
  /** equipment = admin at organization scope (the asset categories). */
  canAssetCategories: boolean;
  /** maintenance = admin somewhere (requests, work orders, preventive plans). */
  canMaintenance: boolean;
  /** time_clock = admin somewhere (the day's shifts and punches, fixes, missed punches). */
  canTimeClock: boolean;
  /** audit_log = admin at organization scope (keep periods, archives, audit log deletions). */
  canRetention: boolean;
  /** audit_log = admin somewhere (place and release legal holds there). */
  canLegalHold: boolean;
  /** documents = admin somewhere (add, replace, archive documents; old versions). */
  canDocuments: boolean;
  /** certifications = admin somewhere (the "Expiring" view of qualifications). */
  canCertifications: boolean;
  /** reports = admin somewhere (who gets the report emails, slice 7e). */
  canReportEmails: boolean;
  /** billing >= view somewhere (customers, invoices, aging, contracts). */
  canBilling: boolean;
  /** billing = admin somewhere (rate cards, settings, void an invoice). */
  canBillingAdmin: boolean;
  /** readings = admin somewhere (reading types, starters, the day's readings and missed logs). */
  canReadings: boolean;
  /** lost_found = admin somewhere (the holding time, giving items away, who collected them). */
  canLostFound: boolean;
  /** checkout = admin somewhere (what may be lent, the loan history). */
  canCheckout: boolean;
  /** A platform admin, or rink_modules = admin somewhere while the RinkReports add-on is allowed (ADR-0010). */
  canRinkLink: boolean;
  /** A platform admin (allows or withdraws the RinkReports add-on). */
  isPlatformAdmin: boolean;
};

const hasRole = cache(async (orgId: string, locationId: string | null, role: string) => {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('has_role', {
    p_organization_id: orgId,
    p_location_id: locationId,
    p_role_key: role,
  });
  if (error) return false;
  return data === true;
});

export const hasPermission = cache(
  async (orgId: string, locationId: string | null, moduleKey: string, level: PermissionLevel) => {
    const supabase = await createClient();
    const { data, error } = await supabase.rpc('has_permission', {
      p_organization_id: orgId,
      p_location_id: locationId,
      p_module_key: moduleKey,
      p_min_level: level,
    });
    if (error) return false;
    return data === true;
  },
);

/**
 * The same question as hasPermission, with a failed lookup kept apart from a "no": callers that
 * must not turn a database error into a refusal (the offline sync answers `retry`) use this.
 */
export async function checkPermission(
  orgId: string,
  locationId: string | null,
  moduleKey: string,
  level: PermissionLevel,
): Promise<'yes' | 'no' | 'error'> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('has_permission', {
    p_organization_id: orgId,
    p_location_id: locationId,
    p_module_key: moduleKey,
    p_min_level: level,
  });
  if (error) return 'error';
  return data === true ? 'yes' : 'no';
}

async function myLocationIds(orgId: string): Promise<string[]> {
  const ctx = await getSessionContext();
  const ids = ctx.roleAssignments
    .filter((a) => a.organizationId === orgId && a.locationId !== null)
    .map((a) => a.locationId as string);
  return [...new Set(ids)];
}

export async function permissionAnywhere(
  orgId: string,
  moduleKey: string,
  level: PermissionLevel,
): Promise<boolean> {
  const locations = await myLocationIds(orgId);
  const checks = [
    hasPermission(orgId, null, moduleKey, level),
    ...locations.map((id) => hasPermission(orgId, id, moduleKey, level)),
  ];
  return (await Promise.all(checks)).some(Boolean);
}

export const getAdminAccess = cache(async (orgId: string): Promise<AdminAccess> => {
  const locations = await myLocationIds(orgId);
  const [
    isOrgAdmin,
    locationAdmin,
    canSpaces,
    canSpaceKinds,
    canPeople,
    canPeopleAdmin,
    canAudit,
    canTasks,
    canNotices,
    canSchedule,
    canScheduleAdmin,
    swapsAdmin,
    timeOffAdmin,
    canForms,
    canChecklists,
    canIncidents,
    canAccidents,
    canIncidentChoices,
    canLogCategories,
    canHeadcountPoints,
    canFacility,
    canEquipment,
    canAssetCategories,
    canMaintenance,
    canTimeClock,
    canRetention,
    canLegalHold,
    canDocuments,
    canCertifications,
    canReportEmails,
    canBilling,
    canBillingAdmin,
    canReadings,
    canLostFound,
    canCheckout,
    rinkAdmin,
    ctx,
    rinkAddon,
  ] = await Promise.all([
    hasRole(orgId, null, 'admin'),
    Promise.all(locations.map((id) => hasRole(orgId, id, 'admin'))).then((r) => r.some(Boolean)),
    permissionAnywhere(orgId, 'locations_spaces', 'edit'),
    hasPermission(orgId, null, 'locations_spaces', 'edit'),
    permissionAnywhere(orgId, 'people_roles', 'edit'),
    permissionAnywhere(orgId, 'people_roles', 'admin'),
    permissionAnywhere(orgId, 'audit_log', 'view'),
    permissionAnywhere(orgId, 'tasks', 'admin'),
    permissionAnywhere(orgId, 'communications', 'admin'),
    permissionAnywhere(orgId, 'staff_schedule', 'edit'),
    permissionAnywhere(orgId, 'staff_schedule', 'admin'),
    permissionAnywhere(orgId, 'shift_swaps', 'admin'),
    permissionAnywhere(orgId, 'availability_time_off', 'admin'),
    permissionAnywhere(orgId, 'forms', 'view'),
    permissionAnywhere(orgId, 'checklists', 'admin'),
    permissionAnywhere(orgId, 'incidents', 'admin'),
    permissionAnywhere(orgId, 'accidents', 'view'),
    hasPermission(orgId, null, 'incidents', 'admin'),
    hasPermission(orgId, null, 'daily_log', 'admin'),
    permissionAnywhere(orgId, 'headcounts', 'admin'),
    permissionAnywhere(orgId, 'facility_schedule', 'admin'),
    permissionAnywhere(orgId, 'equipment', 'view'),
    hasPermission(orgId, null, 'equipment', 'admin'),
    permissionAnywhere(orgId, 'maintenance', 'admin'),
    permissionAnywhere(orgId, 'time_clock', 'admin'),
    hasPermission(orgId, null, 'audit_log', 'admin'),
    permissionAnywhere(orgId, 'audit_log', 'admin'),
    permissionAnywhere(orgId, 'documents', 'admin'),
    permissionAnywhere(orgId, 'certifications', 'admin'),
    permissionAnywhere(orgId, 'reports', 'admin'),
    permissionAnywhere(orgId, 'billing', 'view'),
    permissionAnywhere(orgId, 'billing', 'admin'),
    permissionAnywhere(orgId, 'readings', 'admin'),
    permissionAnywhere(orgId, 'lost_found', 'admin'),
    permissionAnywhere(orgId, 'checkout', 'admin'),
    permissionAnywhere(orgId, 'rink_modules', 'admin'),
    getSessionContext(),
    rinkAddonAllowed(orgId),
  ]);
  return {
    isOrgAdmin,
    canLocations: isOrgAdmin || locationAdmin,
    canSpaces,
    canSpaceKinds,
    canPeople,
    canPeopleAdmin,
    canAudit,
    canTasks,
    canNotices,
    canSchedule,
    canScheduleAdmin,
    canScheduleRequests: swapsAdmin || timeOffAdmin,
    canForms,
    canChecklists,
    canIncidents,
    canAccidents,
    canIncidentChoices,
    canLogCategories,
    canHeadcountPoints,
    canFacility,
    canEquipment,
    canAssetCategories,
    canMaintenance,
    canTimeClock,
    canRetention,
    canLegalHold,
    canDocuments,
    canCertifications,
    canReportEmails,
    canBilling,
    canBillingAdmin,
    canReadings,
    canLostFound,
    canCheckout,
    canRinkLink: ctx.isPlatformAdmin || (rinkAdmin && rinkAddon.ok && rinkAddon.data),
    isPlatformAdmin: ctx.isPlatformAdmin,
  };
});

export type AdminContext = { orgId: string; orgName: string; access: AdminAccess };

/**
 * For pages: the active organization (or back to /app to choose one), the caller's
 * membership, and the access flags. Pass `area` to answer 404 unless that flag is true.
 */
export async function requireAdminArea(area?: keyof AdminAccess): Promise<AdminContext> {
  // An admin whose session is not aal2 has no active organization as far as the database is
  // concerned: send them to the code or set-up screen, not to /app or a 404.
  await redirectIfMfaPending();
  const active = await getActiveOrganization();
  if (!active) redirect('/app');
  await requireOrgMember(active.organizationId);
  const access = await getAdminAccess(active.organizationId);
  if (area && !access[area]) notFound();
  return { orgId: active.organizationId, orgName: active.organizationName, access };
}

/** For actions that act on a person without a known scope: people_roles = admin somewhere, else 404. */
export async function requirePeopleAdmin(orgId: string): Promise<void> {
  await requireOrgMember(orgId);
  if (!(await getAdminAccess(orgId)).canPeopleAdmin) notFound();
}

/**
 * Active locations where the caller has locations_spaces >= edit: every location when they
 * hold it at organization scope, else the locations they are assigned to. Each one is checked
 * with the database, so an override that lowers the level is respected. For the "Spaces" list
 * that managers without an admin role use to reach their locations' spaces and closures.
 */
export async function getManageableSpaceLocations(
  orgId: string,
): Promise<{ ok: true; data: Location[] } | { ok: false; message: string }> {
  const all = await listAllLocations(orgId);
  if (!all.ok) return all;
  const orgWide = await hasPermission(orgId, null, 'locations_spaces', 'edit');
  const mine = new Set(await myLocationIds(orgId));
  const candidates = orgWide ? all.data : all.data.filter((l) => mine.has(l.id));
  const checks = await Promise.all(
    candidates.map((l) => hasPermission(orgId, l.id, 'locations_spaces', 'edit')),
  );
  return { ok: true, data: candidates.filter((_, i) => checks[i]) };
}

/**
 * Active locations where the caller holds `level` or more on a module: every location when they
 * hold it at organization scope, else the locations they are assigned to. Each one is checked
 * with the database, so an override that lowers the level is respected.
 */
export async function getLocationsWithPermission(
  orgId: string,
  moduleKey: string,
  level: PermissionLevel,
): Promise<{ ok: true; data: Location[]; orgWide: boolean } | { ok: false; message: string }> {
  const all = await listAllLocations(orgId);
  if (!all.ok) return all;
  const orgWide = await hasPermission(orgId, null, moduleKey, level);
  const mine = new Set(await myLocationIds(orgId));
  const candidates = orgWide ? all.data : all.data.filter((l) => mine.has(l.id));
  const checks = await Promise.all(
    candidates.map((l) => hasPermission(orgId, l.id, moduleKey, level)),
  );
  return { ok: true, data: candidates.filter((_, i) => checks[i]), orgWide };
}
