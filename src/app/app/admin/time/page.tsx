import { ModuleConsole } from '@/experiences/admin/module-console';
import Link from 'next/link';
import { Chip } from '@/experiences/ui/chip';
import { ActionForm } from '@/experiences/admin/action-form';
import { requireAdminArea } from '@/experiences/admin/access';
import { addPunchAction, fixPunchAction } from '@/experiences/admin/actions/time-clock';
import { ErrorMessage } from '@/experiences/admin/ui';
import { currentTimeMs } from '@/experiences/employee/clock';
import { LocationLinks } from '@/experiences/facility/ui';
import { choosePlace } from '@/experiences/maintenance/places';
import { listLocationPeople } from '@/experiences/schedule/people';
import { displayName, getPersonNames } from '@/domains/identity';
import {
  MAX_BREAK_MINUTES,
  MAX_REASON,
  OPEN_PUNCH_LIMIT,
  clockText,
  dayClockText,
  dayHeading,
  dayQuerySchema,
  flagLabels,
  formatMinutes,
  geoBadges,
  getTimeClockDay,
  listOpenPunches,
  localDateOf,
  openLongerThan,
  workedMinutes,
  type DayRow,
} from '@/domains/time-clock';
import { requireOrgMember } from '@/lib/auth';
import { addDays, utcToZonedLocal } from '@/lib/time';
import { buildHref, firstParam } from '@/lib/paging';

