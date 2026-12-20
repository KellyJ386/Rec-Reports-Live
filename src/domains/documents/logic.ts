// Pure rules of the documents domain (slice 7c), unit tested. They mirror the database
// (migration 20261222000300): the same file types, the same 25 MB limit. The database checks again
// at finish (size, type and eTag of the stored file), so these only give a plain answer sooner.
import { daysBetween, expiresLabel, expiryTone } from '@/lib/expiry-text';

/** 25 MB, the same as private.max_document_bytes() and the bucket's file_size_limit. */
export const MAX_DOCUMENT_BYTES = 26_214_400;
export const MAX_DOCUMENT_VERSIONS = 200;

export type DocumentFileKind = 'pdf' | 'ole' | 'zip' | 'text' | 'png' | 'jpeg';

/** The allowed types, by extension (private.document_file_types()). */
export const DOCUMENT_FILE_TYPES: Record<
  string,
  { mime: string; kind: DocumentFileKind; label: string }
> = {
  pdf: { mime: 'application/pdf', kind: 'pdf', label: 'PDF' },
  doc: { mime: 'application/msword', kind: 'ole', label: 'Word' },
  docx: {
    mime: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    kind: 'zip',
    label: 'Word',
  },
  xls: { mime: 'application/vnd.ms-excel', kind: 'ole', label: 'Excel' },
  xlsx: {
    mime: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    kind: 'zip',
    label: 'Excel',
  },
  ppt: { mime: 'application/vnd.ms-powerpoint', kind: 'ole', label: 'PowerPoint' },
  pptx: {
    mime: 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    kind: 'zip',
    label: 'PowerPoint',
  },
  txt: { mime: 'text/plain', kind: 'text', label: 'Text' },
  csv: { mime: 'text/csv', kind: 'text', label: 'CSV' },
  png: { mime: 'image/png', kind: 'png', label: 'Picture' },
  jpg: { mime: 'image/jpeg', kind: 'jpeg', label: 'Picture' },
  jpeg: { mime: 'image/jpeg', kind: 'jpeg', label: 'Picture' },
};

/** The accept attribute of the file input. */
export const DOCUMENT_ACCEPT = Object.keys(DOCUMENT_FILE_TYPES)
  .map((ext) => `.${ext}`)
  .join(',');

export const FILE_MISSING = 'Choose a file.';
export const FILE_TOO_BIG = 'A file is at most 25 MB.';
export const FILE_TYPE_NOT_ALLOWED =
  'That file type is not allowed. Use PDF, Word, Excel, PowerPoint, text, CSV, PNG or JPEG.';
export const FILE_NOT_WHAT_IT_SAYS = 'That file is not what its name says. Check it and try again.';
export const FILE_NAME_BAD = 'Rename the file (1 to 200 characters) and try again.';

/** The extension of a file name, lower case, or ''. */
export function extensionOf(fileName: string): string {
  const m = /\.([A-Za-z0-9]{1,8})$/.exec(fileName.trim());
  return m ? m[1]!.toLowerCase() : '';
}

/** A file name the database accepts: no folders, no control characters, 1 to 200 characters. */
export function cleanFileName(raw: string): string | null {
  // Browsers send the base name; some older ones a full path.
  const base = raw.split(/[\\/]/).pop() ?? '';
  const name = base.replace(/[\u0000-\u001f\u007f]/g, '').trim();
  if (name.length < 1 || name.length > 200) return null;
  return name;
}

function startsWith(bytes: Uint8Array, sig: number[]): boolean {
  if (bytes.length < sig.length) return false;
  return sig.every((b, i) => bytes[i] === b);
}

/** Does the start of the file match its kind? Text: no NUL byte in the first 8 KB. */
export function matchesKind(bytes: Uint8Array, kind: DocumentFileKind): boolean {
  switch (kind) {
    case 'pdf':
      return startsWith(bytes, [0x25, 0x50, 0x44, 0x46, 0x2d]); // %PDF-
    case 'ole':
      return startsWith(bytes, [0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1]);
    case 'zip':
      return startsWith(bytes, [0x50, 0x4b, 0x03, 0x04]);
    case 'png':
      return startsWith(bytes, [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
    case 'jpeg':
      return startsWith(bytes, [0xff, 0xd8, 0xff]);
    case 'text': {
      if (bytes.length === 0) return false;
      const head = bytes.subarray(0, 8192);
      return !head.includes(0);
    }
  }
}

export type CheckedFile = { fileName: string; mimeType: string; byteSize: number };

/**
 * Check a file before it is reserved: its name, its type (by extension, never the browser's guess),
 * its size, and that its first bytes match the type.
 */
export function checkDocumentFile(
  rawName: string,
  bytes: Uint8Array,
): { ok: true; data: CheckedFile } | { ok: false; message: string } {
  if (bytes.length === 0) return { ok: false, message: FILE_MISSING };
  if (bytes.length > MAX_DOCUMENT_BYTES) return { ok: false, message: FILE_TOO_BIG };
  const fileName = cleanFileName(rawName);
  if (!fileName) return { ok: false, message: FILE_NAME_BAD };
  const type = DOCUMENT_FILE_TYPES[extensionOf(fileName)];
  if (!type) return { ok: false, message: FILE_TYPE_NOT_ALLOWED };
  if (!matchesKind(bytes, type.kind)) return { ok: false, message: FILE_NOT_WHAT_IT_SAYS };
  return { ok: true, data: { fileName, mimeType: type.mime, byteSize: bytes.length } };
}

/** "PDF", "Word", ... for a stored mime type. */
export function fileTypeLabel(mimeType: string): string {
  for (const t of Object.values(DOCUMENT_FILE_TYPES)) if (t.mime === mimeType) return t.label;
  return 'File';
}

/** "2.4 MB", "830 KB", "120 bytes". */
export function fileSizeText(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes < 0) return '';
  if (bytes < 1024) return `${bytes} bytes`;
  if (bytes < 1024 * 1024) return `${Math.round(bytes / 1024)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

export const AUDIENCES = ['everyone', 'admins'] as const;
export type DocumentAudience = (typeof AUDIENCES)[number];

export function audienceLabel(audience: string): string {
  return audience === 'admins' ? 'Admins only' : 'Everyone';
}

/** The expiry of a document as a line and a tone, from today's local date. */
export function documentExpiry(
  expiresOn: string | null,
  today: string,
): { text: string; tone: 'expired' | 'soon' | 'later' | 'none' } {
  if (!expiresOn) return { text: 'Does not expire', tone: 'none' };
  const days = daysBetween(today, expiresOn);
  if (days === null) return { text: '', tone: 'none' };
  return { text: expiresLabel(days), tone: expiryTone(days) };
}

/** A safe Content-Disposition for a download: ASCII fallback plus the UTF-8 name. */
export function contentDisposition(fileName: string, inline: boolean): string {
  const ascii = fileName.replace(/[^\x20-\x7e]/g, '_').replace(/["\\]/g, '_');
  const encoded = encodeURIComponent(fileName).replace(
    /['()*]/g,
    (c) => `%${c.charCodeAt(0).toString(16).toUpperCase()}`,
  );
  return `${inline ? 'inline' : 'attachment'}; filename="${ascii}"; filename*=UTF-8''${encoded}`;
}

/**
 * Shown in the browser: pictures only (in a CSP sandbox). Everything else downloads, PDFs included,
 * the same as the incident PDF: an uploaded PDF or Office file may hold scripts or macros, and a
 * download keeps them out of this site's pages.
 */
export function opensInline(mimeType: string): boolean {
  return mimeType === 'image/png' || mimeType === 'image/jpeg';
}
