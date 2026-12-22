import 'server-only';
// The top of a module console screen: its group, its title and its tabs (src/experiences/admin/
// admin-consoles.ts). Access comes from the same cached lookup the page already made.
import { requireAdminArea } from './access';
import { moduleConsole, type ConsoleKey } from './admin-consoles';
import { ConsoleTabs } from './console-tabs';

export async function ModuleConsole({ name }: { name: ConsoleKey }) {
  const { access } = await requireAdminArea();
  const c = moduleConsole(name, access);
  return (
    <div>
      <p className="mb-1 text-xs font-bold uppercase tracking-wider text-muted">{c.group}</p>
      <h1 className="mb-3 text-2xl font-bold tracking-tight">{c.title}</h1>
      {c.tabs.length > 1 ? <ConsoleTabs label={c.title} tabs={c.tabs} /> : null}
    </div>
  );
}
