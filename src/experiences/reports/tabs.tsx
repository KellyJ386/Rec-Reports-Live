// The body of each /app/reports tab: big numbers, a chart of the days (or weeks) with its table,
// and breakdowns. Counts and dates only; the time clock's per-person hours come only when the
// database sent them (time_clock admins).
import {
  REPORT_LABELS,
  bucketDays,
  countText,
  hoursText,
  percent,
  type ReportData,
  type ReportKey,
} from '@/domains/reports';
import { BarChart, BreakdownTable, StatTiles } from './charts';

/** "in_progress" -> "In progress". */
export function codeLabel(code: string): string {
  const text = code.replace(/_/g, ' ').trim();
  return text === '' ? 'Not set' : text.charAt(0).toUpperCase() + text.slice(1);
}

const pct = (part: number, total: number) => {
  const p = percent(part, total);
  return p === null ? 'None yet' : `${p}%`;
};

export function ReportTab({ report, data }: { report: ReportKey; data: ReportData[ReportKey] }) {
  switch (report) {
    case 'checklists':
      return <Checklists data={data as ReportData['checklists']} />;
    case 'incidents':
    case 'accidents':
      return <Incidents kind={report} data={data as ReportData['incidents']} />;
    case 'daily_log':
      return <DailyLog data={data as ReportData['daily_log']} />;
    case 'headcounts':
      return <Headcounts data={data as ReportData['headcounts']} />;
    case 'tasks':
      return <Tasks data={data as ReportData['tasks']} />;
    case 'bookings':
      return <Bookings data={data as ReportData['bookings']} />;
    case 'work_orders':
      return <WorkOrders data={data as ReportData['work_orders']} />;
    case 'time_clock':
      return <TimeClock data={data as ReportData['time_clock']} />;
  }
}

function Checklists({ data }: { data: ReportData['checklists'] }) {
  const t = data.totals;
  const due = t.on_time + t.late + t.missed;
  return (
    <>
      <StatTiles
        tiles={[
          { label: 'Done on time', value: pct(t.on_time, due) },
          { label: 'On time', value: countText(t.on_time) },
          { label: 'Late', value: countText(t.late) },
          { label: 'Missed', value: countText(t.missed) },
        ]}
      />
      <p className="text-sm text-muted">
        Also {countText(t.on_the_spot)} filled in on the spot (not scheduled).
      </p>
      <BarChart
        title="Scheduled checklists"
        buckets={bucketDays(data.days, ['on_time', 'late', 'missed'] as const)}
        series={[
          { key: 'on_time', label: 'On time', fill: 'fill-ok', swatch: 'bg-ok' },
          { key: 'late', label: 'Late', fill: 'fill-warn', swatch: 'bg-warn' },
          { key: 'missed', label: 'Missed', fill: 'fill-danger', swatch: 'bg-danger' },
        ]}
      />
    </>
  );
}

function Incidents({
  kind,
  data,
}: {
  kind: 'incidents' | 'accidents';
  data: ReportData['incidents'];
}) {
  const label = REPORT_LABELS[kind];
  return (
    <>
      <StatTiles tiles={[{ label, value: countText(data.total) }]} />
      <BarChart
        title={`${label} by day`}
        buckets={bucketDays(data.days, ['count'] as const)}
        series={[{ key: 'count', label, fill: 'fill-brand', swatch: 'bg-brand' }]}
      />
      <div className="grid gap-x-4 md:grid-cols-2">
        {data.by_type ? (
          <BreakdownTable
            title="Type"
            rows={data.by_type.map((r) => ({ label: r.label, value: r.count }))}
          />
        ) : null}
        <BreakdownTable
          title="Severity"
          rows={data.by_severity.map((r) => ({ label: r.label, value: r.count }))}
        />
        <BreakdownTable
          title="Activity"
          rows={data.by_activity.map((r) => ({ label: r.label, value: r.count }))}
        />
        <BreakdownTable
          title="Status"
          rows={data.by_status.map((r) => ({ label: codeLabel(r.status), value: r.count }))}
        />
      </div>
    </>
  );
}

function DailyLog({ data }: { data: ReportData['daily_log'] }) {
  return (
    <>
      <StatTiles
        tiles={[
          { label: 'Entries', value: countText(data.total) },
          { label: 'Handoffs', value: countText(data.handoffs) },
          { label: 'Corrections', value: countText(data.corrections) },
        ]}
      />
      <BarChart
        title="Log entries"
        buckets={bucketDays(
          data.days.map((d) => ({
            day: d.day,
            other: d.entries - d.handoffs,
            handoffs: d.handoffs,
          })),
          ['other', 'handoffs'] as const,
        )}
        series={[
          { key: 'other', label: 'Entries', fill: 'fill-brand', swatch: 'bg-brand' },
          { key: 'handoffs', label: 'Handoffs', fill: 'fill-warn', swatch: 'bg-warn' },
        ]}
      />
      <BreakdownTable
        title="Category"
        rows={data.by_category.map((r) => ({ label: r.label, value: r.count }))}
      />
    </>
  );
}

