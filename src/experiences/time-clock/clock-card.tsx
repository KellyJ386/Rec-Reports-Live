import 'server-only';
// The Clock in / Clock out block shown on /app, /app/time and /app/schedule. While a punch is
// open it shows when and where it started and a Clock out button with a break field (the punch
// comes from my_open_punch, so it shows even if time_clock was switched off there since, and the
// form sends its id); otherwise a Clock in button for the locations where the person holds
// time_clock edit. The submission id is made on the server for each render, so a double press
// writes one punch.
import { getLocationsWithPermission } from '@/experiences/admin/access';
import { newSubmissionId } from '@/experiences/checklists/ids';
import { ErrorMessage } from '@/experiences/admin/ui';
import { dayClockText, getMyOpenPunch } from '@/domains/time-clock';
import { ClockPanel } from './clock-panel';

export async function ClockCard({
  orgId,
  personId,
  back,
  status,
}: {
  orgId: string;
  personId: string | null;
  back: '/app' | '/app/time' | '/app/schedule';
  /** ?clock=in or ?clock=out after a redirect. */
  status?: string;
}) {
  if (!personId) return null;
  const [open, places] = await Promise.all([
    getMyOpenPunch(orgId),
    getLocationsWithPermission(orgId, 'time_clock', 'edit'),
  ]);
  if (!open.ok) return <ErrorMessage message={open.message} />;
  const done =
    status === 'in' ? 'You are clocked in.' : status === 'out' ? 'You are clocked out.' : null;

  if (open.data) {
    const zone = open.data.location_timezone || 'UTC';
    return (
      <ClockPanel
        back={back}
        done={done}
        submissionId={newSubmissionId()}
        open={{
          punchId: open.data.id,
          since: dayClockText(open.data.clock_in_at, zone),
          locationName: open.data.location_name,
        }}
      />
    );
  }

  if (!places.ok) return <ErrorMessage message={places.message} />;
  if (places.data.length === 0) return null;
  return (
    <ClockPanel
      back={back}
      done={done}
      submissionId={newSubmissionId()}
      places={places.data.map((l) => ({ id: l.id, name: l.name }))}
    />
  );
}
