// Small pure helpers for the staff home screen.
import type { StaffAccess } from './access';

/** For a signed-in person with no organization yet: every staff screen hidden. */
export const NO_STAFF_ACCESS: StaffAccess = {
  tasks: false,
  tasksEdit: false,
  comms: false,
  commsEdit: false,
  schedule: false,
  checklists: false,
  checklistsEdit: false,
  incidentsEdit: false,
  accidentsEdit: false,
  report: false,
  log: false,
  logEdit: false,
  headcounts: false,
  headcountsEdit: false,
  facility: false,
  facilityEdit: false,
  maintenanceEdit: false,
  timeClock: false,
  documents: false,
  certifications: false,
  reports: false,
  readings: false,
  readingsEdit: false,
  lostFound: false,
  checkout: false,
  rink: false,
};

/** "Good morning" / "Good afternoon" / "Good evening" by the local hour, or "Hello". */
export function greetingFor(nowMs: number, timeZone: string | undefined): string {
  if (!timeZone) return 'Hello';
  let hour: number;
  try {
    hour = Number(
      new Intl.DateTimeFormat('en-US', { timeZone, hour: 'numeric', hourCycle: 'h23' }).format(
        nowMs,
      ),
    );
  } catch {
    return 'Hello';
  }
  if (Number.isNaN(hour)) return 'Hello';
  if (hour < 12) return 'Good morning';
  if (hour < 17) return 'Good afternoon';
  return 'Good evening';
}
