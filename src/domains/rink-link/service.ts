import 'server-only';
// The RinkReports add-on as the signed-in person sees it (ADR-0010). Reads go through RLS; every
// change is one RPC. Pairing talks to RinkReports through the pinned client: the address comes only
// from RINKREPORTS_URL, never from what a person types. Secrets and passes are never logged.
import { randomUUID } from 'node:crypto';
import { createClient } from '@/lib/supabase/server';
import { fail, failure, ok, type Result } from '@/lib/db-errors';
import { RINK_LINK_ERROR_TEXT, RINK_TILES, pairingCodeSchema, type RinkTile } from './contract';
import { newRinkSecret, rinkClient } from './client';

export type RinkLinkRow = {
  id: string;
  location_id: string;
  state: 'pending' | 'active' | 'ended';
  rink_name: string;
  linked_at: string;
  rink_confirmed_at: string | null;
  work_order_kinds: string[];
  ended_at: string | null;
  ended_reason: string | null;
};

export type RinkCountRow = {
  link_id: string;
  module: RinkTile;
  needs_attention: number;
  missed_logs: number;
};

export type RinkAlertRow = {
  id: string;
  link_id: string;
  location_id: string;
  kind: string;
  module: string;
  tile: string;
  occurred_at: string;
  events_capped: boolean;
};

export type RinkHealthRow = {
  link_id: string;
  last_answer_at: string | null;
  last_error: string | null;
  last_error_at: string | null;
  counts_as_of: string | null;
};

const LINK_COLUMNS =
  'id, location_id, state, rink_name, created_at, rink_confirmed_at, work_order_kinds, ended_at, ended_reason';

type RawLink = Omit<RinkLinkRow, 'linked_at'> & { created_at: string };
const toLink = (r: RawLink): RinkLinkRow => {
  const { created_at, ...rest } = r;
  return { ...rest, linked_at: created_at };
};

/** Whether the add-on is allowed for the organization (false when there is no row). */
export async function rinkAddonAllowed(orgId: string): Promise<Result<boolean>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('rink_addon_grants')
    .select('allowed')
    .eq('organization_id', orgId)
    .maybeSingle();
  return error ? failure(error) : ok(data?.allowed === true);
}

/** Whether the person can see any active link (RLS: add-on allowed and rink_modules view there). */
export async function anyLiveRinkLink(orgId: string): Promise<Result<boolean>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('rink_links')
    .select('id')
    .eq('organization_id', orgId)
    .eq('state', 'active')
    .limit(1);
  return error ? failure(error) : ok((data ?? []).length > 0);
}

/** Live links (pending and active) the person can see, newest first; ended ones only when asked. */
export async function listRinkLinks(
  orgId: string,
  opts: { includeEnded?: boolean; locationId?: string } = {},
): Promise<Result<RinkLinkRow[]>> {
  const supabase = await createClient();
  let q = supabase
    .from('rink_links')
    .select(LINK_COLUMNS)
    .eq('organization_id', orgId)
    .order('created_at', { ascending: false })
    .limit(200);
  if (!opts.includeEnded) q = q.in('state', ['pending', 'active']);
  if (opts.locationId) q = q.eq('location_id', opts.locationId);
  const { data, error } = await q;
  return error ? failure(error) : ok(((data ?? []) as RawLink[]).map(toLink));
}

export async function listRinkCounts(
  orgId: string,
  linkIds: string[],
): Promise<Result<RinkCountRow[]>> {
  if (linkIds.length === 0) return ok([]);
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('rink_link_counts')
    .select('link_id, module, needs_attention, missed_logs')
    .eq('organization_id', orgId)
    .in('link_id', linkIds);
  if (error) return failure(error);
  return ok(
    ((data ?? []) as RinkCountRow[]).filter((r) =>
      (RINK_TILES as readonly string[]).includes(r.module),
    ),
  );
}

export async function listRinkAlerts(
  orgId: string,
  linkIds: string[],
  limit = 20,
): Promise<Result<RinkAlertRow[]>> {
  if (linkIds.length === 0) return ok([]);
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('rink_alerts')
    .select('id, link_id, location_id, kind, module, tile, occurred_at, events_capped')
    .eq('organization_id', orgId)
    .in('link_id', linkIds)
    .order('occurred_at', { ascending: false })
    .limit(Math.min(Math.max(limit, 1), 100));
  return error ? failure(error) : ok((data ?? []) as RinkAlertRow[]);
}

