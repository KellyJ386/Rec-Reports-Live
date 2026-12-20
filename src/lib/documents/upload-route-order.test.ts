// The document upload route (POST /app/admin/documents/<id>/file) checks that the caller is a
// documents admin somewhere in the organization BEFORE it reads the body (20261222000700 L5), so a
// signed-in person without that access cannot make the server read up to 25 MB. A static check:
// the route needs a session and cookies, which vitest does not have.
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { describe, expect, it } from 'vitest';

const ROUTE = join(process.cwd(), 'src/app/app/admin/documents/[id]/file/route.ts');

describe('document upload route order', () => {
  it('checks documents admin, refusing with 403, before reading the body', () => {
    const src = readFileSync(ROUTE, 'utf8');
    const session = src.indexOf('await getSessionContext()');
    const gate = src.indexOf("permissionAnywhere(active.organizationId, 'documents', 'admin')");
    const refuse = src.indexOf("plain(403, 'Not allowed.')", gate);
    const body = src.indexOf('readBytesLimited(request.body');
    expect(session).toBeGreaterThan(0);
    expect(gate).toBeGreaterThan(session);
    expect(refuse).toBeGreaterThan(gate);
    expect(body).toBeGreaterThan(refuse);
  });
});
