import { createHash } from 'node:crypto';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { checkPwnedPassword } from './pwned-password';

const PASSWORD = 'correct horse battery staple';
const HASH = createHash('sha1').update(PASSWORD).digest('hex').toUpperCase();
const PREFIX = HASH.slice(0, 5);
const SUFFIX = HASH.slice(5);

function answer(body: string, status = 200) {
  return vi.fn(async () => new Response(body, { status })) as unknown as typeof fetch &
    ReturnType<typeof vi.fn>;
}

afterEach(() => vi.restoreAllMocks());

describe('checkPwnedPassword', () => {
  it('sends only the first 5 hex characters of the hash, with padding asked for', async () => {
    const fetchMock = answer('0000000000000000000000000000000000A:3\r\n');
    await checkPwnedPassword(PASSWORD, fetchMock);
    expect(fetchMock).toHaveBeenCalledTimes(1);
    const [url, init] = fetchMock.mock.calls[0] as [string, RequestInit];
    expect(url).toBe(`https://api.pwnedpasswords.com/range/${PREFIX}`);
    expect(url).not.toContain(SUFFIX);
    expect(url).not.toContain(PASSWORD);
    expect((init.headers as Record<string, string>)['Add-Padding']).toBe('true');
  });

  it('finds a breached password', async () => {
    const fetchMock = answer(`0018A45C4D1DEF81644B54AB7F969B88D65:1\r\n${SUFFIX}:42\r\n`);
    await expect(checkPwnedPassword(PASSWORD, fetchMock)).resolves.toBe('pwned');
  });

  it('matches the suffix whatever its case', async () => {
    const fetchMock = answer(`${SUFFIX.toLowerCase()}:7`);
    await expect(checkPwnedPassword(PASSWORD, fetchMock)).resolves.toBe('pwned');
  });

  it('says not found when the suffix is absent', async () => {
    const fetchMock = answer('0018A45C4D1DEF81644B54AB7F969B88D65:1\r\n');
    await expect(checkPwnedPassword(PASSWORD, fetchMock)).resolves.toBe('not_found');
  });

  it('ignores a padding line with a count of 0', async () => {
    const fetchMock = answer(`${SUFFIX}:0\r\n`);
    await expect(checkPwnedPassword(PASSWORD, fetchMock)).resolves.toBe('not_found');
  });

  it('fails open on an error status, without logging the password', async () => {
    const log = vi.spyOn(console, 'error').mockImplementation(() => {});
    await expect(checkPwnedPassword(PASSWORD, answer('', 503))).resolves.toBe('unknown');
    expect(JSON.stringify(log.mock.calls)).not.toContain(PASSWORD);
    expect(JSON.stringify(log.mock.calls)).not.toContain(PREFIX);
  });

  it('fails open on a timeout or network error', async () => {
    const log = vi.spyOn(console, 'error').mockImplementation(() => {});
    const fetchMock = vi.fn(async () => {
      throw new DOMException('timed out', 'TimeoutError');
    }) as unknown as typeof fetch;
    await expect(checkPwnedPassword(PASSWORD, fetchMock)).resolves.toBe('unknown');
    expect(JSON.stringify(log.mock.calls)).not.toContain(PASSWORD);
  });
});
