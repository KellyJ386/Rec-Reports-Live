import { ModuleConsole } from '@/experiences/admin/module-console';
import Link from 'next/link';
import { ActionForm } from '@/experiences/admin/action-form';
import { hasPermission, requireAdminArea } from '@/experiences/admin/access';
import {
  saveLocationSettingsAction,
  saveSettingsAction,
} from '@/experiences/admin/actions/timesheets';
import { ErrorMessage } from '@/experiences/admin/ui';
import { LocationLinks } from '@/experiences/facility/ui';
import { choosePlace } from '@/experiences/maintenance/places';
import { MapPointFields } from '@/experiences/time-clock/map-point-fields';
import {
  GEO_MODES,
  GEO_MODE_LABEL,
  MAX_RADIUS_M,
  MIN_RADIUS_M,
  PAY_PERIOD_KINDS,
  PAY_PERIOD_LABEL,
  getLocationClockSettings,
  getTimeClockSettings,
  minutesToHoursText,
} from '@/domains/time-clock';
import { WEEK_START_OPTIONS } from '@/lib/time';
import { buildHref, firstParam } from '@/lib/paging';

export const metadata = { title: 'Time clock settings | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/admin/time/settings';

export default async function TimeClockSettingsPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId } = await requireAdminArea('canTimeClock');
  const sp = await searchParams;
  const orgAdmin = await hasPermission(orgId, null, 'time_clock', 'admin');
  const choice = await choosePlace(orgId, 'time_clock', 'admin', firstParam(sp.location));
  if (!choice.ok) return <ErrorMessage message={choice.message} />;
  if (choice.none) return <p>You do not manage the time clock at any location.</p>;
  const { location, places } = choice;
  const [org, here] = await Promise.all([
    getTimeClockSettings(orgId),
    getLocationClockSettings(location.id),
  ]);
  const o = org.ok ? org.data : null;
  const l = here.ok ? here.data : null;

  return (
    <main>
      <ModuleConsole name="time" />
      <p>
        <Link href={buildHref('/app/admin/time', { location: location.id })}>
          Back to the time clock
        </Link>
      </p>

      <section aria-labelledby="pay-period">
        <h2 id="pay-period">Pay period and overtime</h2>
        {!org.ok ? <ErrorMessage message={org.message} /> : null}
        {o?.is_default ? (
          <p>
            Using the standard setup (every two weeks, overtime after 40 hours). Save to set your
            own.
          </p>
        ) : null}
        {orgAdmin && o ? (
          <ActionForm action={saveSettingsAction} submitLabel="Save pay period">
            <p>
              <label>
                Pay period
                <select name="pay_period_kind" defaultValue={o.pay_period_kind}>
                  {PAY_PERIOD_KINDS.map((k) => (
                    <option key={k} value={k}>
                      {PAY_PERIOD_LABEL[k]}
                    </option>
                  ))}
                </select>
              </label>
            </p>
            <p>
              <label>
                First day of any one pay period (every week or every two weeks)
                <input
                  type="date"
                  name="pay_period_anchor"
                  defaultValue={o.pay_period_anchor ?? ''}
                />
              </label>
            </p>
            <p>
              <label>
                The work week starts on
                <select name="week_starts_on" defaultValue={String(o.week_starts_on)}>
                  {WEEK_START_OPTIONS.map((d) => (
                    <option key={d.value} value={String(d.value)}>
                      {d.label}
                    </option>
                  ))}
                </select>
              </label>
            </p>
            <p>
              <label>
                Overtime after (hours a week, blank for none)
                <input
                  name="overtime_hours"
                  inputMode="decimal"
                  size={6}
                  defaultValue={minutesToHoursText(o.weekly_overtime_minutes)}
                  autoComplete="off"
                />
              </label>
            </p>
            <p className="text-sm text-muted">
              Overtime is counted for each person across all locations, by work week. Minutes are
              exact.
            </p>
          </ActionForm>
        ) : (
          <p>Only an organization admin can change the pay period.</p>
        )}
      </section>

      <section aria-labelledby="location-check">
        <h2 id="location-check">Location check and kiosk</h2>
        <LocationLinks places={places} currentId={location.id} path={PATH} />
        {!here.ok ? <ErrorMessage message={here.message} /> : null}
        <p>
          The phone is asked where it is once, when someone taps Clock in. Only whether it was
          inside the circle and how far away it was are kept, never the position. A phone can fake
          its location, so this is a deterrent. The kiosk is the real on-site control.
        </p>
        <ActionForm action={saveLocationSettingsAction} submitLabel="Save location">
          <input type="hidden" name="location_id" value={location.id} />
          <MapPointFields
            key={location.id}
            latitude={l?.latitude ?? null}
            longitude={l?.longitude ?? null}
          />
          <p>
            <label>
              Radius (metres, {MIN_RADIUS_M} to {MAX_RADIUS_M})
              <input
                name="radius_m"
                inputMode="numeric"
                size={6}
                defaultValue={String(l?.radius_m ?? 150)}
              />
            </label>
          </p>
          <p>
            <label>
              Check where the phone is
              <select name="geo_mode" defaultValue={l?.geo_mode ?? 'off'}>
                {GEO_MODES.map((m) => (
                  <option key={m} value={m}>
                    {GEO_MODE_LABEL[m]}
                  </option>
                ))}
              </select>
            </label>
          </p>
          <p>
            <label className="flex items-center gap-2">
              <input
                type="checkbox"
                name="phone_clock_in"
                value="yes"
                defaultChecked={l?.phone_clock_in !== false}
              />
              Phones can clock in here
            </label>
          </p>
          <p className="text-sm text-muted">
            Turn that off to make people clock in at the kiosk. Clocking out from a phone still
            works.
          </p>
        </ActionForm>
      </section>
    </main>
  );
}
