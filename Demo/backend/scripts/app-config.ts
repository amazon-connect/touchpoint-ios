// npm run app-config
// Prints the iOS demo's live-mode settings from the stack outputs, as its LiveConfig.plist. None of
// the values is a secret.
import { ConnectClient, DescribeInstanceCommand } from '@aws-sdk/client-connect';
import { instanceId, main, region, requireOutputs } from './lib';

main(async () => {
  const o = await requireOutputs('agent');
  // The instance's access URL, for Connect Views: from its alias, so nothing has to be typed.
  const alias = (await new ConnectClient({ region: region() }).send(new DescribeInstanceCommand({ InstanceId: instanceId() }))).Instance?.InstanceAlias;
  const connectUrl = alias ? `https://${alias}.my.connect.aws` : '';
  const values: Array<[string, string]> = [
    ['ACME_LIVE_ENDPOINT', o.ApiEndpoint],
    ['ACME_LIVE_REGION', o.Region],
    ['ACME_COGNITO_USER_POOL_ID', o.UserPoolId],
    ['ACME_COGNITO_CLIENT_ID', o.UserPoolClientId],
    ['ACME_COGNITO_IDENTITY_POOL_ID', o.IdentityPoolId],
    ['ACME_CONNECT_INSTANCE_URL', connectUrl],
  ];

  console.log('# iOS — save as Demo/AcmeBank/Resources/LiveConfig.plist (gitignored), then build and run');
  console.log('<?xml version="1.0" encoding="UTF-8"?>');
  console.log('<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">');
  console.log('<plist version="1.0">\n<dict>');
  for (const [key, value] of values) console.log(`  <key>${key}</key>\n  <string>${value}</string>`);
  console.log('</dict>\n</plist>');

});
