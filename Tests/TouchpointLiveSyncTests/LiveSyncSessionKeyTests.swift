import Foundation
import Testing
import TouchpointCore
@testable import TouchpointLiveSync

/// The session key the service issues for a conversation: how it arrives, where it is kept, where it
/// is sent, and when it is forgotten.
extension LiveSyncStubBackedSuites {
    @Suite("Session key", .serialized)
    @MainActor
    struct LiveSyncSessionKeyTests {
        private let item = "livesync.sessionKey.v1.\(TestSecrets.conversation)"

        private func query(_ request: URLRequest?) -> [String: String] {
            let items = request?.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
            return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        }

        @Test("Every connect declares protocol 2 and, with no key held, carries no ticket")
        func declaresProtocol() async throws {
            StubURLProtocol.reset()
            let transports = FakeTransportFactory()
            let client = try makeTestClient(transports: transports)
            client.connect()
            let t = try #require(await transports.waitFor(1))
            #expect(query(t.request)["protocol"] == "2")
            #expect(query(t.request)["ticket"] == nil)
            client.disconnect()
        }

        @Test("The reconnect ticket is asked for beside the context endpoint")
        func ticketURL() throws {
            let configuration = LiveSyncConfiguration(region: "us-west-2", conversationId: TestSecrets.conversation,
                                                      channel: try LiveSyncChannel(locale: Locale(identifier: "en_US")))
            let credentials = LiveSyncCredentials(deploymentKey: "deployment-key", apiKey: "api", expiresAt: nil)
            #expect(try configuration.reconnectTicketURL(credentials: credentials).absoluteString
                    == "https://nlu.acxd.connect.us-west-2.amazonaws.com/nlu/c/deployment-key/connect-en-US/reconnect-ticket")
        }

        @Test("The key frame is taken for this conversation, and never reaches a handler or the error callback")
        func keyFrameTaken() async throws {
            StubURLProtocol.reset()
            let transports = FakeTransportFactory()
            let client = try makeTestClient(transports: transports)
            let errors = Capture<[LiveSyncError]>([]); client.onError = { errors.value.append($0) }
            let actions = Capture(0); client.onAction = { _ in actions.value += 1 }
            client.connect()
            let t = try #require(await transports.waitFor(1)); t.opened()
            t.frame(TestSecrets.keyFrame(TestSecrets.keyA))
            #expect(await eventually { client.sessionKey == TestSecrets.keyA })
            #expect(actions.value == 0)
            #expect(errors.value.isEmpty)
            #expect(client.diagnostics == LiveSyncClient.Diagnostics())
            client.disconnect()
        }

        @Test("A key frame for another conversation, or with a malformed key, is consumed and not taken")
        func keyFrameRefused() async throws {
            StubURLProtocol.reset()
            let transports = FakeTransportFactory()
            let client = try makeTestClient(transports: transports)
            let errors = Capture<[LiveSyncError]>([]); client.onError = { errors.value.append($0) }
            client.connect()
            let t = try #require(await transports.waitFor(1)); t.opened()
            let frames = [
                TestSecrets.keyFrame(TestSecrets.keyA, conversationId: "another-conversation"),
                TestSecrets.keyFrame(String(repeating: "a", count: 31)),
                TestSecrets.keyFrame(String(repeating: "a", count: 513)),
                TestSecrets.keyFrame("kA0kA0kA0kA0kA0kA0kA0kA0kA0kA0kA0kA0kA0kA0+"),
                #"{"classification":"liveSyncSessionKey","conversationId":"\#(TestSecrets.conversation)","sessionKey":42}"#,
                #"{"classification":"liveSyncSessionKey","conversationId":"\#(TestSecrets.conversation)"}"#,
            ]
            for frame in frames { t.frame(frame) }
            // A real key after them proves the frames above were all read and dropped.
            t.frame(TestSecrets.keyFrame(TestSecrets.keyB))
            #expect(await eventually { client.sessionKey == TestSecrets.keyB })
            #expect(errors.value.isEmpty)
            client.disconnect()
        }

