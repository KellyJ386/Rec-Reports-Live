// The look of the facility schedule (/app/facility): location pills, a date bar with the week
// around the day shown, Day / Week / Month, the day view and the day's bookings as cards (or the
// week as a list, or the month as a grid). The page loads the data; a booking's contact is never
// passed in or shown here.
import Link from 'next/link';
import {
  addMonths,
  dateRun,
  formatDateLabel,
  formatMonthLabel,
  formatDateLong,
  groupByLocalDay,
  kindLabel,
  formatTimeSpan,
  type BookingRow,
  type DayLayout,
  type MonthDay,
} from '@/domains/scheduling';
import { buildHref } from '@/lib/paging';
import { addDays } from '@/lib/time';
import { Icon } from '@/experiences/ui/icons';
import { AlertNote, PageHeader, SectionTitle, StatusNote } from '@/experiences/ui/shell';
import { MonthGridView } from './month-view';
import { DayGrid, KindLegend, LocationLinks, kindClass } from './ui';

const PATH = '/app/facility';

export type FacilityViewProps = {
  location: { id: string; name: string; timezone: string };
  places: readonly { id: string; name: string }[];
  canEdit: boolean;
  date: string;
  today: string;
  view: FacilityViewMode;
  added: boolean;
  cancelled: string | undefined;
  bookings: BookingRow[];
  spaceName: (id: string) => string;
  /** The day view (day mode only). */
  layout: DayLayout | null;
  nowPct: number | null;
  /** From import_schedule_status: a stale or failing outside schedule (never a name or an error). */
  importBanner?: { tone: 'failed' | 'stale'; message: string } | null;
  /** The month grid (month mode only). */
  month: MonthDay<BookingRow>[][] | null;
  weekStartsOn: number;
  /** Drag in the day view, for facility_schedule editors only. */
  drag: { bounds: { start: string; end: string }; bookings: readonly BookingRow[] } | null;
};

export type FacilityViewMode = 'day' | 'week' | 'month';

const VIEW_LABELS: Record<FacilityViewMode, string> = { day: 'Day', week: 'Week', month: 'Month' };

