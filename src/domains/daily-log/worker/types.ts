// Ports of the daily log worker (notifications for handoff.posted).
// Production: ./supabase-ports.ts. Tests use small fakes.

export interface HandoffRecipient {
  personId: string;
  /** next_shift or daily_log_admin. */
  reason: string;
}

/** worker_place_for_event: names only, never an entry body. */
export interface EventPlace {
  locationName: string;
  spaceName: string | null;
}

export interface HandoffPort {
  /** One row per person to tell, already filtered by the database (author excluded). */
  recipients(eventId: string): Promise<HandoffRecipient[]>;
  /** Where the handoff was posted. Null when the database has no place for the event. */
  place(eventId: string): Promise<EventPlace | null>;
}

/** What the handler needs from the communications domain (create_notifications). */
export interface HandoffNotifier {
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
