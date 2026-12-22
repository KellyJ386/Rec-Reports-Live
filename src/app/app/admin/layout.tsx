import { requireAdminArea } from '@/experiences/admin/access';
import { AdminMenu } from '@/experiences/admin/admin-menu';
import { adminNavGroups } from '@/experiences/admin/admin-nav';

export const metadata = { title: 'Admin | Rec Reports' };

// The admin area. On a wide screen the side menu becomes the admin menu (src/app/app/layout.tsx
// passes the same groups to the AppShell); on a phone the "Admin menu" button opens it.
export default async function AdminLayout({ children }: { children: React.ReactNode }) {
  const { orgName, access } = await requireAdminArea();
  return (
    <>
      <AdminMenu orgName={orgName} groups={adminNavGroups(access)} />
      {children}
    </>
  );
}
