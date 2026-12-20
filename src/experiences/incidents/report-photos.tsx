// The Photos section of a report page. Server component.
//   reporter of an incident   sees the photos and may add more
//   reporter of an accident   may add photos, and sees only how many they sent (accident photos
//                             are Restricted: only accident admins see them)
//   admin                     sees the photos, adds and removes them (an accident photo: every
//                             view is recorded in the audit log)
import { PhotoForm } from '@/experiences/photos/photo-form';
import { PhotoGrid } from '@/experiences/photos/photo-grid';
import { newSubmissionId } from '@/experiences/checklists/ids';
import { ErrorMessage } from '@/experiences/admin/ui';
import { addReportPhotoAction, removeReportPhotoAction } from './photo-actions';
import { listReportPhotos } from '@/domains/incidents';
import { MAX_PHOTOS_PER_ITEM } from '@/lib/photos/jpeg';

type Props = {
  orgId: string;
  incidentId: string;
  kind: 'incident' | 'accident' | string;
  status: string;
  /** The report page of an admin of this kind (incidents admin or accidents admin). */
  admin: boolean;
};

export async function ReportPhotos({ orgId, incidentId, kind, status, admin }: Props) {
  const photos = await listReportPhotos(orgId, incidentId);
  const list = photos.ok ? photos.data : [];
  const canAdd = status !== 'archived' && list.length < MAX_PHOTOS_PER_ITEM;
  const hiddenFromMe = kind === 'accident' && !admin;
  return (
    <section aria-label="Photos">
      <h2>Photos</h2>
      {!photos.ok ? <ErrorMessage message={photos.message} /> : null}
      {hiddenFromMe ? (
        <p>
          {list.length === 0
            ? 'You have not sent a photo.'
            : `You sent ${list.length === 1 ? '1 photo' : `${list.length} photos`}.`}{' '}
          Only accident admins can see accident photos.
        </p>
      ) : (
        <>
          {kind === 'accident' ? (
            <p>Private. Each time a photo is opened, it is recorded.</p>
          ) : null}
          <PhotoGrid
            photos={list}
            basePath="/app/incidents/photos"
            remove={admin ? removeReportPhotoAction : undefined}
            removeFields={{ incident_id: incidentId }}
          />
        </>
      )}
      {status === 'archived' ? <p>This report is archived, so no photo can be added.</p> : null}
      {status !== 'archived' && !canAdd ? (
        <p>This report has {MAX_PHOTOS_PER_ITEM} photos, the most it can have.</p>
      ) : null}
      {canAdd ? (
        <PhotoForm action={addReportPhotoAction} submissionId={newSubmissionId()}>
          <input type="hidden" name="incident_id" value={incidentId} />
        </PhotoForm>
      ) : null}
    </section>
  );
}
