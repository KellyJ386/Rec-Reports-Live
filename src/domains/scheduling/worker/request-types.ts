// Ports of the booking request and waitlist worker (Phase 8). Production: ./request-ports.ts.
// Tests use small fakes. Names and times only: never a title, a contact or a decline reason.
import type { PlaceAndTime } from '../requests';

export interface RequestRecipient {
  personId: string;
  /** editor (a new request) or requester (a decision). */
  reason: string;
}

/** One person to tell that a space may be free, with their own waiting window. */
export interface WaitlistRecipient extends PlaceAndTime {
  personId: string;
  entryId: string;
}

export interface RequestPort {
  /** worker_booking_request_recipients: empty once the request moved on. */
  requestRecipients(eventId: string): Promise<RequestRecipient[]>;
  /** worker_booking_request_for_event: the request's place and time. Null when there is none. */
  requestPlace(eventId: string): Promise<PlaceAndTime | null>;
  /** worker_waitlist_recipients: one row per person, in join order. */
  waitlistRecipients(eventId: string): Promise<WaitlistRecipient[]>;
}
