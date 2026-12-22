import { getActiveOrganization, getSessionContext } from '@/lib/auth/session';
import { getStaffAccess } from '@/experiences/employee/access';
import { NO_STAFF_ACCESS } from '@/experiences/employee/home-logic';
import { AppShell, PlainFrame } from '@/experiences/ui/shell';
import { getShellData } from '@/experiences/ui/shell-data';

/**
 * The frame of every screen under /app. It only chooses which links to show: each page still
 * checks access (require* helpers) and the database has the final say. While the second sign-in
 * step is owed the menu is left out, because access is hidden until the code is entered.
 */
export default async function AppLayout({ children }: { children: React.ReactNode }) {
  const ctx = await getSessionContext();
  if (ctx.mfaStep !== 'none') return <PlainFrame>{children}</PlainFrame>;
  const active = await getActiveOrganization();
  if (!active) {
    return (
      <AppShell access={NO_STAFF_ACCESS} isAdmin={false} orgName={null}>
        {children}
      </AppShell>
    );
  }
  const [access, shell] = await Promise.all([
    getStaffAccess(active.organizationId),
    getShellData(active.organizationId, active.personId),
  ]);
  return (
    <AppShell
      access={access}
      isAdmin={shell.isAdmin}
      orgName={active.organizationName}
      unreadNotifications={shell.unread}
      adminGroups={shell.adminGroups}
    >
      {children}
    </AppShell>
  );
}
