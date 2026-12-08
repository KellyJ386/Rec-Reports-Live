import 'server-only';
// The Clock in / Clock out block shown on /app, /app/time and /app/schedule. While a punch is
// open it shows when and where it started and a Clock out button with a break field (the punch
// comes from my_open_punch, so it shows even if time_clock was switched off there since, and the
// form sends its id); otherwise a Clock in button for the locations where the person holds
// time_clock edit. The submission id is made on the server for each render, so a double press
// writes one punch.
import { getLocationsWithPermission } from '@/experiences/admin/access';
import { clockInAction, clockOutAction } from '@/experiences/employee/actions/time-clock';
import { newSubmissionId } from '@/experiences/checklists/ids';
import { ErrorMessage } from '@/experiences/admin/ui';
import { MAX_BREAK_MINUTES, dayClockText, getMyOpenPunch } from '@/domains/time-clock';
import { ClockForm } from './clock-form';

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
      <section aria-labelledby="time-clock">
        <h2 id="time-clock">Time clock</h2>
        {done ? <p role="status">{done}</p> : null}
        <p>
          Clocked in since <strong>{dayClockText(open.data.clock_in_at, zone)}</strong> at{' '}
          {open.data.location_name}.
        </p>
        <ClockForm action={clockOutAction} submitLabel="Clock out">
          <input type="hidden" name="punch_id" value={open.data.id} />
          <input type="hidden" name="client_submission_id" value={newSubmissionId()} />
          <input type="hidden" name="back" value={back} />
          <p>
            <label>
              Break (minutes){' '}
              <input
                name="break_minutes"
                type="text"
                inputMode="numeric"
                pattern="[0-9]*"
                maxLength={3}
                defaultValue="0"
                autoComplete="off"
                style={{ width: '5ch' }}
                aria-describedby="break-help"
              />
            </label>{' '}
            <span id="break-help">0 to {MAX_BREAK_MINUTES}, unpaid time only.</span>
          </p>
        </ClockForm>
      </section>
    );
  }

  if (!places.ok) return <ErrorMessage message={places.message} />;
  if (places.data.length === 0) return null;
  const only = places.data.length === 1 ? places.data[0] : undefined;
  return (
    <section aria-labelledby="time-clock">
      <h2 id="time-clock">Time clock</h2>
      {done ? <p role="status">{done}</p> : null}
      <p>You are not clocked in.</p>
      <ClockForm action={clockInAction} submitLabel="Clock in">
        <input type="hidden" name="client_submission_id" value={newSubmissionId()} />
        <input type="hidden" name="back" value={back} />
        {only ? (
          <input type="hidden" name="location_id" value={only.id} />
        ) : (
          <p>
            <label>
              Where{' '}
              <select name="location_id" required defaultValue={places.data[0]?.id}>
                {places.data.map((l) => (
                  <option key={l.id} value={l.id}>
                    {l.name}
                  </option>
                ))}
              </select>
            </label>
          </p>
        )}
        {only ? <p>At {only.name}.</p> : null}
      </ClockForm>
    </section>
  );
}
