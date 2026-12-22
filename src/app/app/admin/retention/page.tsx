import { ModuleConsole } from '@/experiences/admin/module-console';
import Link from 'next/link';
import { ActionForm } from '@/experiences/admin/action-form';
import { requireAdminArea } from '@/experiences/admin/access';
import {
  approveDestructionAction,
  cancelDestructionAction,
  setRetentionAction,
} from '@/experiences/admin/actions/retention';
import { ErrorMessage } from '@/experiences/admin/ui';
import { getPersonNames } from '@/domains/identity';
import { getOrganizationSettings, listAllLocations } from '@/domains/organizations';
import {
  approvalsNeeded,
  secondApprovalOpensAt,
  archiveAccessLabel,
  destructionStatusLabel,
  formatBytes,
  getRetentionOverview,
  keepChoices,
  keepLabel,
  listAuditDestructions,
  listLocationSettings,
  listRetentionArchives,
  type AuditDestruction,
  type RetentionOverviewRow,
} from '@/domains/retention';
import { requireOrgMember } from '@/lib/auth';
import { formatInZone } from '@/lib/time';

export const metadata = { title: 'Retention | Rec Reports' };
export const dynamic = 'force-dynamic';

/** A UTC day ("2026-03-31") for archive months and the dates a deletion covers. */
const day = (iso: string) => iso.slice(0, 10);

