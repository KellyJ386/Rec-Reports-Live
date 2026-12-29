// Forms domain services: form templates and their versions. Reads go through the caller's
// session client, so RLS decides what is visible, and are paged (PostgREST stops at 1000
// rows). Every change is a database RPC. Field definitions are form structure, not answers;
// answers never pass through this file.
import { createClient } from '@/lib/supabase/server';
import type { Tables } from '@/lib/supabase/database.types';
import { failure, ok, type DbErrorLike, type Result } from '@/lib/db-errors';
import { fetchAllRows } from '@/lib/paging';
import {
  formFieldsSchema,
  type FormDraftSave,
  type FormField,
  type FormPush,
  type FormPushRow,
  type FormTemplateSave,
  type StarterApply,
} from './schemas';

export type FormTemplateRow = Pick<
  Tables<'form_templates'>,
  'id' | 'organization_id' | 'location_id' | 'kind' | 'name' | 'archived_at' | 'starter_key'
>;
export type FormVersionRow = Pick<
  Tables<'form_template_versions'>,
  'id' | 'template_id' | 'version' | 'status' | 'published_at'
> & { fields: FormField[] };

/** A version with the name and kind of its form (what a run or report needs to show). */
export type FormVersionSummary = FormVersionRow & { template_name: string; template_kind: string };

const TEMPLATE_COLUMNS = 'id, organization_id, location_id, kind, name, archived_at, starter_key';
const VERSION_COLUMNS = 'id, template_id, version, status, published_at, fields';

function done<T>(error: DbErrorLike | null, data: T): Result<T> {
  return error ? failure(error) : ok(data);
}

/** Fields come back as stored JSON; a value that does not parse is shown as no fields. */
function toFields(value: unknown): FormField[] {
  if (Array.isArray(value) && value.length === 0) return [];
  const parsed = formFieldsSchema.safeParse(value);
  return parsed.success ? parsed.data : [];
}

function toVersion(row: {
  id: string;
  template_id: string;
  version: number;
  status: string;
  published_at: string | null;
  fields: unknown;
}): FormVersionRow {
  return { ...row, fields: toFields(row.fields) };
}

/**
 * Forms the caller may read. `locationId` narrows to the forms at that location plus the
 * organization-wide ones. Names sort case-insensitively enough for a short list.
 */
export async function listFormTemplates(
  orgId: string,
  opts: { kind?: string; locationId?: string | null; includeArchived?: boolean } = {},
): Promise<Result<FormTemplateRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<FormTemplateRow>((from, to) => {
    let q = supabase.from('form_templates').select(TEMPLATE_COLUMNS).eq('organization_id', orgId);
    if (opts.kind) q = q.eq('kind', opts.kind);
    if (opts.locationId) q = q.or(`location_id.eq.${opts.locationId},location_id.is.null`);
    if (!opts.includeArchived) q = q.is('archived_at', null);
    return q.order('name').order('id').range(from, to);
  });
}

export async function getFormTemplate(
  orgId: string,
  id: string,
): Promise<Result<FormTemplateRow | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('form_templates')
    .select(TEMPLATE_COLUMNS)
    .eq('organization_id', orgId)
    .eq('id', id)
    .maybeSingle();
  return done(error, data);
}

/** Every version of a form, newest first (the draft, when there is one, comes first). */
export async function listFormVersions(
  orgId: string,
  templateId: string,
): Promise<Result<FormVersionRow[]>> {
  const supabase = await createClient();
  const rows = await fetchAllRows<Parameters<typeof toVersion>[0]>((from, to) =>
    supabase
      .from('form_template_versions')
      .select(VERSION_COLUMNS)
      .eq('organization_id', orgId)
      .eq('template_id', templateId)
      .order('version', { ascending: false })
      .range(from, to),
  );
  return rows.ok ? ok(rows.data.map(toVersion)) : rows;
}

/** Versions by id, with the form's name, for the screens that show a run or a report. */
export async function getFormVersionsByIds(
  orgId: string,
  ids: readonly string[],
): Promise<Result<FormVersionSummary[]>> {
  const unique = [...new Set(ids)].slice(0, 200);
  if (unique.length === 0) return ok([]);
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('form_template_versions')
    .select(`${VERSION_COLUMNS}, form_templates(name, kind)`)
    .eq('organization_id', orgId)
    .in('id', unique);
  if (error) return failure(error);
  return ok(
    (data ?? []).map((row) => {
      const { form_templates: template, ...rest } = row as typeof row & {
        form_templates: { name: string; kind: string } | null;
      };
      return {
        ...toVersion(rest),
        template_name: template?.name ?? 'A form',
        template_kind: template?.kind ?? 'checklist',
      };
    }),
  );
}

/** The newest published version of each form, by form id. */
export async function getLatestPublishedVersions(
  orgId: string,
  templateIds: readonly string[],
): Promise<Result<Map<string, FormVersionRow>>> {
  const unique = [...new Set(templateIds)].slice(0, 200);
  if (unique.length === 0) return ok(new Map());
  const supabase = await createClient();
  const rows = await fetchAllRows<Parameters<typeof toVersion>[0]>((from, to) =>
    supabase
      .from('form_template_versions')
      .select(VERSION_COLUMNS)
      .eq('organization_id', orgId)
      .eq('status', 'published')
      .in('template_id', unique)
      .order('version', { ascending: false })
      .order('id')
      .range(from, to),
  );
  if (!rows.ok) return rows;
  const latest = new Map<string, FormVersionRow>();
  for (const row of rows.data) {
    if (!latest.has(row.template_id)) latest.set(row.template_id, toVersion(row));
  }
  return ok(latest);
}

export async function saveFormTemplate(
  input: FormTemplateSave,
  templateId: string | null = null,
): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('save_form_template', {
    p_organization_id: input.organization_id,
    p_location_id: input.location_id,
    p_kind: input.kind,
    p_name: input.name,
    p_template_id: templateId,
  });
  return done(error, data as string);
}

export async function saveFormDraft(input: FormDraftSave): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('save_form_draft', {
    p_template_id: input.template_id,
    p_fields: input.fields,
  });
  return done(error, data as string);
}

export async function publishFormDraft(templateId: string): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('publish_form_draft', { p_template_id: templateId });
  return done(error, data as string);
}

export async function archiveFormTemplate(
  templateId: string,
  archived: boolean,
): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('archive_form_template', {
    p_template_id: templateId,
    p_archived: archived,
  });
  return done(error, null);
}

/**
 * Adds starter checklists to a location as DRAFTS (nothing is published). A key already applied
 * at the location is skipped, so a repeat is safe. Returns the ids of the forms this call made.
 */
export async function applyStarterChecklists(input: StarterApply): Promise<Result<string[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('apply_starter_checklists', {
    p_location_id: input.location_id,
    p_keys: input.keys,
  });
  return done(error, (data ?? []) as string[]);
}

// ---- push to other locations (20261227000300) ----

/**
 * The preview (`expect` null) or the push. The push sends back the stamp of each location's preview
 * line; the database refuses it when the source or that location changed since.
 */
export async function pushForm(
  input: FormPush,
  expect: Record<string, string> | null,
): Promise<Result<FormPushRow[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('push_form', {
    p_template_id: input.template_id,
    p_location_ids: input.location_ids,
    p_apply: expect !== null,
    p_expect: expect,
    p_publish: input.publish,
    p_schedule: input.schedule,
  });
  return done(error, (data ?? []) as FormPushRow[]);
}
