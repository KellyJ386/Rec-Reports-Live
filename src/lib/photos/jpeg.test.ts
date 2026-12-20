import { describe, expect, it } from 'vitest';
import {
  MAX_PHOTO_BYTES,
  PHOTO_MISSING,
  PHOTO_NOT_JPEG,
  PHOTO_TOO_BIG,
  isJpeg,
  preparePhoto,
  stripJpegMetadata,
} from './jpeg';

function seg(marker: number, payload: number[]): number[] {
  const length = payload.length + 2;
  return [0xff, marker, length >> 8, length & 0xff, ...payload];
}

const gps = Array.from('Exif\0\0GPS 43.0481 -76.1474', (c) => c.charCodeAt(0));
const scan = [...seg(0xda, [1, 1, 0, 0, 63, 0]), 0x12, 0x34, 0xff, 0x00, 0x56, 0xff, 0xd9];
const jpeg = Uint8Array.from([
  0xff,
  0xd8,
  ...seg(0xe0, [0x4a, 0x46, 0x49, 0x46, 0]), // APP0 JFIF: kept
  ...seg(0xe1, gps), // APP1 EXIF with a GPS position: removed
  ...seg(0xfe, [0x68, 0x69]), // comment: removed
  ...seg(0xdb, [0, 1, 2, 3]), // quantization table: kept
  ...seg(0xed, [9, 9]), // APP13 (IPTC): removed
  ...seg(0xc0, [8, 0, 1, 0, 1, 1, 1, 0x11, 0]), // frame: kept
  ...scan,
]);

describe('isJpeg', () => {
  it('knows a JPEG by its first bytes', () => {
    expect(isJpeg(jpeg)).toBe(true);
    expect(isJpeg(Uint8Array.from([0x89, 0x50, 0x4e, 0x47, 0x0d]))).toBe(false); // PNG
    expect(isJpeg(new Uint8Array())).toBe(false);
  });
});

describe('stripJpegMetadata', () => {
  it('removes EXIF, comments and other APPn segments, and keeps the image', () => {
    const out = stripJpegMetadata(jpeg)!;
    expect(out).not.toBeNull();
    const text = new TextDecoder('latin1').decode(out);
    expect(text).not.toContain('Exif');
    expect(text).not.toContain('GPS');
    expect(text).toContain('JFIF');
    expect(Array.from(out.subarray(0, 2))).toEqual([0xff, 0xd8]);
    // The scan and the end marker are copied byte for byte.
    expect(Array.from(out.subarray(out.length - scan.length))).toEqual(scan);
    expect(out.length).toBe(jpeg.length - (gps.length + 4) - 6 - 6);
  });

  it('accepts fill bytes and standalone markers before the scan', () => {
    const bytes = Uint8Array.from([
      0xff,
      0xd8,
      0xff,
      0xff,
      ...seg(0xe1, gps).slice(1),
      0xff,
      0xd0,
      ...scan,
    ]);
    const out = stripJpegMetadata(bytes)!;
    expect(new TextDecoder('latin1').decode(out)).not.toContain('GPS');
  });

  it('drops everything after the end of image (an appended JPEG with its own EXIF)', () => {
    const extra = [0xff, 0xd8, ...seg(0xe1, gps), ...scan];
    const out = stripJpegMetadata(Uint8Array.from([...jpeg, ...extra]))!;
    expect(new TextDecoder('latin1').decode(out)).not.toContain('GPS');
    expect(Array.from(out.subarray(out.length - 2))).toEqual([0xff, 0xd9]);
    expect(out.length).toBe(stripJpegMetadata(jpeg)!.length);
  });

  it('keeps tables and drops metadata between the scans of a progressive JPEG', () => {
    const scanData = [0x12, 0xff, 0x00, 0xff, 0xd3, 0x34];
    const sos = seg(0xda, [1, 1, 0, 0, 63, 0]);
    const bytes = Uint8Array.from([
      0xff,
      0xd8,
      ...seg(0xc2, [8, 0, 1, 0, 1, 1, 1, 0x11, 0]),
      ...sos,
      ...scanData,
      ...seg(0xe1, gps), // APP1 between scans: removed
      ...seg(0xc4, [0, 1, 2]), // DHT between scans: kept
      ...sos,
      ...scanData,
      0xff,
      0xd9,
    ]);
    const out = stripJpegMetadata(bytes)!;
    expect(out).not.toBeNull();
    expect(new TextDecoder('latin1').decode(out)).not.toContain('GPS');
    expect(out.length).toBe(bytes.length - (gps.length + 4));
  });

  it('refuses broken files', () => {
    expect(
      stripJpegMetadata(Uint8Array.from([0xff, 0xd8, ...seg(0xda, [1, 1, 0, 0, 63, 0]), 1, 2, 3])),
    ).toBeNull(); // no end of image
    expect(
      stripJpegMetadata(
        Uint8Array.from([
          0xff,
          0xd8,
          ...seg(0xda, [1, 1, 0, 0, 63, 0]),
          1,
          0xff,
          0xc0,
          0,
          2,
          0xff,
          0xd9,
        ]),
      ),
    ).toBeNull(); // a frame after a scan
    expect(stripJpegMetadata(Uint8Array.from([0xff, 0xd8, 0xff, 0xe1, 0x00]))).toBeNull(); // cut short
    expect(
      stripJpegMetadata(Uint8Array.from([0xff, 0xd8, 0xff, 0xe1, 0xff, 0xff, 1, 2])),
    ).toBeNull(); // length past the end
    expect(stripJpegMetadata(Uint8Array.from([0xff, 0xd8, 0xff, 0xd9, 0, 0]))).toBeNull(); // no scan
    expect(stripJpegMetadata(Uint8Array.from([0xff, 0xd8, 0x00, 0x00, 0, 0]))).toBeNull(); // not a marker
    expect(stripJpegMetadata(Uint8Array.from([0xff, 0xd8, 0xff, 0xc0, 0x00, 0x01, 0]))).toBeNull(); // length below 2
    expect(stripJpegMetadata(Uint8Array.from([0x47, 0x49, 0x46, 0x38, 0x39]))).toBeNull(); // GIF
  });
});

describe('preparePhoto', () => {
  it('returns the stripped bytes of a good photo', () => {
    const r = preparePhoto(jpeg);
    expect(r.ok).toBe(true);
    if (r.ok) expect(r.bytes.length).toBeLessThan(jpeg.length);
  });
  it('refuses an empty file, a big file and a file that is not a JPEG', () => {
    expect(preparePhoto(new Uint8Array())).toEqual({ ok: false, message: PHOTO_MISSING });
    expect(preparePhoto(new Uint8Array(MAX_PHOTO_BYTES + 1))).toEqual({
      ok: false,
      message: PHOTO_TOO_BIG,
    });
    expect(preparePhoto(Uint8Array.from([1, 2, 3, 4, 5]))).toEqual({
      ok: false,
      message: PHOTO_NOT_JPEG,
    });
  });
});
