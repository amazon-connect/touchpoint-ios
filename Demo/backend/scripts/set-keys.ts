// npm run set-keys — stores the Agentic CX Designer programmatic user's API key and the workspace id
// in the admin secret, before `npm run deploy`. Typed without echo; nothing is written to disk.
import { PutSecretValueCommand, SecretsManagerClient } from '@aws-sdk/client-secrets-manager';
import { ADMIN_SECRET_NAME } from '../lib/config';
import { fail, main, prompt, region, requireOutputs } from './lib';

main(async () => {
  await requireOutputs('base');
  console.log('From Agentic CX Designer: Workspace > Users > API Access (programmatic user, Workspace administrator).');
  const apiKey = await prompt('Programmatic user API key: ', true);
  if (!/^acxd_live_[A-Za-z0-9._-]{8,}$/.test(apiKey)) fail('That does not look like an Agentic CX Designer API key (acxd_live_…).');
  console.log('The workspace id is in the browser URL: …/acxd/w/<workspace-id>/applications');
  const workspaceId = await prompt('Workspace id: ');
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(workspaceId)) fail('That does not look like a workspace id (a UUID).');
  await new SecretsManagerClient({ region: region() }).send(
    new PutSecretValueCommand({ SecretId: ADMIN_SECRET_NAME, SecretString: JSON.stringify({ apiKey, workspaceId }) }),
  );
  console.log('✔ Saved. Next: npm run deploy');
});
