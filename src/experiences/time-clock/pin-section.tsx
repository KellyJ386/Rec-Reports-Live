import 'server-only';
// "Kiosk PIN" on My time: set or change the PIN used at the shared kiosk. The PIN is never shown
// again after it is saved (the database keeps a hash). Status only: has a PIN, locked until.
import { ActionForm } from '@/experiences/admin/action-form';
import { ErrorMessage } from '@/experiences/admin/ui';
import { setPinAction } from '@/experiences/employee/actions/timesheets';
import { currentTimeMs } from '@/experiences/employee/clock';
import { PIN_MAX, PIN_MIN, dayClockText, getMyPinStatus, waitText } from '@/domains/time-clock';

export async function PinSection({ orgId, zone }: { orgId: string; zone: string }) {
  const status = await getMyPinStatus(orgId);
  if (!status.ok) return <ErrorMessage message={status.message} />;
  const has = status.data?.has_pin === true;
  const lockedUntil = status.data?.locked_until ?? null;
  const locked = lockedUntil !== null && Date.parse(lockedUntil) > currentTimeMs();
  return (
    <section aria-labelledby="kiosk-pin">
      <h2 id="kiosk-pin">Kiosk PIN</h2>
      <p>
        {has
          ? 'You have a PIN for the kiosk.'
          : 'You have no PIN yet. Set one to clock in at a kiosk.'}
        {status.data?.set_at ? ` Set ${dayClockText(status.data.set_at, zone)}.` : ''}
      </p>
      {locked ? (
        <p role="status">
          Your PIN is locked after too many wrong tries. Try again in{' '}
          {waitText(lockedUntil, currentTimeMs())}. Setting a new PIN unlocks it.
        </p>
      ) : null}
      <ActionForm action={setPinAction} submitLabel={has ? 'Change PIN' : 'Set PIN'}>
        <p>
          <label>
            New PIN ({PIN_MIN} to {PIN_MAX} digits)
            <input
              name="pin"
              type="password"
              inputMode="numeric"
              pattern="[0-9]*"
              minLength={PIN_MIN}
              maxLength={PIN_MAX}
              autoComplete="new-password"
              required
            />
          </label>
        </p>
        <p>
          <label>
            Type it again
            <input
              name="again"
              type="password"
              inputMode="numeric"
              pattern="[0-9]*"
              minLength={PIN_MIN}
              maxLength={PIN_MAX}
              autoComplete="new-password"
              required
            />
          </label>
        </p>
        <p className="text-sm text-muted">
          Not the same digit over and over, and not a run like 1234.
        </p>
      </ActionForm>
    </section>
  );
}
