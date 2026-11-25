import assert from 'node:assert/strict';
import { test } from 'node:test';
import { deploy, type Deps, type Props } from '../lambda/acxd-deploy/index';

const props: Props = {
  AdminSecretId: 'admin',
  LiveSyncSecretId: 'livesync',
  Region: 'us-west-2',
  ApplicationName: 'acme-dispute',
  FlowId: 'acmedispute',
  Environment: 'production',
  LanguageCode: 'en-US',
  ContextVariables: ['channel', 'screen'],
  FlowJson: JSON.stringify({ description: 'test', nodes: {} }),
};

type Handler = (input: Record<string, unknown>) => unknown;

/** A fake Agentic CX Designer: each command name answers from `overrides`, else a working default. */
function fake(overrides: Record<string, Handler> = {}) {
  const calls: string[] = [];
  const secrets: Record<string, string> = { admin: JSON.stringify({ apiKey: 'acxd_live_test', workspaceId: 'ws' }) };
  let clock = 0;
  const defaults: Record<string, Handler> = {
    GetWorkspaceCommand: () => ({}),
    ListApplicationsCommand: () => ({ items: [{ applicationId: 'app-1', name: 'acme-dispute' }] }),
    ListContextVariablesCommand: () => ({ items: [{ name: 'channel' }] }),
    CreateContextVariableCommand: () => ({}),
    GetFlowCommand: () => ({}),
    UpdateFlowCommand: () => ({}),
    CreateFlowCommand: () => ({}),
    UpdateApplicationCommand: () => ({}),
    CreateApplicationBuildCommand: () => ({ buildId: 'build-1' }),
    GetApplicationBuildCommand: () => ({ status: 'BUILT' }),
    ListApplicationDeploymentsCommand: () => ({ items: [] }),
    CreateApplicationDeploymentCommand: () => ({ deploymentId: 'dep-1' }),
    UpdateApplicationDeploymentCommand: () => ({ deploymentId: 'dep-1' }),
    GetApplicationDeploymentCommand: () => ({ deploymentStatus: 'deployed', deploymentAlias: 'alias-1', apiKey: 'ls-key' }),
  };
  const deps: Deps = {
    acxd: () => ({
      send: async (command: unknown) => {
        const name = (command as object).constructor.name;
        calls.push(name);
        const h = overrides[name] ?? defaults[name];
        if (!h) throw new Error(`unexpected ${name}`);
        return h((command as { input: Record<string, unknown> }).input);
      },
    }),
    getSecret: async (id) => secrets[id],
    putSecret: async (id, value) => { secrets[id] = value; },
    sleep: async (ms) => { clock += ms; },
    now: () => clock,
  };
  return { deps, calls, secrets };
}

test('a first deploy creates the flow and the missing context variable, and stores the Live Sync keys', async () => {
  const f = fake({ GetFlowCommand: () => { throw Object.assign(new Error('no flow'), { name: 'ResourceNotFoundException' }); } });
  const out = await deploy(props, f.deps);
  assert.equal(out.DeploymentAlias, 'alias-1');
  assert.ok(f.calls.includes('CreateFlowCommand'));
  assert.ok(!f.calls.includes('UpdateFlowCommand'));
  assert.equal(f.calls.filter((c) => c === 'CreateContextVariableCommand').length, 1, 'only "screen" was missing');
  assert.deepEqual(JSON.parse(f.secrets.livesync), { deploymentKey: 'alias-1', apiKey: 'ls-key' });
});

test('a redeploy updates the flow and the existing deployment in place', async () => {
  const f = fake({ ListApplicationDeploymentsCommand: () => ({ items: [{ deploymentId: 'dep-1', environment: 'production' }] }) });
  await deploy(props, f.deps);
  assert.ok(f.calls.includes('UpdateFlowCommand'));
  assert.ok(f.calls.includes('UpdateApplicationDeploymentCommand'));
  assert.ok(!f.calls.includes('CreateApplicationDeploymentCommand'));
});

test('a GetFlow error other than "not found" stops the deploy instead of creating a second flow', async () => {
  const f = fake({ GetFlowCommand: () => { throw Object.assign(new Error('slow down'), { name: 'ThrottlingException' }); } });
  await assert.rejects(deploy(props, f.deps), /slow down/);
  assert.ok(!f.calls.includes('CreateFlowCommand'));
});

test('the application is found on a later page', async () => {
  const f = fake({
    ListApplicationsCommand: (input) =>
      input.nextToken ? { items: [{ applicationId: 'app-2', name: 'acme-dispute' }] } : { items: [{ applicationId: 'x', name: 'other' }], nextToken: 'p2' },
  });
  const out = await deploy(props, f.deps);
  assert.equal(out.ApplicationId, 'app-2');
});

test('a missing application says to create it', async () => {
  const f = fake({ ListApplicationsCommand: () => ({ items: [] }) });
  await assert.rejects(deploy(props, f.deps), /No application named "acme-dispute"/);
});

test('no admin key says to run set-keys', async () => {
  const f = fake();
  f.secrets.admin = 'generated-by-secrets-manager';
  await assert.rejects(deploy(props, f.deps), /npm run set-keys/);
});

test('a build that never finishes times out within the shared deadline', async () => {
  const f = fake({ GetApplicationBuildCommand: () => ({ status: 'BUILDING' }) });
  await assert.rejects(deploy(props, f.deps), /Build did not finish in time/);
});

test('a deployment without an API key fails rather than storing half the keys', async () => {
  const f = fake({ GetApplicationDeploymentCommand: () => ({ deploymentStatus: 'deployed', deploymentAlias: 'alias-1' }) });
  await assert.rejects(deploy(props, f.deps), /returned no API key/);
  assert.equal(f.secrets.livesync, undefined);
});