export function FacilityView(p: FacilityViewProps) {
  const { location, date, today, view } = p;
  const week = view === 'week';
  const monthMode = view === 'month';
  const zone = location.timezone;
  const step = week ? 7 : 1;
  const prev = (monthMode ? addMonths(date, -1) : addDays(date, -step)) ?? date;
  const next = (monthMode ? addMonths(date, 1) : addDays(date, step)) ?? date;
  const monthStart = addMonths(date, 0) ?? date;
  const subtitle = monthMode
    ? formatMonthLabel(monthStart)
    : week
      ? `Week of ${formatDateLabel(date)}`
      : formatDateLong(date);
  const prevLabel = monthMode ? 'Previous month' : week ? 'Previous week' : 'Previous day';
  const nextLabel = monthMode ? 'Next month' : week ? 'Next week' : 'Next day';
  const link = (d: string, v: string = view) =>
    buildHref(PATH, { location: location.id, date: d, view: v });
  const strip = dateRun(addDays(date, -3) ?? date, 7);

  return (
    <div className="mx-auto max-w-5xl">
      <PageHeader
        title="Facility"
        subtitle={subtitle}
        actions={
          <>
            <Link
              href={buildHref(`${PATH}/free`, { location: location.id, date })}
              className="btn btn-secondary"
            >
              <Icon name="search" />
              <span className="sr-only sm:not-sr-only">Find a free space</span>
            </Link>
            {p.canEdit ? (
              <Link
                href={buildHref(`${PATH}/book`, { location: location.id, date })}
                className="btn btn-primary"
              >
                <Icon name="plus" />
                Book
              </Link>
            ) : (
              <Link
                href={buildHref(`${PATH}/request`, { location: location.id, date })}
                className="btn btn-primary"
              >
                <Icon name="plus" />
                Ask for a space
              </Link>
            )}
            <Link href={`${PATH}/requests`} className="btn btn-secondary">
              My requests
            </Link>
          </>
        }
      />

      <LocationLinks
        places={p.places}
        currentId={location.id}
        path={PATH}
        params={{ date, view }}
      />
      {p.importBanner ? (
        p.importBanner.tone === 'failed' ? (
          <AlertNote>{p.importBanner.message}</AlertNote>
        ) : (
          <p role="status" className="mb-4 rounded-xl bg-surface-2 px-4 py-3 text-sm font-semibold">
            {p.importBanner.message}
          </p>
        )
      ) : null}
      {p.added ? <StatusNote>Booked.</StatusNote> : null}
      {p.cancelled !== undefined && /^\d{1,4}$/.test(p.cancelled) ? (
        <StatusNote>
          {p.cancelled === '1' ? 'Cancelled.' : `Cancelled ${p.cancelled} bookings.`}
        </StatusNote>
      ) : null}

      <div className="card mb-4 p-2">
        <div className="flex items-center gap-1">
          <Link
            href={link(prev)}
            className="grid size-11 shrink-0 place-items-center rounded-xl text-ink hover:bg-surface-2"
          >
            <Icon name="chevronLeft" />
            <span className="sr-only">{prevLabel}</span>
          </Link>
          {monthMode ? (
            <p className="m-0 flex-1 text-center text-lg font-bold">
              {formatMonthLabel(monthStart)}
            </p>
          ) : (
            <ol className="flex flex-1 justify-between gap-1">
              {strip.map((d) => {
                const label = formatDateLabel(d); // "Sun Dec 20"
                const weekday = label.split(/[\s,]+/)[0] ?? '';
                const dayNum = String(Number(d.slice(8, 10)));
                const current = d === date;
                return (
                  <li key={d} className="flex-1">
                    <Link
                      href={link(d)}
                      aria-current={current ? 'date' : undefined}
                      aria-label={`${label}${d === today ? ', today' : ''}`}
                      className={`flex h-14 flex-col items-center justify-center rounded-xl no-underline ${
                        current ? 'bg-brand text-on-brand' : 'text-ink hover:bg-surface-2'
                      }`}
                    >
                      <span
                        className={`text-[0.6875rem] font-semibold uppercase ${current ? '' : 'text-muted'}`}
                      >
                        {weekday.slice(0, 3)}
                      </span>
                      <span className="text-lg font-bold leading-none tabular-nums">{dayNum}</span>
                      {d === today ? (
                        <span
                          aria-hidden="true"
                          className={`mt-1 size-1 rounded-full ${current ? 'bg-on-brand' : 'bg-brand'}`}
                        />
                      ) : null}
                    </Link>
                  </li>
                );
              })}
            </ol>
          )}
          <Link
            href={link(next)}
            className="grid size-11 shrink-0 place-items-center rounded-xl text-ink hover:bg-surface-2"
          >
            <Icon name="chevronRight" />
            <span className="sr-only">{nextLabel}</span>
          </Link>
        </div>
      </div>

      <div className="mb-4 flex flex-wrap items-center gap-2">
        <div
          className="inline-flex rounded-xl border border-line bg-surface p-1"
          role="group"
          aria-label="Show"
        >
          {(['day', 'week', 'month'] as const).map((v) => (
            <Link
              key={v}
              href={link(date, v)}
              aria-current={v === view ? 'page' : undefined}
              className={`flex min-h-9 items-center rounded-lg px-4 text-sm font-semibold no-underline ${
                v === view ? 'bg-ink text-surface' : 'text-muted hover:text-ink'
              }`}
            >
              {VIEW_LABELS[v]}
            </Link>
          ))}
        </div>
        {date !== today ? (
          <Link href={link(today)} className="btn btn-secondary min-h-11">
            Today
          </Link>
        ) : null}
        <form
          method="get"
          action={PATH}
          className="flex w-full items-center gap-1.5 sm:ml-auto sm:w-auto"
        >
          <input type="hidden" name="location" value={location.id} />
          <input type="hidden" name="view" value={view} />
          <label className="sr-only" htmlFor="facility-date">
            Date
          </label>
          <input
            id="facility-date"
            type="date"
            name="date"
            defaultValue={date}
            required
            className="field min-w-0 flex-1 px-2 sm:w-auto sm:flex-none"
          />
          <button type="submit" className="btn btn-secondary px-3">
            Go
          </button>
        </form>
      </div>

      {monthMode ? (
        p.month ? (
          <MonthGridView
            weeks={p.month}
            weekStartsOn={p.weekStartsOn}
            today={today}
            dayHref={(d) => buildHref(PATH, { location: location.id, date: d, view: 'day' })}
          />
        ) : null
      ) : week ? (
        <WeekList {...p} dates={dateRun(date, 7)} />
      ) : (
        <>
          {p.layout ? (
            <DayGrid layout={p.layout} timeZone={zone} nowPct={p.nowPct} drag={p.drag} />
          ) : null}
          <KindLegend />
          <section aria-labelledby="day-bookings" className="mt-6">
            <SectionTitle id="day-bookings">
              {p.bookings.length === 0
                ? 'Bookings this day'
                : `Bookings this day (${p.bookings.length})`}
            </SectionTitle>
            {p.bookings.length === 0 ? (
              <p className="card p-4 text-muted">Nothing is booked.</p>
            ) : (
              <ul className="space-y-2">
                {p.bookings.map((b) => (
                  <li key={b.id}>
                    <BookingCard booking={b} spaceName={p.spaceName} zone={zone} />
                  </li>
                ))}
              </ul>
            )}
          </section>
        </>
      )}
      <p className="mt-6 text-xs text-muted">
        Times are in the time zone of {location.name} ({zone}).
      </p>
    </div>
  );
}

