#if canImport(AmazonConnectChatIOS)
import AmazonConnectChatIOS
import AWSConnectParticipant
import Foundation
import Testing
import TouchpointCore
@testable import TouchpointChat

// The real driver over a fake vendor session and client. Built only where the chat SDK links
// (iOS), so these run on a simulator, not in `swift test` on macOS.

private let initiated = "application/vnd.amazonaws.connect.event.authentication.initiated"
private let succeeded = "application/vnd.amazonaws.connect.event.authentication.succeeded"
private let typing = "application/vnd.amazonaws.connect.event.typing"

/// `ChatSessionProtocol` with only what the driver touches doing anything.
private final class FakeVendorSession: ChatSessionProtocol, @unchecked Sendable {
    var connectionToken: String? = "ct-1"
    private(set) var connects = 0

    func configure(config: GlobalConfig) {}
    func getConnectionDetailsProvider() -> ConnectionDetailsProviderProtocol { Provider(token: connectionToken) }
    func connect(chatDetails: ChatDetails, completion: @escaping (Result<Void, Error>) -> Void) { connects += 1; completion(.success(())) }
    func disconnect(completion: @escaping (Result<Void, Error>) -> Void) { completion(.success(())) }
    func suspendWebSocketConnection() {}
    func resumeWebSocketConnection() {}
    func reset() {}
    func sendMessage(contentType: ContentType, message: String, completion: @escaping (Result<Void, Error>) -> Void) {}
    func resendFailedMessage(messageId: String, completion: @escaping (Result<Void, Error>) -> Void) {}
    func sendEvent(event: ContentType, content: String, completion: @escaping (Result<Void, Error>) -> Void) {}
    func sendMessageReceipt(for transcriptItem: AmazonConnectChatIOS.TranscriptItem, eventType: MessageReceiptType) {}
    func getTranscript(scanDirection: ScanDirection?, sortOrder: SortKey?, maxResults: NSNumber?, nextToken: String?,
                       startPosition: String?, completion: @escaping (Result<TranscriptResponse, Error>) -> Void) {}
    func sendAttachment(file: URL, completion: @escaping (Result<Void, Error>) -> Void) {}
    func downloadAttachment(attachmentId: String, filename: String, completion: @escaping (Result<URL, Error>) -> Void) {}
    func getAttachmentDownloadUrl(attachmentId: String, completion: @escaping (Result<URL, Error>) -> Void) {}
    func isChatSessionActive() -> Bool { true }

    var onConnectionEstablished: (() -> Void)?
    var onConnectionReEstablished: (() -> Void)?
    var onConnectionBroken: (() -> Void)?
    var onMessageReceived: ((AmazonConnectChatIOS.TranscriptItem) -> Void)?
    var onTranscriptUpdated: ((TranscriptData) -> Void)?
    var onChatEnded: (() -> Void)?
    var onDeepHeartbeatFailure: (() -> Void)?
    var onParticipantIdle: ((Event?) -> Void)?
    var onParticipantReturned: ((Event?) -> Void)?
    var onAutoDisconnection: ((Event?) -> Void)?
    var onTyping: ((Event?) -> Void)?
    var onReadReceipt: ((Event?) -> Void)?
    var onDeliveredReceipt: ((Event?) -> Void)?
    var onParticipantInvited: ((Event?) -> Void)?
    var onChatRehydrated: ((Event?) -> Void)?
    var onTransferSucceeded: ((Event?) -> Void)?
    var onTransferFailed: ((Event?) -> Void)?
    var onAuthenticationEvent: ((Event?) -> Void)?

    private struct Provider: ConnectionDetailsProviderProtocol {
        let token: String?
        func updateChatDetails(newDetails: ChatDetails) {}
        func getConnectionDetails() -> ConnectionDetails? {
            token.map { ConnectionDetails(websocketUrl: "wss://example.invalid", connectionToken: $0, expiry: nil) }
        }
        func updateConnectionDetails(newDetails: ConnectionDetails) {}
        func getChatDetails() -> ChatDetails? { nil }
        func isChatSessionActive() -> Bool { true }
        func setChatSessionState(isActive: Bool) {}
        func reset() {}
    }
}

