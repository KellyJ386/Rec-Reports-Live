import Link from 'next/link';
import { ActionForm } from '@/experiences/admin/action-form';
import { requireAdminArea } from '@/experiences/admin/access';
import { setAssetLendingAction } from '@/experiences/admin/actions/checkout';
import { ModuleConsole } from '@/experiences/admin/module-console';
import { ErrorMessage, Pager } from '@/experiences/admin/ui';
import { LocationLinks } from '@/experiences/facility/ui';
import { choosePlace } from '@/experiences/maintenance/places';
import {
  CONDITION_LABELS,
  DEFAULT_LOAN_MINUTES,
  LOAN_CHOICES,
  assetLabel,
  lendingList,
  listLoans,
  loanText,
  type ReturnCondition,
} from '@/domains/checkout';
import { listDisabledModules } from '@/domains/organizations';
import { firstParam, parsePage } from '@/lib/paging';
import { formatInZone } from '@/lib/time';

export const metadata = { title: 'Equipment checkout | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/admin/checkout';

export default async function AdminCheckoutPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId } = await requireAdminArea('canCheckout');
  const sp = await searchParams;
  const choice = await choosePlace(orgId, 'checkout', 'admin', firstParam(sp.location));
  if (!choice.ok) return <ErrorMessage message={choice.message} />;
  if (choice.none) return <p>You do not manage checkout at any location.</p>;
  const { location, places } = choice;
  const zone = location.timezone;
  const [assets, loans, off] = await Promise.all([
    lendingList(location.id),
    listLoans(orgId, location.id, parsePage(sp.page)),
    listDisabledModules(orgId, location.id),
  ]);
  const byId = new Map((assets.ok ? assets.data : []).map((a) => [a.asset_id, assetLabel(a)]));

  const active = assets.ok ? assets.data.filter((a) => a.active) : [];

  return (
    <main>
      <ModuleConsole name="checkout" />
      <LocationLinks places={places} currentId={location.id} path={PATH} />
      <h2>What can be lent</h2>
      {!assets.ok ? <ErrorMessage message={assets.message} /> : null}
      {off.ok && off.data.includes('equipment') ? (
        <p role="note">
          The Equipment module is turned off here. Turn it on under{' '}
          <Link href={`/app/admin/locations/${location.id}`}>Locations and modules</Link> to add
          equipment, or to put something back in service after it came back damaged.
        </p>
      ) : null}
      {assets.ok && active.length === 0 ? (
        <p>
          There is no equipment here yet. Add it under{' '}
          <Link href="/app/admin/equipment">Equipment</Link> first.
        </p>
      ) : null}
      <ul className="grid gap-3">
        {active.map((a) => (
          <li key={a.asset_id} className="card p-4">
            <p>
              <strong>{byId.get(a.asset_id)}</strong>:{' '}
              {a.lendable
                ? `lent for ${loanText(a.loan_minutes ?? DEFAULT_LOAN_MINUTES)}`
                : 'not lent'}
              {a.asset_status === 'in_service' ? '' : ' (out of service)'}
            </p>
            <details>
              <summary>Change</summary>
              <ActionForm action={setAssetLendingAction} submitLabel="Save">
                <input type="hidden" name="asset_id" value={a.asset_id} />
                <p>
                  <label>
                    Lend it{' '}
                    <select name="lendable" defaultValue={a.lendable ? 'yes' : 'no'}>
                      <option value="yes">Yes</option>
                      <option value="no">No</option>
                    </select>
                  </label>
                </p>
                <p>
                  <label>
                    For how long{' '}
                    <select
                      name="loan_minutes"
                      defaultValue={String(a.loan_minutes ?? DEFAULT_LOAN_MINUTES)}
                    >
                      {LOAN_CHOICES.map((c) => (
                        <option key={c.minutes} value={c.minutes}>
                          {c.label}
                        </option>
                      ))}
                    </select>
                  </label>
                </p>
              </ActionForm>
            </details>
          </li>
        ))}
      </ul>

      <h2>Loan history</h2>
      {!loans.ok ? <ErrorMessage message={loans.message} /> : null}
      {loans.ok && loans.data.rows.length === 0 ? <p>Nothing has been lent yet.</p> : null}
      {loans.ok && loans.data.rows.length > 0 ? (
        <>
          <table>
            <thead>
              <tr>
                <th scope="col">Equipment</th>
                <th scope="col">Borrower</th>
                <th scope="col">Out</th>
                <th scope="col">Due back</th>
                <th scope="col">Back</th>
              </tr>
            </thead>
            <tbody>
              {loans.data.rows.map((l) => (
                <tr key={l.id}>
                  <td>{byId.get(l.asset_id) ?? 'Equipment no longer listed'}</td>
                  <td>
                    {l.borrower_name}
                    {l.borrower_kind === 'staff' ? ' (staff)' : ''}
                    {l.borrower_contact ? `, ${l.borrower_contact}` : ''}
                  </td>
                  <td>{formatInZone(l.checked_out_at, zone)}</td>
                  <td>{formatInZone(l.due_at, zone)}</td>
                  <td>
                    {l.returned_at ? formatInZone(l.returned_at, zone) : 'Still out'}
                    {l.return_condition && l.return_condition !== 'ok'
                      ? `. ${CONDITION_LABELS[l.return_condition as ReturnCondition]}`
                      : ''}
                    {l.return_note ? ` (${l.return_note})` : ''}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
          <Pager
            path={PATH}
            page={loans.data.page}
            total={loans.data.total}
            pageSize={loans.data.pageSize}
            params={{ location: location.id }}
          />
        </>
      ) : null}
    </main>
  );
}
