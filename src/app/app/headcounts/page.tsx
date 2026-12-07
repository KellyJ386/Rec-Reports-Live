import Link from 'next/link';
import { notFound } from 'next/navigation';
import { ErrorMessage, Pager } from '@/experiences/admin/ui';
import { requireStaffArea } from '@/experiences/employee/access';
import { currentTimeMs } from '@/experiences/employee/clock';
import { chooseStaffPlace } from '@/experiences/employee/places';
import { StaffNav } from '@/experiences/employee/ui';
import { recordCountAction } from '@/experiences/employee/actions/headcounts';
import { newSubmissionId } from '@/experiences/checklists/ids';
import { FillForm } from '@/experiences/checklists/fill-form';
import { loadNames, nameOf } from '@/experiences/schedule/lookups';
import { dayBoundsUtc, listCounts, listPoints } from '@/domains/headcounts';
import { listSpaces } from '@/domains/resources';
import { buildHref, firstParam, parsePage } from '@/lib/paging';
import { formatInZone } from '@/lib/time';

export const metadata = { title: 'Headcounts | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function HeadcountsPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, access } = await requireStaffArea();
  if (!access.headcounts) notFound();
  const sp = await searchParams;
  const choice = await chooseStaffPlace(orgId, 'headcounts', firstParam(sp.location));
  return (
    <main>
      <h1>Headcounts</h1>
      <StaffNav access={access} />
      {!choice.ok ? <ErrorMessage message={choice.message} /> : null}
      {choice.ok && choice.none ? <p>You cannot see headcounts at any location.</p> : null}
      {choice.ok && !choice.none ? (
        <CountsBody
          orgId={orgId}
          choice={choice}
          page={parsePage(sp.page)}
          added={firstParam(sp.added) === '1'}
        />
      ) : null}
    </main>
  );
}

async function CountsBody({
  orgId,
  choice,
  page,
  added,
}: {
  orgId: string;
  choice: Extract<Awaited<ReturnType<typeof chooseStaffPlace>>, { none: false }>;
  page: number;
  added: boolean;
}) {
  const { location, places, canEdit } = choice;
  const bounds = dayBoundsUtc(currentTimeMs(), location.timezone);
  if (!bounds) return <ErrorMessage message="Could not work out today's date. Try again." />;
  const [counts, points, spaces] = await Promise.all([
    listCounts(orgId, location.id, bounds, page),
    listPoints(orgId, location.id),
    listSpaces(orgId, location.id),
  ]);
  if (!counts.ok) return <ErrorMessage message={counts.message} />;
  const rows = counts.data.rows;
  const names = await loadNames(
    orgId,
    rows.map((r) => r.entered_by_person_id),
  );
  const allSpaces = spaces.ok ? spaces.data : [];
  const spaceName = new Map(allSpaces.map((s) => [s.id, s.name]));
  const pointLabel = new Map(points.ok ? points.data.map((p) => [p.id, p.label]) : []);
  const activeSpaces = allSpaces.filter((s) => !s.archived_at);
  const activePoints = points.ok ? points.data : [];

  return (
    <>
      {places.length > 1 ? (
        <p>
          Location:{' '}
          {places.map((l, i) => (
            <span key={l.id}>
              {i > 0 ? ' | ' : ''}
              {l.id === location.id ? (
                <strong>{l.name}</strong>
              ) : (
                <Link href={buildHref('/app/headcounts', { location: l.id })}>{l.name}</Link>
              )}
            </span>
          ))}
        </p>
      ) : (
        <p>Location: {location.name}</p>
      )}
      {added ? <p role="status">Count saved.</p> : null}

      {canEdit ? (
        <section>
          <h2>Enter a count</h2>
          <FillForm action={recordCountAction} submitLabel="Save count">
            <input type="hidden" name="location_id" value={location.id} />
            <input type="hidden" name="client_submission_id" value={newSubmissionId()} />
            <p>
              <label>
                Where{' '}
                <select name="where" required defaultValue="">
                  <option value="" disabled>
                    Choose one
                  </option>
                  {activePoints.length > 0 ? (
                    <optgroup label="Counting points">
                      {activePoints.map((p) => (
                        <option key={p.id} value={`point:${p.id}`}>
                          {p.label} ({spaceName.get(p.space_id) ?? 'a space'})
                        </option>
                      ))}
                    </optgroup>
                  ) : null}
                  <optgroup label="Spaces">
                    {activeSpaces.map((s) => (
                      <option key={s.id} value={`space:${s.id}`}>
                        {s.name}
                      </option>
                    ))}
                  </optgroup>
                </select>
              </label>
            </p>
            <p>
              <label>
                How many people
                <br />
                <input
                  name="count"
                  type="text"
                  inputMode="numeric"
                  pattern="[0-9]*"
                  required
                  maxLength={6}
                  autoComplete="off"
                  style={{ fontSize: '2rem', width: '6ch' }}
                />
              </label>
            </p>
            <p>
              <label>
                Note (optional) <input name="note" maxLength={500} />
              </label>
            </p>
          </FillForm>
        </section>
      ) : null}

      <h2>Today&apos;s counts</h2>
      {rows.length === 0 ? <p>No counts yet today.</p> : null}
      <ul>
        {rows.map((c) => (
          <li key={c.id}>
            <p>
              <strong>{c.count}</strong>
              {c.over_capacity ? <strong> Over capacity</strong> : null}
              {c.capacity !== null ? ` (capacity ${c.capacity})` : ''}
              <br />
              {c.point_id && pointLabel.get(c.point_id) ? `${pointLabel.get(c.point_id)}, ` : ''}
              {spaceName.get(c.space_id) ?? 'A space'}
              <br />
              {nameOf(names, c.entered_by_person_id)},{' '}
              {formatInZone(c.counted_at, location.timezone)}
            </p>
            {c.note ? <p>{c.note}</p> : null}
          </li>
        ))}
      </ul>
      <Pager
        path="/app/headcounts"
        page={counts.data.page}
        total={counts.data.total}
        pageSize={counts.data.pageSize}
        params={{ location: location.id }}
      />
    </>
  );
}
