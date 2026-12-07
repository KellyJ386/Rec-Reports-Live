// Shared admin pieces for incident and accident reports. Server components. The list shows
// time, place, type and status only: never a summary or a name. The detail shows the report's
// confidential facts (summary, people, notes) to someone who may see them; the Restricted injury
// section is a separate component used only by the accidents page.
import Link from 'next/link';
import { ActionForm } from '@/experiences/admin/action-form';
import { addNoteAction, transitionReportAction } from '@/experiences/admin/actions/incidents';
import { Paragraphs } from '@/experiences/employee/ui';
import {
  ALERT_HELD_BACK,
  REPORT_STATUSES,
  historyLine,
  kindLabel,
  statusActions,
  statusChangeTakesNote,
  statusLabel,
  type HistoryRow,
  type LookupRow,
  type PartyRow,
  type ReportDetail,
  type ReportRow,
} from '@/domains/incidents';
import { buildHref } from '@/lib/paging';
import { formatInZone } from '@/lib/time';

export type PlaceInfo = { id: string; name: string; timezone: string };

export function Filters({
  path,
  status,
  locationId,
  places,
}: {
  path: string;
  status: string | undefined;
  locationId: string | undefined;
  places: PlaceInfo[];
}) {
  return (
    <form method="get" action={path}>
      <p>
        <label>
          Status{' '}
          <select name="status" defaultValue={status ?? ''}>
            <option value="">All</option>
            {REPORT_STATUSES.map((s) => (
              <option key={s} value={s}>
                {statusLabel(s)}
              </option>
            ))}
          </select>
        </label>{' '}
        {places.length > 1 ? (
          <label>
            Location{' '}
            <select name="location" defaultValue={locationId ?? ''}>
              <option value="">All</option>
              {places.map((l) => (
                <option key={l.id} value={l.id}>
                  {l.name}
                </option>
              ))}
            </select>
          </label>
        ) : null}{' '}
        <button type="submit">Show</button>
      </p>
    </form>
  );
}

export function ReportList({
  basePath,
  rows,
  places,
  lookups,
}: {
  basePath: string;
  rows: ReportRow[];
  places: Map<string, PlaceInfo>;
  lookups: LookupRow[];
}) {
  const label = new Map(lookups.map((l) => [l.id, l.label]));
  return (
    <ul>
      {rows.map((r) => {
        const place = places.get(r.location_id);
        const type = r.incident_type_id ? label.get(r.incident_type_id) : null;
        const severity = r.severity_id ? label.get(r.severity_id) : null;
        return (
          <li key={r.id}>
            <p>
              <Link href={buildHref(`${basePath}/${r.id}`, {})}>
                {kindLabel(r.kind)}
                {type ? `: ${type}` : ''}
              </Link>
              <br />
              {place?.name ?? 'A location'}, {formatInZone(r.occurred_at, place?.timezone ?? 'UTC')}
              <br />
              Status: {statusLabel(r.status)}
              {severity ? `. ${severity}` : ''}
              {r.events_capped ? (
                <>
                  <br />
                  <strong>{ALERT_HELD_BACK}</strong>
                </>
              ) : null}
            </p>
          </li>
        );
      })}
    </ul>
  );
}

export function ReportDetailView({
  report,
  place,
  parties,
  history,
  lookups,
  names,
  reporterName,
  canAct,
  children,
}: {
  report: ReportDetail;
  place: PlaceInfo | undefined;
  parties: PartyRow[];
  history: HistoryRow[];
  lookups: LookupRow[];
  names: Record<string, string>;
  reporterName: string | undefined;
  canAct: boolean;
  /** The Restricted injury section, for accidents only. */
  children?: React.ReactNode;
}) {
  const zone = place?.timezone ?? 'UTC';
  const label = (id: string | null) => (id ? lookups.find((l) => l.id === id)?.label : undefined);
  const actions = statusActions(report.status);
  return (
    <>
      <p>
        {place?.name ?? 'A location'}. {formatInZone(report.occurred_at, zone)}
        <br />
        Status: {statusLabel(report.status)}
        {report.events_capped ? (
          <>
            <br />
            <strong>{ALERT_HELD_BACK}</strong>: too many reports this hour, so no one was alerted.
          </>
        ) : null}
        <br />
        Reported by: {reporterName ?? 'Unknown'}, {formatInZone(report.created_at, zone)}
        {label(report.incident_type_id) ? (
          <>
            <br />
            Type: {label(report.incident_type_id)}
          </>
        ) : null}
        {label(report.severity_id) ? (
          <>
            <br />
            How serious: {label(report.severity_id)}
          </>
        ) : null}
        {label(report.activity_id) ? (
          <>
            <br />
            Activity: {label(report.activity_id)}
          </>
        ) : null}
      </p>

      {canAct && actions.length > 0 ? (
        <section aria-label="Change status">
          {statusChangeTakesNote(report.kind) ? null : (
            <p>The person who reported this sees each status change. Put your notes below.</p>
          )}
          {actions.map((a) => (
            <ActionForm key={a.to} action={transitionReportAction} submitLabel={a.label}>
              <input type="hidden" name="incident_id" value={report.id} />
              <input type="hidden" name="status" value={a.to} />
              {statusChangeTakesNote(report.kind) ? (
                <p>
                  <label>
                    Note (optional) <input name="note" maxLength={2000} />
                  </label>
                </p>
              ) : null}
            </ActionForm>
          ))}
        </section>
      ) : null}

      <h2>What happened</h2>
      <Paragraphs text={report.summary} />

      {parties.length > 0 ? (
        <>
          <h2>People</h2>
          <ul>
            {parties.map((p) => (
              <li key={p.id}>
                {p.name} ({p.role === 'witness' ? 'witness' : 'involved'}
                {p.is_minor ? ', under 18' : ''}){p.phone ? `. Phone: ${p.phone}` : ''}
                {p.email ? `. Email: ${p.email}` : ''}
              </li>
            ))}
          </ul>
        </>
      ) : null}

      {children}

      <h2>History</h2>
      <ul>
        <li>Sent {formatInZone(report.created_at, zone)}</li>
        {history.map((h) => (
          <li key={h.id}>
            {historyLine(h)}, {formatInZone(h.created_at, zone)}
            {h.actor_person_id && names[h.actor_person_id] ? ` by ${names[h.actor_person_id]}` : ''}
            {h.body ? <Paragraphs text={h.body} /> : null}
          </li>
        ))}
      </ul>

      {canAct && report.status !== 'archived' ? (
        <ActionForm action={addNoteAction} submitLabel="Add note">
          <input type="hidden" name="incident_id" value={report.id} />
          <p>
            <label>
              Note <textarea name="body" required maxLength={2000} rows={3} />
            </label>
          </p>
        </ActionForm>
      ) : null}
    </>
  );
}
