// The shared kiosk (slice 5e). Outside /app: no session, no sign-in. The device proves itself with
// the httpOnly rr_kiosk cookie that "Make this device a kiosk" set. The page lists the people with
// a PIN at this kiosk's location (names only, no clocked-in state) and hands them to the PIN pad.
// Never cached: next.config.ts sends no-store for /kiosk, and the service worker never keeps it.
import type { Metadata } from 'next';
import { cookies } from 'next/headers';
import { KIOSK_COOKIE, KIOSK_NOT_SET_UP, getKioskRoster } from '@/domains/time-clock';
import { currentTimeMs } from '@/experiences/employee/clock';
import { KioskPad } from './kiosk-pad';

export const metadata: Metadata = {
  title: 'Time clock | Rec Reports',
  robots: { index: false, follow: false },
};
export const dynamic = 'force-dynamic';

function Shell({ children }: { children: React.ReactNode }) {
  return <main className="mx-auto min-h-dvh max-w-5xl p-4 sm:p-8">{children}</main>;
}

export default async function KioskPage() {
  const token = (await cookies()).get(KIOSK_COOKIE)?.value;
  if (!token) {
    return (
      <Shell>
        <h1 className="mb-2 text-2xl font-bold">Time clock</h1>
        <p role="alert">{KIOSK_NOT_SET_UP}</p>
      </Shell>
    );
  }
  const roster = await getKioskRoster(token);
  if (!roster.ok) {
    return (
      <Shell>
        <h1 className="mb-2 text-2xl font-bold">Time clock</h1>
        <p role="alert">{'notSetUp' in roster ? KIOSK_NOT_SET_UP : roster.message}</p>
      </Shell>
    );
  }
  const { kiosk_name, location_name, location_timezone, locked_until, people } = roster.data;
  return (
    <Shell>
      <header className="mb-5">
        <h1 className="text-2xl font-bold tracking-tight">Time clock</h1>
        <p className="text-sm text-muted">
          {location_name}
          {kiosk_name ? ` · ${kiosk_name}` : ''}
        </p>
      </header>
      <KioskPad
        people={people.map((p) => ({ id: p.person_id, name: p.display_name }))}
        zone={location_timezone}
        lockedUntil={
          locked_until && Date.parse(locked_until) > currentTimeMs() ? locked_until : null
        }
      />
    </Shell>
  );
}
