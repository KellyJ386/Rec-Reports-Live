// The PDF of one invoice, for a billing viewer at its location. The answer is never cached.
import { z } from 'zod';
import { getActiveOrganization, getSessionContext, requireModulePermission } from '@/lib/auth';
import { mfaStepPath } from '@/lib/auth/mfa';
import { sameSiteDownload } from '@/lib/photos/fetch-site';
import {
  buildInvoicePdf,
  formatCents,
  formatDateOnly,
  formatQuantity,
  getCustomer,
  getInvoice,
  getSettings,
  invoiceLabel,
  invoiceStatusLabel,
  lineAmountText,
  listInvoiceLines,
} from '@/domains/billing';
import { getLocation, getOrganization } from '@/domains/organizations';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

function plain(status: number, text: string): Response {
  return new Response(text, {
    status,
    headers: {
      'Content-Type': 'text/plain; charset=utf-8',
      'Cache-Control': 'private, no-store, max-age=0',
      'X-Content-Type-Options': 'nosniff',
    },
  });
}

export async function GET(request: Request, { params }: { params: Promise<{ id: string }> }) {
  if (!sameSiteDownload(request.headers.get('sec-fetch-site'))) return plain(403, 'Not allowed.');
  const parsed = z.guid().safeParse((await params).id);
  if (!parsed.success) return plain(404, 'Not found.');
  const ctx = await getSessionContext();
  if (mfaStepPath(ctx.mfaStep)) return plain(401, 'Finish signing in first.');
  const active = await getActiveOrganization();
  if (!active) return plain(404, 'Not found.');
  const orgId = active.organizationId;
  const found = await getInvoice(orgId, parsed.data);
  if (!found.ok || !found.data) return plain(404, 'Not found.');
  const inv = found.data;
  await requireModulePermission(orgId, inv.location_id, 'billing', 'view');

  const [lines, customer, settings, place, org] = await Promise.all([
    listInvoiceLines(orgId, inv.id),
    getCustomer(orgId, inv.customer_id),
    getSettings(orgId),
    getLocation(orgId, inv.location_id),
    getOrganization(orgId),
  ]);
  if (!lines.ok) return plain(500, 'Could not make the PDF.');
  const s = settings.ok ? settings.data : null;
  const pdf = await buildInvoicePdf({
    organizationName: org.ok && org.data ? org.data.name : active.organizationName,
    remitTo: s?.remit_to ?? null,
    footerNote: s?.footer_note ?? null,
    numberLabel: invoiceLabel(inv),
    isDraft: inv.status === 'draft',
    isVoid: inv.status === 'void',
    statusLabel: invoiceStatusLabel(inv.status),
    customerName: customer.ok && customer.data ? customer.data.name : 'Customer',
    customerAddress: customer.ok && customer.data ? customer.data.billing_address : null,
    locationName: place.ok && place.data ? place.data.name : 'Location',
    issuedOn: inv.issued_on ? formatDateOnly(inv.issued_on) : null,
    dueOn: inv.due_on ? formatDateOnly(inv.due_on) : null,
    lines: lines.data.map((l) => ({
      description: l.description,
      quantity: formatQuantity(l.quantity_milli),
      unit: formatCents(l.unit_cents),
      amount: lineAmountText(l.amount_cents),
    })),
    subtotal: formatCents(inv.subtotal_cents),
    tax: inv.status === 'draft' ? null : formatCents(inv.tax_cents),
    taxLabel: s?.tax_label || 'Tax',
    total: formatCents(inv.total_cents),
    paid: formatCents(inv.amount_paid_cents),
    balance: formatCents(inv.balance_cents),
    notes: inv.notes,
  });
  const name = `invoice-${inv.number ?? `draft-${inv.id.slice(0, 8)}`}.pdf`.replace(
    /[^A-Za-z0-9._-]/g,
    '_',
  );
  return new Response(pdf as BodyInit, {
    status: 200,
    headers: {
      'Content-Type': 'application/pdf',
      'Content-Disposition': `attachment; filename="${name}"`,
      'Cache-Control': 'private, no-store, max-age=0',
      'X-Content-Type-Options': 'nosniff',
    },
  });
}
