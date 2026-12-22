import { describe, expect, it } from 'vitest';
import {
  FILE_MISSING,
  FILE_NAME_BAD,
  FILE_NOT_WHAT_IT_SAYS,
  FILE_TOO_BIG,
  FILE_TYPE_NOT_ALLOWED,
  MAX_DOCUMENT_BYTES,
  audienceLabel,
  checkDocumentFile,
  cleanFileName,
  contentDisposition,
  documentExpiry,
  extensionOf,
  fileSizeText,
  fileTypeLabel,
  opensInline,
} from './logic';

const PDF = new Uint8Array([0x25, 0x50, 0x44, 0x46, 0x2d, 0x31, 0x2e, 0x37]);
const ZIP = new Uint8Array([0x50, 0x4b, 0x03, 0x04, 0, 0]);
const OLE = new Uint8Array([0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1, 0]);
const PNG = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0]);
const JPG = new Uint8Array([0xff, 0xd8, 0xff, 0xe0]);
const TEXT = new TextEncoder().encode('name,expires\nPermit,2027-01-01\n');

describe('checkDocumentFile', () => {
  it('takes the type from the extension and checks the first bytes', () => {
    expect(checkDocumentFile('Permit.PDF', PDF)).toEqual({
      ok: true,
      data: { fileName: 'Permit.PDF', mimeType: 'application/pdf', byteSize: PDF.length },
    });
    expect(checkDocumentFile('plan.docx', ZIP).ok).toBe(true);
    expect(checkDocumentFile('old.xls', OLE).ok).toBe(true);
    expect(checkDocumentFile('map.png', PNG).ok).toBe(true);
    expect(checkDocumentFile('photo.jpeg', JPG)).toMatchObject({
      data: { mimeType: 'image/jpeg' },
    });
    expect(checkDocumentFile('list.csv', TEXT)).toMatchObject({ data: { mimeType: 'text/csv' } });
  });

  it('refuses a missing, too big, unnamed, unknown or disguised file', () => {
    expect(checkDocumentFile('a.pdf', new Uint8Array())).toEqual({
      ok: false,
      message: FILE_MISSING,
    });
    const big = new Uint8Array(MAX_DOCUMENT_BYTES + 1);
    big.set(PDF);
    expect(checkDocumentFile('a.pdf', big)).toEqual({ ok: false, message: FILE_TOO_BIG });
    expect(checkDocumentFile('   ', PDF)).toEqual({ ok: false, message: FILE_NAME_BAD });
    expect(checkDocumentFile('run.exe', PDF)).toEqual({
      ok: false,
      message: FILE_TYPE_NOT_ALLOWED,
    });
    expect(checkDocumentFile('page.html', TEXT)).toEqual({
      ok: false,
      message: FILE_TYPE_NOT_ALLOWED,
    });
    expect(checkDocumentFile('fake.pdf', PNG)).toEqual({
      ok: false,
      message: FILE_NOT_WHAT_IT_SAYS,
    });
    expect(checkDocumentFile('fake.txt', PDF.slice().fill(0, 5))).toEqual({
      ok: false,
      message: FILE_NOT_WHAT_IT_SAYS,
    });
  });
});

describe('file names', () => {
  it('drops folders and control characters', () => {
    expect(cleanFileName('C:\\fakepath\\Permit.pdf')).toBe('Permit.pdf');
    expect(cleanFileName('a/b/c.pdf')).toBe('c.pdf');
    expect(cleanFileName('bad\u0007name.pdf')).toBe('badname.pdf');
    expect(cleanFileName('x'.repeat(201))).toBeNull();
    expect(extensionOf('archive.tar.GZ')).toBe('gz');
    expect(extensionOf('noext')).toBe('');
  });

  it('builds a Content-Disposition that cannot be broken by the name', () => {
    expect(contentDisposition('Permit "2027".pdf', true)).toBe(
      `inline; filename="Permit _2027_.pdf"; filename*=UTF-8''Permit%20%222027%22.pdf`,
    );
    expect(contentDisposition('Plan é.docx', false)).toBe(
      `attachment; filename="Plan _.docx"; filename*=UTF-8''Plan%20%C3%A9.docx`,
    );
  });
});

describe('labels', () => {
  it('says the type, size, audience and whether it opens in the browser', () => {
    expect(fileTypeLabel('application/pdf')).toBe('PDF');
    expect(fileTypeLabel('text/html')).toBe('File');
    expect(fileSizeText(120)).toBe('120 bytes');
    expect(fileSizeText(2048)).toBe('2 KB');
    expect(fileSizeText(2.5 * 1024 * 1024)).toBe('2.5 MB');
    expect(audienceLabel('admins')).toBe('Admins only');
    expect(audienceLabel('everyone')).toBe('Everyone');
    expect(opensInline('application/pdf')).toBe(false);
    expect(opensInline('image/png')).toBe(true);
    expect(opensInline('text/csv')).toBe(false);
  });

  it('says how long until a document expires', () => {
    expect(documentExpiry(null, '2026-12-20')).toEqual({ text: 'Does not expire', tone: 'none' });
    expect(documentExpiry('2026-12-27', '2026-12-20')).toEqual({
      text: 'Expires in 7 days',
      tone: 'soon',
    });
    expect(documentExpiry('2026-12-19', '2026-12-20')).toEqual({
      text: 'Expired yesterday',
      tone: 'expired',
    });
    expect(documentExpiry('2027-06-01', '2026-12-20').tone).toBe('later');
  });
});