function Headcounts({ data }: { data: ReportData['headcounts'] }) {
  return (
    <>
      <StatTiles
        tiles={[
          { label: 'Counts taken', value: countText(data.total) },
          { label: 'Highest count', value: countText(data.peak) },
          { label: 'Over capacity', value: countText(data.over_capacity) },
        ]}
      />
      <BarChart
        title="Highest count"
        buckets={bucketDays(data.days, ['peak'] as const, ['peak'] as const)}
        series={[{ key: 'peak', label: 'Highest count', fill: 'fill-brand', swatch: 'bg-brand' }]}
      />
      <section className="card my-4 overflow-x-auto p-4">
        <h3 className="mt-0">By space</h3>
        {data.spaces.length === 0 ? (
          <p className="text-sm text-muted">No counts in these dates.</p>
        ) : (
          <table className="w-full text-sm">
            <thead>
              <tr>
                <th scope="col" className="text-left">
                  Space
                </th>
                <th scope="col" className="text-right">
                  Counts
                </th>
                <th scope="col" className="text-right">
                  Average
                </th>
                <th scope="col" className="text-right">
                  Highest
                </th>
                <th scope="col" className="text-right">
                  Over capacity
                </th>
              </tr>
            </thead>
            <tbody>
              {data.spaces.map((s) => (
                <tr key={s.space_id ?? s.space}>
                  <th scope="row" className="text-left font-normal">
                    {s.space}
                  </th>
                  <td className="text-right tabular-nums">{countText(s.counts)}</td>
                  <td className="text-right tabular-nums">{countText(s.average)}</td>
                  <td className="text-right tabular-nums">{countText(s.peak)}</td>
                  <td className="text-right tabular-nums">{countText(s.over_capacity)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </section>
    </>
  );
}

function Tasks({ data }: { data: ReportData['tasks'] }) {
  const t = data.totals;
  const done = t.done_on_time + t.done_late;
  return (
    <>
      <StatTiles
        tiles={[
          { label: 'Done on time', value: pct(t.done_on_time, done) },
          { label: 'Done', value: countText(done) },
          { label: 'Overdue', value: countText(t.overdue) },
          { label: 'Still open', value: countText(t.open) },
        ]}
      />
      <p className="text-sm text-muted">
        Tasks are counted on their due day. {countText(data.done_without_due)} tasks with no due
        time were done in these dates.
      </p>
      <BarChart
        title="Tasks by due day"
        buckets={bucketDays(data.days, ['done_on_time', 'done_late', 'overdue', 'open'] as const)}
        series={[
          { key: 'done_on_time', label: 'Done on time', fill: 'fill-ok', swatch: 'bg-ok' },
          { key: 'done_late', label: 'Done late', fill: 'fill-warn', swatch: 'bg-warn' },
          { key: 'overdue', label: 'Overdue', fill: 'fill-danger', swatch: 'bg-danger' },
          { key: 'open', label: 'Open', fill: 'fill-muted', swatch: 'bg-muted' },
        ]}
      />
    </>
  );
}

function Bookings({ data }: { data: ReportData['bookings'] }) {
  return (
    <>
      <StatTiles
        tiles={[
          { label: 'Bookings', value: countText(data.total) },
          { label: 'Hours booked', value: hoursText(data.hours) },
        ]}
      />
      <BarChart
        title="Hours booked"
        buckets={bucketDays(data.days, ['hours'] as const)}
        series={[{ key: 'hours', label: 'Hours', fill: 'fill-brand', swatch: 'bg-brand' }]}
        format={hoursText}
      />
      <BreakdownTable
        title="Space"
        unit="Hours"
        format={hoursText}
        rows={data.spaces.map((s) => ({ label: s.space, value: s.hours }))}
      />
    </>
  );
}

function WorkOrders({ data }: { data: ReportData['work_orders'] }) {
  return (
    <>
      <StatTiles
        tiles={[
          { label: 'Opened', value: countText(data.opened) },
          { label: 'Done', value: countText(data.done) },
          { label: 'Open now', value: countText(data.open_now) },
          { label: 'Overdue now', value: countText(data.overdue_now) },
        ]}
      />
      <p className="text-sm text-muted">
        {countText(data.done_late)} were done after their due day.
      </p>
      <BarChart
        title="Work orders opened and done"
        buckets={bucketDays(data.days, ['opened', 'done'] as const)}
        series={[
          { key: 'opened', label: 'Opened', fill: 'fill-warn', swatch: 'bg-warn' },
          { key: 'done', label: 'Done', fill: 'fill-ok', swatch: 'bg-ok' },
        ]}
      />
      <div className="grid gap-x-4 md:grid-cols-2">
        <BreakdownTable
          title="Source"
          rows={data.by_source.map((r) => ({ label: codeLabel(r.source), value: r.count }))}
        />
        <BreakdownTable
          title="Priority"
          rows={data.by_priority.map((r) => ({ label: codeLabel(r.priority), value: r.count }))}
        />
      </div>
    </>
  );
}

function TimeClock({ data }: { data: ReportData['time_clock'] }) {
  return (
    <>
      <StatTiles
        tiles={[
          { label: 'Punches', value: countText(data.punches) },
          { label: 'Hours worked', value: hoursText(data.hours) },
          { label: 'Still clocked in', value: countText(data.open) },
        ]}
      />
      <BarChart
        title="Hours worked"
        buckets={bucketDays(data.days, ['hours'] as const)}
        series={[{ key: 'hours', label: 'Hours', fill: 'fill-brand', swatch: 'bg-brand' }]}
        format={hoursText}
      />
      {data.people ? (
        <BreakdownTable
          title="Person"
          unit="Hours"
          format={hoursText}
          rows={data.people.map((p) => ({ label: p.name, value: p.hours }))}
        />
      ) : null}
    </>
  );
}