function BookingCard({
  booking: b,
  spaceName,
  zone,
}: {
  booking: BookingRow;
  spaceName: (id: string) => string;
  zone: string;
}) {
  return (
    <Link
      href={`${PATH}/bookings/${b.id}`}
      className={`${kindClass(b.kind)} card flex items-stretch gap-3 overflow-hidden p-0 text-ink no-underline hover:bg-surface-2`}
    >
      <span aria-hidden="true" className="w-1.5 shrink-0" style={{ background: 'var(--k)' }} />
      <span className="min-w-0 flex-1 py-3">
        <span className="block truncate font-bold">{b.title}</span>
        <span className="mt-0.5 block text-sm text-muted">
          {formatTimeSpan(b.start_at, b.end_at, zone)}
        </span>
        <span className="mt-1.5 flex flex-wrap items-center gap-1.5 text-xs">
          <span
            className="rounded-full px-2 py-0.5 font-semibold"
            style={{ background: 'var(--k-soft)', color: 'var(--k)' }}
          >
            {kindLabel(b.kind)}
          </span>
          <span className="text-muted">{spaceName(b.space_id)}</span>
          {b.source === 'imported' ? (
            <span className="rounded-full border border-line px-2 py-0.5 font-semibold">
              Imported
            </span>
          ) : null}
          {b.import_clash ? (
            <span className="rounded-full bg-danger-soft px-2 py-0.5 font-semibold text-danger">
              Clash
            </span>
          ) : null}
        </span>
      </span>
      <span className="grid place-items-center pr-3 text-muted">
        <Icon name="chevronRight" />
      </span>
    </Link>
  );
}

function WeekList({
  dates,
  today,
  bookings,
  spaceName,
  location,
}: FacilityViewProps & { dates: string[] }) {
  const groups = groupByLocalDay(dates, bookings, location.timezone);
  return (
    <div className="space-y-5">
      {groups.map((g) => (
        <section key={g.date} aria-labelledby={`day-${g.date}`}>
          <h2 id={`day-${g.date}`} className="mb-2 flex items-center gap-2">
            <Link
              href={buildHref(PATH, { location: location.id, date: g.date, view: 'day' })}
              className="font-bold text-ink no-underline hover:underline"
            >
              {formatDateLabel(g.date)}
            </Link>
            {g.date === today ? (
              <span className="rounded-full bg-brand-soft px-2 py-0.5 text-xs font-bold text-brand">
                Today
              </span>
            ) : null}
            <span className="text-sm text-muted">
              {g.bookings.length === 0
                ? ''
                : g.bookings.length === 1
                  ? '1 booking'
                  : `${g.bookings.length} bookings`}
            </span>
          </h2>
          {g.bookings.length === 0 ? (
            <p className="rounded-xl border border-dashed border-line px-4 py-3 text-sm text-muted">
              Nothing is booked.
            </p>
          ) : (
            <ul className="space-y-2">
              {g.bookings.map((b) => (
                <li key={b.id}>
                  <BookingCard booking={b} spaceName={spaceName} zone={location.timezone} />
                </li>
              ))}
            </ul>
          )}
        </section>
      ))}
    </div>
  );
}
