// The display board: a lobby screen with, for each space, what is on now and what is next today.
// No sign-in; read as anon through public_facility_schedule (space names, times, the public name
// or "Booked" only). Reloads itself every 60 seconds with a plain meta refresh, which every screen
// browser understands without JavaScript.
import { notFound } from 'next/navigation';
import {
  BOARD_REFRESH_SECONDS,
  boardRows,
  formatTimeSpan,
  getPublicSchedule,
  isTokenShape,
  localDateOf,
  formatDateLong,
  heldLabel,
} from '@/domains/scheduling';
import {
  PublicError,
  PublicFrame,
  PublicNotAvailable,
  PublicSlowDown,
} from '@/experiences/public/frame';
import { publicMetadata } from '@/experiences/public/metadata';
import { currentTimeMs } from '@/experiences/employee/clock';

export const metadata = publicMetadata('Display board');
export const dynamic = 'force-dynamic';

function clockNow(ms: number, zone: string): string {
  try {
    return new Intl.DateTimeFormat('en-US', {
      timeZone: zone,
      hour: 'numeric',
      minute: '2-digit',
    }).format(new Date(ms));
  } catch {
    return '';
  }
}

export default async function BoardPage({ params }: { params: Promise<{ token: string }> }) {
  const { token } = await params;
  if (!isTokenShape(token)) notFound();
  const read = await getPublicSchedule(token, 'board');
  const refresh = <meta httpEquiv="refresh" content={String(BOARD_REFRESH_SECONDS)} />;
  if (read.status === 'not_found') return <PublicNotAvailable />;
  if (read.status === 'slow_down')
    return (
      <>
        {refresh}
        <PublicSlowDown />
      </>
    );
  if (read.status === 'error')
    return (
      <>
        {refresh}
        <PublicError />
      </>
    );
  const schedule = read.data;
  const zone = schedule.time_zone;
  // The answer may come from the short server cache (up to a minute old): "now" is this render.
  const now = currentTimeMs();
  const rows = boardRows(schedule, now);
  return (
    <PublicFrame wide>
      {refresh}
      <main>
        <header className="mb-6 flex flex-wrap items-baseline justify-between gap-4">
          <h1 className="text-4xl font-bold sm:text-5xl">{schedule.location}</h1>
          <p className="text-3xl font-semibold sm:text-4xl">
            {formatDateLong(localDateOf(now, zone))}, {clockNow(now, zone)}
          </p>
        </header>
        {rows.length === 0 ? <p className="text-3xl">No spaces to show.</p> : null}
        <div className="grid gap-4 md:grid-cols-2 xl:grid-cols-3">
          {rows.map((row) => (
            <section key={row.space} className="card p-5">
              <h2 className="mb-3 text-3xl font-bold">{row.space}</h2>
              <p className="text-2xl">
                <span className="font-semibold text-muted">Now: </span>
                {row.now ? (
                  <>
                    {heldLabel(row.now)}, until {clockNow(Date.parse(row.now.end_at), zone)}
                  </>
                ) : (
                  'Free'
                )}
              </p>
              <p className="text-2xl">
                <span className="font-semibold text-muted">Next: </span>
                {row.next ? (
                  <>
                    {heldLabel(row.next)},{' '}
                    {formatTimeSpan(row.next.start_at, row.next.end_at, zone)}
                    {localDateOf(Date.parse(row.next.start_at), zone) !== localDateOf(now, zone)
                      ? ` (${formatDateLong(localDateOf(Date.parse(row.next.start_at), zone))})`
                      : null}
                  </>
                ) : (
                  'Nothing booked'
                )}
              </p>
              {row.laterToday.length > 0 ? (
                <ul className="mt-2 text-xl">
                  {row.laterToday.map((b) => (
                    <li key={b.uid}>
                      {formatTimeSpan(b.start_at, b.end_at, zone)}: {heldLabel(b)}
                    </li>
                  ))}
                </ul>
              ) : null}
            </section>
          ))}
        </div>
        <p className="mt-6 text-lg text-muted">
          Times are in {zone}. This screen updates every minute.
        </p>
      </main>
    </PublicFrame>
  );
}