        @Test("A key frame is not activity: it resets neither the backoff nor the stale-contact watch")
        func keyFrameIsNotActivity() async throws {
            StubURLProtocol.reset()
            let transports = FakeTransportFactory()
            let clock = ManualClock(); let idle = HeldClock()
            let policy = ReconnectionPolicy(maxAttempts: 10, totalBudget: .seconds(600),
                                            initialDelay: .milliseconds(100), maxDelay: .seconds(100), jitterFactor: 0)
            let client = try makeTestClient(transports: transports, reconnection: policy, clock: clock, idleClock: idle,
                                            staleContactThreshold: .seconds(45))
            let errors = Capture<[LiveSyncError]>([]); client.onError = { errors.value.append($0) }
            try await client.sendContext(scopes: ["accounts"])
            client.connect()
            let first = try #require(await transports.waitFor(1)); first.opened()
            #expect(await eventually { idle.pending == 1 })              // the stale watch is armed
            first.frame(TestSecrets.keyFrame(TestSecrets.keyA, conversationId: "another-conversation"))
            first.frame(TestSecrets.keyFrame(TestSecrets.keyA))
            #expect(await eventually { client.sessionKey == TestSecrets.keyA })   // both frames were read
            #expect(idle.pending == 1, "a key frame must not disarm the stale-contact watch")
            idle.fire()
            #expect(await eventually { client.contactMayBeStale })
            StubURLProtocol.script([StubURLProtocol.Stub(statusCode: 200, body: TestSecrets.ticketBody(TestSecrets.ticketA))],
                                   forPathSuffix: "/reconnect-ticket")
            first.end(error: .socketFailure(description: "dropped"))
            let second = try #require(await transports.waitFor(2)); second.opened()
            second.frame(TestSecrets.keyFrame(TestSecrets.keyA))
            second.end(error: .socketFailure(description: "dropped"))
            #expect(await eventually { clock.slept.count >= 2 })
            #expect(clock.slept[1] > clock.slept[0], "a key frame must not reset the backoff: \(clock.slept)")
            client.disconnect()
        }

        @Test("Context posts carry the key once it is held, and not before")
        func contextHeader() async throws {
            StubURLProtocol.reset()
            let transports = FakeTransportFactory()
            let client = try makeTestClient(transports: transports)
            client.connect()
            let t = try #require(await transports.waitFor(1)); t.opened()
            #expect(await eventually { client.connectionState == .connected })
            try await client.sendContext(scopes: ["before"])
            t.frame(TestSecrets.keyFrame(TestSecrets.keyA))
            #expect(await eventually { client.sessionKey != nil })
            try await client.sendContext(scopes: ["after"])
            let posts = StubURLProtocol.requests(withPathSuffix: "/context")
            #expect(posts.count == 2)
            #expect(posts.first?.value(forHTTPHeaderField: "nlx-session-key") == nil)
            #expect(posts.last?.value(forHTTPHeaderField: "nlx-session-key") == TestSecrets.keyA)
            client.disconnect()
        }

