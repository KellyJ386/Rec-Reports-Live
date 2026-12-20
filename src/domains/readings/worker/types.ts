// Ports of the readings worker (the missed-log watch and its notifications). Production:
// ./supabase-ports.ts. Tests use small fakes.

/** worker_reading_for_event: the place, the reading type (or checklist) name and the time only. */
export interface ReadingPlace {
  kind: 'out_of_range' | 'missed' | 'checklist_missed';
  locationId: string;
  locationName: string;
  /** IANA zone of the location. */
  timezone: string;
  /** The reading type's name, or the checklist's. */
  subjectName: string;
  /** When it was taken (out of range), expected (missed) or due (checklist). */
  at: string;
}

export interface ReadingRecipient {
  personId: string;
  /** readings_admin or checklists_admin. */
  reason: string;
}

export interface ReadingsPort {
  /** flag_missed_readings: one event per missed slot and missed checklist run. Returns how many it sent. */
  flagMissed(limit?: number): Promise<number>;
  /** Who to tell, from the current state (nobody once a late reading covers the slot). */
  recipients(eventId: string): Promise<ReadingRecipient[]>;
  place(eventId: string): Promise<ReadingPlace | null>;
}

/** What the handlers need from the communications domain (create_notifications). */
export interface ReadingsNotifier {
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
