// Ports of the time clock worker (the exception sweep and its notifications). Production:
// ./supabase-ports.ts. Tests use small fakes.

/** worker_time_clock_for_event: the place and the time only, never a person's name. */
export interface TimeClockPlace {
  kind: 'no_show' | 'missed_clock_out';
  locationId: string;
  locationName: string;
  /** IANA zone of the location. */
  timezone: string;
  shiftId: string | null;
  punchId: string | null;
  /** The shift start (no-show) or the clock-in time (missed clock-out). */
  startsAt: string;
}

export interface TimeClockRecipient {
  personId: string;
  /** no_show, own_punch or time_clock_admin. */
  reason: string;
}

export interface TimeClockPort {
  /** flag_time_clock_exceptions: one event per no-show and per missed clock-out. Returns how many it sent. */
  flagExceptions(limit?: number): Promise<number>;
  /** Who to tell, from the current state (nobody once the person clocked in or out). */
  recipients(eventId: string): Promise<TimeClockRecipient[]>;
  place(eventId: string): Promise<TimeClockPlace | null>;
}

/** What the handlers need from the communications domain (create_notifications). */
export interface TimeClockNotifier {
  createNotifications(input: {
    eventId: string;
    personIds: string[];
    kind: string;
    title: string;
    body?: string | null;
    linkPath?: string | null;
    urgency?: 'normal' | 'high' | 'critical';
  }): Promise<number>;
}
