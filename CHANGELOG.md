# Changelog

Notable changes to the Amazon Connect Customer Touchpoint SDK for iOS, newest first. Versions
follow [Semantic Versioning](https://semver.org). Until 1.0.0, a minor release may change the
public API; a patch release never does. Each release is a git tag equal to `Touchpoint.version`.

Changes since the last release go under a `## [Unreleased]` heading at the top. How to release is
in [CONTRIBUTING.md](CONTRIBUTING.md#releasing).

## [Unreleased]

### Added

- `TouchpointCore`: `TouchpointSession.startChat(credentials:)` and `startVoice(credentials:)`
  start a contact your app has already started, the counterpart of web's `details` and
  `voiceDetails` given as a value. Your backend is not called for that start; chat credentials
  are persisted for `resume(contactID:)` and forgotten at the end, as on the request path.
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

- `TouchpointCore`: every start is `.connecting` from the call, while its credentials resolve,
  not only once they have arrived; `contactID` is `nil` until they do. A start whose credentials
  fail returns to `.idle` and emits `failed` before it throws; an `end()` in that window returns
  to `.idle` at once.
- `TouchpointCore`: a message sent in that window (text, choice, slot or view response) is
  accepted, as web queues it, rather than refused for having no contact: its echo shows at once,
  and it goes out through the outbox once connected, or becomes `failed` if the start fails or is
  ended.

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
