import 'server-only';
// "Out of service: <asset>" lines for a space and a time. A warning only: it never blocks a
// booking and never changes one (booking.confirmed is unchanged). A refusal or a failure shows
// nothing, because the booking screens must work without it. The database gives no rows while the
// equipment module is off at the location, and the reason (admin free text) only to people with
// equipment view there: for anyone else it is null and the line names the asset only.
import { bookingSpaceWarnings, outOfServiceWarning } from '@/domains/maintenance';

export async function SpaceWarnings({
  locationId,
  spaceId,
  startAt,
  endAt,
}: {
  locationId: string;
  spaceId: string;
  /** UTC ISO instants of the booking. */
  startAt: string;
  endAt: string;
}) {
  const res = await bookingSpaceWarnings({
    location_id: locationId,
    space_id: spaceId,
    start_at: startAt,
    end_at: endAt,
  });
  if (!res.ok || res.data.length === 0) return null;
  return (
    <section aria-label="Equipment warnings">
      <ul>
        {res.data.map((w) => (
          <li key={w.asset_id} role="status">
            {outOfServiceWarning(w.asset_name)}
            {w.space_id !== spaceId ? ` (in ${w.space_name})` : ''}
            {w.out_of_service_reason !== null && w.out_of_service_reason.trim() !== ''
              ? `. ${w.out_of_service_reason}`
              : ''}
          </li>
        ))}
      </ul>
      <p>
        <small>You can still book this space.</small>
      </p>
    </section>
  );
}