/// The vendor's `AWSClient`, answering `getTranscript` from a script and recording every call the
/// driver could make to open a connection of its own.
private final class RecordingClient: AWSClient, @unchecked Sendable {
    private let lock = NSLock()
    private var _transcriptRequests: [GetTranscriptInput] = []
    private var _connectionRequests = 0
    var transcript: [ConnectParticipantClientTypes.Item] = []
    /// When set, replies wait in `held` until the test releases them.
    var holdsReplies = false
    var fails = false
    private var _held: [() -> Void] = []
    func releaseHeld() { let held = lock.withLock { let h = _held; _held = []; return h }; held.forEach { $0() } }

    var transcriptRequests: [GetTranscriptInput] { lock.withLock { _transcriptRequests } }
    var connectionRequests: Int { lock.withLock { _connectionRequests } }

    override func getTranscript(getTranscriptArgs: GetTranscriptInput, completion: @escaping (Result<GetTranscriptOutput, Error>) -> Void) {
        lock.withLock { _transcriptRequests.append(getTranscriptArgs) }
        let reply: () -> Void = { [transcript, fails] in
            completion(fails ? .failure(NSError(domain: "transcript", code: 500))
                             : .success(GetTranscriptOutput(initialContactId: "c1", nextToken: nil, transcript: transcript)))
        }
        if holdsReplies { lock.withLock { _held.append(reply) } } else { reply() }
    }

    override func createParticipantConnection(participantToken: String, completion: @escaping (Result<ConnectionDetails, Error>) -> Void) {
        lock.withLock { _connectionRequests += 1 }
        completion(.failure(NSError(domain: "unexpected", code: 1)))
    }
}

private final class Received: @unchecked Sendable {
    struct Call: Equatable { let type: String; let content: String?; let time: String?; var readBack = true }
    private let lock = NSLock()
    private var _calls: [Call] = []
    var calls: [Call] { lock.withLock { _calls } }
    func add(_ c: Call) { lock.withLock { _calls.append(c) } }
}

private func item(_ type: String, id: String, content: String? = nil, time: String) -> ConnectParticipantClientTypes.Item {
    ConnectParticipantClientTypes.Item(absoluteTime: time, content: content, contentType: type, id: id, type: .event)
}

private func vendorEvent(_ type: String, text: String?, time: String, id: String = "e-1") -> Event {
    Event(text: text, timeStamp: time, contentType: type, messageId: id, participant: "SYSTEM", serializedContent: [:])
}

@Suite("Connect chat driver: sign-in events", .serialized)
struct ConnectChatSessionDriverTests {
    private func make(enabled: Bool = true) async -> (ConnectChatSessionDriver, FakeVendorSession, RecordingClient, Received) {
        let session = FakeVendorSession()
        let client = RecordingClient()
        let driver = ConnectChatSessionDriver(region: Region("ca-central-1"), session: session, client: client)
        let received = Received()
        await driver.setHandlers(ChatDriverHandlers(
            onConnected: {}, onConnectionBroken: {}, onChatEnded: {},
            onItem: { _ in }, onReceipt: { _, _ in }, onTyping: { _ in },
            onAuthenticationEvent: { received.add(.init(type: $0, content: $1, time: $2, readBack: $3)) }))
        if enabled { await driver.enableAuthenticationEvents() }
        try? await driver.connect(contactID: "c1", participantID: "p1", participantToken: "pt")
        return (driver, session, client, received)
    }

