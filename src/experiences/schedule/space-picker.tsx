// The "Area" picker of a shift or a template line: a space of the location, or the whole location (blank).
// An archived space that is still picked stays listed under its name so a save does not clear it by accident.
export function SpacePicker({
  spaces,
  current,
  currentName,
}: {
  spaces: readonly { id: string; name: string }[];
  current: string | null;
  currentName?: string;
}) {
  if (spaces.length === 0) return null;
  const listed = !current || spaces.some((x) => x.id === current);
  return (
    <p>
      <label>
        Area{' '}
        <select name="space_id" defaultValue={current ?? ''}>
          <option value="">Whole location</option>
          {!listed && current ? (
            <option value={current}>{currentName ?? 'Archived space'}</option>
          ) : null}
          {spaces.map((x) => (
            <option key={x.id} value={x.id}>
              {x.name}
            </option>
          ))}
        </select>
      </label>
    </p>
  );
}
