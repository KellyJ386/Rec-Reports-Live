import { notFound } from 'next/navigation';
import { ErrorMessage } from '@/experiences/admin/ui';
import { requireStaffArea } from '@/experiences/employee/access';
import { listAllLocations } from '@/domains/organizations';
import {
  RINK_TILES,
  RINK_TILE_LABELS,
  listRinkAlerts,
  listRinkCounts,
  listRinkLinks,
  openTileUrl,
  rinkAlertTitle,
} from '@/domains/rink-link';
import { getRinkReportsUrl } from '@/lib/env';
import { formatInZone } from '@/lib/time';
import { firstParam } from '@/lib/paging';

export const metadata = { title: 'Rink | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function RinkPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, access } = await requireStaffArea();
  if (!access.rink) notFound();
  const sp = await searchParams;
  const [links, locations] = await Promise.all([listRinkLinks(orgId), listAllLocations(orgId)]);
  if (!links.ok) return <ErrorMessage message={links.message} />;
  if (!locations.ok) return <ErrorMessage message={locations.message} />;
  const active = links.data.filter((l) => l.state === 'active');
  const asked = firstParam(sp.location);
  const link = active.find((l) => l.location_id === asked) ?? active[0];
  if (!link) notFound();
  const places = new Map(locations.data.map((l) => [l.id, l]));
  const place = places.get(link.location_id);
  const zone = place?.timezone ?? 'UTC';
  const base = getRinkReportsUrl();
  const [counts, alerts] = await Promise.all([
    listRinkCounts(orgId, [link.id]),
    listRinkAlerts(orgId, [link.id], 10),
  ]);

  return (
    <main>
      <h1>Rink</h1>
      {active.length > 1 ? (
        <p>
          {active.map((l, i) => (
            <span key={l.id}>
              {i > 0 ? ' | ' : null}
              {l.id === link.id ? (
                <strong>{places.get(l.location_id)?.name ?? l.rink_name}</strong>
              ) : (
                <a href={`/app/rink?location=${encodeURIComponent(l.location_id)}`}>
                  {places.get(l.location_id)?.name ?? l.rink_name}
                </a>
              )}
            </span>
          ))}
        </p>
      ) : null}
      <p>
        {place?.name ?? ''}: {link.rink_name}. These open in RinkReports. You stay signed in for up
        to 12 hours, or until you sign out here.
      </p>
      {!base ? <p>RinkReports is not connected yet.</p> : null}
      <ul>
        {RINK_TILES.map((tile) => {
          const c = counts.ok ? counts.data.find((x) => x.module === tile) : undefined;
          const note =
            c && (c.needs_attention > 0 || c.missed_logs > 0)
              ? ` (${[
                  c.needs_attention > 0 ? `${c.needs_attention} need attention` : '',
                  c.missed_logs > 0 ? `${c.missed_logs} missed` : '',
                ]
                  .filter(Boolean)
                  .join(', ')})`
              : '';
          return (
            <li key={tile}>
              {base ? (
                <a href={openTileUrl(base, link.id, tile)} rel="noreferrer">
                  {RINK_TILE_LABELS[tile]}
                </a>
              ) : (
                RINK_TILE_LABELS[tile]
              )}
              {note}
            </li>
          );
        })}
      </ul>
      {alerts.ok && alerts.data.length > 0 ? (
        <>
          <h2>Recent rink alerts</h2>
          <ul>
            {alerts.data.map((a) => (
              <li key={a.id}>
                {rinkAlertTitle(a.kind, a.module)}, {formatInZone(a.occurred_at, zone)}
              </li>
            ))}
          </ul>
        </>
      ) : null}
    </main>
  );
}
