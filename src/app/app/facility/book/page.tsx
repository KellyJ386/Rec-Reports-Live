import Link from 'next/link';
import { notFound } from 'next/navigation';
import { hasPermission } from '@/experiences/admin/access';
import { ErrorMessage } from '@/experiences/admin/ui';
import { requireStaffArea } from '@/experiences/employee/access';
import { currentTimeMs } from '@/experiences/employee/clock';
import { chooseStaffPlace } from '@/experiences/employee/places';
import { StaffNav } from '@/experiences/employee/ui';
import { createBookingAction, createSeriesAction } from '@/experiences/employee/actions/facility';
import { FillForm } from '@/experiences/checklists/fill-form';
import { newSubmissionId } from '@/experiences/checklists/ids';
import { BookingFields, KindSelect, LocationLinks } from '@/experiences/facility/ui';
import { SpaceWarnings } from '@/experiences/maintenance/space-warnings';
import { listSpaces } from '@/domains/resources';
import { localDateOf, parseDateParam } from '@/domains/scheduling';
import { buildHref, firstParam } from '@/lib/paging';
import { ISO_WEEKDAYS, addDays, zonedLocalToUtc } from '@/lib/time';

export const metadata = { title: 'Book a space | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/facility/book';
const LOCAL_TIME = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$/;

export default async function BookPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, access } = await requireStaffArea();
  if (!access.facility) notFound();
  const sp = await searchParams;
  const choice = await chooseStaffPlace(orgId, 'facility_schedule', firstParam(sp.location));
  if (!choice.ok) return <ErrorMessage message={choice.message} />;
  if (choice.none) return <p>You cannot see the facility schedule at any location.</p>;
  const { location, places, canEdit } = choice;
  const weekly = firstParam(sp.mode) === 'weekly';
  const date =
    parseDateParam(firstParam(sp.date)) ?? localDateOf(currentTimeMs(), location.timezone);
  const startParam = firstParam(sp.start);
  const endParam = firstParam(sp.end);
  const start = startParam && LOCAL_TIME.test(startParam) ? startParam : `${date}T09:00`;
  const end = endParam && LOCAL_TIME.test(endParam) ? endParam : `${date}T10:00`;
  const spacesRes = await listSpaces(orgId, location.id);
  const spaces = spacesRes.ok ? spacesRes.data : [];
  const canOverride = await hasPermission(orgId, location.id, 'facility_schedule', 'admin');
  const back = buildHref('/app/facility', { location: location.id, date });
  // A space already chosen (?space=, as the "Book it" link of a free space gives it): say which
  // equipment in it is out of service at that time. A warning only.
  const spaceParam = firstParam(sp.space);
  const warnSpace = spaces.find((s) => s.id === spaceParam)?.id ?? null;
  const warnStart = zonedLocalToUtc(start, location.timezone);
  const warnEnd = zonedLocalToUtc(end, location.timezone);
  return (
    <main>
      <h1>Book a space</h1>
      <StaffNav access={access} />
      <p>
        <Link href={back}>Back to the day</Link>
      </p>
      <LocationLinks
        places={places}
        currentId={location.id}
        path={PATH}
        params={{ date, mode: weekly ? 'weekly' : undefined }}
      />
      {!spacesRes.ok ? <ErrorMessage message={spacesRes.message} /> : null}
      {!canEdit ? (
        <p>You can look at the schedule at {location.name} but not book a space there.</p>
      ) : (
        <>
          <p>
            {weekly ? (
              <>
                <Link href={buildHref(PATH, { location: location.id, date })}>One time</Link> |{' '}
                <strong>Every week</strong>
              </>
            ) : (
              <>
                <strong>One time</strong> |{' '}
                <Link href={buildHref(PATH, { location: location.id, date, mode: 'weekly' })}>
                  Every week
                </Link>
              </>
            )}
          </p>
          <p>
            Times are in the time zone of {location.name} ({location.timezone}).
          </p>
          {warnSpace && warnStart && warnEnd ? (
            <SpaceWarnings
              locationId={location.id}
              spaceId={warnSpace}
              startAt={warnStart}
              endAt={warnEnd}
            />
          ) : null}
          {weekly ? (
            <FillForm action={createSeriesAction} submitLabel="Book every week">
              <input type="hidden" name="location_id" value={location.id} />
              <input type="hidden" name="client_submission_id" value={newSubmissionId()} />
              <BookingFields
                spaces={spaces}
                canOverride={canOverride}
                defaults={{ space_id: firstParam(sp.space) }}
              />
              <p>
                <label>
                  Kind <KindSelect />
                </label>
              </p>
              <fieldset>
                <legend>Days</legend>
                {ISO_WEEKDAYS.map((d) => (
                  <label key={d.value} style={{ display: 'block' }}>
                    <input type="checkbox" name="day" value={d.value} /> {d.label}
                  </label>
                ))}
              </fieldset>
              <p>
                <label>
                  Start time <input type="time" name="start_time" required defaultValue="09:00" />
                </label>
              </p>
              <p>
                <label>
                  Length (minutes){' '}
                  <input
                    name="duration_minutes"
                    type="text"
                    inputMode="numeric"
                    pattern="[0-9]*"
                    required
                    maxLength={4}
                    size={5}
                    defaultValue="60"
                  />
                </label>
              </p>
              <p>
                <label>
                  Starts on <input type="date" name="starts_on" required defaultValue={date} />
                </label>
              </p>
              <p>
                <label>
                  Ends on (at most 52 weeks later){' '}
                  <input
                    type="date"
                    name="ends_on"
                    required
                    defaultValue={addDays(date, 7 * 12) ?? date}
                  />
                </label>
              </p>
              <p>
                <label>
                  <input type="checkbox" name="skip_conflicts" value="yes" /> Skip dates that clash
                  or are closed
                </label>
                <br />
                <small>
                  Without this box, nothing is booked if any date clashes. With it, the other dates
                  are booked and the skipped dates are listed.
                </small>
              </p>
            </FillForm>
          ) : (
            <FillForm action={createBookingAction} submitLabel="Book">
              <input type="hidden" name="location_id" value={location.id} />
              <input type="hidden" name="client_submission_id" value={newSubmissionId()} />
              <BookingFields
                spaces={spaces}
                canOverride={canOverride}
                defaults={{ space_id: firstParam(sp.space) }}
              />
              <p>
                <label>
                  Kind <KindSelect />
                </label>
              </p>
              <p>
                <label>
                  Starts <input type="datetime-local" name="start" required defaultValue={start} />
                </label>
              </p>
              <p>
                <label>
                  Ends <input type="datetime-local" name="end" required defaultValue={end} />
                </label>
              </p>
            </FillForm>
          )}
        </>
      )}
    </main>
  );
}
