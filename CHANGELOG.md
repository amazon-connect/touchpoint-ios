# Changelog

Notable changes to the Amazon Connect Customer Touchpoint SDK for iOS, newest first. Versions
follow [Semantic Versioning](https://semver.org). Until 1.0.0, a minor release may change the
public API; a patch release never does. Each release is a git tag equal to `Touchpoint.version`.

Changes since the last release go under a `## [Unreleased]` heading at the top. How to release is
in [CONTRIBUTING.md](CONTRIBUTING.md#releasing).

## [Unreleased]

### Added

- `TouchpointLiveSync`: Live Sync session keys. Every connect declares `protocol=2`. The client
  takes the session key the service sends for the conversation, sends it as `nlx-session-key` on
  each context post, and reconnects with a single-use ticket from `.../reconnect-ticket`. A service that checks session
  keys can then refuse requests for the conversation that don't carry one. On a fresh connection,
  context posts wait up to 2.5 seconds for the key. Pass `sessionKeyStore:` to keep the key in the
  Keychain across a relaunch; without it the key is held in memory only. `teardown()` deletes it.
  `LiveSyncClient.sessionKey` returns it, for a Live Sync Script step your app posts itself.

### Changed

- `TouchpointLiveSync`: one `LiveSyncClient` runs a contact at a time in an app. Connecting a
  client stops any other client for the same contact, which reports `.invalidConfiguration` and
  stays stopped while the newer one runs.
- `TouchpointLiveSync`: a 403 no longer refreshes the API key every time. A refused context post
  or reconnect ticket refreshes it once. A refused handshake refreshes it once and retries at once,
  then backs off, refreshing again on every fifth refusal until a socket opens. A 401 on the
  handshake or a context post still refreshes every time.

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
