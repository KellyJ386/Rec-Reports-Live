// The public schedule link: a location's bookings for the next days, for anyone with the link (no
// sign-in). Read as anon through public_facility_schedule; only the location name and time zone,
// space names, times and the public name or "Booked" are shown. Never a title or a contact.
import { notFound } from 'next/navigation';
import {
  formatDateLong,
  formatTimeSpan,
  getPublicSchedule,
  groupPublicByDay,
  isTokenShape,
} from '@/domains/scheduling';
import {
  PublicError,
  PublicFrame,
  PublicNotAvailable,
  PublicSlowDown,
} from '@/experiences/public/frame';
import { publicMetadata } from '@/experiences/public/metadata';

export const metadata = publicMetadata('Schedule');
export const dynamic = 'force-dynamic';

export default async function PublicSchedulePage({
  params,
}: {
  params: Promise<{ token: string }>;
}) {
  const { token } = await params;
  if (!isTokenShape(token)) notFound();
  const read = await getPublicSchedule(token, 'schedule');
  if (read.status === 'not_found') return <PublicNotAvailable />;
  if (read.status === 'slow_down') return <PublicSlowDown />;
  if (read.status === 'error') return <PublicError />;
  const schedule = read.data;
  const days = groupPublicByDay(schedule);
  return (
    <PublicFrame>
      <main>
        <h1>{schedule.location}</h1>
        <p>When spaces are booked. Times are in {schedule.time_zone}.</p>
        {days.length === 0 ? <p>Nothing is booked in the coming days.</p> : null}
        {days.map((day) => (
          <section key={day.date} className="card p-4" style={{ marginBottom: '1rem' }}>
            <h2>{formatDateLong(day.date)}</h2>
            <ul>
              {day.bookings.map((b) => (
                <li key={b.uid}>
                  <strong>{formatTimeSpan(b.start_at, b.end_at, schedule.time_zone)}</strong>{' '}
                  {b.space}
                  {b.holds.length > 0 ? ` (also ${b.holds.join(', ')})` : null}: {b.title}
                </li>
              ))}
            </ul>
          </section>
        ))}
        {schedule.truncated ? <p>Only the first 1,000 bookings are shown.</p> : null}
      </main>
    </PublicFrame>
  );
}
