// Ports of the incidents worker (notifications for incident and accident events).
// Production: ./supabase-ports.ts. Tests use small fakes.

/** worker_incident_for_event: ids, place and time only. Never a summary, a name or a detail. */
export interface ReportSnapshot {
  incidentId: string;
  kind: string;
  locationId: string;
  locationName: string;
  timezone: string;
  spaceName: string | null;
  occurredAt: string;
  status: string;
}

export interface IncidentRecipient {
  personId: string;
  reason: string;
}

export interface IncidentPort {
  /** Null: the report is gone. */
  reportForEvent(eventId: string): Promise<ReportSnapshot | null>;
  /** One row per person to tell, already filtered by the database. */
  recipients(eventId: string): Promise<IncidentRecipient[]>;
}

/** What the handlers need from the communications domain (create_notifications). */
export interface IncidentNotifier {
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
