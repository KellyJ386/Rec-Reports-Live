'use client';

// "Add a photo": pick or take a picture, and the phone turns it into a JPEG of at most 1600
// pixels on its longest side before it is sent (a phone photo is often 4 to 12 MB; this makes it
// a few hundred KB, which also drops the picture's metadata). The server checks and strips the
// file again; this is only so it fits. Nothing is kept on the phone: a photo needs a connection.
import { useActionState, useRef } from 'react';
import type { AdminFormState } from '@/experiences/admin/actions/helpers';
import { MAX_PHOTO_BYTES, PHOTO_NOT_JPEG, PHOTO_TOO_BIG } from '@/lib/photos/jpeg';

type Props = {
  action: (previous: AdminFormState, formData: FormData) => Promise<AdminFormState>;
  /** A fresh id from the server for each photo, so a retry never adds it twice. */
  submissionId: string;
  children?: React.ReactNode;
};

const MAX_SIDE = 1600;
const TARGET_BYTES = 1_800_000;

async function encode(bitmap: ImageBitmap, maxSide: number, quality: number): Promise<Blob | null> {
  const scale = Math.min(1, maxSide / Math.max(bitmap.width, bitmap.height));
  const canvas = document.createElement('canvas');
  canvas.width = Math.max(1, Math.round(bitmap.width * scale));
  canvas.height = Math.max(1, Math.round(bitmap.height * scale));
  const context = canvas.getContext('2d');
  if (!context) return null;
  context.drawImage(bitmap, 0, 0, canvas.width, canvas.height);
  return new Promise((resolve) => canvas.toBlob(resolve, 'image/jpeg', quality));
}

/** The picture as a smaller JPEG, or the original file when the browser cannot read it. */
async function shrink(file: File): Promise<Blob> {
  try {
    const bitmap = await createImageBitmap(file, { imageOrientation: 'from-image' });
    try {
      let blob = await encode(bitmap, MAX_SIDE, 0.82);
      if (blob && blob.size > TARGET_BYTES) blob = await encode(bitmap, 1200, 0.7);
      return blob ?? file;
    } finally {
      bitmap.close();
    }
  } catch {
    return file;
  }
}

export function PhotoForm({ action, submissionId, children }: Props) {
  const inputRef = useRef<HTMLInputElement>(null);
  const [state, formAction, pending] = useActionState<AdminFormState, FormData>(
    async (previous, formData) => {
      const picked = formData.get('photo');
      if (picked instanceof File && picked.size > 0) {
        const small = await shrink(picked);
        if (small.type !== 'image/jpeg') return { ok: false, message: PHOTO_NOT_JPEG };
        if (small.size > MAX_PHOTO_BYTES) return { ok: false, message: PHOTO_TOO_BIG };
        formData.set('photo', small, 'photo.jpg');
      }
      try {
        const result = await action(previous, formData);
        if (result.ok && inputRef.current) inputRef.current.value = '';
        return result;
      } catch {
        return {
          ok: false,
          message: 'The photo did not send. Check your connection and try again.',
        };
      }
    },
    {},
  );

  return (
    <form action={formAction}>
      {children}
      <input type="hidden" name="client_submission_id" value={submissionId} />
      <p>
        <label>
          Add a photo <input ref={inputRef} type="file" name="photo" accept="image/*" required />
        </label>
      </p>
      {state.message ? <p role={state.ok ? 'status' : 'alert'}>{state.message}</p> : null}
      <button type="submit" disabled={pending}>
        {pending ? 'Sending…' : 'Send photo'}
      </button>
    </form>
  );
}
