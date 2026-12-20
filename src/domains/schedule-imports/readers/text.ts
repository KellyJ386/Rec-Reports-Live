// Text cleaning shared by the readers. Text from another system is made safe to store and show:
// controls and bidi/invisible characters removed, whitespace collapsed, cut to `max` CODE POINTS
// (never through a surrogate pair: a lone surrogate serialises to JSON that Postgres jsonb
// refuses, which would fail the whole bulk write), and guaranteed well-formed UTF-16.

// Control characters, line/paragraph separators, and the invisible/bidi formatting characters
// that let a title render differently from what it is (RLO/LRO overrides, isolates, zero-width
// spaces, BOM). ZWJ/ZWNJ are kept: they are part of emoji sequences and some scripts.
const STRIP_RE = /[\u0000-\u001f\u007f-\u009f\u2028\u2029]+/g;
const INVISIBLE_RE = /[\u00ad\u200b\u200e\u200f\u202a-\u202e\u2060-\u2064\u2066-\u2069\ufeff]/g;
const LONE_SURROGATE_RE = /[\ud800-\udbff](?![\udc00-\udfff])|(?<![\ud800-\udbff])[\udc00-\udfff]/g;

export function cleanText(value: unknown, max: number): string {
  if (typeof value !== 'string') return '';
  const collapsed = value
    .replace(STRIP_RE, ' ')
    .replace(INVISIBLE_RE, '')
    .replace(/\s+/g, ' ')
    .trim();
  // Bound the work before splitting into code points.
  const bounded = collapsed.length > max * 2 ? collapsed.slice(0, max * 2) : collapsed;
  const cut = Array.from(bounded).slice(0, max).join('');
  return cut.replace(LONE_SURROGATE_RE, '\ufffd');
}
