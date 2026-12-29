import Link from 'next/link';
import { notFound } from 'next/navigation';
import { ActionForm } from '@/experiences/admin/action-form';
import { ErrorMessage } from '@/experiences/admin/ui';
import { newSubmissionId } from '@/experiences/checklists/ids';
import { requireStaffArea } from '@/experiences/employee/access';
import {
  checkOutAction,
  extendCheckoutAction,
  returnAssetAction,
} from '@/experiences/employee/actions/checkout';
import { chooseStaffPlace } from '@/experiences/employee/places';
import { LocationLinks } from '@/experiences/facility/ui';
import { Chip } from '@/experiences/ui/chip';
import {
  CONDITION_LABELS,
  MAX_BORROWER,
  MAX_CONTACT,
  MAX_RETURN_NOTE,
  RETURN_CONDITIONS,
  assetLabel,
  checkoutDesk,
  loanText,
  splitDesk,
  type DeskRow,
} from '@/domains/checkout';
import { firstParam } from '@/lib/paging';
import { formatInZone, utcToZonedLocal } from '@/lib/time';

export const metadata = { title: 'Checkout | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/checkout';
const SAVED: Record<string, string> = {
  out: 'Checked out.',
  in: 'Back in.',
  broken: 'Back in. It is out of service until a manager puts it back on the list.',
};

export default async function CheckoutPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, access } = await requireStaffArea();
  if (!access.checkout) notFound();
  const sp = await searchParams;
  const choice = await chooseStaffPlace(orgId, 'checkout', firstParam(sp.location));
  if (!choice.ok) return <ErrorMessage message={choice.message} />;
  if (choice.none) return <p>You cannot see checkout at any location.</p>;
  const { location, places, canEdit } = choice;
  const desk = await checkoutDesk(location.id);
  const saved = firstParam(sp.saved);
  const note = saved && Object.hasOwn(SAVED, saved) ? SAVED[saved] : undefined;

  return (
    <main>
      <h1>Checkout</h1>
      <LocationLinks places={places} currentId={location.id} path={PATH} />
      {note ? <p role="status">{note}</p> : null}
      {!desk.ok ? (
        <ErrorMessage message={desk.message} />
      ) : desk.data.length === 0 ? (
        <p>
          Nothing can be lent here yet. A manager chooses the equipment under{' '}
          <Link href="/app/admin/checkout">Equipment checkout</Link>.
        </p>
      ) : (
        <Desk
          rows={desk.data}
          canEdit={canEdit}
          locationId={location.id}
          zone={location.timezone}
        />
      )}
    </main>
  );
}

function Desk({
  rows,
  canEdit,
  locationId,
  zone,
}: {
  rows: DeskRow[];
  canEdit: boolean;
  locationId: string;
  zone: string;
}) {
  const { out, ready, unavailable } = splitDesk(rows);
  return (
    <>
      {canEdit && ready.length > 0 ? (
        <section className="card my-4 p-4">
          <h2 className="text-lg font-bold">Lend something</h2>
          <ActionForm action={checkOutAction} submitLabel="Check out">
            <input type="hidden" name="location_id" value={locationId} />
            <input type="hidden" name="client_submission_id" value={newSubmissionId()} />
            <p>
              <label>
                Equipment{' '}
                <select name="asset_id" required defaultValue="">
                  <option value="" disabled>
                    Choose one
                  </option>
                  {ready.map((r) => (
                    <option key={r.asset_id} value={r.asset_id}>
                      {assetLabel(r)}, {loanText(r.loan_minutes)}
                    </option>
                  ))}
                </select>
              </label>
            </p>
            <p>
              <label>
                Who is it for{' '}
                <select name="borrower_kind" defaultValue="guest">
                  <option value="guest">Guest</option>
                  <option value="staff">Staff</option>
                </select>
              </label>
            </p>
            <p>
              <label>
                Name{' '}
                <input name="borrower_name" required maxLength={MAX_BORROWER} autoComplete="off" />
              </label>
            </p>
            <p>
              <label>
                Phone or email (optional){' '}
                <input name="borrower_contact" maxLength={MAX_CONTACT} autoComplete="off" />
              </label>
            </p>
            <p>
              <label>
                Due back (leave empty for the usual time){' '}
                <input name="due_at" type="datetime-local" />
              </label>
            </p>
          </ActionForm>
        </section>
      ) : null}

      <h2>Out now ({out.length})</h2>
      {out.length === 0 ? <p>Everything is back.</p> : null}
      <ul className="grid gap-3">
        {out.map((r) => (
          <li key={r.checkout_id} className="card p-4">
            <p>
              <strong>{assetLabel(r)}</strong> {r.overdue ? <Chip tone="danger">Late</Chip> : null}
            </p>
            <p className="text-sm text-muted">
              Due back {r.due_at ? formatInZone(r.due_at, zone) : ''}
              {r.borrower_name
                ? `. ${r.borrower_name}${r.borrower_kind === 'staff' ? ' (staff)' : ''}`
                : ''}
              {r.borrower_contact ? `, ${r.borrower_contact}` : ''}
            </p>
            {canEdit && r.checkout_id ? (
              <>
                <details>
                  <summary>Take it back</summary>
                  <ActionForm action={returnAssetAction} submitLabel="Check in">
                    <input type="hidden" name="location_id" value={locationId} />
                    <input type="hidden" name="checkout_id" value={r.checkout_id} />
                    <p>
                      <label>
                        How is it{' '}
                        <select name="condition" defaultValue="ok">
                          {RETURN_CONDITIONS.map((c) => (
                            <option key={c} value={c}>
                              {CONDITION_LABELS[c]}
                            </option>
                          ))}
                        </select>
                      </label>
                    </p>
                    <p>
                      <label>
                        Note (optional) <input name="note" maxLength={MAX_RETURN_NOTE} />
                      </label>
                    </p>
                  </ActionForm>
                </details>
                <details>
                  <summary>Give more time</summary>
                  <ActionForm action={extendCheckoutAction} submitLabel="Save new time">
                    <input type="hidden" name="location_id" value={locationId} />
                    <input type="hidden" name="checkout_id" value={r.checkout_id} />
                    <p>
                      <label>
                        Due back{' '}
                        <input
                          name="due_at"
                          type="datetime-local"
                          required
                          defaultValue={utcToZonedLocal(r.due_at, zone)}
                        />
                      </label>
                    </p>
                  </ActionForm>
                </details>
              </>
            ) : null}
          </li>
        ))}
      </ul>

      <h2>Ready to lend ({ready.length})</h2>
      {ready.length === 0 ? <p>Nothing is left to lend.</p> : null}
      <ul>
        {ready.map((r) => (
          <li key={r.asset_id}>
            {assetLabel(r)}
            {r.space_name ? `, ${r.space_name}` : ''}
          </li>
        ))}
      </ul>
      {unavailable.length > 0 ? (
        <>
          <h2>Out of service ({unavailable.length})</h2>
          <ul>
            {unavailable.map((r) => (
              <li key={r.asset_id}>{assetLabel(r)}</li>
            ))}
          </ul>
        </>
      ) : null}
    </>
  );
}
