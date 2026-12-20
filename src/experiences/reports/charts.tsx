// Hand-made SVG charts for /app/reports (no chart library, no client JavaScript). Each chart sits
// beside a table of the same numbers, so the figures can be read without the picture and by a
// screen reader (the SVG itself is aria-hidden). Colors come from the design system's theme.
import type { Bucket } from '@/domains/reports';
import { countText } from '@/domains/reports';

export type Series<T extends string> = {
  key: T;
  label: string;
  /** A Tailwind fill class from the theme, e.g. fill-ok. */
  fill: string;
  /** A Tailwind bg class for the legend swatch, e.g. bg-ok. */
  swatch: string;
};

const W = 640;
const H = 200;
const PAD_L = 36;
const PAD_B = 22;
const PAD_T = 8;

function niceMax(n: number): number {
  if (n <= 5) return 5;
  const p = 10 ** Math.floor(Math.log10(n));
  for (const m of [1, 2, 2.5, 5, 10]) if (n <= m * p) return m * p;
  return 10 * p;
}

/**
 * Stacked bars, one per bucket (a day, or a week on long ranges), and the table of their numbers.
 * `format` writes a value (hours, counts).
 */
export function BarChart<T extends string>({
  title,
  buckets,
  series,
  format = countText,
}: {
  title: string;
  buckets: Bucket<T>[];
  series: Series<T>[];
  format?: (n: number) => string;
}) {
  const totals = buckets.map((b) => series.reduce((s, x) => s + (b.values[x.key] ?? 0), 0));
  const top = niceMax(Math.max(0, ...totals));
  const plotW = W - PAD_L - 4;
  const plotH = H - PAD_T - PAD_B;
  const slot = buckets.length > 0 ? plotW / buckets.length : plotW;
  const barW = Math.max(1, Math.min(28, slot * 0.7));
  const y = (v: number) => PAD_T + plotH - (v / top) * plotH;
  const labelEvery = Math.max(1, Math.ceil(buckets.length / 8));

  return (
    <section className="card my-4 p-4">
      <h3 className="mt-0">{title}</h3>
      <div className="flex flex-wrap gap-3 text-sm text-muted">
        {series.map((s) => (
          <span key={s.key} className="inline-flex items-center gap-1">
            <span className={`inline-block size-3 rounded-sm ${s.swatch}`} aria-hidden="true" />
            {s.label}
          </span>
        ))}
      </div>
      <div className="mt-2 grid gap-4 lg:grid-cols-[minmax(0,3fr)_minmax(0,2fr)]">
        <svg
          viewBox={`0 0 ${W} ${H}`}
          className="h-auto w-full"
          aria-hidden="true"
          preserveAspectRatio="xMidYMid meet"
        >
          {[0, 0.5, 1].map((f) => (
            <g key={f}>
              <line
                x1={PAD_L}
                x2={W - 4}
                y1={y(top * f)}
                y2={y(top * f)}
                className="stroke-line"
                strokeWidth={1}
              />
              <text
                x={PAD_L - 6}
                y={y(top * f) + 4}
                textAnchor="end"
                className="fill-muted text-[11px]"
              >
                {format(top * f)}
              </text>
            </g>
          ))}
          {buckets.map((b, i) => {
            const x = PAD_L + i * slot + (slot - barW) / 2;
            let base = 0;
            return (
              <g key={b.from}>
                {series.map((s) => {
                  const v = b.values[s.key] ?? 0;
                  if (v <= 0) return null;
                  const rect = (
                    <rect
                      key={s.key}
                      x={x}
                      width={barW}
                      y={y(base + v)}
                      height={Math.max(0.5, y(base) - y(base + v))}
                      className={s.fill}
                    />
                  );
                  base += v;
                  return rect;
                })}
                {i % labelEvery === 0 ? (
                  <text
                    x={x + barW / 2}
                    y={H - 6}
                    textAnchor="middle"
                    className="fill-muted text-[11px]"
                  >
                    {b.label.split(' to ')[0]}
                  </text>
                ) : null}
              </g>
            );
          })}
        </svg>
        <div className="max-h-72 overflow-auto">
          <table className="w-full text-sm">
            <caption className="sr-only">{title}</caption>
            <thead>
              <tr>
                <th scope="col" className="text-left">
                  {buckets.length > 0 && buckets[0]!.from !== buckets[0]!.to ? 'Week' : 'Day'}
                </th>
                {series.map((s) => (
                  <th key={s.key} scope="col" className="text-right">
                    {s.label}
                  </th>
                ))}
              </tr>
            </thead>
            <tbody>
              {buckets.map((b) => (
                <tr key={b.from}>
                  <th scope="row" className="text-left font-normal">
                    {b.label}
                  </th>
                  {series.map((s) => (
                    <td key={s.key} className="text-right tabular-nums">
                      {format(b.values[s.key] ?? 0)}
                    </td>
                  ))}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </div>
    </section>
  );
}

/** A breakdown (by type, by space...) as a table with a small SVG bar in each row. */
export function BreakdownTable({
  title,
  rows,
  unit = 'Count',
  format = countText,
}: {
  title: string;
  rows: { label: string; value: number }[];
  unit?: string;
  format?: (n: number) => string;
}) {
  const top = Math.max(1, ...rows.map((r) => r.value));
  return (
    <section className="card my-4 p-4">
      <h3 className="mt-0">{title}</h3>
      {rows.length === 0 ? (
        <p className="text-sm text-muted">Nothing in these dates.</p>
      ) : (
        <table className="w-full text-sm">
          <thead>
            <tr>
              <th scope="col" className="text-left">
                {title}
              </th>
              <th scope="col" className="text-right">
                {unit}
              </th>
              <th scope="col" className="w-1/3">
                <span className="sr-only">Bar</span>
              </th>
            </tr>
          </thead>
          <tbody>
            {rows.map((r, i) => (
              <tr key={`${i}:${r.label}`}>
                <th scope="row" className="text-left font-normal">
                  {r.label}
                </th>
                <td className="text-right tabular-nums">{format(r.value)}</td>
                <td>
                  <svg
                    viewBox="0 0 100 10"
                    className="h-3 w-full"
                    aria-hidden="true"
                    preserveAspectRatio="none"
                  >
                    <rect x={0} y={0} width={100} height={10} className="fill-surface-2" />
                    <rect
                      x={0}
                      y={0}
                      width={(r.value / top) * 100}
                      height={10}
                      className="fill-brand"
                    />
                  </svg>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </section>
  );
}

/** A row of big numbers at the top of a tab. */
export function StatTiles({ tiles }: { tiles: { label: string; value: string }[] }) {
  return (
    <dl className="my-4 grid grid-cols-2 gap-3 sm:grid-cols-4">
      {tiles.map((t) => (
        <div key={t.label} className="card p-3">
          <dt className="text-sm text-muted">{t.label}</dt>
          <dd className="m-0 text-2xl font-semibold tracking-tight tabular-nums">{t.value}</dd>
        </div>
      ))}
    </dl>
  );
}
