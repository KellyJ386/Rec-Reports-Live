// JPEG checks and metadata stripping for uploaded photos. Pure: no I/O, so it is unit tested.
//
// Every photo is a JPEG (the phone turns any picture into one before it sends it). The server
// still checks the bytes itself and removes every metadata segment before the file is stored:
// EXIF (camera, time and GPS position), XMP, ICC profiles, comments and maker notes. A photo of an
// accident or a minor must never carry where it was taken.

/** At most this many bytes per photo (2 MiB), as the database and the Storage buckets say. */
export const MAX_PHOTO_BYTES = 2 * 1024 * 1024;
/** At most this many photos per report and per work order. */
export const MAX_PHOTOS_PER_ITEM = 10;

const SOI = 0xd8;
const EOI = 0xd9;
const SOS = 0xda;

/** Starts with the JPEG start-of-image marker and a segment marker. */
export function isJpeg(bytes: Uint8Array): boolean {
  return bytes.length > 4 && bytes[0] === 0xff && bytes[1] === SOI && bytes[2] === 0xff;
}

/** Markers that carry metadata only: APP1..APP15 and COM. APP0 (JFIF) is kept. */
function isMetadataMarker(marker: number): boolean {
  return (marker >= 0xe1 && marker <= 0xef) || marker === 0xfe;
}

/** Markers that stand alone (no length): TEM and RST0..RST7. */
function isStandalone(marker: number): boolean {
  return marker === 0x01 || (marker >= 0xd0 && marker <= 0xd7);
}

/**
 * The same image without its metadata segments, or null when the bytes are not a well-formed
 * JPEG (a broken length, no image data). Everything from the start of scan on is copied as is.
 */
export function stripJpegMetadata(bytes: Uint8Array): Uint8Array | null {
  if (!isJpeg(bytes)) return null;
  const at = (k: number): number => bytes[k] ?? -1;
  const out: Uint8Array[] = [bytes.subarray(0, 2)];
  let i = 2;
  while (i < bytes.length) {
    if (at(i) !== 0xff) return null;
    // Fill bytes: any number of 0xFF before a marker.
    let m = i + 1;
    while (m < bytes.length && at(m) === 0xff) m++;
    if (m >= bytes.length) return null;
    const marker = at(m);
    if (marker === EOI) return null; // an image with no scan
    if (isStandalone(marker)) {
      out.push(bytes.subarray(i, m + 1));
      i = m + 1;
      continue;
    }
    if (m + 2 >= bytes.length) return null;
    const length = (at(m + 1) << 8) | at(m + 2);
    if (length < 2) return null;
    const end = m + 1 + length;
    if (end > bytes.length) return null;
    if (marker === SOS) {
      out.push(bytes.subarray(i)); // the scan and everything after it
      return concat(out);
    }
    if (!isMetadataMarker(marker)) out.push(bytes.subarray(i, end));
    i = end;
  }
  return null;
}

function concat(parts: Uint8Array[]): Uint8Array {
  const total = parts.reduce((n, p) => n + p.length, 0);
  const result = new Uint8Array(total);
  let at = 0;
  for (const p of parts) {
    result.set(p, at);
    at += p.length;
  }
  return result;
}

export type PhotoCheck = { ok: true; bytes: Uint8Array } | { ok: false; message: string };

export const PHOTO_MISSING = 'Choose a photo.';
export const PHOTO_TOO_BIG = 'The photo is too big. Try a smaller one.';
export const PHOTO_NOT_JPEG = 'That file is not a photo we can use. Take or choose a photo.';

/** Check an uploaded file's bytes and strip its metadata, ready to store. */
export function preparePhoto(bytes: Uint8Array): PhotoCheck {
  if (bytes.length === 0) return { ok: false, message: PHOTO_MISSING };
  if (bytes.length > MAX_PHOTO_BYTES) return { ok: false, message: PHOTO_TOO_BIG };
  const clean = stripJpegMetadata(bytes);
  if (!clean) return { ok: false, message: PHOTO_NOT_JPEG };
  return { ok: true, bytes: clean };
}
