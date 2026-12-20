import Link from 'next/link';
import { notFound } from 'next/navigation';
import { ErrorMessage } from '@/experiences/admin/ui';
import { hasPermission } from '@/experiences/admin/access';
import { requireStaffArea } from '@/experiences/employee/access';
import { currentTimeMs } from '@/experiences/employee/clock';
import { LocationLinks } from '@/experiences/facility/ui';
import { choosePlace } from '@/experiences/maintenance/places';
import { ReportTab } from '@/experiences/reports/tabs';
import {
  EXPORT_FORMATS,
  EXPORT_LEVEL,
  EXPORT_MAX_DAYS,
  FORMAT_LABELS,
  REPORT_KEYS,
  REPORT_LABELS,
  REPORT_MODULE,
  daysInRange,
  defaultRange,
  getReport,
  isReportKey,
  localDate,
  rangeDaysText,
  rangeText,
  reportQuerySchema,
  type ReportKey,
} from '@/domains/reports';
import { buildHref, firstParam } from '@/lib/paging';

export const metadata = { title: 'Reports | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/reports';

export default async function ReportsPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, access } = await requireStaffArea();
  if (!access.reports) notFound();
  const sp = await searchParams;
  const choice = await choosePlace(orgId, 'reports', 'view', firstParam(sp.location));
  if (!choice.ok) return <ErrorMessage message={choice.message} />;
  if (choice.none) return <p>You cannot see reports at any location.</p>;
  const { location, places } = choice;

  // Tabs: the reports whose source module this person may view here (an export may need admin).
  const [views, exports] = await Promise.all([
    Promise.all(
      REPORT_KEYS.map((k) => hasPermission(orgId, location.id, REPORT_MODULE[k], 'view')),
    ),
    Promise.all(
      REPORT_KEYS.map((k) => hasPermission(orgId, location.id, REPORT_MODULE[k], EXPORT_LEVEL[k])),
    ),
  ]);
  const tabs = REPORT_KEYS.filter((_, i) => views[i]);
  const canExport = new Set(REPORT_KEYS.filter((_, i) => exports[i]));
  if (tabs.length === 0) {
    return (
      <main>
        <h1>Reports</h1>
        <LocationLinks places={places} currentId={location.id} path={PATH} />
        <p>There are no reports you can see at {location.name}.</p>
      </main>
    );
  }
  const asked = firstParam(sp.report);
  const report: ReportKey = isReportKey(asked) && tabs.includes(asked) ? asked : tabs[0]!;

  const today = localDate(currentTimeMs(), location.timezone);
  const fallback = defaultRange(today);
  const wanted = {
    from: firstParam(sp.from) ?? fallback.from,
    to: firstParam(sp.to) ?? fallback.to,
  };
  const query = reportQuerySchema.safeParse({ location_id: location.id, report, ...wanted });
  const rangeError = query.success ? null : (query.error.issues[0]?.message ?? 'Check the dates.');
  const { from, to } = query.success ? query.data : fallback;
  const data = await getReport(report, location.id, from, to);
  const keep = { report, from, to };
  const exportable = canExport.has(report) && daysInRange(from, to) <= EXPORT_MAX_DAYS;

  return (
    <main>
      <h1>Reports</h1>
      <LocationLinks places={places} currentId={location.id} path={PATH} params={keep} />
      <nav aria-label="Reports" className="my-3 flex flex-wrap gap-2">
        {tabs.map((k) =>
          k === report ? (
            <strong key={k} className="btn btn-primary" aria-current="page">
              {REPORT_LABELS[k]}
            </strong>
          ) : (
            <Link
              key={k}
              className="btn btn-secondary"
              href={buildHref(PATH, { location: location.id, report: k, from, to })}
            >
              {REPORT_LABELS[k]}
            </Link>
          ),
        )}
      </nav>
      <form method="get" action={PATH} className="card my-3 flex flex-wrap items-end gap-3 p-4">
        <input type="hidden" name="location" value={location.id} />
        <input type="hidden" name="report" value={report} />
        <label className="label">
          From
          <input className="field" type="date" name="from" defaultValue={from} required />
        </label>
        <label className="label">
          To
          <input className="field" type="date" name="to" defaultValue={to} required />
        </label>
        <button type="submit" className="btn btn-primary">
          Show
        </button>
        <Link
          className="btn btn-secondary"
          href={buildHref(PATH, { location: location.id, report, ...fallback })}
        >
          Last 30 days
        </Link>
      </form>
      {rangeError ? <ErrorMessage message={`${rangeError} Showing the last 30 days.`} /> : null}
      <h2>
        {REPORT_LABELS[report]} at {location.name}: {rangeText(from, to)} ({rangeDaysText(from, to)}
        )
      </h2>
      {canExport.has(report) ? (
        <p className="flex flex-wrap items-center gap-2">
          {exportable ? (
            <>
              <span className="text-sm text-muted">Download:</span>
              {EXPORT_FORMATS.map((f) => (
                <a
                  key={f}
                  className="btn btn-secondary"
                  href={buildHref(`${PATH}/export`, {
                    location: location.id,
                    report,
                    from,
                    to,
                    format: f,
                  })}
                  download
                >
                  {FORMAT_LABELS[f]}
                </a>
              ))}
              <span className="text-sm text-muted">At most 2,000 rows, newest first.</span>
            </>
          ) : (
            <span className="text-sm text-muted">
              Pick at most {EXPORT_MAX_DAYS} days to download these rows.
            </span>
          )}
        </p>
      ) : null}
      {data.ok ? (
        <ReportTab report={report} data={data.data} />
      ) : (
        <ErrorMessage message={data.message} />
      )}
    </main>
  );
}
