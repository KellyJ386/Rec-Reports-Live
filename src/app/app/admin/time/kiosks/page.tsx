import { ModuleConsole } from '@/experiences/admin/module-console';
import Link from 'next/link';
import { ActionForm } from '@/experiences/admin/action-form';
import { requireAdminArea } from '@/experiences/admin/access';
import {
  clearPinAction,
  revokeKioskAction,
  setUpKioskAction,
  unlockKioskAction,
} from '@/experiences/admin/actions/timesheets';
import { ErrorMessage } from '@/experiences/admin/ui';
import { currentTimeMs } from '@/experiences/employee/clock';
import { LocationLinks } from '@/experiences/facility/ui';
import { choosePlace } from '@/experiences/maintenance/places';
import {
  KIOSK_NAME_MAX,
  dayClockText,
  listKiosks,
  listPinPeople,
  personLabel,
  waitText,
} from '@/domains/time-clock';
import { buildHref, firstParam } from '@/lib/paging';

export const metadata = { title: 'Kiosks and PINs | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/admin/time/kiosks';

export default async function KiosksPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId } = await requireAdminArea('canTimeClock');
  const sp = await searchParams;
  const choice = await choosePlace(orgId, 'time_clock', 'admin', firstParam(sp.location));
  if (!choice.ok) return <ErrorMessage message={choice.message} />;
  if (choice.none) return <p>You do not manage the time clock at any location.</p>;
  const { location, places } = choice;
  const zone = location.timezone;
  const [kiosks, people] = await Promise.all([listKiosks(location.id), listPinPeople(location.id)]);
  const now = currentTimeMs();

  return (
    <main>
      <ModuleConsole name="time" />
      <p>
        <Link href={buildHref('/app/admin/time', { location: location.id })}>
          Back to the time clock
        </Link>
      </p>
      <LocationLinks places={places} currentId={location.id} path={PATH} />

      <section aria-labelledby="kiosk-list">
        <h2 id="kiosk-list">Kiosks at {location.name}</h2>
        {!kiosks.ok ? <ErrorMessage message={kiosks.message} /> : null}
        {kiosks.ok && kiosks.data.length === 0 ? <p>No kiosks yet.</p> : null}
        {kiosks.ok && kiosks.data.length > 0 ? (
          <ul>
            {kiosks.data.map((k) => {
              const locked = k.locked_until !== null && Date.parse(k.locked_until) > now;
              return (
                <li key={k.id}>
                  <p>
                    <strong>{k.name}</strong>
                    {k.revoked_at ? ' (switched off)' : ''}
                  </p>
                  <p className="text-sm text-muted">
                    Set up {dayClockText(k.created_at, zone)}
                    {k.created_by_name ? ` by ${k.created_by_name}` : ''}.{' '}
                    {k.last_used_at
                      ? `Last used ${dayClockText(k.last_used_at, zone)}.`
                      : 'Not used yet.'}
                  </p>
                  {locked ? (
                    <p role="status">
                      Locked after too many wrong PINs. Opens again in{' '}
                      {waitText(k.locked_until, now)}.
                    </p>
                  ) : null}
                  {k.revoked_at ? null : (
                    <>
                      {locked ? (
                        <ActionForm action={unlockKioskAction} submitLabel="Unlock">
                          <input type="hidden" name="location_id" value={location.id} />
                          <input type="hidden" name="kiosk_id" value={k.id} />
                        </ActionForm>
                      ) : null}
                      <details>
                        <summary>Switch this kiosk off</summary>
                        <p>
                          It stops working for good. To use that tablet again, make it a kiosk
                          again.
                        </p>
                        <ActionForm action={revokeKioskAction} submitLabel="Switch off for good">
                          <input type="hidden" name="location_id" value={location.id} />
                          <input type="hidden" name="kiosk_id" value={k.id} />
                        </ActionForm>
                      </details>
                    </>
                  )}
                </li>
              );
            })}
          </ul>
        ) : null}
      </section>

      <section aria-labelledby="new-kiosk">
        <h2 id="new-kiosk">Make this device a kiosk</h2>
        <p>
          Open this page on the tablet that stays at the front desk. It becomes a kiosk for{' '}
          {location.name}, and you are signed out on it. Staff clock in there with a name and a PIN.
        </p>
        <p>
          If you use this tablet yourself, sign out first so your alerts and saved items leave it.
        </p>
        <ActionForm action={setUpKioskAction} submitLabel="Make this device a kiosk">
          <input type="hidden" name="location_id" value={location.id} />
          <p>
            <label>
              Kiosk name (for example Front desk)
              <input name="name" required maxLength={KIOSK_NAME_MAX} autoComplete="off" />
            </label>
          </p>
        </ActionForm>
      </section>

      <section aria-labelledby="pins">
        <h2 id="pins">PINs</h2>
        <p>
          Each person sets their own PIN on their phone, under My time. You can clear one if it is
          forgotten or locked.
        </p>
        {!people.ok ? <ErrorMessage message={people.message} /> : null}
        {people.ok && people.data.length === 0 ? (
          <p>Nobody can use the time clock here yet.</p>
        ) : null}
        {people.ok && people.data.length > 0 ? (
          <ul>
            {people.data.map((p) => {
              const locked = p.locked_until !== null && Date.parse(p.locked_until) > now;
              return (
                <li key={p.person_id}>
                  <p>
                    <strong>{personLabel(p)}</strong>:{' '}
                    {p.has_pin ? (locked ? 'PIN locked' : 'Has a PIN') : 'No PIN yet'}
                  </p>
                  {p.has_pin ? (
                    <ActionForm action={clearPinAction} submitLabel="Clear PIN">
                      <input type="hidden" name="location_id" value={location.id} />
                      <input type="hidden" name="person_id" value={p.person_id} />
                    </ActionForm>
                  ) : null}
                </li>
              );
            })}
          </ul>
        ) : null}
      </section>
    </main>
  );
}
