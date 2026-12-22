import { ModuleConsole } from '@/experiences/admin/module-console';
import { ActionForm } from '@/experiences/admin/action-form';
import { requireAdminArea } from '@/experiences/admin/access';
import { saveSettingsAction } from '@/experiences/admin/actions/billing';
import { ErrorMessage } from '@/experiences/admin/ui';
import { BillingNav } from '@/experiences/billing/ui';
import { getSettings } from '@/domains/billing';

export const metadata = { title: 'Billing settings | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function BillingSettingsPage() {
  const { orgId } = await requireAdminArea('canBillingAdmin');
  const res = await getSettings(orgId);
  if (!res.ok) return <ErrorMessage message={res.message} />;
  const s = res.data;
  const tax = s
    ? `${Math.trunc(s.tax_rate_bp / 100)}.${String(s.tax_rate_bp % 100).padStart(2, '0')}`
    : '0';
  return (
    <main>
      <ModuleConsole name="billing" />
      <BillingNav isAdmin />
      <p>These apply to every location. They apply to invoices issued from now on.</p>
      <ActionForm action={saveSettingsAction} submitLabel="Save">
        <p>
          <label>
            Invoice number prefix{' '}
            <input
              name="invoice_prefix"
              required
              maxLength={10}
              size={8}
              defaultValue={s?.invoice_prefix ?? 'INV'}
            />
          </label>{' '}
          (numbers look like INV-2027-0001)
        </p>
        <p>
          <label>
            Days to pay{' '}
            <input
              name="payment_terms_days"
              inputMode="numeric"
              size={4}
              required
              defaultValue={s?.payment_terms_days ?? 30}
            />
          </label>{' '}
          (0 to 120)
        </p>
        <p>
          <label>
            Tax rate (%) <input name="tax_rate" inputMode="decimal" size={6} defaultValue={tax} />
          </label>{' '}
          (0 means no tax)
        </p>
        <p>
          <label>
            Tax name <input name="tax_label" maxLength={50} defaultValue={s?.tax_label ?? ''} />
          </label>
        </p>
        <p>
          <label>
            Where to send payment (shown at the top of the PDF)
            <br />
            <textarea name="remit_to" rows={3} maxLength={500} defaultValue={s?.remit_to ?? ''} />
          </label>
        </p>
        <p>
          <label>
            Note at the bottom of the PDF
            <br />
            <textarea
              name="footer_note"
              rows={3}
              maxLength={500}
              defaultValue={s?.footer_note ?? ''}
            />
          </label>
        </p>
      </ActionForm>
    </main>
  );
}
