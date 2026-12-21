// The look of the Clock in / Clock out block (ClockCard loads the data). One big button a person
// can hit on a phone mid-shift; while clocked in, when and where the punch started and a break
// field. The submission id comes from the server for each render, so a double press writes one
// punch.
import { clockInAction, clockOutAction } from '@/experiences/employee/actions/time-clock';
import { MAX_BREAK_MINUTES, type GeoMode } from '@/domains/time-clock';
import { Icon } from '@/experiences/ui/icons';
import { ClockForm } from './clock-form';

type Back = '/app' | '/app/time' | '/app/schedule';

export function ClockPanel({
  back,
  done,
  submissionId,
  open,
  places = [],
}: {
  back: Back;
  /** "You are clocked in." after a redirect. */
  done: string | null;
  submissionId: string;
  /** The open punch, if any. */
  open?: {
    punchId: string;
    since: string;
    locationName: string;
    locationId: string;
    /** The location check at the place of the punch (clock-out only records it). */
    geo: GeoMode;
  };
  /** Where this person may clock in (when no punch is open), and how that place checks location. */
  places?: readonly { id: string; name: string; geo: GeoMode; phoneClockIn: boolean }[];
}) {
  // A place that clocks in at a kiosk only is not offered here (clock-out from a phone still works).
  const phonePlaces = places.filter((p) => p.phoneClockIn);
  const kioskOnly = places.filter((p) => !p.phoneClockIn);
  const only = phonePlaces.length === 1 ? phonePlaces[0] : undefined;
  const geoModes = Object.fromEntries(phonePlaces.map((p) => [p.id, p.geo]));
  return (
    <section aria-labelledby="time-clock" className="card mb-5 overflow-hidden">
      <div className="flex items-center gap-3 px-4 pt-4">
        <span
          className={`grid size-10 place-items-center rounded-full ${
            open ? 'bg-ok-soft text-ok' : 'bg-surface-2 text-muted'
          }`}
        >
          <Icon name="clock" className="size-6" />
        </span>
        <div className="min-w-0 flex-1">
          <h2 id="time-clock" className="font-bold">
            Time clock
          </h2>
          <p className="text-sm text-muted">
            {open ? (
              <>
                <span className="mr-1.5 inline-block size-2 rounded-full bg-ok align-middle" />
                Clocked in
              </>
            ) : (
              'You are not clocked in.'
            )}
          </p>
        </div>
      </div>
      <div className="p-4">
        {done ? (
          <p
            role="status"
            className="mb-3 rounded-xl bg-ok-soft px-4 py-3 text-sm font-semibold text-ok"
          >
            {done}
          </p>
        ) : null}
        {open ? (
          <>
            <p className="mb-4">
              <span className="block text-sm text-muted">Since</span>
              <strong className="block text-xl tracking-tight">{open.since}</strong>
              <span className="mt-1 flex items-center gap-1 text-sm text-muted">
                <Icon name="pin" className="size-4" />
                {open.locationName}
              </span>
            </p>
            <ClockForm
              action={clockOutAction}
              submitLabel="Clock out"
              tone="out"
              geoModes={{ [open.locationId]: open.geo }}
            >
              <input type="hidden" name="location_id" value={open.locationId} />
              <input type="hidden" name="punch_id" value={open.punchId} />
              <input type="hidden" name="client_submission_id" value={submissionId} />
              <input type="hidden" name="back" value={back} />
              <div className="mb-3 flex items-center gap-3">
                <label htmlFor="break-minutes" className="text-sm font-semibold">
                  Break (minutes)
                </label>
                <input
                  id="break-minutes"
                  name="break_minutes"
                  type="text"
                  inputMode="numeric"
                  pattern="[0-9]*"
                  maxLength={3}
                  defaultValue="0"
                  autoComplete="off"
                  className="field w-20 text-center"
                  aria-describedby="break-help"
                />
              </div>
              <p id="break-help" className="-mt-1 mb-3 text-xs text-muted">
                0 to {MAX_BREAK_MINUTES}, unpaid time only.
              </p>
            </ClockForm>
          </>
        ) : phonePlaces.length === 0 ? (
          <p className="font-semibold">Clock in at the kiosk.</p>
        ) : (
          <ClockForm action={clockInAction} submitLabel="Clock in" tone="in" geoModes={geoModes}>
            <input type="hidden" name="client_submission_id" value={submissionId} />
            <input type="hidden" name="back" value={back} />
            {only ? (
              <>
                <input type="hidden" name="location_id" value={only.id} />
                <p className="mb-3 flex items-center gap-1 text-sm text-muted">
                  <Icon name="pin" className="size-4" />
                  At {only.name}
                </p>
              </>
            ) : (
              <p className="mb-3">
                <label htmlFor="clock-where" className="label">
                  Where
                </label>
                <select
                  id="clock-where"
                  name="location_id"
                  required
                  defaultValue={phonePlaces[0]?.id}
                  className="field"
                >
                  {phonePlaces.map((l) => (
                    <option key={l.id} value={l.id}>
                      {l.name}
                    </option>
                  ))}
                </select>
              </p>
            )}
            {kioskOnly.length > 0 ? (
              <p className="mb-3 text-sm text-muted">
                At {kioskOnly.map((p) => p.name).join(' and ')}, clock in at the kiosk.
              </p>
            ) : null}
          </ClockForm>
        )}
      </div>
    </section>
  );
}
