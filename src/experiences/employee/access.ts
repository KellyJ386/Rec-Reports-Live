import 'server-only';
// What the signed-in person may do on the staff screens under /app. Like the admin access
// file, these checks only choose what to show; every Server Action still calls a require*
// guard and the database (RLS and the RPCs) has the final say.
import { cache } from 'react';
import { redirect } from 'next/navigation';
import { createClient } from '@/lib/supabase/server';
import { getActiveOrganization, redirectIfMfaPending, requireOrgMember } from '@/lib/auth';
import { permissionAnywhere } from '@/experiences/admin/access';
import { listPersonJobTitles } from '@/domains/identity';
import { listAllLocations } from '@/domains/organizations';
import { anyLiveRinkLink } from '@/domains/rink-link';
import type { PermissionLevelName, TitleScope } from '@/domains/workflows';

export type StaffAccess = {
  /** tasks >= view somewhere: sees "My work". */
  tasks: boolean;
  /** tasks >= edit somewhere: may start work and make a task. */
  tasksEdit: boolean;
  /** communications >= view somewhere: sees notices and messages. */
  comms: boolean;
  /** communications >= edit somewhere: may write messages. */
  commsEdit: boolean;
  /** staff_schedule >= view somewhere: sees "Schedule". */
  schedule: boolean;
  /** checklists >= view somewhere: sees "Checklists". */
  checklists: boolean;
  /** checklists >= edit somewhere: may fill them in. */
  checklistsEdit: boolean;
  /** incidents >= edit somewhere: may report an incident and read their own reports. */
  incidentsEdit: boolean;
  /** accidents >= edit somewhere: may report an accident. */
  accidentsEdit: boolean;
  /** Either of the two: sees "Report". */
  report: boolean;
  /** daily_log >= view somewhere: sees "Log". */
  log: boolean;
  /** daily_log >= edit somewhere: may add to the log and post a handoff. */
  logEdit: boolean;
  /** headcounts >= view somewhere: sees "Headcounts". */
  headcounts: boolean;
  /** headcounts >= edit somewhere: may enter a count. */
  headcountsEdit: boolean;
  /** facility_schedule >= view somewhere: sees "Facility". */
  facility: boolean;
  /** facility_schedule >= edit somewhere: may book a space. */
  facilityEdit: boolean;
  /** maintenance >= edit somewhere: may report a problem; sees "Maintenance" (own reports, own work orders). */
  maintenanceEdit: boolean;
  /** time_clock >= edit somewhere: sees the Clock in / Clock out button and "My time". */
  timeClock: boolean;
  /** documents >= view somewhere: sees "Documents". */
  documents: boolean;
  /** certifications >= view somewhere: sees their own expiring qualifications on Home. */
  certifications: boolean;
  /** reports >= view somewhere: sees "Reports" (slice 7d). */
  reports: boolean;
  /** readings >= view somewhere: sees "Readings". */
  readings: boolean;
  /** readings >= edit somewhere: may record a reading. */
  readingsEdit: boolean;
  /** lost_found >= view somewhere: sees "Lost and found". */
  lostFound: boolean;
  /** checkout >= view somewhere: sees "Checkout". */
  checkout: boolean;
  /** Sees a linked rink (RLS: the add-on allowed and rink_modules >= view there): sees "Rink". */
  rink: boolean;
};

