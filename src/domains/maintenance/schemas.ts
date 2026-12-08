// Input validation for the maintenance domain (equipment and maintenance, Phase 5b). Mirrors the
// RPCs of supabase/migrations/20261212000100_equipment_and_maintenance.sql: same limits. The
// database stays the authority; these schemas reject bad input before it reaches an RPC. Strict
// objects: unknown keys are rejected. Messages are plain sentences that never repeat what was
// typed: a problem report, a note and a reason are staff free text.
import { z } from 'zod';
import { btrim, charLength } from '@/domains/forms';

export const ASSET_STATUSES = ['in_service', 'out_of_service', 'retired'] as const;
export type AssetStatus = (typeof ASSET_STATUSES)[number];
export const URGENCIES = ['low', 'normal', 'urgent'] as const;
export type Urgency = (typeof URGENCIES)[number];
export const PRIORITIES = ['low', 'normal', 'high', 'urgent'] as const;
export type Priority = (typeof PRIORITIES)[number];
/** The statuses a person moves a work order between (cancelled only through cancel_work_order). */
export const WORKING_STATUSES = ['open', 'in_progress', 'on_hold', 'done'] as const;
export type WorkingStatus = (typeof WORKING_STATUSES)[number];
export const WORK_ORDER_STATUSES = [...WORKING_STATUSES, 'cancelled'] as const;
export type WorkOrderStatus = (typeof WORK_ORDER_STATUSES)[number];
export const INTERVAL_UNITS = ['day', 'week', 'month'] as const;
export type IntervalUnit = (typeof INTERVAL_UNITS)[number];

export const MAX_CATEGORY_LABEL = 100;
export const MAX_ASSET_NAME = 200;
export const MAX_TAG = 50;
export const MAX_ASSET_TEXT = 100;
export const MAX_REASON = 500;
export const MAX_SUMMARY = 2000;
export const MAX_TITLE = 200;
export const MAX_DESCRIPTION = 2000;
export const MAX_NOTE = 2000;
export const MAX_PARTS = 500;
export const MAX_SORT_ORDER = 100000;
export const MAX_INTERVAL = 365;

const ID = z.guid('Reload the page and try again');
const optionalId = z.guid('Reload the page and try again').nullable().optional();

const dateOnly = z
  .string()
  .regex(/^\d{4}-\d{2}-\d{2}$/, 'That date is not valid')
  .refine((v) => {
    const ms = Date.parse(`${v}T00:00:00Z`);
    return !Number.isNaN(ms) && new Date(ms).toISOString().slice(0, 10) === v;
  }, 'That date is not valid');
const optionalDate = dateOnly.nullable().optional();

function text(min: number, max: number, message: string) {
  return z.string().refine((v) => {
    const n = charLength(btrim(v));
    return n >= min && n <= max;
  }, message);
}

/** Text that may be blank (or null) meaning none, with a top length. */
function optionalText(max: number, message: string) {
  return z
    .string()
    .nullable()
    .optional()
    .refine((v) => v == null || charLength(btrim(v)) <= max, message);
}

const urgency = z.enum(URGENCIES, 'Choose low, normal or urgent');
const priority = z.enum(PRIORITIES, 'Choose a priority');
const workingStatus = z.enum(WORKING_STATUSES, 'Choose open, in progress, on hold or done');
const TITLE_MESSAGE = 'A title needs 1 to 200 characters';
const DESCRIPTION_MESSAGE = 'A description has at most 2000 characters';

// ---- asset categories (organization scope) ----

export const categorySaveSchema = z.strictObject({
  organization_id: ID,
  label: text(1, MAX_CATEGORY_LABEL, 'A label needs 1 to 100 characters'),
  sort_order: z
    .number('The order is not valid')
    .int('The order is not valid')
    .min(0, 'The order is not valid')
    .max(MAX_SORT_ORDER, 'The order is not valid')
    .nullable()
    .optional(),
  category_id: optionalId,
});

export const categoryArchiveSchema = z.strictObject({ category_id: ID, archived: z.boolean() });

// ---- assets ----

export const assetSaveSchema = z.strictObject({
  location_id: ID,
  category_id: ID,
  name: text(1, MAX_ASSET_NAME, 'A name needs 1 to 200 characters'),
  space_id: optionalId,
  tag: optionalText(MAX_TAG, 'A tag has at most 50 characters'),
  make: optionalText(MAX_ASSET_TEXT, 'Make, model and serial have at most 100 characters each'),
  model: optionalText(MAX_ASSET_TEXT, 'Make, model and serial have at most 100 characters each'),
  serial: optionalText(MAX_ASSET_TEXT, 'Make, model and serial have at most 100 characters each'),
  installed_on: optionalDate,
  asset_id: optionalId,
});

/** set_asset_status: a reason (1 to 500 characters) goes with out of service, and only with it. */
export const assetStatusSchema = z
  .strictObject({
    asset_id: ID,
    status: z.enum(ASSET_STATUSES, 'Choose in service, out of service or retired'),
    reason: z.string().nullable().optional(),
  })
  .superRefine((v, ctx) => {
    const reason = v.reason == null ? '' : btrim(v.reason);
    if (v.status === 'out_of_service') {
      const n = charLength(reason);
      if (n < 1 || n > MAX_REASON) {
        ctx.addIssue({
          code: 'custom',
          path: ['reason'],
          message: 'Say why it is out of service (1 to 500 characters)',
        });
      }
    } else if (reason !== '') {
      ctx.addIssue({
        code: 'custom',
        path: ['reason'],
        message: 'A reason is only for out of service',
      });
    }
  });