        @Test("With a store, the key is kept under its conversation, device-only, with the time it was saved")
        func storedPerConversation() async throws {
            StubURLProtocol.reset()
            let keychain = FakeKeychain()
            let transports = FakeTransportFactory()
            let saved = Date(timeIntervalSince1970: 1_800_000_000)
            let client = try makeTestClient(transports: transports, sessionKeyStore: keychain, now: { saved })
            client.connect()
            let t = try #require(await transports.waitFor(1)); t.opened()
            t.frame(TestSecrets.keyFrame(TestSecrets.keyA))
            #expect(await eventually { await keychain.string(item) != nil })
            struct Record: Decodable { let sessionKey: String; let savedAt: Date }
            let record = try JSONDecoder().decode(Record.self, from: try #require(await keychain.items[item]))
            #expect(record.sessionKey == TestSecrets.keyA)
            #expect(record.savedAt == saved)
            #expect(await keychain.accessibility[item] == .whenUnlockedThisDeviceOnly)
            client.disconnect()
        }

        @Test("Two conversations share one store; tearing one down leaves the other's key")
        func twoConversations() async throws {
            StubURLProtocol.reset()
            let keychain = FakeKeychain()
            let registry = LiveSyncConversationRegistry()
            let transportsA = FakeTransportFactory(), transportsB = FakeTransportFactory()
            let a = try makeTestClient(transports: transportsA, sessionKeyStore: keychain, registry: registry)
            let other = "9d1c2a77-0b6e-4f0e-8d55-3f0e7b2c1a90"
            let b = try makeTestClient(transports: transportsB, sessionKeyStore: keychain, registry: registry,
                                       configuration: LiveSyncConfiguration(region: "us-west-2", conversationId: other,
                                                                            channel: try LiveSyncChannel(locale: Locale(identifier: "en_US"))))
            a.connect(); b.connect()
            let ta = try #require(await transportsA.waitFor(1)); ta.opened(); ta.frame(TestSecrets.keyFrame(TestSecrets.keyA))
            let tb = try #require(await transportsB.waitFor(1)); tb.opened(); tb.frame(TestSecrets.keyFrame(TestSecrets.keyB, conversationId: other))
            #expect(await eventually { await keychain.items.count == 2 })
            await a.teardown()
            #expect(await eventually { await keychain.string(item) == nil })
            #expect(await keychain.string("livesync.sessionKey.v1.\(other)")?.contains(TestSecrets.keyB) == true)
            #expect(a.sessionKey == nil)
            #expect(b.sessionKey == TestSecrets.keyB)
            b.disconnect()
        }

        @Test("A relaunch reads the stored key back; an expired one is deleted; a failed read is tried again")
        func readBack() async throws {
            StubURLProtocol.reset()
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            func record(_ savedAt: Date) -> String {
                #"{"sessionKey":"\#(TestSecrets.keyA)","savedAt":\#(savedAt.timeIntervalSinceReferenceDate)}"#
            }
            let fresh = FakeKeychain([item: record(now.addingTimeInterval(-3600))])
            let client = try makeTestClient(sessionKeyStore: fresh, now: { now })
            await client.loadSessionKeyForTesting()
            #expect(client.sessionKey == TestSecrets.keyA)

            let expired = FakeKeychain([item: record(now.addingTimeInterval(-8 * 24 * 3600))])
            let old = try makeTestClient(sessionKeyStore: expired, now: { now })
            await old.loadSessionKeyForTesting()
            #expect(old.sessionKey == nil)
            #expect(await eventually { await expired.items[item] == nil })

            let future = FakeKeychain([item: record(now.addingTimeInterval(25 * 3600))])
            let skewed = try makeTestClient(sessionKeyStore: future, now: { now })
            await skewed.loadSessionKeyForTesting()
            await skewed.settleSessionKeyStoreForTesting()
            #expect(skewed.sessionKey == nil, "saved more than a day in the future: the clock was wrong")
            #expect(await future.items[item] == nil)

            let slightlyAhead = FakeKeychain([item: record(now.addingTimeInterval(3600))])
            let ahead = try makeTestClient(sessionKeyStore: slightlyAhead, now: { now })
            await ahead.loadSessionKeyForTesting()
            #expect(ahead.sessionKey == TestSecrets.keyA)

            let locked = FakeKeychain([item: record(now)])
            await locked.failNextReads(1)
            let relaunched = try makeTestClient(sessionKeyStore: locked, now: { now })
            await relaunched.loadSessionKeyForTesting()
            #expect(relaunched.sessionKey == nil, "the device was locked: no key yet")
            await relaunched.loadSessionKeyForTesting()
            #expect(relaunched.sessionKey == TestSecrets.keyA, "a failed read is tried again, not taken as no key")
        }

        @Test("A second client for the same conversation in this process uses the key the first was given")
        func sharedInProcess() async throws {
            StubURLProtocol.reset()
            let registry = LiveSyncConversationRegistry()
            let transports = FakeTransportFactory()
            let first = try makeTestClient(transports: transports, registry: registry)
            first.connect()
            let t = try #require(await transports.waitFor(1)); t.opened(); t.frame(TestSecrets.keyFrame(TestSecrets.keyA))
            #expect(await eventually { first.sessionKey == TestSecrets.keyA })
            first.disconnect()
            let second = try makeTestClient(registry: registry)
            #expect(second.sessionKey == TestSecrets.keyA)
        }

        @Test("Teardown forgets the key in memory and in the store; disconnect keeps it; a key after teardown is ignored")
        func lifetime() async throws {
            StubURLProtocol.reset()
            let keychain = FakeKeychain()
            let transports = FakeTransportFactory()
            let client = try makeTestClient(transports: transports, sessionKeyStore: keychain)
            client.connect()
            let t = try #require(await transports.waitFor(1)); t.opened(); t.frame(TestSecrets.keyFrame(TestSecrets.keyA))
            #expect(await eventually { await keychain.string(item) != nil })
            client.disconnect()
            #expect(client.sessionKey == TestSecrets.keyA)
            #expect(await keychain.string(item) != nil)
            await client.teardown()
            #expect(client.sessionKey == nil)
            #expect(await eventually { await keychain.string(item) == nil })
            #expect(client.consumeSessionKeyFrame(TestSecrets.keyFrame(TestSecrets.keyB)))
            try? await Task.sleep(for: .milliseconds(30))
            #expect(client.sessionKey == nil)
            #expect(await keychain.string(item) == nil)
        }

        @Test("A key or a clear that lands while the store is being read wins over what the read returns")
        func loadRace() async throws {
            StubURLProtocol.reset()
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let stored = #"{"sessionKey":"\#(TestSecrets.keyA)","savedAt":\#(now.timeIntervalSinceReferenceDate)}"#
            for lands in ["key", "clear"] {
                let keychain = FakeKeychain([item: stored])
                await keychain.holdNextRead()
                let client = try makeTestClient(sessionKeyStore: keychain, now: { now })
                let load = Task { await client.loadSessionKeyForTesting() }
                #expect(await eventually { await keychain.readIsHeld })
                if lands == "key" {
                    #expect(client.consumeSessionKeyFrame(TestSecrets.keyFrame(TestSecrets.keyB)))
                } else {
                    await client.teardown()
                }
                await keychain.releaseRead()
                await load.value
                await client.settleSessionKeyStoreForTesting()
                #expect(client.sessionKey == (lands == "key" ? TestSecrets.keyB : nil), "\(lands)")
                if lands == "clear" { #expect(await keychain.items[item] == nil) }
            }
        }

        @Test("A stored item that is not a record is deleted, not used")
        func unreadableRecord() async throws {
            StubURLProtocol.reset()
            let keychain = FakeKeychain([item: "not json"])
            let client = try makeTestClient(sessionKeyStore: keychain)
            await client.loadSessionKeyForTesting()
            await client.settleSessionKeyStoreForTesting()
            #expect(client.sessionKey == nil)
            #expect(await keychain.items[item] == nil)
        }

        @Test("A key that arrives as the client disconnects is still taken: the service counts it delivered")
        func keyOnStoppingLoop() async throws {
            StubURLProtocol.reset()
            let transports = FakeTransportFactory()
            let client = try makeTestClient(transports: transports)
            client.connect()
            let t = try #require(await transports.waitFor(1)); t.opened()
            #expect(await eventually { client.connectionState == .connected })
            t.frame(TestSecrets.keyFrame(TestSecrets.keyA))
            client.disconnect()
            #expect(await eventually { client.sessionKey == TestSecrets.keyA })
        }

        @Test("The key never shows in a description of the client's state")
        func neverDescribed() async throws {
            StubURLProtocol.reset()
            let registry = LiveSyncConversationRegistry()
            let transports = FakeTransportFactory()
            let client = try makeTestClient(transports: transports, registry: registry)
            client.connect()
            let t = try #require(await transports.waitFor(1)); t.opened(); t.frame(TestSecrets.keyFrame(TestSecrets.keyA))
            #expect(await eventually { client.sessionKey != nil })
            var dumped = ""
            dump(registry, to: &dumped)
            dump(client.diagnostics, to: &dumped)
            dumped += String(describing: registry) + String(reflecting: registry)
            #expect(!dumped.contains(TestSecrets.keyA))
            client.disconnect()
        }
    }
}
