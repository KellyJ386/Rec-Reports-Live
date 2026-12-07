import Link from 'next/link';
import { notFound } from 'next/navigation';
import { ErrorMessage } from '@/experiences/admin/ui';
import { getLocationsWithPermission } from '@/experiences/admin/access';
import { requireStaffArea } from '@/experiences/employee/access';
import { StaffNav } from '@/experiences/employee/ui';
import { getLatestPublishedVersions, listFormTemplates } from '@/domains/forms';

export const metadata = { title: 'Do a checklist now | Rec Reports' };

export default async function DoChecklistNowPage() {
  const { orgId, access } = await requireStaffArea();
  if (!access.checklistsEdit) notFound();
  const places = await getLocationsWithPermission(orgId, 'checklists', 'edit');
  if (!places.ok) return <ErrorMessage message={places.message} />;
  const lists = await Promise.all(
    places.data.map(async (location) => {
      const forms = await listFormTemplates(orgId, { kind: 'checklist', locationId: location.id });
      if (!forms.ok) return { location, error: forms.message, forms: [] };
      const versions = await getLatestPublishedVersions(
        orgId,
        forms.data.map((f) => f.id),
      );
      const published = versions.ok ? versions.data : new Map();
      return { location, error: null, forms: forms.data.filter((f) => published.has(f.id)) };
    }),
  );

  return (
    <main>
      <h1>Do a checklist now</h1>
      <StaffNav access={access} />
      <p>
        <Link href="/app/checklists">All checklists</Link>
      </p>
      <p>Pick a checklist. It is saved as done on the spot, not as part of the schedule.</p>
      {lists.length === 0 ? <p>You cannot fill in checklists at any location.</p> : null}
      {lists.map(({ location, error, forms }) => (
        <section key={location.id}>
          <h2>{location.name}</h2>
          {error ? <ErrorMessage message={error} /> : null}
          {!error && forms.length === 0 ? <p>No published checklists here yet.</p> : null}
          <ul>
            {forms.map((f) => (
              <li key={f.id}>
                <Link href={`/app/checklists/now/${f.id}?location=${location.id}`}>{f.name}</Link>
              </li>
            ))}
          </ul>
        </section>
      ))}
    </main>
  );
}
