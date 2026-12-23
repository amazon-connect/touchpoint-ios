import { Stack, Validations } from 'aws-cdk-lib';
import { AwsSolutionsChecks } from 'cdk-nag';
import { IConstruct } from 'constructs';

/**
 * Security checks on every synth, and the findings this demo accepts, each with its reason.
 *
 * cdk-nag's AWS Solutions pack runs on both stacks; an unacknowledged error fails `cdk synth` (and so
 * CI). Each acknowledgement is attached to the construct it is about, not to a whole stack, so a
 * resource added later is checked in full. They are also written into the templates' Metadata.
 *
 * Everything accepted here is a cost or an operational choice for a short-lived demo in your own
 * account, not a gap in who can reach what: every API route still requires AWS_IAM, and every role
 * is scoped to this demo's resources.
 */
export function applySecurityChecks(app: IConstruct, base: Stack, agent: Stack): void {
  Validations.of(app).addPlugins(new AwsSolutionsChecks(app, { writeSuppressionsToCloudFormation: true }));

  acknowledge(base.node.findChild('DemoUsers'), {
    'AwsSolutions-COG2': 'Demo users are synthetic, created by the deployer, and the demo app signs in with a username and password only. A production app uses its own sign-in, with MFA.',
    'AwsSolutions-COG8': 'The Essentials feature plan keeps the demo free to run; threat protection (Plus) is a paid feature this demo does not need.',
  });
  acknowledge(base.node.findChild('AcxdAdminKey'), {
    'AwsSolutions-SMG4': "The Agentic CX Designer programmatic user's key is rotated by hand (generate a new key, run npm run set-keys, delete the old one), which is accepted for a demo.",
  });

  const basicExecution = {
    'AwsSolutions-IAM4[Policy::arn:<AWS::Partition>:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole]':
      'The managed basic execution policy grants CloudWatch Logs writes only.',
  };
  const acxd = agent.node.findChild('Acxd');
  acknowledge(acxd.node.findChild('DeployFunction'), basicExecution);
  acknowledge(acxd.node.findChild('Provider'), {
    ...basicExecution,
    'AwsSolutions-IAM5[Resource::<AcxdDeployFunctionA93E55FD.Arn>:*]':
      'The CDK custom resource framework may invoke any version of the one deploy function it fronts.',
    'AwsSolutions-L1': "The CDK custom resource framework's own function: its runtime is set by aws-cdk-lib. The demo's functions use the latest Node.js runtime.",
  });
  acknowledge(agent.node.findChild('DemoApi'), basicExecution);
  acknowledge(agent.node.findChild('LiveSyncKeys'), {
    'AwsSolutions-SMG4': "The AI agent's Live Sync keys change only when the deployment is replaced; rotating them by hand is accepted for a demo.",
  });
  acknowledge(agent.node.findChild('Agents').node.findChild('AgentPassword'), {
    'AwsSolutions-SMG4': "The agent user's initial password, which Amazon Connect requires the agent to change at first sign-in.",
  });
}

function acknowledge(scope: IConstruct, findings: Record<string, string>): void {
  for (const [id, reason] of Object.entries(findings)) Validations.of(scope).acknowledge({ id, reason });
}
