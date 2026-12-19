// Ports of the maintenance worker (the checklist work order, the preventive sweep and the
// notifications). Production: ./supabase-ports.ts. Tests use small fakes.

/** worker_maintenance_request_for_event: names only, never the summary or the reporter. */
export interface RequestPlace {
  requestId: string;
  locationId: string;
  locationName: string;
  /** IANA zone of the location. */
  timezone: string;
  spaceName: string | null;
  assetName: string | null;
  urgency: string;
  status: string;
}

/** worker_work_order_for_event: the title and names, never a description, note or person. */
export interface WorkOrderPlace {
  workOrderId: string;
  locationId: string;
  locationName: string;
  timezone: string;
  title: string;
  priority: string;
  status: string;
  dueOn: string | null;
  source: string;
  spaceName: string | null;
  assetName: string | null;
}

export interface MaintenanceRecipient {
  personId: string;
  /** maintenance_admin, assignee or requester. */
  reason: string;
}

export interface MaintenancePort {
  /** checklist.item_failed_maintenance: one work order per run and item. Returns its id, or null. */
  createFromChecklist(eventId: string): Promise<string | null>;
  /** The maintenance admins to tell about an urgent request (empty for any other). */
  requestRecipients(eventId: string): Promise<MaintenanceRecipient[]>;
  request(eventId: string): Promise<RequestPlace | null>;
  /** The owner (work_order.assigned) or the requester (work_order.completed). */
  workOrderRecipients(eventId: string): Promise<MaintenanceRecipient[]>;
  workOrder(eventId: string): Promise<WorkOrderPlace | null>;
  /** open_preventive_work_orders: one work order per plan and due date. Returns how many it opened. */
  openPreventive(limit?: number): Promise<number>;
  /**
   * open_missed_checklist_work_orders: the work orders of flagged failed checklist items that an
   * hourly cap held back (completed runs of the last 48 hours). Returns how many it opened.
   */
  openMissedChecklist(limit?: number): Promise<number>;
}

/** What the handlers need from the communications domain (create_notifications). */
export interface MaintenanceNotifier {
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
