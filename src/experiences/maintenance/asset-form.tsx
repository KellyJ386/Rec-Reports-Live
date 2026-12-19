// The add / edit form of an asset. A server component: only the ActionForm wrapper has state.
import { ActionForm } from '@/experiences/admin/action-form';
import { saveAssetAction } from '@/experiences/admin/actions/equipment';
import { SpaceSelect } from '@/experiences/facility/ui';
import type { CategoryRow } from '@/domains/maintenance';

export type AssetFormValues = {
  id: string;
  name: string;
  tag: string | null;
  make: string | null;
  model: string | null;
  serial: string | null;
  installed_on: string | null;
  category_id: string;
  space_id: string | null;
};

export function AssetForm({
  locationId,
  categories,
  spaces,
  asset,
}: {
  locationId: string;
  categories: readonly CategoryRow[];
  spaces: Parameters<typeof SpaceSelect>[0]['spaces'];
  asset: AssetFormValues | null;
}) {
  return (
    <ActionForm action={saveAssetAction} submitLabel={asset ? 'Save' : 'Add'}>
      <input type="hidden" name="location_id" value={locationId} />
      {asset ? <input type="hidden" name="asset_id" value={asset.id} /> : null}
      <p>
        <label>
          Name{' '}
          <input name="name" required maxLength={200} size={40} defaultValue={asset?.name ?? ''} />
        </label>
      </p>
      <p>
        <label>
          Category{' '}
          <select name="category_id" required defaultValue={asset?.category_id ?? ''}>
            <option value="" disabled>
              Choose one
            </option>
            {categories.map((c) => (
              <option key={c.id} value={c.id}>
                {c.label}
              </option>
            ))}
          </select>
        </label>
      </p>
      <p>
        <label>
          Space <SpaceSelect spaces={spaces} value={asset?.space_id ?? ''} required={false} />
        </label>
      </p>
      <p>
        <label>
          Tag (optional, one per organization){' '}
          <input name="tag" maxLength={50} defaultValue={asset?.tag ?? ''} />
        </label>
      </p>
      <p>
        <label>
          Make <input name="make" maxLength={100} defaultValue={asset?.make ?? ''} />
        </label>{' '}
        <label>
          Model <input name="model" maxLength={100} defaultValue={asset?.model ?? ''} />
        </label>{' '}
        <label>
          Serial <input name="serial" maxLength={100} defaultValue={asset?.serial ?? ''} />
        </label>
      </p>
      <p>
        <label>
          Installed on{' '}
          <input type="date" name="installed_on" defaultValue={asset?.installed_on ?? ''} />
        </label>
      </p>
    </ActionForm>
  );
}
