// Ports of the headcounts worker (notifications for headcount.over_capacity).
// Production: ./supabase-ports.ts. Tests use small fakes.

export interface OverCapacityRecipient {
  personId: string;
  /** manager_on_shift or headcounts_admin. */
  reason: string;
}

export interface OverCapacityPort {
  /** One row per person to tell, already filtered by the database (the person who counted excluded). */
  recipients(eventId: string): Promise<OverCapacityRecipient[]>;
}

/** What the handler needs from the communications domain (create_notifications). */
export interface OverCapacityNotifier {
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
