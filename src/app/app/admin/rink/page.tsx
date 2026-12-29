import { ActionForm } from '@/experiences/admin/action-form';
import { requireAdminArea } from '@/experiences/admin/access';
import {
  endRinkLinkAction,
  linkRinkAction,
  previewRinkCodeAction,
  setRinkAddonAction,
  setRinkWorkOrdersAction,
} from '@/experiences/admin/actions/rink';
import { ConfirmAction } from '@/experiences/admin/confirm-action';
import { ErrorMessage } from '@/experiences/admin/ui';
import { currentTimeMs } from '@/experiences/employee/clock';
import { listAllLocations } from '@/domains/organizations';
import {
  RINK_ALERT_KINDS,
  RINK_ALERT_KIND_LABELS,
  RINK_LINK_ERROR_TEXT,
  RINK_LINK_STATE_TEXT,
  RINK_TILES,
  RINK_TILE_LABELS,
  isStale,
  listRinkAlerts,
  listRinkCounts,
  listRinkLinks,
  rinkAddonAllowed,
  rinkAlertTitle,
  rinkLinkHealth,
} from '@/domains/rink-link';
import { getRinkReportsUrl } from '@/lib/env';
import { formatInZone } from '@/lib/time';

export const metadata = { title: 'RinkReports | Rec Reports' };
export const dynamic = 'force-dynamic';

const ENDED_TEXT: Readonly<Record<string, string>> = {
  admin: 'Unlinked here',
  add_on_withdrawn: 'The add-on was turned off',
  rinkreports: 'Unlinked in RinkReports',
  not_confirmed: 'Not confirmed in RinkReports within 7 days',
};

