import Link from 'next/link';
import { notFound } from 'next/navigation';
import { LocationLinks } from '@/experiences/facility/ui';
import { ModuleConsole } from '@/experiences/admin/module-console';
import { loadAreaPlaces, loadAreaSpaces, requireAreaAdmin } from '@/experiences/areas/load';
import { buildHref, firstParam } from '@/lib/paging';

export const metadata = { title: 'Areas | Rec Reports' };

const PATH = '/app/admin/areas';

export default async function AreasPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, allowed, access } = await requireAreaAdmin();
  if (!allowed) notFound();
  const sp = await searchParams;
  const places = await loadAreaPlaces(orgId);
  const location = places.find((l) => l.id === firstParam(sp.location)) ?? places[0];
  if (!location) {
    return (
      <main>
        <ModuleConsole name="spaces" />
        <p>Add a location first.</p>
      </main>
    );
  }
  const spaces = await loadAreaSpaces(orgId, location.id);
  const top = spaces.filter(
    (s) => !s.parent_space_id || !spaces.some((p) => p.id === s.parent_space_id),
  );
  const partsOf = (id: string) => spaces.filter((s) => s.parent_space_id === id);
  return (
    <main className="max-w-5xl">
      <ModuleConsole name="spaces" />
      <p className="text-muted">
        Pick an area to see its bookings, who is working, its tasks, checklists, equipment and work
        orders in one place.
      </p>
      <LocationLinks places={places} currentId={location.id} path={PATH} />
      {spaces.length === 0 ? (
        <div className="card">
          <p>This location has no spaces yet.</p>
          {access.canSpaces ? (
            <Link href={`/app/admin/locations/${location.id}/spaces`} className="btn btn-primary">
              Add spaces
            </Link>
          ) : null}
        </div>
      ) : (
        <ul className="grid list-none gap-3 p-0 sm:grid-cols-2 lg:grid-cols-3">
          {top.map((s) => (
            <li key={s.id} className="card m-0 p-4">
              <Link
                href={buildHref(`${PATH}/${s.id}`, { location: location.id })}
                className="text-lg font-bold"
              >
                {s.name}
              </Link>
              {s.capacity ? <p className="m-0 text-sm text-muted">Holds {s.capacity}</p> : null}
              {partsOf(s.id).length > 0 ? (
                <p className="m-0 mt-2 text-sm">
                  Parts:{' '}
                  {partsOf(s.id).map((c, i) => (
                    <span key={c.id}>
                      {i > 0 ? ', ' : ''}
                      <Link href={buildHref(`${PATH}/${c.id}`, { location: location.id })}>
                        {c.name}
                      </Link>
                    </span>
                  ))}
                </p>
              ) : null}
            </li>
          ))}
        </ul>
      )}
    </main>
  );
}
