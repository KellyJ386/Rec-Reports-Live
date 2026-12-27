// Small shared pieces for the schedule screens.
import { SubNav } from '@/experiences/ui/sub-nav';

export function ScheduleNav() {
  return (
    <SubNav
      label="Schedule"
      links={[
        { href: '/app/schedule', label: 'My schedule' },
        { href: '/app/schedule/team', label: 'Team' },
        { href: '/app/schedule/open', label: 'Open shifts' },
        { href: '/app/schedule/swaps', label: 'Swaps and drops' },
        { href: '/app/schedule/time-off', label: 'Time off' },
        { href: '/app/schedule/availability', label: 'Availability' },
        { href: '/app/schedule/calendar', label: 'My calendar' },
      ]}
    />
  );
}

/** The day of a shift as a calendar tile ("SUN" over "20"), in the location's time zone. */
export function DayBadge({ iso, timeZone }: { iso: string; timeZone: string }) {
  let weekday = '';
  let day = '';
  try {
    const d = new Date(iso);
    weekday = new Intl.DateTimeFormat('en-US', { timeZone, weekday: 'short' }).format(d);
    day = new Intl.DateTimeFormat('en-US', { timeZone, day: 'numeric' }).format(d);
  } catch {
    return null;
  }
  return (
    <span
      aria-hidden="true"
      className="flex size-14 shrink-0 flex-col items-center justify-center rounded-xl bg-brand-soft text-brand"
    >
      <span className="text-[0.6875rem] font-bold uppercase">{weekday}</span>
      <span className="text-xl font-bold leading-none">{day}</span>
    </span>
  );
}