export default async function RetentionPage() {
  const { orgId } = await requireAdminArea('canRetention');
  const me = (await requireOrgMember(orgId)).personId;
  const [overview, settings, archives, destructions, locations, orgSettings] = await Promise.all([
    getRetentionOverview(orgId),
    listLocationSettings(orgId),
    listRetentionArchives(orgId),
    listAuditDestructions(orgId),
    listAllLocations(orgId),
    getOrganizationSettings(orgId),
  ]);
  const zone = (orgSettings.ok && orgSettings.data?.default_timezone) || 'UTC';
  const when = (iso: string | null) => (iso ? formatInZone(iso, zone) : 'Never');
  const types = overview.ok ? overview.data : [];
  const labelOf = (key: string) => types.find((t) => t.record_type === key)?.label ?? key;
  const places = locations.ok ? locations.data.filter((l) => l.archived_at === null) : [];
  const placeName = (id: string | null) =>
    places.find((l) => l.id === id)?.name ?? (locations.ok ? 'An archived location' : '');

  return (
    <main>
      <ModuleConsole name="system" />
      <p>
        How long each kind of record is kept. Each night, records past their keep period are copied
        into an archive (a CSV file you can download here) and then deleted. Nothing is deleted
        before it is archived, and nothing under a{' '}
        <Link href="/app/admin/legal-hold">legal hold</Link> is deleted. Auto delete is off until
        you turn it on.
      </p>

      <section aria-labelledby="keep">
        <h2 id="keep">Keep periods</h2>
        {!overview.ok ? <ErrorMessage message={overview.message} /> : null}
        <ul>
          {types.map((t) => (
            <TypeItem key={t.record_type} t={t} when={when} />
          ))}
        </ul>
      </section>

      <section aria-labelledby="by-location">
        <h2 id="by-location">Different keep period at one location</h2>
        {!settings.ok ? <ErrorMessage message={settings.message} /> : null}
        {settings.ok && settings.data.length === 0 ? (
          <p>Every location follows the keep periods above.</p>
        ) : null}
        {settings.ok && settings.data.length > 0 ? (
          <ul>
            {settings.data.map((s) => (
              <li key={s.id}>
                <strong>{placeName(s.location_id)}</strong>: {labelOf(s.record_type)}, keep{' '}
                {keepLabel(s.keep_days)}
                {s.auto_purge ? ', auto delete on' : ', auto delete off'}.
                <ActionForm action={setRetentionAction} submitLabel="Use the organization's">
                  <input type="hidden" name="location_id" value={s.location_id ?? ''} />
                  <input type="hidden" name="record_type" value={s.record_type} />
                  <input type="hidden" name="keep_days" value="default" />
                </ActionForm>
              </li>
            ))}
          </ul>
        ) : null}
        {places.length > 0 ? (
          <details>
            <summary>Set one for a location</summary>
            <ActionForm action={setRetentionAction} submitLabel="Save">
              <p>
                <label>
                  Location{' '}
                  <select name="location_id" required defaultValue="">
                    <option value="" disabled>
                      Choose a location
                    </option>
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
                  Kind of record{' '}
                  <select name="record_type" required defaultValue="">
                    <option value="" disabled>
                      Choose one
                    </option>
                    {types
                      .filter((t) => t.configurable && t.record_type !== 'audit_log')
                      .map((t) => (
                        <option key={t.record_type} value={t.record_type}>
                          {t.label}
                        </option>
                      ))}
                  </select>
                </label>
              </p>
              <p>
                <label>
                  Keep for{' '}
                  <select name="keep_days" required defaultValue="">
                    <option value="" disabled>
                      Choose
                    </option>
                    {keepChoices(30, 0).map((c) => (
                      <option key={c.days} value={c.days === 0 ? 'forever' : String(c.days)}>
                        {c.label}
                      </option>
                    ))}
                  </select>
                </label>{' '}
                <span>A kind with a longer minimum refuses a shorter period.</span>
              </p>
              <p>
                <label>
                  <input type="checkbox" name="auto_purge" /> Delete automatically each night
                </label>
              </p>
            </ActionForm>
          </details>
        ) : null}
      </section>

      <section aria-labelledby="audit-deletions">
        <h2 id="audit-deletions">Audit log deletions</h2>
        <p>
          Audit log rows past their keep period are archived first. Deleting them needs two
          different organization admins to approve. The second approval opens 24 hours after the
          first, and only an admin who already had this access when the deletion was proposed can
          give it. Any admin can cancel; then nothing is proposed again for 30 days.
        </p>
        {!destructions.ok ? <ErrorMessage message={destructions.message} /> : null}
        {destructions.ok && destructions.data.length === 0 ? (
          <p>No audit log deletion has been proposed.</p>
        ) : null}
        {destructions.ok && destructions.data.length > 0 ? (
          <Destructions orgId={orgId} rows={destructions.data} me={me} when={when} />
        ) : null}
      </section>

      <section aria-labelledby="archives">
        <h2 id="archives">Archives</h2>
        <p>
          One CSV file per month and kind of record. You can download an archive if you are an admin
          of its module at that location; accident archives need an accidents admin. Every download
          is written to the audit log.
        </p>
        {!archives.ok ? <ErrorMessage message={archives.message} /> : null}
        {archives.ok && archives.data.length === 0 ? <p>No archives yet.</p> : null}
        {archives.ok && archives.data.length > 0 ? (
          <ul>
            {archives.data.map((a) => (
              <li key={a.id}>
                <strong>{a.label}</strong>
                {a.location_name ? `, ${a.location_name}` : ''}, {day(a.month).slice(0, 7)}:{' '}
                {a.row_count.toLocaleString('en-US')} {a.row_count === 1 ? 'record' : 'records'} (
                {formatBytes(a.byte_size)}), archived {when(a.created_at)}.{' '}
                {a.can_download ? (
                  <a href={`/app/admin/retention/archives/${a.id}`} download>
                    Download CSV
                  </a>
                ) : (
                  <span>{archiveAccessLabel(a.access)}.</span>
                )}
              </li>
            ))}
          </ul>
        ) : null}
      </section>
    </main>
  );
}

