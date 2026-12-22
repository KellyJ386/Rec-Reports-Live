import 'server-only';
// The top of every Staff scheduling console screen: its title and the tabs Schedule, Requests
// (with how many wait for a decision) and Setup. A count that cannot be read shows no badge.
import { ConsoleTabs } from '@/experiences/admin/console-tabs';
import {
  listClaimsAwaitingDecision,
  listPendingTimeOff,
  listSwapsAwaitingDecision,
} from '@/domains/staffing';

export async function countScheduleRequests(orgId: string): Promise<number | null> {
  const [swaps, claims, timeOff] = await Promise.all([
    listSwapsAwaitingDecision(orgId, 1),
    listClaimsAwaitingDecision(orgId, 1),
    listPendingTimeOff(orgId, 1),
  ]);
  const totals = [swaps, claims, timeOff].map((r) => (r.ok ? r.data.total : 0));
  return totals.reduce((a, b) => a + b, 0);
}

export async function ScheduleConsole({
  orgId,
  canRequests,
}: {
  orgId: string;
  canRequests: boolean;
}) {
  const waiting = canRequests ? await countScheduleRequests(orgId) : null;
  return (
    <div>
      <p className="mb-1 text-xs font-bold uppercase tracking-wider text-muted">Module admin</p>
      <h1 className="mb-3 text-2xl font-bold tracking-tight">Staff scheduling</h1>
      <ConsoleTabs
        label="Staff scheduling"
        tabs={[
          { href: '/app/admin/schedule', label: 'Schedule' },
          ...(canRequests
            ? [{ href: '/app/admin/schedule/requests', label: 'Requests', count: waiting }]
            : []),
          {
            href: '/app/admin/schedule/setup',
            label: 'Setup',
            covers: [
              '/app/admin/positions',
              '/app/admin/qualifications',
              '/app/admin/shift-templates',
            ],
          },
        ]}
      />
    </div>
  );
}
