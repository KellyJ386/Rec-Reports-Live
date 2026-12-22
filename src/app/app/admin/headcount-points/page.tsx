import { ModuleConsole } from '@/experiences/admin/module-console';
import Link from 'next/link';
import { z } from 'zod';
import { getLocationsWithPermission, requireAdminArea } from '@/experiences/admin/access';
import { ActionForm } from '@/experiences/admin/action-form';
import { archivePointAction, savePointAction } from '@/experiences/admin/actions/headcount-points';
import { ArchivedMark, ErrorMessage } from '@/experiences/admin/ui';
import { listPoints, timesLabel } from '@/domains/headcounts';
import { listSpaces } from '@/domains/resources';
import { buildHref, firstParam } from '@/lib/paging';

export const metadata = { title: 'Counting points | Rec Reports' };

const PATH = '/app/admin/headcount-points';

export default async function HeadcountPointsPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId } = await requireAdminArea('canHeadcountPoints');
  const places = await getLocationsWithPermission(orgId, 'headcounts', 'admin');
  if (!places.ok) return <ErrorMessage message={places.message} />;
  if (places.data.length === 0) return <p>You do not manage counting points at any location.</p>;
  const asked = z.guid().safeParse(firstParam((await searchParams).location));
  const location =
    (asked.success ? places.data.find((l) => l.id === asked.data) : undefined) ?? places.data[0];
  if (!location) return <p>You do not manage counting points at any location.</p>;
  const [points, spaces] = await Promise.all([
    listPoints(orgId, location.id, true),
    listSpaces(orgId, location.id),
  ]);
  if (!points.ok) return <ErrorMessage message={points.message} />;
  const activeSpaces = spaces.ok ? spaces.data.filter((s) => !s.archived_at) : [];
  const spaceName = new Map((spaces.ok ? spaces.data : []).map((s) => [s.id, s.name]));
  return (
    <main>
      <ModuleConsole name="headcounts" />
      <p>
        Places in a space where staff count people, like a door or a pool deck. Times are in the
        time zone of the location ({location.timezone}). Leave times blank for any time.
      </p>
      {places.data.length > 1 ? (
        <p>
          Location:{' '}
          {places.data.map((l, i) => (
            <span key={l.id}>
              {i > 0 ? ' | ' : ''}
              {l.id === location.id ? (
                <strong>{l.name}</strong>
              ) : (
                <Link href={buildHref(PATH, { location: l.id })}>{l.name}</Link>
              )}
            </span>
          ))}
        </p>
      ) : (
        <p>Location: {location.name}</p>
      )}
      {points.data.length === 0 ? <p>No counting points yet.</p> : null}
      <ul>
        {points.data.map((p) => (
          <li key={p.id}>
            <p>
              {p.label}
              <ArchivedMark archivedAt={p.archived_at} />. {spaceName.get(p.space_id) ?? 'A space'}.
              Times: {timesLabel(p.times)}.
            </p>
            {p.archived_at ? null : (
              <ActionForm action={savePointAction} submitLabel="Save">
                <input type="hidden" name="location_id" value={location.id} />
                <input type="hidden" name="space_id" value={p.space_id} />
                <input type="hidden" name="point_id" value={p.id} />
                <p>
                  <label>
                    Name <input name="label" required maxLength={100} defaultValue={p.label} />
                  </label>
                </p>
                <p>
                  <label>
                    Times (like 09:00, 12:30){' '}
                    <input
                      name="times"
                      defaultValue={p.times ? timesLabel(p.times).replace('Any time', '') : ''}
                    />
                  </label>
                </p>
              </ActionForm>
            )}
            <ActionForm
              action={archivePointAction}
              submitLabel={p.archived_at ? 'Restore' : 'Archive'}
            >
              <input type="hidden" name="location_id" value={location.id} />
              <input type="hidden" name="point_id" value={p.id} />
              <input type="hidden" name="archived" value={p.archived_at ? 'no' : 'yes'} />
            </ActionForm>
          </li>
        ))}
      </ul>
      <h2>Add a counting point</h2>
      {activeSpaces.length === 0 ? (
        <p>This location has no spaces yet. Add a space first.</p>
      ) : (
        <ActionForm action={savePointAction} submitLabel="Add">
          <input type="hidden" name="location_id" value={location.id} />
          <p>
            <label>
              Space{' '}
              <select name="space_id" required defaultValue="">
                <option value="" disabled>
                  Choose one
                </option>
                {activeSpaces.map((s) => (
                  <option key={s.id} value={s.id}>
                    {s.name}
                  </option>
                ))}
              </select>
            </label>
          </p>
          <p>
            <label>
              Name <input name="label" required maxLength={100} />
            </label>
          </p>
          <p>
            <label>
              Times (like 09:00, 12:30) <input name="times" />
            </label>
          </p>
        </ActionForm>
      )}
    </main>
  );
}
