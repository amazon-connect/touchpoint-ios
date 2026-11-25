import { CfnOutput, Duration, RemovalPolicy, Stack, StackProps } from 'aws-cdk-lib';
import * as cognito from 'aws-cdk-lib/aws-cognito';
import * as secretsmanager from 'aws-cdk-lib/aws-secretsmanager';
import { Construct } from 'constructs';
import { ADMIN_SECRET_NAME, PROJECT_PREFIX } from './config';

/**
 * Step 1. Two things the rest needs before the console step:
 *
 * - The **user pool** the demo app signs in to. No self sign-up: you create the demo user yourself
 *   (README), so nobody else can get credentials for your API.
 * - The **admin secret** for the Agentic CX Designer programmatic user's key and the workspace id,
 *   which you store with `npm run set-keys`: that key can only be created in the console.
 */
export class BaseStack extends Stack {
  readonly userPool: cognito.UserPool;
  readonly userPoolClient: cognito.UserPoolClient;
  readonly secret: secretsmanager.Secret;

  constructor(scope: Construct, id: string, props: StackProps) {
    super(scope, id, props);

    this.userPool = new cognito.UserPool(this, 'DemoUsers', {
      userPoolName: `${PROJECT_PREFIX}-users`,
      selfSignUpEnabled: false,
      signInAliases: { username: true },
      passwordPolicy: { minLength: 12, requireDigits: true, requireLowercase: true, requireUppercase: true, requireSymbols: true },
      accountRecovery: cognito.AccountRecovery.NONE,
      featurePlan: cognito.FeaturePlan.ESSENTIALS,
      removalPolicy: RemovalPolicy.DESTROY,
    });

    // The demo app signs in with username and password straight to Cognito (no hosted UI), so the
    // client has no secret (a mobile app cannot keep one) and no OAuth grants or callback URLs.
    this.userPoolClient = this.userPool.addClient('DemoApp', {
      userPoolClientName: `${PROJECT_PREFIX}-app`,
      generateSecret: false,
      authFlows: { userPassword: true },
      disableOAuth: true,
      preventUserExistenceErrors: true,
      accessTokenValidity: Duration.hours(1),
      idTokenValidity: Duration.hours(1),
      refreshTokenValidity: Duration.days(1),
    });

    // Created with a generated value and no template, so a later deploy never resets the key you
    // stored; the agent stack refuses to deploy until `npm run set-keys` has stored one.
    this.secret = new secretsmanager.Secret(this, 'AcxdAdminKey', {
      secretName: ADMIN_SECRET_NAME,
      description: "Agentic CX Designer programmatic user's API key and workspace id, for deploying the Touchpoint demo's AI agent",
      removalPolicy: RemovalPolicy.DESTROY,
    });

    new CfnOutput(this, 'UserPoolId', { value: this.userPool.userPoolId });
    new CfnOutput(this, 'UserPoolClientId', { value: this.userPoolClient.userPoolClientId });
    new CfnOutput(this, 'SecretName', {
      value: this.secret.secretName,
      description: 'npm run set-keys stores the Agentic CX Designer key and workspace id here',
    });
  }
}
