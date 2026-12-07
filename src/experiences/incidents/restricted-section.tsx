// The Restricted injury section of an accident report. Rendered only on the accidents admin page
// (force-dynamic, never cached). Server component: the values go into the page and nowhere else.
import { formatInZone } from '@/lib/time';
import {
  bodyPartLabel,
  injuryLabel,
  treatmentLabel,
  type SensitiveDetails,
} from '@/domains/incidents';

const yesNo = (v: boolean | null) => (v ? 'Yes' : 'No');

export function RestrictedSection({
  details,
  zone,
  employeeName,
}: {
  details: SensitiveDetails;
  zone: string;
  employeeName: string | undefined;
}) {
  return (
    <section aria-label="Injury details">
      <h2>Injury details</h2>
      <p>Private. Only accident admins can see this.</p>
      <ul>
        <li>
          Injured person: {details.injured_name}
          {details.injured_age !== null ? `, age ${details.injured_age}` : ''}
          {details.is_minor ? ' (under 18)' : ''}
        </li>
        {details.is_minor ? (
          <li>
            Guardian: {details.guardian_name ?? 'Not given'}, {details.guardian_phone ?? 'no phone'}
          </li>
        ) : null}
        <li>Where hurt: {details.body_parts.map(bodyPartLabel).join(', ')}</li>
        <li>Injury: {details.injury_types.map(injuryLabel).join(', ')}</li>
        <li>Care: {treatmentLabel(details.treatment_level)}</li>
        <li>EMS called: {yesNo(details.ems_called)}</li>
        <li>AED used: {yesNo(details.aed_used)}</li>
        <li>Care refused: {yesNo(details.care_refused)}</li>
      </ul>
      <p>{details.description}</p>
      {details.is_staff_injury ? (
        <>
          <h3>Staff injury (workers&apos; comp)</h3>
          <ul>
            <li>Staff member: {employeeName ?? 'Not named'}</li>
            <li>
              Told a supervisor:{' '}
              {details.reported_to_supervisor_at
                ? formatInZone(details.reported_to_supervisor_at, zone)
                : 'Not recorded'}
            </li>
            <li>
              Missed work: {details.lost_time === null ? 'Not recorded' : yesNo(details.lost_time)}
            </li>
          </ul>
        </>
      ) : null}
    </section>
  );
}