export const assetArchiveSchema = z.strictObject({ asset_id: ID, archived: z.boolean() });

// ---- problem reports ----

export const problemReportSchema = z.strictObject({
  location_id: ID,
  summary: text(1, MAX_SUMMARY, 'Describe the problem in 1 to 2000 characters'),
  urgency,
  space_id: optionalId,
  asset_id: optionalId,
  client_submission_id: ID,
});

export const requestDeclineSchema = z.strictObject({
  request_id: ID,
  reason: text(1, MAX_REASON, 'Say why (1 to 500 characters)'),
});

/** create_work_order_from_request. A blank priority means the request's urgency. */
export const requestAcceptSchema = z.strictObject({
  request_id: ID,
  title: text(1, MAX_TITLE, TITLE_MESSAGE),
  priority: priority.nullable().optional(),
  due_on: optionalDate,
  assigned_person_id: optionalId,
  description: optionalText(MAX_DESCRIPTION, DESCRIPTION_MESSAGE),
});

// ---- work orders ----

export const workOrderCreateSchema = z.strictObject({
  location_id: ID,
  title: text(1, MAX_TITLE, TITLE_MESSAGE),
  priority,
  description: optionalText(MAX_DESCRIPTION, DESCRIPTION_MESSAGE),
  asset_id: optionalId,
  space_id: optionalId,
  due_on: optionalDate,
  assigned_person_id: optionalId,
});

/** update_work_order: a full replace of title, description, priority, due date, owner and status. */
export const workOrderUpdateSchema = z.strictObject({
  work_order_id: ID,
  title: text(1, MAX_TITLE, TITLE_MESSAGE),
  description: optionalText(MAX_DESCRIPTION, DESCRIPTION_MESSAGE),
  priority,
  due_on: optionalDate,
  assigned_person_id: optionalId,
  status: workingStatus,
});

/**
 * add_work_order_update: a note, a status and / or the parts used (at least one). The form's
 * submission id makes a double press or a retry one history row (20261212000200).
 */
export const workOrderNoteSchema = z
  .strictObject({
    work_order_id: ID,
    note: optionalText(MAX_NOTE, 'A note has at most 2000 characters'),
    status: workingStatus.nullable().optional(),
    parts_used: optionalText(MAX_PARTS, 'Parts used has at most 500 characters'),
    client_submission_id: ID,
  })
  .refine(
    (v) => btrim(v.note ?? '') !== '' || v.status != null || btrim(v.parts_used ?? '') !== '',
    { message: 'Add a note, a status or the parts used', path: ['note'] },
  );

export const workOrderCancelSchema = z.strictObject({
  work_order_id: ID,
  note: optionalText(MAX_NOTE, 'A note has at most 2000 characters'),
});

// ---- preventive plans ----

export const planSaveSchema = z.strictObject({
  asset_id: ID,
  title: text(1, MAX_TITLE, TITLE_MESSAGE),
  interval_count: z
    .number('Repeat every 1 to 365')
    .int('Repeat every 1 to 365')
    .min(1, 'Repeat every 1 to 365')
    .max(MAX_INTERVAL, 'Repeat every 1 to 365'),
  interval_unit: z.enum(INTERVAL_UNITS, 'Choose days, weeks or months'),
  next_due_on: dateOnly,
  default_assignee_person_id: optionalId,
  priority,
  plan_id: optionalId,
});

export const planArchiveSchema = z.strictObject({ plan_id: ID, archived: z.boolean() });

// ---- booking warnings ----

export const spaceWarningsSchema = z
  .strictObject({
    location_id: ID,
    space_id: ID,
    start_at: z.string().refine((v) => !Number.isNaN(Date.parse(v)), 'That time is not valid'),
    end_at: z.string().refine((v) => !Number.isNaN(Date.parse(v)), 'That time is not valid'),
  })
  .refine((v) => Date.parse(v.end_at) > Date.parse(v.start_at), {
    message: 'The end must be after the start',
    path: ['end_at'],
  });

export type CategorySave = z.infer<typeof categorySaveSchema>;
export type AssetSave = z.infer<typeof assetSaveSchema>;
export type AssetStatusChange = z.infer<typeof assetStatusSchema>;
export type ProblemReport = z.infer<typeof problemReportSchema>;
export type RequestDecline = z.infer<typeof requestDeclineSchema>;
export type RequestAccept = z.infer<typeof requestAcceptSchema>;
export type WorkOrderCreate = z.infer<typeof workOrderCreateSchema>;
export type WorkOrderUpdate = z.infer<typeof workOrderUpdateSchema>;
export type WorkOrderNote = z.infer<typeof workOrderNoteSchema>;
export type WorkOrderCancel = z.infer<typeof workOrderCancelSchema>;
export type PlanSave = z.infer<typeof planSaveSchema>;
export type SpaceWarningsQuery = z.infer<typeof spaceWarningsSchema>;
