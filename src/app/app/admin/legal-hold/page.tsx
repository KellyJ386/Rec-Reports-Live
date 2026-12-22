import { ModuleConsole } from '@/experiences/admin/module-console';
import Link from 'next/link';
import { ActionForm } from '@/experiences/admin/action-form';
import { hasPermission, requireAdminArea } from '@/experiences/admin/access';
import { placeHoldAction, releaseHoldAction } from '@/experiences/admin/actions/retention';
import { ErrorMessage } from '@/experiences/admin/ui';
import { getPersonNames } from '@/domains/identity';
import { getOrganizationSettings, listAllLocations } from '@/domains/organizations';
import {
  HOLD_LIST_LIMIT,
  HOLD_RECORD_TYPES,
  MAX_REASON,
  canReleaseHold,
  holdSummary,
  listLegalHolds,
  type LegalHold,
} from '@/domains/retention';
import { formatInZone } from '@/lib/time';
import { buildHref, firstParam } from '@/lib/paging';

export const metadata = { title: 'Legal holds | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/admin/legal-hold';

export default async function LegalHoldPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId } = await requireAdminArea('canLegalHold');
  const sp = await searchParams;
  const view = firstParam(sp.view) === 'released' ? 'released' : 'active';
  const [holds, locations, orgSettings, orgWide] = await Promise.all([
    listLegalHolds(orgId, view),
    listAllLocations(orgId),
    getOrganizationSettings(orgId),
    hasPermission(orgId, null, 'audit_log', 'admin'),
  ]);
  const zone = (orgSettings.ok && orgSettings.data?.default_timezone) || 'UTC';
  const all = locations.ok ? locations.data : [];
  // Locations this admin can hold: every one for an organization admin, else where they are one.
  const allowed = await Promise.all(
    all.map((l) => (orgWide ? true : hasPermission(orgId, l.id, 'audit_log', 'admin'))),
  );
  const places = all.filter((l, i) => allowed[i] && l.archived_at === null);
  const placeName = (id: string | null) =>
    id === null ? 'Every location' : (all.find((l) => l.id === id)?.name ?? 'A location');

  return (
    <main>
      <ModuleConsole name="system" />
      <p>
        A legal hold keeps records from being deleted, by the nightly clean-up or by anyone, until
        it is released. Use it when records may be needed for a claim, an inspection or a lawsuit.
        Keep periods are set on <Link href="/app/admin/retention">Retention</Link>.
      </p>

      <section aria-labelledby="place">
        <h2 id="place">Place a legal hold</h2>
        <details open>
          <summary>Date range</summary>
          <ActionForm action={placeHoldAction} submitLabel="Place hold">
            <input type="hidden" name="scope" value="range" />
            <p>
              <label>
                What{' '}
                <select name="record_type" defaultValue="">
                  <option value="">Every kind of record</option>
                  {HOLD_RECORD_TYPES.map((t) => (
                    <option key={t.key} value={t.key}>
                      {t.label}
                    </option>
                  ))}
                </select>
              </label>
            </p>
            <p>
              <label>
                Where{' '}
                <select name="location_id" defaultValue={orgWide ? '' : (places[0]?.id ?? '')}>
                  {orgWide ? <option value="">Every location</option> : null}
                  {places.map((l) => (
                    <option key={l.id} value={l.id}>
                      {l.name}
                    </option>
                  ))}
                </select>
              </label>
            </p>
            <p>
              <label>
                First day <input type="date" name="from_date" required />
              </label>{' '}
              <label>
                Last day <input type="date" name="until_date" required />
              </label>
            </p>
            <ReasonField label="Why (required)" />
          </ActionForm>
        </details>
        <details>
          <summary>One record</summary>
          <p>Copy the record&apos;s id from the end of its page address.</p>
          <ActionForm action={placeHoldAction} submitLabel="Place hold">
            <input type="hidden" name="scope" value="record" />
            <p>
              <label>
                What{' '}
                <select name="record_type" required defaultValue="">
                  <option value="" disabled>
                    Choose one
                  </option>
                  {HOLD_RECORD_TYPES.filter((t) => t.byRecord).map((t) => (
                    <option key={t.key} value={t.key}>
                      {t.label}
                    </option>
                  ))}
                </select>
              </label>
            </p>
            <p>
              <label>
                Record id{' '}
                <input
                  name="record_id"
                  required
                  maxLength={36}
                  autoComplete="off"
                  spellCheck={false}
                  style={{ width: '38ch' }}
                />
              </label>
            </p>
            <ReasonField label="Why (required)" />
          </ActionForm>
        </details>
      </section>

      <section aria-labelledby="holds">
        <h2 id="holds">{view === 'active' ? 'Active holds' : 'Released holds'}</h2>
        <p>
          {view === 'active' ? (
            <Link href={buildHref(PATH, { view: 'released' })}>Show released holds</Link>
          ) : (
            <Link href={PATH}>Show active holds</Link>
          )}
        </p>
        {!holds.ok ? <ErrorMessage message={holds.message} /> : null}
        {holds.ok && holds.data.length === 0 ? (
          <p>{view === 'active' ? 'No active holds.' : 'No released holds.'}</p>
        ) : null}
        {holds.ok && holds.data.length > 0 ? (
          <HoldList
            orgId={orgId}
            holds={holds.data}
            zone={zone}
            placeName={placeName}
            orgWide={orgWide}
          />
        ) : null}
        {holds.ok && holds.data.length >= HOLD_LIST_LIMIT ? (
          <p>Only the first {HOLD_LIST_LIMIT} are shown.</p>
        ) : null}
      </section>
    </main>
  );
}

function ReasonField({ label }: { label: string }) {
  return (
    <p>
      <label>
        {label}{' '}
        <textarea name="reason" required minLength={3} maxLength={MAX_REASON} rows={2} cols={50} />
      </label>
    </p>
  );
}

async function HoldList({
  orgId,
  holds,
  zone,
  placeName,
  orgWide,
}: {
  orgId: string;
  holds: LegalHold[];
  zone: string;
  placeName: (id: string | null) => string;
  orgWide: boolean;
}) {
  const names = await getPersonNames(
    orgId,
    holds.flatMap((h) =>
      [h.placed_by_person_id, h.released_by_person_id].filter((p): p is string => p !== null),
    ),
  );
  const nameOf = (id: string | null) => (id && names.ok ? names.data[id] : undefined) ?? 'An admin';
  return (
    <ul>
      {holds.map((h) => (
        <li key={h.id}>
          <strong>{holdSummary(h)}</strong>, {placeName(h.location_id)}. Placed by{' '}
          {nameOf(h.placed_by_person_id)} {formatInZone(h.placed_at, zone)}.
          <br />
          Why: {h.reason}
          {h.released_at ? (
            <>
              <br />
              Released by {nameOf(h.released_by_person_id)} {formatInZone(h.released_at, zone)}.
              Why: {h.release_reason}
            </>
          ) : !canReleaseHold(h.placed_scope, orgWide) ? (
            <p>
              An organization admin placed this hold, so only an organization admin can release it.
            </p>
          ) : (
            <details>
              <summary>Release this hold</summary>
              <p>Once released, these records follow their keep period again.</p>
              <ActionForm action={releaseHoldAction} submitLabel="Release hold">
                <input type="hidden" name="hold_id" value={h.id} />
                <ReasonField label="Why release it (required)" />
              </ActionForm>
            </details>
          )}
        </li>
      ))}
    </ul>
  );
}
