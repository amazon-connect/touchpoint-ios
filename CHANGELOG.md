# Changelog

Notable changes to the Amazon Connect Customer Touchpoint SDK for iOS, newest first. Versions
follow [Semantic Versioning](https://semver.org): only a major release changes or removes public
API, a minor release adds to it, and a patch release fixes bugs. Each release is a git tag equal to
`Touchpoint.version`.

Changes since the last release go under a `## [Unreleased]` heading at the top. How to release is
in [CONTRIBUTING.md](CONTRIBUTING.md#releasing).

## [Unreleased]

### Added

- Acme Bank demo app (`Demo/AcmeBank`): a fictional bank that uses the SDK through its public API.
  Offline it talks to a scripted agent; live, an AI agent drives its screens through Live Sync to help
  dispute a card charge, by chat or by an in-app call, with hand-off to a person and screen sharing.
  `make demo-project` generates its Xcode project and `make demo` builds it; a separate CI workflow
  (`demo.yml`) builds it too, outside `make check`.
- Demo backend (`Demo/backend`): an AWS CDK app that deploys what live mode needs into your account:
  the dispute AI agent (Agentic CX Designer), chat and voice contact flows, hand-off routing, and an
  IAM-authorized demo API with Cognito sign-in. The deploy stores the AI agent's Live Sync keys, and
  the API hands them to a signed-in app.

### Changed

- `TouchpointChat`: sign-in (Connect's Authenticate Customer block) hears its events on the chat
  SDK's own connection, and no longer opens a second, listen-only connection for them. The chat
  SDK floor is now 3.0.1, the first release that delivers those events. Events that are already in
  the transcript when a chat is resumed are still read back, so a pending sign-in card returns
  after a relaunch.
- `TouchpointChat`: `ConnectChatTransport.live(…, customChatClient:)` with `authentication` no
  longer requires the client to adopt `TouchpointSignInSocketProviding`, and no longer throws
  for one that doesn't. The backend route behind its `signInEventsWebSocketURL()` can be retired.

### Deprecated

- `TouchpointChat`: `TouchpointSignInSocketProviding`. The SDK no longer calls it; remove the
  conformance.

### Fixed

- `TouchpointChat`: a sign-in event read back late from an earlier sign-in no longer lands on a
  newer sign-in card. Connect's outcome events carry no session id, so the SDK compares Connect's
  own times: an outcome or a sign-in prompt sent before the card's sign-in began is ignored, and so
  is a prompt read back after its own outcome has arrived.
- `TouchpointChat`: a second sign-in that starts while the first card still asks shows its own
  card. Before, the transport moved to the new sign-in but the transcript kept the old card.
- `TouchpointChat`: a sign-in card that arrives at the end of the transcript is scrolled into view,
  as a new message is. In the half-height window it used to land below the fold.

## [1.0.0] - 2026-12-17

First stable release. From this release, public API changes follow Semantic Versioning.

### Added

- `TouchpointVoice`: `TouchpointVoiceCall(…, attributes:)` sends contact attributes, such as the
  screen the customer called from, to your backend's `startVoiceContact` on every start. A call
  started through `startContact` doesn't use them.
- README: using Touchpoint web's `chatEndpoint` and `voiceEndpoint`, with a backend to copy that
  sends web's request bodies and reads the response shapes web accepts, and the mapping from web's
  connection settings.
- `TouchpointLiveSync`: Live Sync session keys. Every connect declares `protocol=2`. The client
  takes the session key the service sends for the conversation, sends it as `nlx-session-key` on
  each context post, and reconnects with a single-use ticket from `.../reconnect-ticket`. A service that checks session
  keys can then refuse requests for the conversation that don't carry one. On a fresh connection,
  context posts wait up to 2.5 seconds for the key. Pass `sessionKeyStore:` to keep the key in the
  Keychain across a relaunch; without it the key is held in memory only. `teardown()` deletes it.
  `LiveSyncClient.sessionKey` returns it, for a Live Sync Script step your app posts itself.
- `TouchpointCore`: `TouchpointSession.startChat(credentials:)` and `startVoice(credentials:)`
  start a contact your app has already started, the counterpart of web's `details` and
  `voiceDetails` given as a value. Your backend is not called for that start; chat credentials
  are persisted for `resume(contactID:)` and forgotten at the end, as on the request path. A chat
  started this way may already be under way, so, as on a resume, Live Sync dispatch is suspended
  until its transcript has been read once connected, and stays suspended if a human agent is on
  the contact or the transcript cannot be read.
- `TouchpointVoice`: `TouchpointVoiceCall(…, startContact:)` lets your app start the call's
  contact itself, for example with `startVoice(credentials:)`. It runs inside the CallKit start
  and again on every `start()`, so Retry starts a fresh contact. Without it, nothing changes.
- `TouchpointCore`: `startChat(credentials:)` and `startVoice(credentials:)` refuse credentials
  whose `expiresAt` has passed with `credentialVendingFailed`, before anything connects or is
  persisted. The request overloads are unchanged.
- `TouchpointCore`: `startChat(credentials:)` and `startVoice(credentials:)` also take a closure
  the session calls for the credentials, web's `details` and `voiceDetails` given as a function.
  Your backend is not called; the result is checked and kept as a value is.
- `TouchpointChat`: a start that fails shows "Failed to connect. Please try again." in the
  transcript, with Start new conversation when you set `onRestart`.

### Changed

- `TouchpointLiveSync`: one `LiveSyncClient` runs a contact at a time in an app. Connecting a
  client stops any other client for the same contact, which reports `.invalidConfiguration` and
  stays stopped while the newer one runs.
- `TouchpointLiveSync`: a 403 no longer refreshes the API key every time. A refused context post
  or reconnect ticket refreshes it once. A refused handshake refreshes it once and retries at once,
  then backs off, refreshing again on every fifth refusal until a socket opens. A 401 on the
  handshake or a context post still refreshes every time.
- `TouchpointCore`: every start is `.connecting`, and `isActive`, from the call, while its
  credentials resolve, not only once they have arrived; `contactID` is `nil` until the contact
  is recorded. A
  start whose credentials fail returns to `.idle` and emits `failed` before it throws, and a
  subscriber that attaches later still hears that `failed`. An `end()` in that window returns to
  `.idle` at once, and the session can start again straight away; the abandoned start's
  credentials are discarded when they arrive. Cancelling the task that called a start, while its
  credentials resolve, is not reported as a failure.
- `TouchpointCore`: a message sent in that window (text, choice, slot or view response) is
  accepted, as web queues it, rather than refused for having no contact: its echo shows at once,
  and it goes out through the outbox once connected, or becomes `failed` if the start fails or is
  ended.

### Fixed

- `TouchpointChat`: HTML tags that touch each other in an assistant message now each take effect.
  `<br><br>` breaks the line twice, leaving a blank line as on Touchpoint for the web, where before
  both breaks were dropped and the words on either side ran together. Adjacent `<b>`, `<strong>`,
  `<i>`, `<em>`, `<s>`, `<del>`, `<strike>` and `<a>` tags now apply too, and a `<script>` or
  `<style>` next to another tag is dropped with its content instead of showing it, and the text
  after it is no longer lost.
- `TouchpointChat`: a `>` inside a quoted attribute value no longer ends an inline HTML tag. Such a
  tag was dropped whole, so a `<script>` with one showed its content and an `<a>` lost its link.
- `TouchpointChat`: a hyphenated tag name is its own tag. `<b-x>` was read as `<b>` and `<br-x>` as
  `<br>`.

## [0.1.0] - 2026-11-10

First public release.

### Added

- `TouchpointCore`: configuration, credential brokering through your `TouchpointBackend`, session
  coordination, an encrypted conversation store, theme tokens, and strings in 12 languages.
- `TouchpointChat`: chat with an Amazon Connect contact and its transcript UI: markdown, choices,
  cards and carousels, custom modalities, guide cards (Connect Views), attachments, sign-in
  (Authenticate Customer), window modes and the settings panel.
- `TouchpointVoice`: outbound WebRTC calls through CallKit, with in-app screen sharing and
  redaction.
- `TouchpointLiveSync`: Live Sync for a live chat or call: declarative actions, on-device payload
  validation, and consent and confirmation prompts.

### Requirements

- iOS 17.0 or later, Swift 6 language mode, Xcode 26 or later.
- `amazon-connect-chat-ios` 3.0.0 or later; Amazon Chime SDK for iOS (no-video-codecs) 0.27.4 or
  later.
