// The Photos section of a work order page (its owner's page and the admin page). Server component.
import { PhotoForm } from '@/experiences/photos/photo-form';
import { PhotoGrid } from '@/experiences/photos/photo-grid';
import { newSubmissionId } from '@/experiences/checklists/ids';
import { ErrorMessage } from '@/experiences/admin/ui';
import { addWorkOrderPhotoAction, removeWorkOrderPhotoAction } from './photo-actions';
import { listWorkOrderPhotos } from '@/domains/maintenance';
import { MAX_PHOTOS_PER_ITEM } from '@/lib/photos/jpeg';

type Props = {
  orgId: string;
  workOrderId: string;
  status: string;
  /** A maintenance admin's page: may remove photos. */
  admin: boolean;
};

export async function WorkOrderPhotos({ orgId, workOrderId, status, admin }: Props) {
  const photos = await listWorkOrderPhotos(orgId, workOrderId);
  const list = photos.ok ? photos.data : [];
  const cancelled = status === 'cancelled';
  const canAdd = !cancelled && list.length < MAX_PHOTOS_PER_ITEM;
  return (
    <section aria-label="Photos">
      <h2>Photos</h2>
      {!photos.ok ? <ErrorMessage message={photos.message} /> : null}
      <PhotoGrid
        photos={list}
        basePath="/app/maintenance/photos"
        remove={admin ? removeWorkOrderPhotoAction : undefined}
        removeFields={{ work_order_id: workOrderId }}
      />
      {!cancelled && !canAdd ? (
        <p>This work order has {MAX_PHOTOS_PER_ITEM} photos, the most it can have.</p>
      ) : null}
      {canAdd ? (
        <PhotoForm action={addWorkOrderPhotoAction} submissionId={newSubmissionId()}>
          <input type="hidden" name="work_order_id" value={workOrderId} />
        </PhotoForm>
      ) : null}
    </section>
  );
}
