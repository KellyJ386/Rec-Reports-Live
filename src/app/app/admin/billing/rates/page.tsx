import { ModuleConsole } from '@/experiences/admin/module-console';
import { ActionForm } from '@/experiences/admin/action-form';
import { ConfirmAction } from '@/experiences/admin/confirm-action';
import { requireAdminArea } from '@/experiences/admin/access';
import { archiveRateCardAction, saveRateCardAction } from '@/experiences/admin/actions/billing';
import { ArchivedMark, ErrorMessage } from '@/experiences/admin/ui';
import { LocationLinks } from '@/experiences/facility/ui';
import { choosePlace } from '@/experiences/maintenance/places';
import { BILLING_PATH, BillingNav } from '@/experiences/billing/ui';
import { RateFields } from '@/experiences/billing/rate-fields';
import { formatCents, formatDateOnly, listRateCards } from '@/domains/billing';
import { listSpaces } from '@/domains/resources';
import { kindLabel } from '@/domains/scheduling';
import { primeDayLabel } from '@/experiences/billing/days';
import { firstParam } from '@/lib/paging';

export const metadata = { title: 'Rates | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function RatesPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId } = await requireAdminArea('canBillingAdmin');
  const sp = await searchParams;
  const choice = await choosePlace(orgId, 'billing', 'admin', firstParam(sp.location));
  if (!choice.ok) return <ErrorMessage message={choice.message} />;
  if (choice.none) return <p>You do not manage billing at any location.</p>;
  const { location, places } = choice;
  const all = firstParam(sp.show) === 'all';
  const [cards, spacesRes] = await Promise.all([
    listRateCards(orgId, location.id, all),
    listSpaces(orgId, location.id),
  ]);
  if (!cards.ok) return <ErrorMessage message={cards.message} />;
  const spaces = spacesRes.ok ? spacesRes.data : [];
  const spaceName = new Map(spaces.map((s) => [s.id, s.name]));
  const path = `${BILLING_PATH}/rates`;
  return (
    <main>
      <ModuleConsole name="billing" />
      <LocationLinks places={places} currentId={location.id} path={path} />
      <BillingNav locationId={location.id} isAdmin />
      <p>
        The most specific rate wins: a space and a kind, then a space, then a kind, then any. Two
        rates that match the same things are refused.
      </p>
      {cards.data.length === 0 ? (
        <p>No rates here yet. Bookings with no rate have no price.</p>
      ) : null}
      {cards.data.map((c) => (
        <details key={c.id}>
          <summary>
            {c.name}
            <ArchivedMark archivedAt={c.archived_at} />: {formatCents(c.hourly_cents)} an hour
            {c.space_id ? `, ${spaceName.get(c.space_id) ?? 'a space'}` : ', any space'}
            {c.booking_kind ? `, ${kindLabel(c.booking_kind)}` : ', any kind'}
            {c.prime_days && c.prime_days.length > 0
              ? `, prime ${c.prime_days.map(primeDayLabel).join(' ')} ${c.prime_start?.slice(0, 5)}-${c.prime_end?.slice(0, 5)} at ${formatCents(c.prime_hourly_cents)}`
              : ''}
            {c.active_from || c.active_to
              ? `, ${formatDateOnly(c.active_from) || 'any time'} to ${formatDateOnly(c.active_to) || 'no end'}`
              : ''}
          </summary>
          <ActionForm action={saveRateCardAction} submitLabel="Save">
            <RateFields locationId={location.id} spaces={spaces} card={c} />
          </ActionForm>
          <ConfirmAction
            action={archiveRateCardAction}
            label={c.archived_at ? 'Bring back this rate' : 'Archive this rate'}
            question={c.archived_at ? 'Yes, bring it back' : 'Yes, archive this rate'}
            fields={{
              location_id: location.id,
              rate_card_id: c.id,
              archived: c.archived_at ? 'no' : 'yes',
            }}
          />
        </details>
      ))}
      <h2>Add a rate</h2>
      <ActionForm action={saveRateCardAction} submitLabel="Add rate">
        <RateFields locationId={location.id} spaces={spaces} />
      </ActionForm>
    </main>
  );
}