    @Test("The vendor's sign-in callback reaches the transport with the event's type, Content and Connect's time, as not read back")
    func forwardsVendorCallback() async throws {
        let (driver, session, _, received) = await make(); _ = driver
        let callback = try #require(session.onAuthenticationEvent, "the driver did not take the vendor's sign-in callback")
        callback(vendorEvent(initiated, text: #"{"SessionId":"s-1"}"#, time: "2026-12-18T10:00:00.000Z"))
        callback(vendorEvent(succeeded, text: nil, time: "2026-12-18T10:00:20.000Z", id: "e-2"))
        callback(vendorEvent(succeeded, text: nil, time: "", id: "e-3"))
        callback(nil)
        #expect(received.calls == [
            .init(type: initiated, content: #"{"SessionId":"s-1"}"#, time: "2026-12-18T10:00:00.000Z", readBack: false),
            .init(type: succeeded, content: nil, time: "2026-12-18T10:00:20.000Z", readBack: false),
            .init(type: succeeded, content: nil, time: nil, readBack: false),   // no time on the frame
        ])
    }

    @Test("Without sign-in configured, the callback and the connect read pass nothing on")
    func offUntilEnabled() async throws {
        let (driver, session, client, received) = await make(enabled: false); _ = driver
        session.onAuthenticationEvent?(vendorEvent(initiated, text: #"{"SessionId":"s-1"}"#, time: "2026-12-18T10:00:00.000Z"))
        session.onConnectionEstablished?()
        session.onConnectionReEstablished?()
        #expect(received.calls.isEmpty)
        #expect(client.transcriptRequests.isEmpty, "no transcript read without sign-in")
    }

    @Test("Connect and reconnect each read the transcript back and pass on the newest sign-in item, with its time")
    func catchUpOnConnectAndReconnect() async throws {
        let (driver, session, client, received) = await make(); _ = driver
        // Descending, as the driver asks: the newest first.
        client.transcript = [
            item(typing, id: "t", time: "2026-12-18T10:00:30.000Z"),
            item(succeeded, id: "a2", time: "2026-12-18T10:00:20.000Z"),
            item(initiated, id: "a1", content: #"{"SessionId":"s-1"}"#, time: "2026-12-18T10:00:00.000Z"),
        ]
        session.onConnectionEstablished?()
        session.onConnectionReEstablished?()
        // A reconnect the vendor reports as a fresh connection skips its own catch-up: ours still runs.
        session.onConnectionEstablished?()
        #expect(received.calls == Array(repeating: .init(type: succeeded, content: nil, time: "2026-12-18T10:00:20.000Z"), count: 3))
        let requests = client.transcriptRequests
        #expect(requests.count == 3)
        #expect(requests.allSatisfy {
            $0.connectionToken == "ct-1" && $0.maxResults == 15 && $0.scanDirection == .backward && $0.sortOrder == .descending
        })
    }

    @Test("The connect read passes nothing on when the transcript has no sign-in item, or there is no connection token")
    func catchUpWithNothingToFind() async throws {
        let (driver, session, client, received) = await make(); _ = driver
        client.transcript = [item(typing, id: "t", time: "2026-12-18T10:00:30.000Z")]
        session.onConnectionEstablished?()
        session.connectionToken = nil
        session.onConnectionReEstablished?()
        #expect(received.calls.isEmpty)
        #expect(client.transcriptRequests.count == 1, "no read without a connection token")
    }

    @Test("Web's authentication.success alias, which the vendor doesn't name, still arrives through the read")
    func successAliasThroughRead() async throws {
        let (driver, session, client, received) = await make(); _ = driver
        let alias = "application/vnd.amazonaws.connect.event.authentication.success"
        client.transcript = [item(alias, id: "a2", time: "2026-12-18T10:00:20.000Z")]
        session.onConnectionReEstablished?()
        #expect(received.calls == [.init(type: alias, content: nil, time: "2026-12-18T10:00:20.000Z")])
    }

    @Test("A failed read passes nothing on")
    func catchUpFailure() async throws {
        let (driver, session, client, received) = await make(); _ = driver
        client.transcript = [item(succeeded, id: "a2", time: "2026-12-18T10:00:20.000Z")]
        client.fails = true
        session.onConnectionEstablished?()
        #expect(client.transcriptRequests.count == 1)
        #expect(received.calls.isEmpty)
    }

    @Test("A read's reply for a connection that has gone is dropped; the new connection's own read counts")
    func staleReplyDropped() async throws {
        let (driver, session, client, received) = await make(); _ = driver
        client.transcript = [item(initiated, id: "a1", content: #"{"SessionId":"old"}"#, time: "2026-12-18T10:00:00.000Z")]
        client.holdsReplies = true
        session.onConnectionEstablished?()          // read with ct-1
        session.connectionToken = "ct-2"            // a new contact, or a reconnect with a fresh token
        client.releaseHeld()
        #expect(received.calls.isEmpty, "the old connection's reply reached the transport")
        client.transcript = [item(initiated, id: "b1", content: #"{"SessionId":"new"}"#, time: "2026-12-18T10:01:00.000Z")]
        session.onConnectionReEstablished?()        // read with ct-2
        client.releaseHeld()
        #expect(received.calls == [.init(type: initiated, content: #"{"SessionId":"new"}"#, time: "2026-12-18T10:01:00.000Z")])
    }

    @Test("A read's reply is dropped once its contact is released or ended, even while the chat SDK still holds the old token")
    func staleReplyAcrossContacts() async throws {
        let (driver, session, client, received) = await make()
        client.transcript = [item(initiated, id: "a1", content: #"{"SessionId":"old"}"#, time: "2026-12-18T10:00:00.000Z")]
        client.holdsReplies = true
        session.onConnectionEstablished?()          // read for the first contact
        try await driver.release()                  // that contact is let go (the fake keeps "ct-1";
                                                    // the chat SDK keeps it only across a disconnect)
        try await driver.connect(contactID: "c2", participantID: "p2", participantToken: "pt2")
        client.releaseHeld()
        session.onConnectionEstablished?()          // another read, before any end
        try await driver.disconnect()
        client.releaseHeld()
        session.onConnectionEstablished?()          // and one when Connect ends the chat itself
        session.onChatEnded?()
        client.releaseHeld()
        #expect(received.calls.isEmpty, "an earlier connection's sign-in reached a later one")
    }

    @Test("A custom chat client with sign-in needs no extra conformance")
    func customClientWithSignIn() throws {
        let relay = RecordingRelay()
        _ = try ConnectChatTransport.live(region: Region("ca-central-1"),
                                          authentication: ChatAuthentication(redirectURI: URL(string: "acmebank-touchpoint://auth")!, relay: relay),
                                          customChatClient: RecordingClient())
    }

    @Test("Through the transport: the vendor's initiated shows the card, its succeeded resolves it, and the connect read's copy adds nothing")
    func endToEndThroughTransport() async throws {
        let session = FakeVendorSession()
        let client = RecordingClient()
        let driver = ConnectChatSessionDriver(region: Region("ca-central-1"), session: session, client: client)
        let transport = ConnectChatTransport(driver: driver,
                                             authentication: ChatAuthentication(redirectURI: URL(string: "acmebank-touchpoint://auth")!, relay: RecordingRelay()))
        let statuses = StatusLog()
        let stream = transport.events
        let pump = Task { for await e in stream { if case .authenticationChanged(_, let s) = e { statuses.add(s) } } }
        defer { pump.cancel() }
        try await transport.connect(credentials: ChatContactCredentials(contactID: "c1", participantID: "p1", participantToken: "pt", expiresAt: nil))
        let now = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true))
        client.transcript = [item(initiated, id: "a1", content: #"{"SessionId":"s-1"}"#, time: now)]
        session.onConnectionEstablished?()                       // the read finds the same initiated
        session.onAuthenticationEvent?(vendorEvent(initiated, text: #"{"SessionId":"s-1"}"#, time: now, id: "a1"))
        #expect(await statuses.waitFor([.prompt]))
        session.onAuthenticationEvent?(vendorEvent(succeeded, text: nil, time: now, id: "a2"))
        client.transcript = [item(succeeded, id: "a2", time: now)]
        session.onConnectionReEstablished?()                     // the vendor's copy and the read's copy
        session.onAuthenticationEvent?(vendorEvent(succeeded, text: nil, time: now, id: "a2"))
        #expect(await statuses.waitFor([.prompt, .success]))
        try await Task.sleep(for: .milliseconds(100))
        #expect(statuses.all == [.prompt, .success], "one card, one resolution")
    }
}

private final class StatusLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _all: [AuthenticationStatus] = []
    var all: [AuthenticationStatus] { lock.withLock { _all } }
    func add(_ s: AuthenticationStatus) { lock.withLock { _all.append(s) } }
    func waitFor(_ expected: [AuthenticationStatus], timeout: Duration = .seconds(2)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if all == expected { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return all == expected
    }
}
#endif
