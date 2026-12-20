// Builds the PDF answer for /app/admin/incidents/<id>/pdf and /app/admin/accidents/<id>/pdf.
// Only the module's admin at the report's location: an incidents admin for an incident, an
// accidents admin for an accident. The export is written to the audit log first; an accident's
// injury details come from the audited get_accident_details (one call) and each photo from the
// audited open. The answer is never cached; the file name holds the date and a short id only.
// Nothing here logs report content.
import { z } from 'zod';
import { getActiveOrganization, getSessionContext, requireModulePermission } from '@/lib/auth';
import { mfaStepPath } from '@/lib/auth/mfa';
import { formatInZone } from '@/lib/time';
import { sameSiteDownload } from '@/lib/photos/fetch-site';
import {
  bodyPartLabel,
  getReport,
  getSensitiveDetails,
  historyLine,
  injuryLabel,
  kindLabel,
  listHistory,
  listLookups,
  listParties,
  statusLabel,
  treatmentLabel,
  type SensitiveDetails,
} from '@/domains/incidents';
import { listReportPhotos, openReportPhoto, recordReportExport } from '@/domains/incidents';
import { buildReportPdf, type PdfBlock } from '@/domains/incidents';
import { getPersonNames } from '@/domains/identity';
import { getLocation } from '@/domains/organizations';

/** Photos are added until this many bytes; the rest are listed as left out (Vercel's 4.5 MB answer limit). */
const PHOTO_BUDGET = 3_200_000;

function plain(status: number, text: string): Response {
  return new Response(text, {
    status,
    headers: {
      'Content-Type': 'text/plain; charset=utf-8',
      'Cache-Control': 'private, no-store, max-age=0',
      'X-Content-Type-Options': 'nosniff',
    },
  });
}

const yesNo = (v: boolean | null) => (v ? 'Yes' : 'No');

function injuryBlocks(
  d: SensitiveDetails,
  zone: string,
  employeeName: string | undefined,
): PdfBlock[] {
  const blocks: PdfBlock[] = [
    { kind: 'heading', text: 'Injury details (private: accident admins only)' },
    {
      kind: 'line',
      label: 'Injured person',
      text: `${d.injured_name}${d.injured_age !== null ? `, age ${d.injured_age}` : ''}${d.is_minor ? ' (under 18)' : ''}`,
    },
  ];
  if (d.is_minor) {
    blocks.push({
      kind: 'line',
      label: 'Guardian',
      text: `${d.guardian_name ?? 'Not given'}, ${d.guardian_phone ?? 'no phone'}`,
    });
  }
  blocks.push(
    { kind: 'line', label: 'Where hurt', text: d.body_parts.map(bodyPartLabel).join(', ') },
    { kind: 'line', label: 'Injury', text: d.injury_types.map(injuryLabel).join(', ') },
    { kind: 'line', label: 'Care', text: treatmentLabel(d.treatment_level) },
    { kind: 'line', label: 'EMS called', text: yesNo(d.ems_called) },
    { kind: 'line', label: 'AED used', text: yesNo(d.aed_used) },
    { kind: 'line', label: 'Care refused', text: yesNo(d.care_refused) },
    { kind: 'paragraph', text: d.description },
  );
  if (d.is_staff_injury) {
    blocks.push(
      { kind: 'heading', text: "Staff injury (workers' comp)" },
      { kind: 'line', label: 'Staff member', text: employeeName ?? 'Not named' },
      {
        kind: 'line',
        label: 'Told a supervisor',
        text: d.reported_to_supervisor_at
          ? formatInZone(d.reported_to_supervisor_at, zone)
          : 'Not recorded',
      },
      {
        kind: 'line',
        label: 'Missed work',
        text: d.lost_time === null ? 'Not recorded' : yesNo(d.lost_time),
      },
    );
  }
  return blocks;
}

