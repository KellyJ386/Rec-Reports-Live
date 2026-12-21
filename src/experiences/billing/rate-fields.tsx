import { BOOKING_KIND_OPTIONS, type SpaceInfo } from '@/domains/scheduling';
import { PRIME_DAYS } from './days';
import { SpaceSelect } from '@/experiences/facility/ui';
import type { RateCardRow } from '@/domains/billing';
import { MoneyField } from './ui';

export function RateFields({
  locationId,
  spaces,
  card,
}: {
  locationId: string;
  spaces: readonly SpaceInfo[];
  card?: RateCardRow;
}) {
  return (
    <>
      <input type="hidden" name="location_id" value={locationId} />
      {card ? <input type="hidden" name="rate_card_id" value={card.id} /> : null}
      <p>
        <label>
          Name <input name="name" required maxLength={200} defaultValue={card?.name ?? ''} />
        </label>
      </p>
      <p>
        <label>
          Space <SpaceSelect spaces={spaces} required={false} value={card?.space_id ?? ''} />
        </label>
      </p>
      <p>
        <label>
          Kind of booking{' '}
          <select name="booking_kind" defaultValue={card?.booking_kind ?? ''}>
            <option value="">Any kind</option>
            {BOOKING_KIND_OPTIONS.map((o) => (
              <option key={o.value} value={o.value}>
                {o.label}
              </option>
            ))}
          </select>
        </label>
      </p>
      <MoneyField name="hourly" label="Rate per hour" cents={card?.hourly_cents} />
      <MoneyField
        name="flat"
        label="Flat amount per booking"
        cents={card?.flat_cents ?? 0}
        required={false}
      />
      <fieldset>
        <legend>Prime time (optional)</legend>
        <p>
          {PRIME_DAYS.map((d) => (
            <label key={d.value}>
              <input
                type="checkbox"
                name="prime_days"
                value={d.value}
                defaultChecked={card?.prime_days?.includes(d.value) ?? false}
              />{' '}
              {d.label}{' '}
            </label>
          ))}
        </p>
        <p>
          <label>
            From{' '}
            <input
              type="time"
              name="prime_start"
              defaultValue={card?.prime_start?.slice(0, 5) ?? ''}
            />
          </label>{' '}
          <label>
            Until{' '}
            <input
              name="prime_end"
              placeholder="22:00 or 24:00"
              size={8}
              defaultValue={card?.prime_end?.slice(0, 5) ?? ''}
            />
          </label>
        </p>
        <MoneyField
          name="prime_hourly"
          label="Prime time rate per hour"
          cents={card?.prime_hourly_cents}
          required={false}
        />
      </fieldset>
      <p>
        <label>
          Starts <input type="date" name="active_from" defaultValue={card?.active_from ?? ''} />
        </label>{' '}
        <label>
          Ends <input type="date" name="active_to" defaultValue={card?.active_to ?? ''} />
        </label>
      </p>
    </>
  );
}
