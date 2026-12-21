import type { CustomerRow } from '@/domains/billing';

/** The boxes of a customer. Never put a card number here. */
export function CustomerFields({ customer }: { customer?: CustomerRow }) {
  return (
    <>
      {customer ? <input type="hidden" name="customer_id" value={customer.id} /> : null}
      <p>
        <label>
          Name <input name="name" required maxLength={200} defaultValue={customer?.name ?? ''} />
        </label>
      </p>
      <p>
        <label>
          Contact person{' '}
          <input name="contact_name" maxLength={200} defaultValue={customer?.contact_name ?? ''} />
        </label>
      </p>
      <p>
        <label>
          Email{' '}
          <input name="email" type="email" maxLength={254} defaultValue={customer?.email ?? ''} />
        </label>
      </p>
      <p>
        <label>
          Phone{' '}
          <input name="phone" type="tel" maxLength={50} defaultValue={customer?.phone ?? ''} />
        </label>
      </p>
      <p>
        <label>
          Billing address
          <br />
          <textarea
            name="billing_address"
            rows={3}
            maxLength={500}
            defaultValue={customer?.billing_address ?? ''}
          />
        </label>
      </p>
      <p>
        <label>
          Notes (private)
          <br />
          <textarea name="notes" rows={3} maxLength={1000} defaultValue={customer?.notes ?? ''} />
        </label>
      </p>
    </>
  );
}
