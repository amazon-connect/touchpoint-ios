# Acme Bank demo backend (AWS CDK)

The backend for **Acme Bank**, the demo app in the Amazon Connect Customer Touchpoint SDK for iOS
([`Demo/AcmeBank`](../AcmeBank/README.md)); an Android demo is coming soon. Deploy it into your own AWS account and
the demo's **live mode** talks to your Amazon Connect Customer instance, where an AI agent built in
Agentic CX Designer drives the app through **Live Sync** to help a customer dispute a card charge — by
chat or by an in-app call — and can hand the customer to a person who sees their screen.

## Quick start

```sh
cd Demo/backend
cp .env.example .env              # set INSTANCE_ID and AWS_REGION
npm ci
npm run doctor                    # checks your setup and says what to do next

npm run deploy:base               # user pool + admin key secret       (~2 min)
npm run create-user               # a demo user, with a password you choose

# Console: in Agentic CX Designer, create an application named "acme-dispute" and a
#          programmatic user with an API key (step 2 below)
npm run set-keys

npm run deploy                    # AI agent, contact flows, API       (~5 min)
npm run verify                    # the API refuses anonymous callers

npm run app-config                # settings for the iOS demo
```

`npm run doctor` changes nothing: run it at any point to see what's missing and the next step.

## What it deploys

