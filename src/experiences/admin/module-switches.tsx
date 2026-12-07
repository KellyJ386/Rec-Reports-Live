// On and off switches for a location's modules. Server component: each row is a small form.
// A core module is shown as always on, with no switch. Only an organization admin turns a module
// off (the database refuses anyone else), so others only see the switch to turn one back on.
import { ActionForm } from './action-form';
import { setLocationModuleAction } from './actions/modules';
import { isCoreModule } from '@/domains/organizations';

export function ModuleSwitches({
  locationId,
  modules,
  disabled,
  canTurnOff,
}: {
  locationId: string;
  modules: readonly { key: string; name: string }[];
  disabled: readonly string[];
  canTurnOff: boolean;
}) {
  const off = new Set(disabled);
  return (
    <ul>
      {modules.map((m) => {
        const core = isCoreModule(m.key);
        const isOff = !core && off.has(m.key);
        return (
          <li key={m.key}>
            <p>
              {m.name}: {core ? 'always on' : isOff ? 'off' : 'on'}
            </p>
            {core || (!isOff && !canTurnOff) ? null : (
              <ActionForm
                action={setLocationModuleAction}
                submitLabel={isOff ? `Turn on ${m.name}` : `Turn off ${m.name}`}
              >
                <input type="hidden" name="location_id" value={locationId} />
                <input type="hidden" name="module_key" value={m.key} />
                <input type="hidden" name="enabled" value={isOff ? 'on' : 'off'} />
              </ActionForm>
            )}
          </li>
        );
      })}
    </ul>
  );
}
