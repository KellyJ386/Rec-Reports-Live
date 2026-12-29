// Ports of the RinkReports add-on worker (the every-5-minutes poll and the rink alert handlers).
// Production: ./supabase-ports.ts. Tests use small fakes.
import type { PollAnswer } from '../contract';
import type { RinkCallError } from '../client-core';

/** worker_rink_links_due: one link to ask about. The secret goes in a header and is never logged. */
export interface DueLink {
  linkId: string;
  rinkRef: string;
  state: string;
  sendSecret: string;
  wantCounts: boolean;
  endSessions: unknown;
}

/** worker_rink_alert_for_event: the place, kind, module and time only (never a reading or a name). */
export interface RinkAlertPlace {
  locationId: string;
  locationName: string;
  timezone: string;
  linkId: string;
  kind: string;
  module: string;
  tile: string;
  occurredAt: string;
}

export interface RinkLinkPort {
  due(limit: number): Promise<DueLink[]>;
  /** worker_rink_link_answer with RinkReports' answer, or with the error code of a failed call. */
  answer(
    linkId: string,
    result: { ok: true; data: PollAnswer } | { ok: false; error: RinkCallError },
  ): Promise<{ newAlerts: number; events: number } | null>;
  recipients(eventId: string): Promise<string[]>;
  place(eventId: string): Promise<RinkAlertPlace | null>;
  /** create_work_order_from_rink_alert: a work order when the link chose this kind; null otherwise. */
  makeWorkOrder(eventId: string): Promise<string | null>;
}

export interface RinkNotifier {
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
