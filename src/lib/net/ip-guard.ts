import { isIPv4, isIPv6 } from 'node:net';

// SSRF guard: which resolved addresses may the server connect to?
//
// Everything that is not clearly public is blocked, and anything we cannot
// parse is blocked too (fail closed). This runs on the addresses the DNS
// lookup RETURNED, immediately before connecting to one of them — the socket is
// pinned to the checked address, so a hostname that re-resolves to a private
// address between the check and the connect (DNS rebinding) is not followed.

function v4Octets(ip: string): [number, number, number, number] | null {
  if (!isIPv4(ip)) return null;
  const p = ip.split('.').map(Number);
  return [p[0]!, p[1]!, p[2]!, p[3]!];
}

function isBlockedV4(o: [number, number, number, number]): boolean {
  const [a, b, c] = o;
  if (a === 0) return true; // 0.0.0.0/8 "this network"
  if (a === 10) return true; // 10/8
  if (a === 100 && b >= 64 && b <= 127) return true; // 100.64/10 CGNAT
  if (a === 127) return true; // loopback
  if (a === 169 && b === 254) return true; // link-local, incl. 169.254.169.254 metadata
  if (a === 172 && b >= 16 && b <= 31) return true; // 172.16/12
  if (a === 192 && b === 0 && c === 0) return true; // 192.0.0/24 IETF
  if (a === 192 && b === 0 && c === 2) return true; // TEST-NET-1
  if (a === 192 && b === 88 && c === 99) return true; // 6to4 relay (deprecated)
  if (a === 192 && b === 168) return true; // 192.168/16
  if (a === 198 && (b === 18 || b === 19)) return true; // 198.18/15 benchmarking
  if (a === 198 && b === 51 && c === 100) return true; // TEST-NET-2
  if (a === 203 && b === 0 && c === 113) return true; // TEST-NET-3
  if (a >= 224) return true; // multicast 224/4, reserved 240/4, broadcast
  return false;
}

/** Expand an IPv6 literal to eight 16-bit groups, or null if malformed. */
function v6Groups(ip: string): number[] | null {
  if (!isIPv6(ip) || ip.includes('%')) return null;
  let s = ip;
  // Embedded dotted IPv4 tail (::ffff:1.2.3.4) -> two hex groups.
  const tail = /(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/.exec(s);
  if (tail) {
    const o = tail.slice(1, 5).map(Number);
    if (o.some((n) => n > 255)) return null;
    const hi = ((o[0]! << 8) | o[1]!).toString(16);
    const lo = ((o[2]! << 8) | o[3]!).toString(16);
    s = s.slice(0, tail.index) + `${hi}:${lo}`;
  }
  const halves = s.split('::');
  if (halves.length > 2) return null;
  const head = halves[0] ? halves[0].split(':') : [];
  const rest = halves.length === 2 && halves[1] ? halves[1].split(':') : [];
  const missing = 8 - head.length - rest.length;
  if (halves.length === 1 ? head.length !== 8 : missing < 0) return null;
  const parts = halves.length === 1 ? head : [...head, ...Array(missing).fill('0'), ...rest];
  const groups = parts.map((h) => (h === '' ? NaN : parseInt(h, 16)));
  if (groups.length !== 8 || groups.some((g) => Number.isNaN(g) || g < 0 || g > 0xffff))
    return null;
  return groups;
}

function embeddedV4(g: number[], at: number): [number, number, number, number] {
  return [g[at]! >> 8, g[at]! & 0xff, g[at + 1]! >> 8, g[at + 1]! & 0xff];
}

function isBlockedV6(g: number[]): boolean {
  const allZeroTo = (n: number) => g.slice(0, n).every((x) => x === 0);
  if (allZeroTo(7) && (g[7]! === 0 || g[7]! === 1)) return true; // :: and ::1
  if (allZeroTo(5) && g[5]! === 0xffff) return isBlockedV4(embeddedV4(g, 6)); // ::ffff:a.b.c.d (mapped)
  if (allZeroTo(6)) return true; // ::a.b.c.d (deprecated IPv4-compatible)
  // Only global unicast (2000::/3) can be a public destination. This one rule
  // also covers ::ffff:0:a.b.c.d (SIIT), 5f00::/16 (SRv6), fc00::/7, fe80::/10,
  // fec0::/10, ff00::/8, 100::/64 and 64:ff9b::/96 (NAT64). The explicit lines
  // below are kept for the ranges INSIDE 2000::/3 that must still be refused.
  if ((g[0]! & 0xe000) !== 0x2000) return true;
  if (g[0]! === 0x64 && g[1]! === 0xff9b) return true; // 64:ff9b::/96 and 64:ff9b:1::/48 NAT64
  if (g[0]! === 0x100 && g[1]! === 0 && g[2]! === 0 && g[3]! === 0) return true; // 100::/64 discard
  if (g[0]! === 0x2001 && g[1]! < 0x0200) return true; // 2001::/23 IETF protocol assignments (Teredo, ORCHID, benchmarking)
  if (g[0]! === 0x2001 && g[1]! === 0xdb8) return true; // 2001:db8::/32 documentation
  if (g[0]! === 0x3fff && (g[1]! & 0xf000) === 0) return true; // 3fff::/20 documentation (RFC 9637)
  if (g[0]! === 0x2002) return true; // 2002::/16 6to4 (embeds an arbitrary IPv4)
  if ((g[0]! & 0xfe00) === 0xfc00) return true; // fc00::/7 unique local
  if ((g[0]! & 0xffc0) === 0xfe80) return true; // fe80::/10 link-local
  if ((g[0]! & 0xffc0) === 0xfec0) return true; // fec0::/10 site-local (deprecated)
  if ((g[0]! & 0xff00) === 0xff00) return true; // ff00::/8 multicast
  return false;
}

/** True when `ip` must not be connected to. Unparseable input is blocked. */
export function isBlockedIp(ip: string): boolean {
  const v4 = v4Octets(ip);
  if (v4) return isBlockedV4(v4);
  const g = v6Groups(ip);
  if (g) return isBlockedV6(g);
  return true;
}
