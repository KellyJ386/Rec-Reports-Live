// Public interface of the rink-link domain (the RinkReports add-on, ADR-0010).
//
// Boundary rule (docs/ARCHITECTURE.md): this file is the only way code outside
// src/domains/rink-link may reach this domain. ESLint enforces this (see eslint.config.mjs).
// service.ts and client.ts are server-only; swap-service.ts runs as anon (the swap route only).
export * from './contract';
export {
  anyLiveRinkLink,
  confirmRinkLink,
  endMyRinkSessions,
  endRinkLink,
  issueRinkPass,
  listRinkAlerts,
  listRinkCounts,
  listRinkLinks,
  previewRinkCode,
  rinkAddonAllowed,
  rinkLinkHealth,
  setRinkAddon,
  setRinkAlertWorkOrders,
} from './service';
export type { RinkAlertRow, RinkCountRow, RinkHealthRow, RinkLinkRow } from './service';
export { swapRinkPass } from './swap-service';
export type { SwapResult } from './swap-service';
export { createRinkClient, RINK_CALL_LIMITS } from './client-core';
export type { RinkCall, RinkCallError, RinkClient, RinkFetch } from './client-core';
export { rinkClient } from './client';

// Background worker (the poll and the rink alert handlers). Composed in src/lib/cron.
export {
  NOTIFY_CHUNK as RINK_NOTIFY_CHUNK,
  RINK_ALERT_EVENT_TYPE,
  RINK_ALERT_FALLBACK_TITLE,
  RINK_ALERT_KIND,
  RINK_ALERT_NOTIFY_HANDLER_NAME,
  RINK_ALERT_WORK_ORDER_HANDLER_NAME,
  createRinkAlertHandlers,
  pollRinkLinks,
  rinkAlertLink,
  rinkAlertNotificationTitle,
} from './worker/handlers';
export { createRinkLinkPort } from './worker/supabase-ports';
export type { DueLink, RinkAlertPlace, RinkLinkPort, RinkNotifier } from './worker/types';
