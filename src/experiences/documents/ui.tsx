// Shared pieces of the document screens (slice 7c): what a document's line says, and the
// lookups (today's date, category and location names) the pages need.
import { getOrganizationSettings } from '@/domains/organizations';
import { todayIn } from '@/domains/staffing';
import {
  documentExpiry,
  fileSizeText,
  fileTypeLabel,
  listDocumentCategories,
  type DocumentCategory,
  type DocumentVersionRow,
} from '@/domains/documents';
import { getLocationMap } from '@/experiences/employee/access';

export type DocumentLookups = {
  /** Today in the organization's time zone (expiry reminders use the location's zone). */
  today: string;
  /** The organization's time zone. */
  zone: string;
  categories: DocumentCategory[];
  categoryLabel: Map<string, string>;
  locationName: Map<string, string>;
};

export async function loadDocumentLookups(orgId: string): Promise<DocumentLookups> {
  const [settings, categories, locations] = await Promise.all([
    getOrganizationSettings(orgId),
    listDocumentCategories(orgId, { includeArchived: true }),
    getLocationMap(orgId),
  ]);
  const zone = settings.ok && settings.data ? settings.data.default_timezone : 'UTC';
  const cats = categories.ok ? categories.data : [];
  return {
    today: todayIn(zone),
    zone,
    categories: cats,
    categoryLabel: new Map(cats.map((c) => [c.id, c.label])),
    locationName: new Map([...locations.values()].map((l) => [l.id, l.name])),
  };
}

export function scopeName(lookups: DocumentLookups, locationId: string | null): string {
  return locationId ? (lookups.locationName.get(locationId) ?? 'A location') : 'All locations';
}

export function ExpiryText({ expiresOn, today }: { expiresOn: string | null; today: string }) {
  const e = documentExpiry(expiresOn, today);
  if (e.tone === 'expired') return <strong>{e.text}</strong>;
  if (e.tone === 'soon') return <strong>{e.text}</strong>;
  return <>{e.text}</>;
}

/** "PDF, 2.4 MB" and the link that opens or downloads it. */
export function FileLink({ version, label }: { version: DocumentVersionRow; label?: string }) {
  return (
    <>
      <a href={`/app/documents/files/${version.id}`}>{label ?? version.file_name}</a> (
      {fileTypeLabel(version.mime_type)}, {fileSizeText(version.byte_size)})
    </>
  );
}
