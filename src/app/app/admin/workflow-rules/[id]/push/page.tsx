import Link from 'next/link';
import { notFound } from 'next/navigation';
import { getLocationsWithPermission, requireAdminArea } from '@/experiences/admin/access';
import { ActionForm } from '@/experiences/admin/action-form';
import { pushWorkflowRuleAction } from '@/experiences/admin/actions/push';
import { guidParam } from '@/experiences/admin/page-params';
import { ChooseLocations, chosenPlaces, pushedText } from '@/experiences/admin/push-form';
import { ErrorMessage } from '@/experiences/admin/ui';
import { getWorkflowRule, pushWorkflowRule, rulePushText } from '@/domains/workflows';
import { firstParam } from '@/lib/paging';

export const metadata = { title: 'Push to other locations | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function PushRulePage({
  params,
  searchParams,
}: {
  params: Promise<{ id: string }>;
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId } = await requireAdminArea('canTasks');
  const id = guidParam((await params).id);
  const sp = await searchParams;
  const res = await getWorkflowRule(orgId, id);
  if (!res.ok) return <ErrorMessage message={res.message} />;
  const rule = res.data;
  if (!rule || !rule.location_id || rule.archived_at) notFound();
  const all = await getLocationsWithPermission(orgId, 'tasks', 'admin');
  if (!all.ok) return <ErrorMessage message={all.message} />;
  if (!all.data.some((l) => l.id === rule.location_id)) notFound();
  const places = all.data.filter((l) => l.id !== rule.location_id);
  const chosen = chosenPlaces(sp.to, places);
  const preview =
    chosen.length > 0 ? await pushWorkflowRule({ rule_id: id, location_ids: chosen }, null) : null;
  const stamp = preview && preview.ok ? (preview.data[0]?.stamp ?? null) : null;
  const does =
    preview !== null &&
    preview.ok &&
    preview.data.some((r) => r.outcome === 'new' || r.outcome === 'change');

  const done = pushedText(firstParam(sp.pushed), firstParam(sp.left));

  return (
    <main>
      <h1>Push {rule.name}</h1>
      <p>
        <Link href={`/app/admin/workflow-rules/${id}`}>Back to the rule</Link>
      </p>
      {done ? <p role="status">{done}</p> : null}
      <p>
        This copies the rule and its task template to other locations you manage. A new rule arrives
        switched off. Each location owns its copy after that.
      </p>
      {places.length === 0 ? <p>You manage tasks at no other location.</p> : null}
      {places.length > 0 ? <ChooseLocations places={places} chosen={chosen} /> : null}

      {preview && !preview.ok ? <ErrorMessage message={preview.message} /> : null}
      {preview && preview.ok ? (
        <>
          <h2>Preview</h2>
          <ul>
            {preview.data.map((row) => (
              <li key={row.location_id}>
                <strong>{row.location_name}:</strong> {rulePushText(row)}
              </li>
            ))}
          </ul>
          {does && stamp ? (
            <ActionForm action={pushWorkflowRuleAction} submitLabel="Push now">
              <input type="hidden" name="rule_id" value={id} />
              <input type="hidden" name="stamp" value={stamp} />
              {chosen.map((c) => (
                <input key={c} type="hidden" name="to" value={c} />
              ))}
            </ActionForm>
          ) : (
            <p role="status">Nothing to push. Every location you chose is up to date.</p>
          )}
        </>
      ) : null}
    </main>
  );
}