export const getStaffAccess = cache(async (orgId: string): Promise<StaffAccess> => {
  const [
    tasks,
    tasksEdit,
    comms,
    commsEdit,
    schedule,
    checklists,
    checklistsEdit,
    incidentsEdit,
    accidentsEdit,
    log,
    logEdit,
    headcounts,
    headcountsEdit,
    facility,
    facilityEdit,
    maintenanceEdit,
    timeClock,
    documents,
    certifications,
    reports,
    readings,
    readingsEdit,
    lostFound,
    checkout,
    rink,
  ] = await Promise.all([
    permissionAnywhere(orgId, 'tasks', 'view'),
    permissionAnywhere(orgId, 'tasks', 'edit'),
    permissionAnywhere(orgId, 'communications', 'view'),
    permissionAnywhere(orgId, 'communications', 'edit'),
    permissionAnywhere(orgId, 'staff_schedule', 'view'),
    permissionAnywhere(orgId, 'checklists', 'view'),
    permissionAnywhere(orgId, 'checklists', 'edit'),
    permissionAnywhere(orgId, 'incidents', 'edit'),
    permissionAnywhere(orgId, 'accidents', 'edit'),
    permissionAnywhere(orgId, 'daily_log', 'view'),
    permissionAnywhere(orgId, 'daily_log', 'edit'),
    permissionAnywhere(orgId, 'headcounts', 'view'),
    permissionAnywhere(orgId, 'headcounts', 'edit'),
    permissionAnywhere(orgId, 'facility_schedule', 'view'),
    permissionAnywhere(orgId, 'facility_schedule', 'edit'),
    permissionAnywhere(orgId, 'maintenance', 'edit'),
    permissionAnywhere(orgId, 'time_clock', 'edit'),
    permissionAnywhere(orgId, 'documents', 'view'),
    permissionAnywhere(orgId, 'certifications', 'view'),
    permissionAnywhere(orgId, 'reports', 'view'),
    permissionAnywhere(orgId, 'readings', 'view'),
    permissionAnywhere(orgId, 'readings', 'edit'),
    permissionAnywhere(orgId, 'lost_found', 'view'),
    permissionAnywhere(orgId, 'checkout', 'view'),
    anyLiveRinkLink(orgId).then((r) => r.ok && r.data),
  ]);
  return {
    tasks,
    tasksEdit,
    comms,
    commsEdit,
    schedule,
    checklists,
    checklistsEdit,
    incidentsEdit,
    accidentsEdit,
    report: incidentsEdit || accidentsEdit,
    log,
    logEdit,
    headcounts,
    headcountsEdit,
    facility,
    facilityEdit,
    maintenanceEdit,
    timeClock,
    documents,
    certifications,
    reports,
    readings,
    readingsEdit,
    lostFound,
    checkout,
    rink,
  };
});

export type StaffContext = {
  orgId: string;
  orgName: string;
  /** The caller's person in this organization; null for a platform admin with no account here. */
  personId: string | null;
  access: StaffAccess;
};

/** For staff pages: the active organization and the caller's person, or a redirect. */
export async function requireStaffArea(): Promise<StaffContext> {
  await redirectIfMfaPending();
  const active = await getActiveOrganization();
  if (!active) redirect('/app');
  const membership = await requireOrgMember(active.organizationId);
  const access = await getStaffAccess(active.organizationId);
  return {
    orgId: active.organizationId,
    orgName: active.organizationName,
    personId: membership.personId,
    access,
  };
}

/** The caller's job titles as (title, location) pairs; a null location means "everywhere". */
export async function getMyTitleScopes(orgId: string, personId: string): Promise<TitleScope[]> {
  const res = await listPersonJobTitles(orgId, personId);
  if (!res.ok) return [];
  return res.data.map((r) => ({ job_title_id: r.job_title_id, location_id: r.location_id }));
}

export type LocationInfo = { id: string; name: string; timezone: string };

/** Every location (including archived ones, which old tasks may still name) by id. */
export async function getLocationMap(orgId: string): Promise<Map<string, LocationInfo>> {
  const res = await listAllLocations(orgId, { includeArchived: true });
  const rows = res.ok ? res.data : [];
  return new Map(rows.map((l) => [l.id, { id: l.id, name: l.name, timezone: l.timezone }]));
}

const levelAt = cache(async (orgId: string, locationId: string): Promise<PermissionLevelName> => {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('effective_permission', {
    p_organization_id: orgId,
    p_location_id: locationId,
    p_module_key: 'tasks',
  });
  if (error) return 'none';
  return data === 'view' || data === 'edit' || data === 'admin' ? data : 'none';
});

/** The caller's tasks level at each location, asked of the database (cached for the request). */
export async function getTaskLevels(
  orgId: string,
  locationIds: readonly string[],
): Promise<Map<string, PermissionLevelName>> {
  const unique = [...new Set(locationIds)];
  const levels = await Promise.all(unique.map((id) => levelAt(orgId, id)));
  return new Map(unique.map((id, i) => [id, levels[i] ?? 'none']));
}
