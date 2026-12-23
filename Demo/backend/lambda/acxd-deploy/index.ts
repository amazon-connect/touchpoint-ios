// Custom resource: deploys the dispute AI agent into your Agentic CX Designer application.
//
// Reads the programmatic user's API key and the workspace id from the admin secret, then, with the
// Agentic CX Designer SDK: checks the workspace, finds the application by name, creates any missing
// context variables, creates or updates the flow, makes it the application's welcome flow, builds,
// and deploys to the environment. It writes the deployment's Live Sync keys (its alias and API key)
// into the Live Sync secret, which is all the demo API can read, and returns the alias, which the
// contact flows' Agentic CX block needs.
//
// The workspace and the application are created by you in the console (README), so a delete
// leaves them in place.
import { GetSecretValueCommand, PutSecretValueCommand, SecretsManagerClient } from '@aws-sdk/client-secrets-manager';
import type { CloudFormationCustomResourceEvent } from 'aws-lambda';
import {
  AgenticCXDesignerClient,
  CreateApplicationBuildCommand,
  CreateApplicationDeploymentCommand,
  CreateContextVariableCommand,
  CreateFlowCommand,
  GetApplicationBuildCommand,
  GetApplicationDeploymentCommand,
  GetFlowCommand,
  GetWorkspaceCommand,
  ListApplicationDeploymentsCommand,
  ListApplicationsCommand,
  ListContextVariablesCommand,
  UpdateApplicationCommand,
  UpdateApplicationDeploymentCommand,
  UpdateFlowCommand,
  type CreateFlowCommandInput,
  type DeploymentEnvironment,
  type LanguageCode,
} from 'amazon-connect-acxd-sdk';

export interface Props {
  AdminSecretId: string;
  LiveSyncSecretId: string;
  Region: string;
  ApplicationName: string;
  FlowId: string;
  Environment: string;
  LanguageCode: string;
  ContextVariables: string[];
  /** One string, so CloudFormation does not turn the flow's numbers into strings. */
  FlowJson: string;
}

/** What the handler talks to; injected so the tests can run it without AWS. */
export interface Deps {
  acxd(region: string, apiKey: string, workspaceId: string): { send(command: unknown): Promise<any> };
  getSecret(id: string): Promise<string | undefined>;
  putSecret(id: string, value: string): Promise<void>;
  sleep(ms: number): Promise<void>;
  now(): number;
}

const POLL_MS = 5000;
/** The build and the deployment share one deadline, inside the function's 14-minute timeout. */
const DEADLINE_MS = 12 * 60 * 1000;
// Never log request bodies or keys: names and statuses only.
const log = (msg: string, data: Record<string, unknown> = {}) => console.log(JSON.stringify({ msg, ...data }));

export const awsDeps: Deps = {
  acxd: (region, apiKey, workspaceId) => new AgenticCXDesignerClient({ region, apiKey, workspaceId }),
  getSecret: async (id) => (await new SecretsManagerClient({}).send(new GetSecretValueCommand({ SecretId: id }))).SecretString,
  putSecret: async (id, value) => {
    await new SecretsManagerClient({}).send(new PutSecretValueCommand({ SecretId: id, SecretString: value }));
  },
  sleep: (ms) => new Promise((r) => setTimeout(r, ms)),
  now: () => Date.now(),
};

async function loadAdminKey(deps: Deps, secretId: string): Promise<{ apiKey: string; workspaceId: string }> {
  // Read outside the try: a Secrets Manager error (access denied, throttling) must surface as itself.
  const raw = await deps.getSecret(secretId);
  let s: Record<string, unknown> = {};
  try {
    s = JSON.parse(raw ?? '{}');
  } catch {
    // Not JSON yet: the secret still holds the value it was created with.
  }
  if (typeof s.apiKey !== 'string' || !s.apiKey || typeof s.workspaceId !== 'string' || !s.workspaceId) {
    throw new Error(
      `Secret ${secretId} has no Agentic CX Designer key yet. Run npm run set-keys with the programmatic ` +
        "user's API key and your workspace id, then deploy again.",
    );
  }
  return { apiKey: s.apiKey, workspaceId: s.workspaceId };
}

/** Every page of a list call. */
async function listAll<T>(fetch: (nextToken?: string) => Promise<{ items?: T[]; nextToken?: string }>): Promise<T[]> {
  const all: T[] = [];
  let nextToken: string | undefined;
  do {
    const page = await fetch(nextToken);
    all.push(...(page.items ?? []));
    nextToken = page.nextToken;
  } while (nextToken);
  return all;
}

