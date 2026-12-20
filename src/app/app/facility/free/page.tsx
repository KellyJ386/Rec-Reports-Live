import Link from 'next/link';
import { notFound } from 'next/navigation';
import { ErrorMessage } from '@/experiences/admin/ui';
import { requireStaffArea } from '@/experiences/employee/access';
import { currentTimeMs } from '@/experiences/employee/clock';
import { chooseStaffPlace } from '@/experiences/employee/places';
import { readSearchRange, type Fields } from '@/experiences/employee/facility-form';
import { LocationLinks } from '@/experiences/facility/ui';
import { listSpaces } from '@/domains/resources';
import {
  findFreeSpaces,
  freeSpacesSchema,
  formatBookingSpan,
  localDateOf,
  parseDateParam,
} from '@/domains/scheduling';
import { firstParam, buildHref } from '@/lib/paging';
import { firstIssue } from '@/lib/auth/schemas';

export const metadata = { title: 'Find a free space | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/facility/free';

type Params = Record<string, string | string[] | undefined>;

function paramFields(sp: Params): Fields {
  return {
    get: (name) => firstParam(sp[name]) ?? '',
    all: (name) => {
      const v = sp[name];
      return Array.isArray(v) ? v : v === undefined ? [] : [v];
    },
  };
}

export default async function FreeSpacePage({ searchParams }: { searchParams: Promise<Params> }) {
  const { orgId, access } = await requireStaffArea();
  if (!access.facility) notFound();
  const sp = await searchParams;
  const choice = await chooseStaffPlace(orgId, 'facility_schedule', firstParam(sp.location));
  if (!choice.ok) return <ErrorMessage message={choice.message} />;
  if (choice.none) return <p>You cannot see the facility schedule at any location.</p>;
  const { location, places, canEdit } = choice;
  const zone = location.timezone;
  const date = parseDateParam(firstParam(sp.date)) ?? localDateOf(currentTimeMs(), zone);
  const asked = firstParam(sp.start) !== undefined && firstParam(sp.end) !== undefined;

  let error: string | null = null;
  let free: Awaited<ReturnType<typeof findFreeSpaces>> | null = null;
  let range: {
    start_at: string;
    end_at: string;
    setup_minutes: number;
    cleanup_minutes: number;
  } | null = null;
  if (asked) {
    const parsed = readSearchRange(paramFields(sp), zone);
    if (!parsed.ok) {
      error = parsed.message;
    } else {
      const query = freeSpacesSchema.safeParse({ location_id: location.id, ...parsed.value });
      if (!query.success) {
        error = firstIssue(query.error);
      } else {
        range = parsed.value;
        free = await findFreeSpaces(query.data);
      }
    }
  }
  const spacesRes = free?.ok ? await listSpaces(orgId, location.id) : null;
  const parentName = new Map(
    (spacesRes?.ok ? spacesRes.data : []).map((s) => [s.id, s.name] as const),
  );

  return (
    <main>
      <h1>Find a free space</h1>
      <p>
        <Link href={buildHref('/app/facility', { location: location.id, date })}>
          Back to the day
        </Link>
      </p>
      <LocationLinks places={places} currentId={location.id} path={PATH} params={{ date }} />
      <p>
        Times are in the time zone of {location.name} ({zone}).
      </p>
      <form method="get" action={PATH}>
        <input type="hidden" name="location" value={location.id} />
        <input type="hidden" name="date" value={date} />
        <p>
          <label>
            From{' '}
            <input
              type="datetime-local"
              name="start"
              required
              defaultValue={firstParam(sp.start) ?? `${date}T09:00`}
            />
          </label>
        </p>
        <p>
          <label>
            To{' '}
            <input
              type="datetime-local"
              name="end"
              required
              defaultValue={firstParam(sp.end) ?? `${date}T10:00`}
            />
          </label>
        </p>
        <p>
          <label>
            Setup (minutes before){' '}
            <input
              name="setup_minutes"
              type="text"
              inputMode="numeric"
              pattern="[0-9]*"
              maxLength={3}
              size={4}
              defaultValue={firstParam(sp.setup_minutes) ?? '0'}
            />
          </label>
        </p>
        <p>
          <label>
            Cleanup (minutes after){' '}
            <input
              name="cleanup_minutes"
              type="text"
              inputMode="numeric"
              pattern="[0-9]*"
              maxLength={3}
              size={4}
              defaultValue={firstParam(sp.cleanup_minutes) ?? '0'}
            />
          </label>
        </p>
        <button type="submit">Find</button>
      </form>

      {error ? <ErrorMessage message={error} /> : null}
      {free && !free.ok ? <ErrorMessage message={free.message} /> : null}
      {free && free.ok && range ? (
        <section>
          <h2>Free {formatBookingSpan(range.start_at, range.end_at, zone)}</h2>
          {free.data.length === 0 ? <p>No space is free then.</p> : null}
          <ul>
            {free.data.map((s) => (
              <li key={s.space_id}>
                {s.space_name}
                {s.parent_space_id
                  ? ` (part of ${parentName.get(s.parent_space_id) ?? 'a space'})`
                  : ''}
                {s.capacity !== null ? `, capacity ${s.capacity}` : ''}
                {canEdit ? (
                  <>
                    {' '}
                    <Link
                      href={buildHref('/app/facility/book', {
                        location: location.id,
                        date,
                        space: s.space_id,
                        start: firstParam(sp.start),
                        end: firstParam(sp.end),
                      })}
                    >
                      Book it
                    </Link>
                  </>
                ) : (
                  <>
                    {' '}
                    <Link
                      href={buildHref('/app/facility/request', {
                        location: location.id,
                        date,
                        space: s.space_id,
                        start: firstParam(sp.start),
                        end: firstParam(sp.end),
                      })}
                    >
                      Ask for it
                    </Link>
                  </>
                )}
              </li>
            ))}
          </ul>
        </section>
      ) : null}
    </main>
  );
}