function TypeItem({ t, when }: { t: RetentionOverviewRow; when: (iso: string | null) => string }) {
  const last =
    t.last_purged_at !== null
      ? ` Last deleted ${when(t.last_purged_at)} (${(t.purged_last_time ?? 0).toLocaleString('en-US')}).`
      : '';
  const archived = t.archived_until ? ` Archived up to ${t.archived_until.slice(0, 10)}.` : '';
  return (
    <li>
      <strong>{t.label}</strong>: keep {keepLabel(t.keep_days)}
      {t.record_type === 'audit_log'
        ? ', then two admins approve each deletion.'
        : t.archivable
          ? t.auto_purge
            ? ', auto delete on.'
            : ', auto delete off.'
          : ', then deleted without an archive.'}
      {archived}
      {last}
      {t.last_error_at ? (
        <p>
          The last nightly run could not finish this kind of record ({when(t.last_error_at)}, code{' '}
          {t.last_error_code ?? 'unknown'}). It tries again the next night.
        </p>
      ) : null}
      {t.configurable ? (
        <details>
          <summary>Change</summary>
          <ActionForm action={setRetentionAction} submitLabel="Save">
            <input type="hidden" name="record_type" value={t.record_type} />
            <p>
              <label>
                Keep for{' '}
                <select
                  name="keep_days"
                  defaultValue={t.keep_days === 0 ? 'forever' : String(t.keep_days)}
                >
                  {keepChoices(t.floor_days, t.keep_days).map((c) => (
                    <option key={c.days} value={c.days === 0 ? 'forever' : String(c.days)}>
                      {c.label}
                    </option>
                  ))}
                  <option value="default">Default ({keepLabel(t.default_days)})</option>
                </select>
              </label>{' '}
              <span>At least {keepLabel(t.floor_days)}.</span>
            </p>
            {t.record_type === 'audit_log' ? null : (
              <p>
                <label>
                  <input type="checkbox" name="auto_purge" defaultChecked={t.auto_purge} /> Delete
                  automatically each night
                </label>
              </p>
            )}
          </ActionForm>
        </details>
      ) : (
        <span> Fixed.</span>
      )}
    </li>
  );
}

async function Destructions({
  orgId,
  rows,
  me,
  when,
}: {
  orgId: string;
  rows: AuditDestruction[];
  me: string | null;
  when: (iso: string | null) => string;
}) {
  const people = rows.flatMap((d) =>
    [
      d.first_approved_by_person_id,
      d.second_approved_by_person_id,
      d.cancelled_by_person_id,
    ].filter((p): p is string => p !== null),
  );
  const names = await getPersonNames(orgId, people);
  const nameOf = (id: string | null) => (id && names.ok ? names.data[id] : undefined) ?? 'An admin';
  return (
    <ul>
      {rows.map((d) => {
        const needed = approvalsNeeded(d);
        return (
          <li key={d.id}>
            <strong>{destructionStatusLabel(d.status)}</strong>:{' '}
            {d.row_count.toLocaleString('en-US')} audit log rows from {day(d.covers_from)} to{' '}
            {day(d.covers_until)}, proposed {when(d.requested_at)}.
            {d.first_approved_by_person_id
              ? ` Approved by ${nameOf(d.first_approved_by_person_id)}.`
              : ''}
            {d.second_approved_by_person_id
              ? ` Approved by ${nameOf(d.second_approved_by_person_id)}.`
              : ''}
            {d.status === 'destroyed'
              ? ` ${(d.destroyed_count ?? 0).toLocaleString('en-US')} deleted ${when(d.destroyed_at)}.`
              : ''}
            {d.status === 'cancelled'
              ? ` Cancelled by ${nameOf(d.cancelled_by_person_id)} ${when(d.cancelled_at)}.`
              : ''}
            {d.status === 'pending' ? (
              <>
                <p>
                  {needed === 2
                    ? 'Needs two approvals.'
                    : `Needs one more approval, from a different admin. The second approval opens 24 hours after the first (${when(secondApprovalOpensAt(d.first_approved_at)?.toISOString() ?? null)}).`}
                </p>
                {d.first_approved_by_person_id !== me ? (
                  <ActionForm action={approveDestructionAction} submitLabel="Approve">
                    <input type="hidden" name="destruction_id" value={d.id} />
                    <label>
                      <input type="checkbox" name="confirm" value="yes" required /> Yes, delete
                      these audit log rows once two admins approve
                    </label>
                  </ActionForm>
                ) : (
                  <p>You approved. A different admin must approve too.</p>
                )}
                <ActionForm action={cancelDestructionAction} submitLabel="Cancel this deletion">
                  <input type="hidden" name="destruction_id" value={d.id} />
                </ActionForm>
              </>
            ) : null}
          </li>
        );
      })}
    </ul>
  );
}