export const metadata = { title: 'Time clock | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/admin/time';
/** An open punch older than this is marked (the same 16 hours as the sweep and the admin home). */
const OPEN_MARK_HOURS = 16;

export default async function AdminTimePage({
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
  const today = localDateOf(currentTimeMs(), zone) ?? '';
  const asked = dayQuerySchema.safeParse({ location_id: location.id, date: firstParam(sp.date) });
  const date = asked.success ? asked.data.date : today;
  const view = firstParam(sp.view) === 'open' ? 'open' : 'day';
  const me = (await requireOrgMember(orgId)).personId;

  return (
    <main>
      <ModuleConsole name="time" />
      <nav aria-label="Time clock screens">
        <ul>
          <li>
            <Link href={buildHref(`${PATH}/timesheets`, { location: location.id })}>
              Timesheets
            </Link>
          </li>
          <li>
            <Link href={buildHref(`${PATH}/payroll`, { location: location.id })}>Payroll</Link>
          </li>
          <li>
            <Link href={buildHref(`${PATH}/kiosks`, { location: location.id })}>
              Kiosks and PINs
            </Link>
          </li>
          <li>
            <Link href={buildHref(`${PATH}/settings`, { location: location.id })}>Settings</Link>
          </li>
        </ul>
      </nav>
      <LocationLinks
        places={places}
        currentId={location.id}
        path={PATH}
        params={view === 'open' ? { view } : { date }}
      />
      <p>
        {view === 'day' ? (
          <strong>Day</strong>
        ) : (
          <Link href={buildHref(PATH, { location: location.id, date })}>Day</Link>
        )}{' '}
        |{' '}
        {view === 'open' ? (
          <strong>Clocked in now</strong>
        ) : (
          <Link href={buildHref(PATH, { location: location.id, view: 'open' })}>
            Clocked in now
          </Link>
        )}
      </p>
      {view === 'open' ? (
        <OpenPunches orgId={orgId} locationId={location.id} zone={zone} />
      ) : (
        <DayView
          orgId={orgId}
          locationId={location.id}
          zone={zone}
          date={date}
          today={today}
          me={me}
        />
      )}
    </main>
  );
}

async function DayView({
  orgId,
  locationId,
  zone,
  date,
  today,
  me,
}: {
  orgId: string;
  locationId: string;
  zone: string;
  date: string;
  today: string;
  me: string | null;
}) {
  const [day, people] = await Promise.all([
    getTimeClockDay({ location_id: locationId, date }),
    listLocationPeople(orgId, locationId),
  ]);
  const before = addDays(date, -1);
  const after = addDays(date, 1);
  return (
    <>
      <h2>{dayHeading(date)}</h2>
      <form method="get" action={PATH}>
        <input type="hidden" name="location" value={locationId} />
        <label>
          Date <input type="date" name="date" defaultValue={date} required />
        </label>{' '}
        <button type="submit">Show</button>{' '}
        {before ? (
          <Link href={buildHref(PATH, { location: locationId, date: before })}>Day before</Link>
        ) : null}
        {after ? (
          <>
            {' | '}
            <Link href={buildHref(PATH, { location: locationId, date: after })}>Day after</Link>
          </>
        ) : null}
        {date !== today && today !== '' ? (
          <>
            {' | '}
            <Link href={buildHref(PATH, { location: locationId, date: today })}>Today</Link>
          </>
        ) : null}
      </form>
      {!day.ok ? <ErrorMessage message={day.message} /> : null}
      {day.ok && day.data.length === 0 ? <p>No shifts or punches on this day.</p> : null}
      {day.ok && day.data.length > 0 ? (
        <ul>
          {day.data.map((r) => (
            <DayItem key={r.punch_id ?? r.shift_id ?? ''} r={r} zone={zone} me={me} />
          ))}
        </ul>
      ) : null}

      <section aria-labelledby="add-punch">
        <h2 id="add-punch">Add a missed punch</h2>
        <p>
          For someone who forgot to clock in and out. Enter both times. You cannot add a punch for
          yourself or for someone at your level or above.
        </p>
        <ActionForm action={addPunchAction} submitLabel="Add punch">
          <input type="hidden" name="location_id" value={locationId} />
          <p>
            <label>
              Person{' '}
              <select name="person_id" required defaultValue="">
                <option value="" disabled>
                  Choose a person
                </option>
                {people
                  .filter((p) => p.id !== me)
                  .map((p) => (
                    <option key={p.id} value={p.id}>
                      {displayName(p)}
                    </option>
                  ))}
              </select>
            </label>
          </p>
          <PunchFields zone={zone} outRequired />
        </ActionForm>
      </section>
    </>
  );
}

function DayItem({ r, zone, me }: { r: DayRow; zone: string; me: string | null }) {
  const flags = flagLabels(r);
  const worked =
    r.clock_in_at && r.break_minutes !== null
      ? workedMinutes(r.clock_in_at, r.clock_out_at, r.break_minutes)
      : null;
  const shift =
    r.shift_starts_at && r.shift_ends_at
      ? `Shift ${clockText(r.shift_starts_at, zone)} to ${clockText(r.shift_ends_at, zone)}${r.position_name ? ` (${r.position_name})` : ''}`
      : 'Not on the schedule';
  const punch = r.clock_in_at
    ? `In ${clockText(r.clock_in_at, zone)}, ${r.clock_out_at ? `out ${clockText(r.clock_out_at, zone)}` : 'not clocked out'}${r.break_minutes ? `, break ${formatMinutes(r.break_minutes)}` : ''}${worked !== null ? `, worked ${formatMinutes(worked)}` : ''}`
    : 'No punch';
  return (
    <li>
      <strong>{r.person_name}</strong>. {shift}. {punch}.
      {flags.length > 0 ? <strong> {flags.join(', ')}.</strong> : null}
      {r.edited ? ' Fixed.' : ''}
      {geoBadges(r).map((b) => (
        <Chip key={b} tone={b === 'Outside' ? 'warn' : 'neutral'}>
          {b}
        </Chip>
      ))}
      {r.punch_id && r.clock_in_at && r.person_id !== me ? (
        <details>
          <summary>Fix this punch</summary>
          <ActionForm action={fixPunchAction} submitLabel="Save fix">
            <input type="hidden" name="punch_id" value={r.punch_id} />
            <PunchFields
              zone={zone}
              clockIn={utcToZonedLocal(r.clock_in_at, zone)}
              clockOut={utcToZonedLocal(r.clock_out_at, zone)}
              breakMinutes={r.break_minutes ?? 0}
            />
          </ActionForm>
        </details>
      ) : null}
    </li>
  );
}

function PunchFields({
  zone,
  clockIn = '',
  clockOut = '',
  breakMinutes = 0,
  outRequired = false,
}: {
  zone: string;
  clockIn?: string;
  clockOut?: string;
  breakMinutes?: number;
  /** A missed punch is always closed: clock-out is required. */
  outRequired?: boolean;
}) {
  return (
    <>
      <p>
        <label>
          Clock in <input type="datetime-local" name="clock_in" required defaultValue={clockIn} />
        </label>{' '}
        <label>
          Clock out{' '}
          <input
            type="datetime-local"
            name="clock_out"
            required={outRequired}
            defaultValue={clockOut}
          />
        </label>{' '}
        <span>Times are in {zone}.</span>
      </p>
      <p>
        <label>
          Break (minutes){' '}
          <input
            name="break_minutes"
            type="text"
            inputMode="numeric"
            pattern="[0-9]*"
            maxLength={3}
            defaultValue={String(breakMinutes)}
            style={{ width: '5ch' }}
          />
        </label>{' '}
        <span>0 to {MAX_BREAK_MINUTES}.</span>
      </p>
      <p>
        <label>
          Why (required) <input name="reason" required maxLength={MAX_REASON} autoComplete="off" />
        </label>
      </p>
    </>
  );
}

async function OpenPunches({
  orgId,
  locationId,
  zone,
}: {
  orgId: string;
  locationId: string;
  zone: string;
}) {
  const open = await listOpenPunches(orgId, locationId);
  if (!open.ok) return <ErrorMessage message={open.message} />;
  if (open.data.length === 0) return <p>Nobody is clocked in here.</p>;
  const names = await getPersonNames(
    orgId,
    open.data.map((p) => p.person_id),
  );
  const nameOf = (id: string) => (names.ok ? names.data[id] : undefined) ?? 'A team member';
  const now = currentTimeMs();
  return (
    <>
      <h2>Clocked in now</h2>
      <ul>
        {open.data.map((p) => {
          const day = localDateOf(Date.parse(p.clock_in_at), zone);
          return (
            <li key={p.id}>
              <strong>{nameOf(p.person_id)}</strong>, since {dayClockText(p.clock_in_at, zone)}
              {openLongerThan(p.clock_in_at, now, OPEN_MARK_HOURS) ? (
                <strong> Over {OPEN_MARK_HOURS} hours: probably forgot to clock out.</strong>
              ) : null}{' '}
              {day ? (
                <Link href={buildHref(PATH, { location: locationId, date: day })}>
                  Fix it on that day
                </Link>
              ) : null}
            </li>
          );
        })}
      </ul>
      {open.data.length >= OPEN_PUNCH_LIMIT ? (
        <p>Only the first {OPEN_PUNCH_LIMIT} are shown.</p>
      ) : null}
    </>
  );
}
