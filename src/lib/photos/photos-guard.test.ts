// Slice 4d guard: photos leave Storage only through the app's photo routes, which check the
// person on every request. A signed or public URL would work for anyone who holds it, for as long
// as it lives, with no audit row for an accident photo; a signed upload URL could replace a
// finished photo. None may appear anywhere in the app. Documents (slice 7c) follow the same rule:
// their one storage module uses the person's session and their files leave through an app route.
import { describe, expect, it } from 'vitest';
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join, relative } from 'node:path';
import { sameSiteDownload, sameSiteFetch } from './fetch-site';

const SRC = join(__dirname, '..', '..');

function files(dir: string): string[] {
  return readdirSync(dir).flatMap((name) => {
    const full = join(dir, name);
    if (statSync(full).isDirectory()) return files(full);
    return /\.(ts|tsx)$/.test(name) && !name.endsWith('photos-guard.test.ts') ? [full] : [];
  });
}

describe('photo storage guard', () => {
  it('no file makes a signed URL, a signed upload URL or a public URL', () => {
    const hits = files(SRC)
      .filter((f) =>
        /createSignedUrls?\b|createSignedUploadUrl|uploadToSignedUrl|getPublicUrl/.test(
          readFileSync(f, 'utf8'),
        ),
      )
      .map((f) => relative(SRC, f));
    expect(hits).toEqual([]);
  });

  it('only the photo and document storage modules touch Storage', () => {
    const hits = files(SRC)
      .filter((f) => /\.storage\s*\.from\(/.test(readFileSync(f, 'utf8')))
      .map((f) => relative(SRC, f).split('\\').join('/'));
    expect(hits.sort()).toEqual(['lib/documents/storage.ts', 'lib/photos/storage.ts']);
  });
});

describe('sameSiteFetch', () => {
  it('lets this site and a typed address in, and keeps other sites out', () => {
    expect(sameSiteFetch(null)).toBe(true);
    expect(sameSiteFetch('same-origin')).toBe(true);
    expect(sameSiteFetch('none')).toBe(true);
    expect(sameSiteFetch('same-site')).toBe(false);
    expect(sameSiteFetch('cross-site')).toBe(false);
  });
});

describe('sameSiteDownload', () => {
  it('needs the header: this site or the person', () => {
    expect(sameSiteDownload('same-origin')).toBe(true);
    expect(sameSiteDownload('none')).toBe(true);
    expect(sameSiteDownload(null)).toBe(false);
    expect(sameSiteDownload('cross-site')).toBe(false);
  });
});
