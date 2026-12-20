// Public interface of the maintenance domain (equipment and maintenance: asset categories,
// assets, problem reports, work orders and preventive plans).
//
// Boundary rule (docs/ARCHITECTURE.md): this file is the only way code outside
// src/domains/maintenance may reach this domain. Never import another domain's internal files,
// only its index. ESLint enforces this (see eslint.config.mjs).
export * from './schemas';
export * from './logic';
export {
  acceptRequest,
  addWorkOrderUpdate,
  archiveAsset,
  archiveCategory,
  archivePlan,
  bookingSpaceWarnings,
  cancelWorkOrder,
  createWorkOrder,
  declineRequest,
  findProblemBySubmission,
  getAsset,
  getRequest,
  getWorkOrder,
  listAssets,
  listCategories,
  listPlans,
  listRequests,
  listWorkOrderUpdates,
  listWorkOrders,
  reportProblem,
  saveAsset,
  saveCategory,
  savePlan,
  setAssetStatus,
  updateWorkOrder,
} from './service';
export type {
  AssetFilter,
  AssetRow,
  CategoryRow,
  PlanRow,
  RequestRow,
  SpaceWarning,
  WorkOrderFilter,
  WorkOrderRow,
  WorkOrderUpdateRow,
} from './service';
// Background worker (checklist work orders, the preventive sweep, notifications). Composed in src/lib/cron.
export {
  ASSIGNED_HANDLER_NAME,
  ASSIGNED_TITLE,
  CHECKLIST_WORK_ORDER_HANDLER_NAME,
  COMPLETED_HANDLER_NAME,
  COMPLETED_TITLE,
  MAINTENANCE_EVENT_TYPES,
  REQUESTED_HANDLER_NAME,
  REQUESTED_TITLE,
  createMaintenanceHandlers,
  maintenanceLink,
  requestedTitle,
  workOrderTitle,
} from './worker/handlers';
// Photos of work orders (slice 4d).
export {
  addWorkOrderPhoto,
  listWorkOrderPhotos,
  openWorkOrderPhoto,
  removeWorkOrderPhoto,
} from './photos';
export type { WorkOrderPhoto } from './photos';

export { createMaintenancePort } from './worker/supabase-ports';
export type {
  MaintenanceNotifier,
  MaintenancePort,
  MaintenanceRecipient,
  RequestPlace,
  WorkOrderPlace,
} from './worker/types';
