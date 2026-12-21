import type { ContractRow, CustomerRow } from '@/domains/billing';
import { CustomerSelect, MoneyField } from './ui';

export function ContractFields({
  locationId,
  customers,
  contract,
}: {
  locationId: string;
  customers: readonly CustomerRow[];
  contract?: ContractRow;
}) {
  return (
    <>
      <input type="hidden" name="location_id" value={locationId} />
      {contract ? <input type="hidden" name="contract_id" value={contract.id} /> : null}
      <p>
        <label>
          Name <input name="name" required maxLength={200} defaultValue={contract?.name ?? ''} />
        </label>
      </p>
      <p>
        <label>
          Customer{' '}
          {contract ? (
            <CustomerSelect customers={customers} value={contract.customer_id} />
          ) : (
            <CustomerSelect customers={customers} />
          )}
        </label>
      </p>
      <p>
        <label>
          First day{' '}
          <input type="date" name="starts_on" required defaultValue={contract?.starts_on ?? ''} />
        </label>
      </p>
      <p>
        <label>
          Last day{' '}
          <input type="date" name="ends_on" required defaultValue={contract?.ends_on ?? ''} />
        </label>
      </p>
      <MoneyField name="hourly" label="Rate per hour" cents={contract?.hourly_cents} />
      <p>
        <label>
          Invoice on day of the month (1 to 28){' '}
          <input
            name="bill_day"
            inputMode="numeric"
            size={3}
            required
            defaultValue={contract?.bill_day ?? 1}
          />
        </label>
      </p>
    </>
  );
}
