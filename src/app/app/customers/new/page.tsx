import Link from 'next/link';
import { notFound } from 'next/navigation';
import { getSessionContext, redirectIfMfaPending } from '@/lib/auth';
import { ActionForm } from '@/experiences/admin/action-form';
import { createCustomerAction } from '@/experiences/admin/actions/quick-setup';
import { TimeZoneSelect } from '@/experiences/admin/fields';

export const metadata = { title: 'Add a customer | Rec Reports' };
export const dynamic = 'force-dynamic';

// Platform admins only: a new customer's organization, first location and first admin. The database
// asks the same question again (is_platform_admin, which needs two-step sign-in).
export default async function NewCustomerPage() {
  await redirectIfMfaPending();
  const ctx = await getSessionContext();
  if (!ctx.isPlatformAdmin) notFound();
  return (
    <main>
      <h1>Add a customer</h1>
      <p>
        <Link href="/app">Back to Home</Link>
      </p>
      <p>
        This makes the organization, its first location and its first admin. Next you choose what
        the building has.
      </p>
      <ActionForm action={createCustomerAction} submitLabel="Add customer">
        <p>
          <label>
            Organization name <input name="name" required maxLength={200} autoComplete="off" />
          </label>
        </p>
        <p>
          <label>
            First location{' '}
            <input name="location_name" required maxLength={200} autoComplete="off" />
          </label>
        </p>
        <TimeZoneSelect name="timezone" label="Time zone" defaultValue="America/New_York" />
        <h2>First admin</h2>
        <p>
          <label>
            First name <input name="first_name" required maxLength={100} autoComplete="off" />
          </label>
        </p>
        <p>
          <label>
            Last name <input name="last_name" required maxLength={100} autoComplete="off" />
          </label>
        </p>
        <p>
          <label>
            Email <input name="email" type="email" required maxLength={254} autoComplete="off" />
          </label>
        </p>
        <p>
          <label>
            <input type="checkbox" name="send_invite" value="yes" /> Email them the invite now
          </label>
        </p>
      </ActionForm>
    </main>
  );
}
