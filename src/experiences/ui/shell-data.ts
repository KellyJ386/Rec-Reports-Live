import 'server-only';
// What the AppShell needs on a staff screen: whether to show Admin, and the bell's count. Both
// are only for showing; a count that cannot be read shows no number.
import { getAdminAccess } from '@/experiences/admin/access';
import { countUnreadNotifications } from '@/domains/communications';
import { adminNavGroups, type AdminNavGroup } from '@/experiences/admin/admin-nav';

export async function getShellData(
  orgId: string,
  personId: string | null,
): Promise<{ isAdmin: boolean; unread: number | null; adminGroups: AdminNavGroup[] }> {
  const [admin, unread] = await Promise.all([
    getAdminAccess(orgId),
    personId ? countUnreadNotifications(orgId, personId) : null,
  ]);
  const isAdmin = Object.values(admin).some(Boolean);
  return {
    isAdmin,
    adminGroups: isAdmin ? adminNavGroups(admin) : [],
    unread: unread && unread.ok ? unread.data : null,
  };
}
