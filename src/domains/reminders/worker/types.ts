// Ports of the reminders worker. Production: ./supabase-ports.ts. Tests use small fakes.

/** worker_reminder_for_event: the admin's own words, the place and the screen to open. */
export interface ReminderMessage {
  locationName: string;
  title: string;
  body: string | null;
  screen: string | null;
}

export interface RemindersPort {
  /** emit_due_reminders: one event per reminder and due time. Returns how many it sent. */
  emitDue(limit?: number): Promise<number>;
  /** Who gets it, from the current state (nobody once it is paused or archived). */
  recipients(eventId: string): Promise<string[]>;
  message(eventId: string): Promise<ReminderMessage | null>;
}

/** What the handler needs from the communications domain (create_notifications). */
export interface RemindersNotifier {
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
