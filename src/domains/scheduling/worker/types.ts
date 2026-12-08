// Ports of the scheduling worker (booking tasks and the coverage gap notification).
// Production: ./supabase-ports.ts. Tests use small fakes.

/** worker_booking_for_event: names and times only, never the contact name or note. */
export interface BookingPlace {
  bookingId: string;
  locationId: string;
  locationName: string;
  /** IANA zone of the location: every time in a notification is shown in it. */
  timezone: string;
  spaceName: string;
  startAt: string;
  endAt: string;
  status: string;
}

export interface CoverageRecipient {
  personId: string;
  /** scheduler (staff_schedule edit) or facility_admin. */
  reason: string;
}

export interface BookingPort {
  /** booking.confirmed: one task per booking task template, once per event. Returns the task count. */
  createTasks(eventId: string): Promise<number>;
  /** booking.rescheduled: the booking's open tasks are due again and move to the new space. */
  moveTasks(eventId: string): Promise<number>;
  /** booking.cancelled: the booking's open tasks are cancelled. */
  cancelTasks(eventId: string): Promise<number>;
  /** Who to tell about a coverage gap (empty once it is covered, moved or cancelled). */
  coverageRecipients(eventId: string): Promise<CoverageRecipient[]>;
  /** The booking an event is about. Null when the database has none. */
  booking(eventId: string): Promise<BookingPlace | null>;
  /**
   * emit_coverage_gap_events: emits booking.coverage_gap once per booking and position for
   * confirmed bookings starting within `withinHours`, until covered. Returns how many it emitted.
   */
  emitCoverageGaps(withinHours: number, limit?: number): Promise<number>;
}

/** What the handler needs from the communications domain (create_notifications). */
export interface BookingNotifier {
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
