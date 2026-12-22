// The month view of the facility schedule: whole weeks, each day with how many bookings start
// that day and the first few titles (the titles the person can already see in the day view; never
// a contact). Tapping a day opens its day view. On a phone only the count shows.
import Link from 'next/link';
import {
  formatDateLabel,
  weekdayHeaders,
  type BookingRow,
  type MonthDay,
} from '@/domains/scheduling';
import { kindClass } from './ui';

export function MonthGridView({
  weeks,
  weekStartsOn,
  today,
  dayHref,
}: {
  weeks: MonthDay<BookingRow>[][];
  weekStartsOn: number;
  today: string;
  dayHref: (date: string) => string;
}) {
  return (
    <div className="card overflow-hidden" role="group" aria-label="Month view">
      <div className="grid grid-cols-7 border-b border-line bg-surface-2" aria-hidden="true">
        {weekdayHeaders(weekStartsOn).map((d) => (
          <span
            key={d}
            className="px-1 py-2 text-center text-[0.6875rem] font-semibold uppercase text-muted"
          >
            {d}
          </span>
        ))}
      </div>
      <ol className="grid grid-cols-7">
        {weeks.flat().map((day) => {
          const isToday = day.date === today;
          const countText =
            day.count === 0
              ? 'nothing booked'
              : day.count === 1
                ? '1 booking'
                : `${day.count} bookings`;
          return (
            <li
              key={day.date}
              className="min-w-0 border-b border-r border-line [&:nth-child(7n)]:border-r-0"
            >
              <Link
                href={dayHref(day.date)}
                aria-label={`${formatDateLabel(day.date)}${isToday ? ', today' : ''}: ${countText}`}
                className={`flex h-full min-h-16 flex-col gap-1 p-1 text-ink no-underline hover:bg-surface-2 sm:min-h-28 sm:p-1.5 ${
                  day.inMonth ? '' : 'bg-surface-2/60 text-muted'
                }`}
              >
                <span className="flex items-center justify-between gap-1">
                  <span
                    className={`grid size-6 place-items-center rounded-full text-xs font-bold tabular-nums ${
                      isToday ? 'bg-brand text-on-brand' : ''
                    }`}
                  >
                    {String(Number(day.date.slice(8, 10)))}
                  </span>
                  {day.count > 0 ? (
                    <span className="rounded-full bg-brand-soft px-1.5 text-[0.6875rem] font-bold text-brand tabular-nums">
                      {day.count}
                    </span>
                  ) : null}
                </span>
                {day.first.length > 0 ? (
                  <ul className="hidden min-w-0 space-y-0.5 sm:block" aria-hidden="true">
                    {day.first.map((b) => (
                      <li
                        key={b.id}
                        className={`${kindClass(b.kind)} truncate rounded border-l-2 px-1 text-[0.6875rem] leading-4`}
                        style={{ background: 'var(--k-soft)', borderLeftColor: 'var(--k)' }}
                      >
                        {b.title}
                        {b.source === 'imported' ? (
                          <span className={b.import_clash ? 'text-danger' : 'text-muted'}>
                            {b.import_clash ? ' · Clash' : ' · Imported'}
                          </span>
                        ) : null}
                      </li>
                    ))}
                    {day.more > 0 ? (
                      <li className="px-1 text-[0.6875rem] text-muted">{day.more} more</li>
                    ) : null}
                  </ul>
                ) : null}
              </Link>
            </li>
          );
        })}
      </ol>
    </div>
  );
}