export async function deploy(p: Props, deps: Deps = awsDeps): Promise<Record<string, string>> {
  const deadline = deps.now() + DEADLINE_MS;
  const waitFor = async <T>(what: string, get: () => Promise<T>, done: (r: T) => boolean, failed: (r: T) => boolean, status: (r: T) => unknown) => {
    while (deps.now() < deadline) {
      const r = await get();
      if (done(r)) return r;
      if (failed(r)) throw new Error(`${what} failed: ${String(status(r))}`);
      await deps.sleep(POLL_MS);
    }
    throw new Error(`${what} did not finish in time`);
  };

  const { apiKey, workspaceId } = await loadAdminKey(deps, p.AdminSecretId);
  const client = deps.acxd(p.Region, apiKey, workspaceId);

  // Workspace: fail with a clear message if the key cannot open it.
  try {
    await client.send(new GetWorkspaceCommand({ workspaceId }));
  } catch (err) {
    throw new Error(
      `The API key cannot open workspace ${workspaceId} (${(err as Error).name}). Check the key is not revoked, ` +
        'the workspace id is right, and the programmatic user is Workspace administrator on that workspace.',
    );
  }

  // Application: created by you in the console, found here by name.
  const apps = await listAll<{ applicationId?: string; name?: string }>((nextToken) =>
    client.send(new ListApplicationsCommand({ maxResults: 100, nextToken })),
  );
  const app = apps.find((a) => a.name === p.ApplicationName);
  if (!app?.applicationId) {
    throw new Error(`No application named "${p.ApplicationName}" in the workspace. Create it in Agentic CX Designer first.`);
  }
  const applicationIdentifier = app.applicationId;

  // Context variables the contact flows pass in.
  const variables = await listAll<{ name?: string }>((nextToken) => client.send(new ListContextVariablesCommand({ nextToken })));
  const existing = new Set(variables.map((v) => v.name));
  for (const name of p.ContextVariables.filter((n) => !existing.has(n))) {
    await client.send(new CreateContextVariableCommand({ name, schema: { type: 'string', isSensitive: false }, disallowExternalModification: false }));
    log('context variable created', { name });
  }

  // The flow: update in place if it exists. Only "not found" means it doesn't; any other error stops.
  const flow = JSON.parse(p.FlowJson) as Omit<CreateFlowCommandInput, 'flowId'>;
  let exists = true;
  try {
    await client.send(new GetFlowCommand({ flowIdentifier: p.FlowId }));
  } catch (err) {
    if ((err as Error).name !== 'ResourceNotFoundException') throw err;
    exists = false;
  }
  if (exists) await client.send(new UpdateFlowCommand({ ...flow, flowIdentifier: p.FlowId }));
  else await client.send(new CreateFlowCommand({ ...flow, flowId: p.FlowId }));
  log(exists ? 'flow updated' : 'flow created', { flowId: p.FlowId });

  // The flow is the application's welcome flow. One update: splitting flows and settings drops settings.
  await client.send(
    new UpdateApplicationCommand({
      applicationIdentifier,
      flows: [{ flowId: p.FlowId }],
      settings: { defaultFlows: { welcome: { flowId: p.FlowId } } },
    }),
  );

  // Build, then deploy (update the environment's deployment if there is one).
  const build = (await client.send(new CreateApplicationBuildCommand({ applicationIdentifier, description: 'Deployed by AWS CDK' }))) as { buildId?: string };
  const buildIdentifier = build.buildId;
  if (!buildIdentifier) throw new Error('The build was not created');
  await waitFor(
    'Build',
    () => client.send(new GetApplicationBuildCommand({ applicationIdentifier, buildIdentifier })) as Promise<{ status?: string }>,
    (r) => r.status === 'BUILT',
    (r) => /fail/i.test(r.status ?? ''),
    (r) => r.status,
  );
  log('built', { buildIdentifier });

  const deployments = await listAll<{ deploymentId?: string; environment?: string }>((nextToken) =>
    client.send(new ListApplicationDeploymentsCommand({ applicationIdentifier, nextToken })),
  );
  const current = deployments.find((d) => d.environment === p.Environment);
  const common = {
    applicationIdentifier,
    buildIdentifier,
    environment: p.Environment as DeploymentEnvironment,
    languageCodes: [p.LanguageCode as LanguageCode],
    description: 'Deployed by AWS CDK',
  };
  const started = (await (current?.deploymentId
    ? client.send(new UpdateApplicationDeploymentCommand({ ...common, deploymentIdentifier: current.deploymentId }))
    : client.send(new CreateApplicationDeploymentCommand(common)))) as { deploymentId?: string };
  const deploymentIdentifier = started.deploymentId ?? current?.deploymentId;
  if (!deploymentIdentifier) throw new Error('The deployment was not created');

  const deployed = await waitFor(
    'Deployment',
    () =>
      client.send(new GetApplicationDeploymentCommand({ applicationIdentifier, deploymentIdentifier })) as Promise<{
        deploymentStatus?: string;
        deploymentAlias?: string;
        apiKey?: string;
      }>,
    (r) => r.deploymentStatus === 'deployed',
    (r) => /fail|error/i.test(r.deploymentStatus ?? ''),
    (r) => r.deploymentStatus,
  );
  if (!deployed.deploymentAlias) throw new Error(`Deployment ${deploymentIdentifier} has no alias`);
  if (!deployed.apiKey) throw new Error(`Deployment ${deploymentIdentifier} returned no API key`);
  log('deployed', { deploymentIdentifier, environment: p.Environment });

  // The app's Live Sync keys: the only secret the internet-facing API can read.
  await deps.putSecret(p.LiveSyncSecretId, JSON.stringify({ deploymentKey: deployed.deploymentAlias, apiKey: deployed.apiKey }));
  log('live sync keys stored');

  return { WorkspaceId: workspaceId, ApplicationId: applicationIdentifier, DeploymentAlias: deployed.deploymentAlias };
}

export const handler = async (event: CloudFormationCustomResourceEvent) => {
  log('event', { requestType: event.RequestType, logicalResourceId: event.LogicalResourceId });
  if (event.RequestType === 'Delete') {
    // The application belongs to you (you created it in the console): leave it in place.
    return { PhysicalResourceId: event.PhysicalResourceId };
  }
  const props = event.ResourceProperties as unknown as Props;
  const data = await deploy(props);
  return { PhysicalResourceId: `${data.WorkspaceId}/${data.ApplicationId}`, Data: data };
};