| Stack | Resources |
|---|---|
| `TouchpointDemo` | An Amazon Cognito user pool for demo users (no self sign-up); an AWS Secrets Manager secret for the Agentic CX Designer programmatic user's key |
| `TouchpointDemoAgent` | The dispute AI agent, deployed with the [Agentic CX Designer SDK](https://www.npmjs.com/package/amazon-connect-acxd-sdk) from a CloudFormation custom resource; a secret for the deployment's Live Sync keys, which the deploy writes; chat and voice contact flows (Amazon Connect agentic voice); hand-off routing; the demo API (Amazon API Gateway HTTP API and AWS Lambda); a Cognito identity pool |

**In your existing Amazon Connect Customer instance**, the agent stack creates: hours of operation
(24/7), a queue (`touchpoint-demo-support`), a routing profile, a security profile, an agent user
(`touchpoint-agent`) and the two contact flows. All are removed with the stack.

The demo API:

| Route | What it does |
|---|---|
| `POST /chat/start` | `StartChatContact` on the chat flow |
| `POST /voice/start` | `StartWebRTCContact` (in-app call) on the voice flow, with screen sharing when asked |
| `POST /livesync/credentials` | The deployment's Live Sync keys, so the app never carries them |

**Every route requires AWS_IAM (SigV4).** A demo user signs in to the user pool, and the identity pool
trades the ID token for temporary credentials whose role can call these three routes and nothing else.
The Lambda function can start chats and in-app calls on your one instance and these two flows, and can
read the Live Sync secret only, never the admin key.

**Security checks.** Every `cdk synth` runs [cdk-nag](https://github.com/cdklabs/cdk-nag)'s AWS Solutions
checks and fails on a new finding. The findings this demo accepts — no MFA, Cognito's Essentials plan,
no secret rotation, and the CDK custom resource framework's own role and runtime — are listed with
their reasons in `lib/security.ts`.

> A production app does not give AWS credentials to the device: it authenticates its own users, and its
> own backend starts the contact. This shape lets a sample reach a real instance without an app server.

## Prerequisites

- An Amazon Connect Customer instance in a
  [Region where Agentic CX Designer is available](https://docs.aws.amazon.com/connect/latest/adminguide/regions.html#agentic-cx_region),
  with inbound calls turned on and an **Agentic CX Designer workspace** (created the first time you open
  Agentic CX Designer from the instance's admin website).
- The instance must use **Connect-managed identity** (users stored in Amazon Connect): the stack creates
  the agent user with a password, which instances using SAML or an existing directory don't allow.
- Node.js 22 or later, and AWS credentials for the account (your default credentials, or `AWS_PROFILE`
  in `.env`).
- The account and Region bootstrapped for AWS CDK. Only if AWS CDK has never been used there:
  `npx cdk bootstrap aws://<account-id>/<region>` (`npm run doctor` checks).

## Step by step

### 1. Deploy the base stack and create a demo user

```sh
npm run deploy:base
npm run create-user        # prompts for a username (default jordan) and a password, without echo
```

AWS CDK shows any IAM changes and asks you to confirm them before it deploys.

### 2. Create the Agentic CX Designer key (console)

Create the application and its programmatic user in the console; the programmatic user's key can
only be generated there.

1. In the Amazon Connect admin website, open **Agentic CX Designer** and your workspace.
2. Create an application named **`acme-dispute`**, for this demo only. Leave its settings: every
   deploy takes the application over, replacing its flow list and its welcome flow with the
   dispute flow.
3. Under **Workspace > Users > API Access**, create a programmatic user with the **Workspace
   administrator** role on this workspace only, then **Generate API key** (it is shown once).
4. Run `npm run set-keys` and paste the key and the workspace id (from the browser URL:
   `…/acxd/w/<workspace-id>/applications`). Nothing is echoed or written to disk.

### 3. Deploy the AI agent, flows and API

```sh
npm run deploy
npm run verify
```

The custom resource creates the context variables and the dispute flow, builds and deploys
`acme-dispute`, and writes the deployment's Live Sync keys into the Live Sync secret. The stack then
creates the contact flows, the hand-off routing and the API. If the admin key is missing, the deploy
stops and says so.

`verify` sends an unsigned request and one with a forged signature and requires both to be refused
before it sends one signed with your credentials. If either succeeds it prints `EXPOSED` and fails.

### 4. Connect a demo app

```sh
npm run app-config
```

prints the iOS `LiveConfig.plist`. Save it as
`Demo/AcmeBank/Resources/LiveConfig.plist` (gitignored), then from the repository root run
`make demo-project`, open `Demo/AcmeBank/AcmeBank.xcodeproj`, build and run, and sign in as your demo
user. The app starts in live mode, and the SDK gets the Live Sync keys from the backend when Live Sync
connects.

## Hand-off and screen sharing (optional)

When the customer asks for a person, the AI agent escalates and the contact flow transfers the chat or
call to the `touchpoint-demo-support` queue. On an in-app call the agent can then see the customer's app.
Screen sharing needs a physical phone: the iOS Simulator has no ReplayKit.

When the app asks for screen sharing, `POST /voice/start` allows the customer `ScreenShare: SEND` and
the agent `Video: SEND` and `ScreenShare: SEND`. The agent's `Video` is needed: without it, the agent
workspace doesn't offer the screen-sharing control for the call. The customer's camera is never
requested.

1. In the AWS Secrets Manager console, open `touchpoint-demo/agent-password` and copy the agent's
   initial password.
2. Sign in to `https://<instance-alias>.my.connect.aws/agent-app-v2` as `touchpoint-agent`, set a new
   password, allow the microphone, and go **Available**.
3. In the demo on a phone: Support > **Call us**, then ask for a person.
4. Accept the call, then start screen sharing; on the phone, tap the share control on the call bar and
   accept the prompt. Views marked `touchpointScreenShareRedacted()` are blacked out.

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| Deploy fails: "has no Agentic CX Designer key yet" | Run `npm run set-keys` first |
| Deploy fails: "No application named acme-dispute" | Create it in Agentic CX Designer with exactly that name |
| Deploy fails: "cannot open workspace" | The key was revoked, the workspace id is wrong, or the programmatic user is not Workspace administrator |
| Deploy fails creating the agent user | The instance doesn't use Connect-managed identity (see Prerequisites) |
| App: "Sign-in is unavailable right now (ResourceNotFoundException)" | The app has the wrong Region or pool ids. Regenerate the settings with `npm run app-config` |
| `/livesync/credentials` returns 503 | The deploy hasn't stored the Live Sync keys; run `npm run deploy` again and check its log |
| Live Sync connected but the screen doesn't move | The AI agent can only call actions the current screen advertises; the debug overlay in the demo shows which |
| A chat started by your own test client never gets a greeting | The contact flow starts only once the customer's participant websocket is open; `CreateParticipantConnection` needs both `WEBSOCKET` and `CONNECTION_CREDENTIALS` |
| Anything else | Turn on flow logs (`npm run doctor` checks) and look in `/aws/connect/<instance-alias>`; the API's access logs are in the `…DemoApiAccessLogs…` log group |

## Costs

You pay for what you use: Amazon Connect Customer chat and in-app calling, Agentic CX Designer, API
Gateway, Lambda, Cognito and Secrets Manager. Idle, the backend costs very little (three secrets and the
always-on pieces of your instance). See [Amazon Connect pricing](https://aws.amazon.com/connect/pricing/)
and the pricing page for each service.

## Clean up

```sh
npm run destroy                       # removes both stacks
npm run destroy -- --delete-acxd-app  # also deletes the acme-dispute application and its flow
```

Then delete the programmatic user in Agentic CX Designer (**Workspace > Users > API Access**).

## Development

The AI agent's actions are declared from the app's own schemas in
`Demo/AcmeBank/Resources/ActionContract`, so a change to an action there changes the agent too.

```sh
npm test         # action contract, flow, routing, API validation and deploy-handler tests (CI runs these)
npm run build    # type-check
npm run synth    # CloudFormation templates
```
