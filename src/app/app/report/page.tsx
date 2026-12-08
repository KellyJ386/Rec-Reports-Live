import Link from 'next/link';
import { notFound } from 'next/navigation';
import { requireStaffArea } from '@/experiences/employee/access';
import { StaffNav } from '@/experiences/employee/ui';

export const metadata = { title: 'Report | Rec Reports' };

export default async function ReportLandingPage() {
  const { access } = await requireStaffArea();
  if (!access.report && !access.maintenanceEdit) notFound();
  return (
    <main>
      <h1>Report</h1>
      <StaffNav access={access} />
      <p>What happened?</p>
      <ul>
        {access.incidentsEdit ? (
          <li>
            <h2>
              <Link href="/app/incidents/new">Report an incident</Link>
            </h2>
            <p>Something went wrong or was unsafe, and nobody needs first aid.</p>
          </li>
        ) : null}
        {access.accidentsEdit ? (
          <li>
            <h2>
              <Link href="/app/accidents/new">Report an accident</Link>
            </h2>
            <p>Someone was hurt.</p>
          </li>
        ) : null}
        {access.maintenanceEdit ? (
          <li>
            <h2>
              <Link href="/app/report/problem">Report a problem</Link>
            </h2>
            <p>Something is broken or needs fixing.</p>
          </li>
        ) : null}
      </ul>
      {access.maintenanceEdit ? (
        <p>
          <Link href="/app/maintenance">My problem reports and work orders</Link>
        </p>
      ) : null}
      {access.incidentsEdit ? (
        <p>
          <Link href="/app/incidents">My reports</Link>
        </p>
      ) : null}
    </main>
  );
}
