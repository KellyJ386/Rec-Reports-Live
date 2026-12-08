// Plain shared pieces of the maintenance and equipment screens. Server components with no state.
// Nothing here shows a report's text outside the screen that was asked for it.
import {
  PRIORITY_OPTIONS,
  URGENCY_OPTIONS,
  WORKING_STATUS_OPTIONS,
  assetOptionLabel,
  type AssetRow,
} from '@/domains/maintenance';

/** An asset picker: "No asset" first, then the assets given (the caller leaves out retired ones). */
export function AssetSelect({
  assets,
  name = 'asset_id',
  value,
  noneLabel = 'No asset',
}: {
  assets: readonly Pick<AssetRow, 'id' | 'name' | 'tag'>[];
  name?: string;
  value?: string | null;
  noneLabel?: string;
}) {
  return (
    <select name={name} defaultValue={value ?? ''}>
      <option value="">{noneLabel}</option>
      {assets.map((a) => (
        <option key={a.id} value={a.id}>
          {assetOptionLabel(a)}
        </option>
      ))}
    </select>
  );
}

/** A person picker for the owner of a work order or a plan. */
export function PersonSelect({
  people,
  name,
  value,
  noneLabel = 'Nobody yet',
}: {
  people: readonly { id: string; name: string }[];
  name: string;
  value?: string | null;
  noneLabel?: string;
}) {
  const known = value && !people.some((p) => p.id === value);
  return (
    <select name={name} defaultValue={value ?? ''}>
      <option value="">{noneLabel}</option>
      {known ? <option value={value}>The current owner</option> : null}
      {people.map((p) => (
        <option key={p.id} value={p.id}>
          {p.name}
        </option>
      ))}
    </select>
  );
}

export function UrgencySelect({
  name = 'urgency',
  value = 'normal',
}: {
  name?: string;
  value?: string;
}) {
  return (
    <select name={name} defaultValue={value}>
      {URGENCY_OPTIONS.map((o) => (
        <option key={o.value} value={o.value}>
          {o.label}
        </option>
      ))}
    </select>
  );
}

export function PrioritySelect({
  name = 'priority',
  value = 'normal',
  blankLabel,
}: {
  name?: string;
  value?: string;
  /** Offers a blank choice (for "the request's urgency"). */
  blankLabel?: string;
}) {
  return (
    <select name={name} defaultValue={blankLabel ? '' : value}>
      {blankLabel ? <option value="">{blankLabel}</option> : null}
      {PRIORITY_OPTIONS.map((o) => (
        <option key={o.value} value={o.value}>
          {o.label}
        </option>
      ))}
    </select>
  );
}

export function StatusSelect({
  name = 'status',
  value,
  blankLabel,
}: {
  name?: string;
  value?: string;
  blankLabel?: string;
}) {
  return (
    <select name={name} defaultValue={value ?? ''}>
      {blankLabel ? <option value="">{blankLabel}</option> : null}
      {WORKING_STATUS_OPTIONS.map((o) => (
        <option key={o.value} value={o.value}>
          {o.label}
        </option>
      ))}
    </select>
  );
}
