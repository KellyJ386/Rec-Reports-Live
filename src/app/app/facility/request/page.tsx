import Link from 'next/link';
import { notFound } from 'next/navigation';
import { ErrorMessage } from '@/experiences/admin/ui';
import { requireStaffArea } from '@/experiences/employee/access';
import { currentTimeMs } from '@/experiences/employee/clock';
import { chooseStaffPlace } from '@/experiences/employee/places';
import {
  joinWaitlistAction,
  requestBookingAction,
} from '@/experiences/employee/actions/facility-requests';
import { FillForm } from '@/experiences/checklists/fill-form';
import { newSubmissionId } from '@/experiences/checklists/ids';
import { KindSelect, LocationLinks, SpaceSelect } from '@/experiences/facility/ui';
import { listSpaces } from '@/domains/resources';
import { localDateOf, parseDateParam } from '@/domains/scheduling';
import { buildHref, firstParam } from '@/lib/paging';

export const metadata = { title: 'Ask for a space | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/facility/request';
const LOCAL_TIME = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$/;

/**
 * Ask for a space (an editor approves or declines), or wait for one that is taken (?mode=wait: you
 * are told if it frees up; nothing is booked for you). For anyone who can see the facility
 * schedule at the location. A contact is never shown back here.
 */
export default async function RequestSpacePage({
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
  const { location, places } = choice;
  const wait = firstParam(sp.mode) === 'wait';
  const date =
    parseDateParam(firstParam(sp.date)) ?? localDateOf(currentTimeMs(), location.timezone);
  const startParam = firstParam(sp.start);
  const endParam = firstParam(sp.end);
  const start = startParam && LOCAL_TIME.test(startParam) ? startParam : `${date}T09:00`;
  const end = endParam && LOCAL_TIME.test(endParam) ? endParam : `${date}T10:00`;
  const spacesRes = await listSpaces(orgId, location.id);
  const spaces = spacesRes.ok ? spacesRes.data : [];
  const spaceParam = firstParam(sp.space);
  const space = spaces.find((s) => s.id === spaceParam)?.id;
  const keep = { location: location.id, date, space, start, end };
  return (
    <main>
      <h1>{wait ? 'Wait for a space' : 'Ask for a space'}</h1>
      <p>
        <Link href={buildHref('/app/facility', { location: location.id, date })}>
          Back to the day
        </Link>{' '}
        | <Link href="/app/facility/requests">My requests</Link>
      </p>
      <LocationLinks
        places={places}
        currentId={location.id}
        path={PATH}
        params={{ date, mode: wait ? 'wait' : undefined }}
      />
      {!spacesRes.ok ? <ErrorMessage message={spacesRes.message} /> : null}
      <p>
        {wait ? (
          <>
            <Link href={buildHref(PATH, keep)}>Ask for a space</Link> |{' '}
            <strong>Wait for one</strong>
          </>
        ) : (
          <>
            <strong>Ask for a space</strong> |{' '}
            <Link href={buildHref(PATH, { ...keep, mode: 'wait' })}>Wait for one</Link>
          </>
        )}
      </p>
      <p>
        Times are in the time zone of {location.name} ({location.timezone}).
      </p>
      {wait ? (
        <>
          <p>
            If that space is taken, join the waitlist. If the booking is cancelled or moved, you get
            a notice. Nothing is booked for you.
          </p>
          <FillForm action={joinWaitlistAction} submitLabel="Join the waitlist">
            <input type="hidden" name="location_id" value={location.id} />
            <input type="hidden" name="client_submission_id" value={newSubmissionId()} />
            <p>
              <label>
                Space <SpaceSelect spaces={spaces} value={space} />
              </label>
            </p>
            <p>
              <label>
                From <input type="datetime-local" name="start" required defaultValue={start} />
              </label>
            </p>
            <p>
              <label>
                To <input type="datetime-local" name="end" required defaultValue={end} />
              </label>
            </p>
          </FillForm>
        </>
      ) : (
        <>
          <p>A manager approves or declines it. You see the answer on My requests.</p>
          <FillForm action={requestBookingAction} submitLabel="Send request">
            <input type="hidden" name="location_id" value={location.id} />
            <input type="hidden" name="client_submission_id" value={newSubmissionId()} />
            <p>
              <label>
                What for <input name="title" required maxLength={200} />
              </label>
            </p>
            <p>
              <label>
                Space <SpaceSelect spaces={spaces} value={space} />
              </label>
            </p>
            <p>
              <label>
                Kind <KindSelect value="rental" />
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
            <p>
              <label>
                Contact name (optional) <input name="contact_name" maxLength={200} />
              </label>
            </p>
            <p>
              <label>
                Contact note (optional) <textarea name="contact_note" maxLength={500} rows={2} />
              </label>
              <br />
              <small>Only managers see the contact. Do not enter card numbers.</small>
            </p>
          </FillForm>
        </>
      )}
    </main>
  );
}
