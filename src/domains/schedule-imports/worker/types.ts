// Ports of the schedule import worker (the failure alert). Production: ./supabase-ports.ts.
// Tests use small fakes.

/** worker_import_alert_for_event: names only, never the link, the error or a count. */
export interface ImportAlertPlace {
  sourceId: string;
  locationId: string;
  locationName: string;
  sourceName: string;
}

export interface ImportAlertRecipient {
  personId: string;
  /** facility_admin. */
  reason: string;
}

export interface ImportAlertPort {
  /** The facility_schedule admins of the source's location (empty once the source works again). */
  recipients(eventId: string): Promise<ImportAlertRecipient[]>;
  place(eventId: string): Promise<ImportAlertPlace | null>;
}

/** What the handler needs from the communications domain (create_notifications). */
export interface ImportAlertNotifier {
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