/** When RinkReports last answered, per link (rink_modules admins and platform admins). */
export async function rinkLinkHealth(orgId: string): Promise<Result<RinkHealthRow[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('rink_link_health', { p_organization_id: orgId });
  return error ? failure(error) : ok((data ?? []) as RinkHealthRow[]);
}

/** Platform admins only: allow or withdraw the add-on. Withdrawing ends every link at once. */
export async function setRinkAddon(orgId: string, allowed: boolean): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('set_rink_addon', {
    p_organization_id: orgId,
    p_allowed: allowed,
  });
  return error ? failure(error) : ok(null);
}

/** Step 1 of linking: the rink's name for a code, so the admin can check it is the right rink. */
export async function previewRinkCode(
  rawCode: string,
): Promise<Result<{ code: string; rinkName: string }>> {
  const code = pairingCodeSchema.safeParse(rawCode);
  if (!code.success) return fail('Enter the code from RinkReports.');
  const answer = await rinkClient().preview(code.data);
  if (!answer.ok)
    return fail(RINK_LINK_ERROR_TEXT[answer.error] ?? 'RinkReports could not be reached.');
  return ok({ code: code.data, rinkName: answer.data.rink_name });
}

/**
 * Step 2: claim the code at RinkReports and keep the link here, waiting for a RinkReports manager
 * to confirm. The checks run first (can_link_rink) so a refused link never claims a code.
 */
export async function confirmRinkLink(input: {
  locationId: string;
  code: string;
  organizationName: string;
  locationName: string;
}): Promise<Result<{ linkId: string; rinkName: string }>> {
  const code = pairingCodeSchema.safeParse(input.code);
  if (!code.success) return fail('Enter the code from RinkReports.');
  const supabase = await createClient();
  const can = await supabase.rpc('can_link_rink', { p_location_id: input.locationId });
  if (can.error) return failure(can.error);
  if (can.data !== true) {
    return fail(
      'You cannot link this location. The add-on must be on, RinkReports turned on here, no rink linked yet, and you need two-step sign-in.',
    );
  }
  const linkId = randomUUID();
  const sendSecret = newRinkSecret();
  const claim = await rinkClient().claim({
    code: code.data,
    linkId,
    sendSecret,
    organizationName: input.organizationName,
    locationName: input.locationName,
  });
  if (!claim.ok)
    return fail(RINK_LINK_ERROR_TEXT[claim.error] ?? 'RinkReports could not be reached.');
  const { error } = await supabase.rpc('start_rink_link', {
    p_link_id: linkId,
    p_location_id: input.locationId,
    p_rink_ref: claim.data.rink_ref,
    p_rink_name: claim.data.rink_name,
    p_send_secret: sendSecret,
    p_check_secret: claim.data.rink_secret,
  });
  if (error) return failure(error);
  return ok({ linkId, rinkName: claim.data.rink_name });
}

export async function endRinkLink(linkId: string): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('end_rink_link', { p_link_id: linkId });
  return error ? failure(error) : ok(null);
}

export async function setRinkAlertWorkOrders(
  linkId: string,
  kinds: string[],
): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('set_rink_alert_work_orders', {
    p_link_id: linkId,
    p_kinds: kinds,
  });
  return error ? failure(error) : ok(null);
}

/** A one-time pass for one tile (60 seconds). Never logged; it goes straight into a redirect. */
export async function issueRinkPass(
  linkId: string,
  tile: RinkTile,
  nonce: string,
): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('issue_rink_pass', {
    p_link_id: linkId,
    p_tile: tile,
    p_nonce: nonce,
  });
  return error ? failure(error) : ok(data as string);
}

/** On sign-out: RinkReports is told (on the next poll) to end this person's rink sessions. */
export async function endMyRinkSessions(): Promise<void> {
  try {
    const supabase = await createClient();
    const { error } = await supabase.rpc('end_my_rink_sessions');
    if (error) console.error('end_my_rink_sessions failed', error.code ?? '');
  } catch {
    console.error('end_my_rink_sessions failed');
  }
}