export default async function AdminRinkPage() {
  const { orgId, access } = await requireAdminArea('canRinkLink');
  const now = currentTimeMs();
  const [allowed, locations, links, health] = await Promise.all([
    rinkAddonAllowed(orgId),
    listAllLocations(orgId),
    listRinkLinks(orgId, { includeEnded: true }),
    rinkLinkHealth(orgId),
  ]);
  if (!allowed.ok) return <ErrorMessage message={allowed.message} />;
  if (!locations.ok) return <ErrorMessage message={locations.message} />;
  const setUp = getRinkReportsUrl() !== null;
  const places = new Map(locations.data.map((l) => [l.id, l]));
  const live = links.ok ? links.data.filter((l) => l.state !== 'ended') : [];
  const ended = links.ok ? links.data.filter((l) => l.state === 'ended').slice(0, 10) : [];
  const liveIds = live.map((l) => l.id);
  const [counts, alerts] = await Promise.all([
    listRinkCounts(orgId, liveIds),
    listRinkAlerts(orgId, liveIds, 20),
  ]);
  const healthOf = new Map((health.ok ? health.data : []).map((h) => [h.link_id, h]));
  const freeLocations = locations.data.filter(
    (l) => !l.archived_at && !live.some((k) => k.location_id === l.id),
  );

  return (
    <main>
      <h1>RinkReports</h1>
      <p>
        Link a location to its rink in RinkReports Pro. Staff then open Refrigeration, Air quality,
        Ice operations, Ice depth and Dasher boards from Rec Reports without signing in again, and
        rink alerts come here.
      </p>

      {access.isPlatformAdmin ? (
        <section>
          <h2>Add-on</h2>
          <p>{allowed.data ? <strong>On for this organization.</strong> : <strong>Off.</strong>}</p>
          {allowed.data ? (
            <ConfirmAction
              action={setRinkAddonAction}
              label="Turn off the add-on"
              question="Yes, turn it off. Every rink link ends at once."
              fields={{ allowed: 'no' }}
            />
          ) : (
            <ActionForm action={setRinkAddonAction} submitLabel="Turn on the add-on">
              <input type="hidden" name="allowed" value="yes" />
            </ActionForm>
          )}
        </section>
      ) : null}

      {!allowed.data ? (
        <p>
          The RinkReports add-on is not on for this organization. Ask Max Facility to turn it on.
        </p>
      ) : (
        <>
          {!setUp ? (
            <p>
              <strong>RinkReports is not connected to this server yet.</strong> Links can be made
              once it is.
            </p>
          ) : null}

          <h2>Linked rinks</h2>
          {!links.ok ? <ErrorMessage message={links.message} /> : null}
          {live.length === 0 ? <p>No rink is linked yet.</p> : null}
          {live.map((link) => {
            const place = places.get(link.location_id);
            const zone = place?.timezone ?? 'UTC';
            const h = healthOf.get(link.id);
            const mine = counts.ok ? counts.data.filter((c) => c.link_id === link.id) : [];
            const stale = isStale(h?.last_answer_at ?? null, now);
            return (
              <section key={link.id}>
                <h3>
                  {place?.name ?? 'Location'}: {link.rink_name}
                </h3>
                <p>{RINK_LINK_STATE_TEXT[link.state] ?? link.state}</p>
                {h?.last_error ? (
                  <p>
                    {RINK_LINK_ERROR_TEXT[h.last_error] ?? 'RinkReports had a problem answering.'}{' '}
                    {h.last_error_at ? `(${formatInZone(h.last_error_at, zone)})` : null}
                  </p>
                ) : null}
                {link.state === 'active' ? (
                  <>
                    <p>
                      {h?.last_answer_at
                        ? `Last answer from RinkReports: ${formatInZone(h.last_answer_at, zone)}.`
                        : 'No answer from RinkReports yet.'}
                      {stale && h?.last_answer_at ? ' The counts below may be out of date.' : null}
                    </p>
                    <table>
                      <thead>
                        <tr>
                          <th>Module</th>
                          <th>Needs attention</th>
                          <th>Missed logs</th>
                        </tr>
                      </thead>
                      <tbody>
                        {RINK_TILES.map((tile) => {
                          const c = mine.find((x) => x.module === tile);
                          return (
                            <tr key={tile}>
                              <td>{RINK_TILE_LABELS[tile]}</td>
                              <td>{c ? c.needs_attention : '-'}</td>
                              <td>{c ? c.missed_logs : '-'}</td>
                            </tr>
                          );
                        })}
                      </tbody>
                    </table>
                    <h4>Open a work order for</h4>
                    <ActionForm action={setRinkWorkOrdersAction} submitLabel="Save">
                      <input type="hidden" name="link_id" value={link.id} />
                      {RINK_ALERT_KINDS.map((kind) => (
                        <p key={kind}>
                          <label>
                            <input
                              type="checkbox"
                              name="kind"
                              value={kind}
                              defaultChecked={link.work_order_kinds.includes(kind)}
                            />{' '}
                            {RINK_ALERT_KIND_LABELS[kind]}
                          </label>
                        </p>
                      ))}
                    </ActionForm>
                  </>
                ) : (
                  <p>A manager of this rink must confirm the link in RinkReports.</p>
                )}
                <ConfirmAction
                  action={endRinkLinkAction}
                  label="Unlink"
                  question="Yes, unlink. Staff can no longer open the rink tiles from here."
                  fields={{ link_id: link.id }}
                />
              </section>
            );
          })}

          {setUp && freeLocations.length > 0 ? (
            <section>
              <h2>Link a rink</h2>
              <ol>
                <li>In RinkReports Pro, a rink manager makes a pairing code.</li>
                <li>Check the code here to see which rink it is for.</li>
                <li>Link it to a location. The rink manager then confirms it in RinkReports.</li>
              </ol>
              <p>You need two-step sign-in and admin rights for the whole organization.</p>
              <ActionForm action={previewRinkCodeAction} submitLabel="Check the code">
                <p>
                  <label>
                    Code from RinkReports
                    <input name="code" required maxLength={40} autoComplete="off" />
                  </label>
                </p>
              </ActionForm>
              <ActionForm action={linkRinkAction} submitLabel="Link this rink">
                <p>
                  <label>
                    Location
                    <select name="location_id" required defaultValue="">
                      <option value="" disabled>
                        Choose a location
                      </option>
                      {freeLocations.map((l) => (
                        <option key={l.id} value={l.id}>
                          {l.name}
                        </option>
                      ))}
                    </select>
                  </label>
                </p>
                <p>
                  <label>
                    Code from RinkReports
                    <input name="code" required maxLength={40} autoComplete="off" />
                  </label>
                </p>
                <p>
                  <label>
                    <input type="checkbox" name="confirm" value="yes" required /> I checked the code
                    and it is the right rink.
                  </label>
                </p>
              </ActionForm>
            </section>
          ) : null}

          {alerts.ok && alerts.data.length > 0 ? (
            <section>
              <h2>Recent rink alerts</h2>
              <ul>
                {alerts.data.map((a) => {
                  const zone = places.get(a.location_id)?.timezone ?? 'UTC';
                  return (
                    <li key={a.id}>
                      {rinkAlertTitle(a.kind, a.module)}, {places.get(a.location_id)?.name ?? ''},{' '}
                      {formatInZone(a.occurred_at, zone)}
                      {a.events_capped ? ' (too many this hour: nobody was told)' : null}
                    </li>
                  );
                })}
              </ul>
            </section>
          ) : null}

          {ended.length > 0 ? (
            <section>
              <h2>Earlier links</h2>
              <ul>
                {ended.map((k) => (
                  <li key={k.id}>
                    {places.get(k.location_id)?.name ?? 'Location'}: {k.rink_name}.{' '}
                    {ENDED_TEXT[k.ended_reason ?? ''] ?? 'Unlinked'}
                    {k.ended_at
                      ? `, ${formatInZone(k.ended_at, places.get(k.location_id)?.timezone ?? 'UTC')}`
                      : ''}
                    .
                  </li>
                ))}
              </ul>
            </section>
          ) : null}
        </>
      )}
    </main>
  );
}