export async function reportPdfResponse(
  request: Request,
  rawId: string,
  kind: 'incident' | 'accident',
): Promise<Response> {
  if (!sameSiteDownload(request.headers.get('sec-fetch-site'))) return plain(403, 'Not allowed.');
  const parsed = z.guid().safeParse(rawId);
  if (!parsed.success) return plain(404, 'Not found.');
  const id = parsed.data;
  const ctx = await getSessionContext(); // redirects to /sign-in when there is no session
  if (mfaStepPath(ctx.mfaStep)) return plain(401, 'Finish signing in first.');
  const active = await getActiveOrganization();
  if (!active) return plain(404, 'Not found.');
  const orgId = active.organizationId;
  const report = await getReport(orgId, id);
  if (!report.ok || !report.data || report.data.kind !== kind) return plain(404, 'Not found.');
  const r = report.data;
  await requireModulePermission(
    orgId,
    r.location_id,
    kind === 'incident' ? 'incidents' : 'accidents',
    'admin',
  );

  const exported = await recordReportExport(id);
  if (!exported.ok) return plain(403, exported.message);

  const [place, parties, history, lookups, photos, details] = await Promise.all([
    getLocation(orgId, r.location_id),
    listParties(orgId, id),
    listHistory(orgId, id),
    listLookups(orgId, true),
    listReportPhotos(orgId, id),
    kind === 'accident' ? getSensitiveDetails(id) : Promise.resolve(null),
  ]);
  const myPersonId = ctx.memberships.find((m) => m.organizationId === orgId)?.personId ?? null;
  const zone = place.ok && place.data ? place.data.timezone : 'UTC';
  const placeName = place.ok && place.data ? place.data.name : 'A location';
  const people = [
    r.reported_by_person_id,
    myPersonId,
    details && details.ok ? (details.data?.employee_person_id ?? null) : null,
    ...(history.ok ? history.data.map((h) => h.actor_person_id) : []),
  ].filter((p): p is string => !!p);
  const names = await getPersonNames(orgId, people);
  const name = (pid: string | null | undefined) => (pid && names.ok ? names.data[pid] : undefined);
  const label = (lid: string | null) =>
    lid && lookups.ok ? lookups.data.find((l) => l.id === lid)?.label : undefined;

  const blocks: PdfBlock[] = [
    { kind: 'line', label: 'Where', text: placeName },
    { kind: 'line', label: 'When it happened', text: formatInZone(r.occurred_at, zone) },
    { kind: 'line', label: 'Status', text: statusLabel(r.status) },
    {
      kind: 'line',
      label: 'Reported by',
      text: `${name(r.reported_by_person_id) ?? 'Unknown'}, ${formatInZone(r.created_at, zone)}`,
    },
  ];
  if (label(r.incident_type_id))
    blocks.push({ kind: 'line', label: 'Type', text: label(r.incident_type_id)! });
  if (label(r.severity_id))
    blocks.push({ kind: 'line', label: 'How serious', text: label(r.severity_id)! });
  if (label(r.activity_id))
    blocks.push({ kind: 'line', label: 'Activity', text: label(r.activity_id)! });
  blocks.push({ kind: 'heading', text: 'What happened' }, { kind: 'paragraph', text: r.summary });
  if (parties.ok && parties.data.length > 0) {
    blocks.push({ kind: 'heading', text: 'People' });
    for (const p of parties.data) {
      blocks.push({
        kind: 'line',
        text: `${p.name} (${p.role === 'witness' ? 'witness' : 'involved'}${p.is_minor ? ', under 18' : ''})${
          p.phone ? `. Phone: ${p.phone}` : ''
        }${p.email ? `. Email: ${p.email}` : ''}`,
      });
    }
  }
  if (details) {
    if (details.ok && details.data) {
      blocks.push(...injuryBlocks(details.data, zone, name(details.data.employee_person_id)));
    } else {
      blocks.push(
        { kind: 'heading', text: 'Injury details' },
        { kind: 'paragraph', text: 'Could not be loaded.' },
      );
    }
  }
  blocks.push(
    { kind: 'heading', text: 'History' },
    { kind: 'line', text: `Sent ${formatInZone(r.created_at, zone)}` },
  );
  for (const h of history.ok ? history.data : []) {
    const by = name(h.actor_person_id);
    blocks.push({
      kind: 'line',
      text: `${historyLine(h)}, ${formatInZone(h.created_at, zone)}${by ? ` by ${by}` : ''}`,
    });
    if (h.body) blocks.push({ kind: 'note', text: h.body });
  }

  // Photos, in order, while they fit.
  const photoBytes: Uint8Array[] = [];
  let used = 0;
  let left = 0;
  for (const p of photos.ok ? photos.data : []) {
    if (used + (p.byte_size ?? 0) > PHOTO_BUDGET) {
      left++;
      continue;
    }
    const file = await openReportPhoto(p.id);
    if (!file.ok) {
      left++;
      continue;
    }
    used += file.data.length;
    photoBytes.push(file.data);
  }

  const generated = formatInZone(new Date().toISOString(), zone);
  const me = name(myPersonId);
  const pdf = await buildReportPdf({
    title: `${kindLabel(r.kind)} report`,
    subtitle: `${placeName}. Generated ${generated}${me ? ` by ${me}` : ''}. Rec Reports.`,
    blocks,
    photos: photoBytes,
    photosNote:
      left > 0
        ? `${left === 1 ? '1 photo was' : `${left} photos were`} left out (too large for one file). See them in Rec Reports.`
        : undefined,
    footer:
      kind === 'accident'
        ? 'Confidential: contains injury and medical details.'
        : 'Internal: for staff of this organization.',
  });
  const day = new Date(r.occurred_at).toISOString().slice(0, 10);
  return new Response(pdf as BodyInit, {
    status: 200,
    headers: {
      'Content-Type': 'application/pdf',
      'Content-Disposition': `attachment; filename="${kind}-${day}-${id.slice(0, 8)}.pdf"`,
      'Cache-Control': 'private, no-store, max-age=0',
      'X-Content-Type-Options': 'nosniff',
    },
  });
}
