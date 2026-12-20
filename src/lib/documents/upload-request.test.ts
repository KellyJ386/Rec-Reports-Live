import { describe, expect, it } from 'vitest';
import { mapDbError, TOO_FAST_ERROR, DENIED_ERROR } from '@/lib/db-errors';
import {
  FILE_MISSING,
  FILE_NAME_BAD,
  FILE_NOT_WHAT_IT_SAYS,
  FILE_TOO_BIG,
  FILE_TYPE_NOT_ALLOWED,
} from '@/domains/documents';
import {
  MAX_UPLOAD_BODY_BYTES,
  isMultipart,
  readBytesLimited,
  uploadResultKey,
  uploadResultText,
} from './upload-request';

function stream(parts: number[]): ReadableStream<Uint8Array> {
  return new ReadableStream({
    start(c) {
      for (const n of parts) c.enqueue(new Uint8Array(n));
      c.close();
    },
  });
}

describe('upload request checks', () => {
  it('reads a body up to the limit and stops past it', async () => {
    expect(await readBytesLimited(stream([3, 4]), 10)).toEqual({
      ok: true,
      bytes: new Uint8Array(7),
    });
    expect(await readBytesLimited(stream([6, 6]), 10)).toEqual({ ok: false });
    expect(await readBytesLimited(null, 10)).toEqual({ ok: true, bytes: new Uint8Array() });
    expect(MAX_UPLOAD_BODY_BYTES).toBeGreaterThan(25 * 1024 * 1024);
  });

  it('takes multipart only', () => {
    expect(isMultipart('multipart/form-data; boundary=x')).toBe(true);
    expect(isMultipart('application/json')).toBe(false);
    expect(isMultipart(null)).toBe(false);
  });

  it('turns every known refusal into a fixed key, and anything else into "failed"', () => {
    expect(uploadResultKey(FILE_MISSING)).toBe('missing');
    expect(uploadResultKey(FILE_TOO_BIG)).toBe('too_big');
    expect(uploadResultKey(FILE_TYPE_NOT_ALLOWED)).toBe('type');
    expect(uploadResultKey(FILE_NOT_WHAT_IT_SAYS)).toBe('mismatch');
    expect(uploadResultKey(FILE_NAME_BAD)).toBe('name');
    expect(uploadResultKey(DENIED_ERROR)).toBe('denied');
    expect(uploadResultKey(TOO_FAST_ERROR)).toBe('too_fast');
    expect(
      uploadResultKey(mapDbError({ code: '22023', message: 'this document is archived' })),
    ).toBe('archived');
    expect(
      uploadResultKey(
        mapDbError({
          code: '22023',
          message: 'wait for the other uploads of this document to finish',
        }),
      ),
    ).toBe('busy');
    expect(uploadResultKey('<script>')).toBe('failed');
  });

  it('shows only the fixed sentences', () => {
    expect(uploadResultText('added')).toEqual({ ok: true, text: 'File added.' });
    expect(uploadResultText('failed')?.ok).toBe(false);
    expect(uploadResultText('anything else')).toBeNull();
    expect(uploadResultText(undefined)).toBeNull();
  });
});
