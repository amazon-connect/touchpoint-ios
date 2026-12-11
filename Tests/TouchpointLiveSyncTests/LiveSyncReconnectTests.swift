import Foundation
import Testing
import TouchpointCore
@testable import TouchpointLiveSync

/// Reconnecting under the session-key protocol: the single-use ticket, the 403 that answers a bad
/// API key, a bad session key and an unknown conversation alike, the wait for the key on a fresh
/// connection, and one running client per conversation.
extension LiveSyncStubBackedSuites {
    @Suite("Reconnect ticket and refusals", .serialized)
    @MainActor
    struct LiveSyncReconnectTests {
        private let item = "livesync.sessionKey.v1.\(TestSecrets.conversation)"
        private let policy = ReconnectionPolicy(maxAttempts: 10, totalBudget: .seconds(600),
                                                initialDelay: .milliseconds(100), maxDelay: .seconds(100), jitterFactor: 0)

        private func query(_ request: URLRequest?) -> [String: String] {
            let items = request?.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
            return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        }

        private func ticket(_ value: String) -> StubURLProtocol.Stub {
            StubURLProtocol.Stub(statusCode: 200, body: TestSecrets.ticketBody(value))
        }

        private func status(_ code: Int) -> StubURLProtocol.Stub { StubURLProtocol.Stub(statusCode: code) }

        /// A client that already holds key A from its first socket, whose first socket has just ended.
        private func clientHoldingKey(credentials: FakeCredentialSource = FakeCredentialSource(),
                                      transports: FakeTransportFactory, clock: ManualClock = ManualClock(),
                                      keychain: FakeKeychain? = nil) async throws -> LiveSyncClient {
            let client = try makeTestClient(credentials: credentials, transports: transports, reconnection: policy,
                                            clock: clock, sessionKeyStore: keychain)
            client.connect()
            let first = try #require(await transports.waitFor(1)); first.opened()
            first.frame(TestSecrets.keyFrame(TestSecrets.keyA))
            #expect(await eventually { client.sessionKey == TestSecrets.keyA })
            first.end(error: .socketFailure(description: "dropped"))
            return client
        }

        // MARK: Ticket

        @Test("While a key is held, each reconnect asks for a ticket with both keys and connects with it")
        func reconnectsWithTicket() async throws {
            StubURLProtocol.reset()
            StubURLProtocol.script([ticket(TestSecrets.ticketA), ticket(TestSecrets.ticketB)], forPathSuffix: "/reconnect-ticket")
            let transports = FakeTransportFactory()
            let client = try await clientHoldingKey(transports: transports)
            let second = try #require(await transports.waitFor(2))
            #expect(query(second.request)["ticket"] == TestSecrets.ticketA)
            #expect(query(second.request)["protocol"] == "2")
            let request = try #require(StubURLProtocol.requests(withPathSuffix: "/reconnect-ticket").first)
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "nlx-api-key") == "test-api-key-placeholder")
            #expect(request.value(forHTTPHeaderField: "nlx-session-key") == TestSecrets.keyA)
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let body = try JSONSerialization.jsonObject(with: try #require(request.httpBody)) as? [String: String]
            #expect(body == ["conversationId": TestSecrets.conversation])
            second.end(error: .socketFailure(description: "dropped"))
            let third = try #require(await transports.waitFor(3))
            #expect(query(third.request)["ticket"] == TestSecrets.ticketB, "a ticket is used once; each attempt gets its own")
            client.disconnect()
        }

        @Test("A refused ticket, after one API-key refresh, drops the key and connects without a ticket")
        func refusedTicketDropsKey() async throws {
            StubURLProtocol.reset()
            StubURLProtocol.script([status(403), status(403)], forPathSuffix: "/reconnect-ticket")
            let credentials = FakeCredentialSource(); let keychain = FakeKeychain()
            let transports = FakeTransportFactory()
            let errors = Capture<[LiveSyncError]>([])
            let client = try await clientHoldingKey(credentials: credentials, transports: transports, keychain: keychain)
            client.onError = { errors.value.append($0) }
            let second = try #require(await transports.waitFor(2))
            #expect(query(second.request)["ticket"] == nil)
            #expect(client.sessionKey == nil)
            #expect(await eventually { await keychain.string(item) == nil })
            #expect(await credentials.invalidations == 1)
            #expect(StubURLProtocol.requests(withPathSuffix: "/reconnect-ticket").count == 2)
            #expect(errors.value.contains(.httpFailure(statusCode: 403, responseBody: nil)))
            client.disconnect()
        }

        @Test("A throttled, failing or unreachable ticket route keeps the key and backs off")
        func transientTicketFailures() async throws {
            for failure in [status(429), status(500), StubURLProtocol.Stub(failure: .notConnectedToInternet), status(404)] {
                StubURLProtocol.reset()
                StubURLProtocol.script([failure, ticket(TestSecrets.ticketA)], forPathSuffix: "/reconnect-ticket")
                let transports = FakeTransportFactory(); let clock = ManualClock()
                let client = try await clientHoldingKey(transports: transports, clock: clock)
                let second = try #require(await transports.waitFor(2))
                #expect(query(second.request)["ticket"] == TestSecrets.ticketA)
                #expect(client.sessionKey == TestSecrets.keyA)
                #expect(clock.slept.count >= 2, "the failed ticket must cost a backoff: \(clock.slept)")
                client.disconnect()
            }
        }

        @Test("A ticket route that keeps answering 404, 400 or nonsense drops the key rather than never reconnecting")
        func persistentTicketFailures() async throws {
            let shortTicket = String(TestSecrets.ticketA.prefix(31))
            let cases: [[StubURLProtocol.Stub]] = [
                [status(404), status(404)],
                [status(400), status(400)],
                [StubURLProtocol.Stub(statusCode: 200, body: Data(#"{"ticket":1}"#.utf8)), StubURLProtocol.Stub(statusCode: 200, body: Data("<html>".utf8))],
                [ticket(shortTicket), ticket(shortTicket)],
            ]
            for stubs in cases {
                StubURLProtocol.reset()
                StubURLProtocol.script(stubs, forPathSuffix: "/reconnect-ticket")
                let transports = FakeTransportFactory()
                let errors = Capture<[LiveSyncError]>([])
                let client = try await clientHoldingKey(transports: transports)
                client.onError = { errors.value.append($0) }
                let next = try #require(await transports.waitFor(2, timeout: .seconds(3)))
                #expect(query(next.request)["ticket"] == nil)
                #expect(client.sessionKey == nil)
                // Nothing in any report carries what the route answered.
                let reported = errors.value.map { "\($0) \($0.errorDescription ?? "") \(String(reflecting: $0))" }.joined()
                #expect(!reported.contains(shortTicket) && !reported.contains("<html>"))
                client.disconnect()
            }
        }

        @Test("A relaunched client reads the stored key and reconnects with a ticket on its first connect")
        func relaunchUsesTicket() async throws {
            StubURLProtocol.reset()
            StubURLProtocol.script([ticket(TestSecrets.ticketA)], forPathSuffix: "/reconnect-ticket")
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let keychain = FakeKeychain([item: #"{"sessionKey":"\#(TestSecrets.keyA)","savedAt":\#(now.timeIntervalSinceReferenceDate)}"#])
            let transports = FakeTransportFactory()
            let client = try makeTestClient(transports: transports, sessionKeyStore: keychain, now: { now })
            client.connect()
            let first = try #require(await transports.waitFor(1))
            #expect(query(first.request)["ticket"] == TestSecrets.ticketA)
            client.disconnect()
        }

        @Test("A store that cannot be read yet costs the ticket on that connect only")
        func lockedStoreRetried() async throws {
            StubURLProtocol.reset()
            StubURLProtocol.script([ticket(TestSecrets.ticketA)], forPathSuffix: "/reconnect-ticket")
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let keychain = FakeKeychain([item: #"{"sessionKey":"\#(TestSecrets.keyA)","savedAt":\#(now.timeIntervalSinceReferenceDate)}"#])
            await keychain.failNextReads(1)
            let transports = FakeTransportFactory()
            let client = try makeTestClient(transports: transports, reconnection: policy, sessionKeyStore: keychain, now: { now })
            client.connect()
            let first = try #require(await transports.waitFor(1))
            #expect(query(first.request)["ticket"] == nil)
            first.end(error: .socketFailure(description: "dropped"))
            let second = try #require(await transports.waitFor(2))
            #expect(query(second.request)["ticket"] == TestSecrets.ticketA)
            client.disconnect()
        }

        @Test("The idle-guard reconnect and a credential rotation both reconnect with a ticket")
        func otherReconnectsUseTicket() async throws {
            StubURLProtocol.reset()
            StubURLProtocol.script([ticket(TestSecrets.ticketA), ticket(TestSecrets.ticketB)], forPathSuffix: "/reconnect-ticket")
            let transports = FakeTransportFactory(); let idle = HeldClock()
            let client = try makeTestClient(transports: transports, idleClock: idle, idleReconnectThreshold: .seconds(240))
            client.connect()
            let first = try #require(await transports.waitFor(1)); first.opened()
            first.frame(TestSecrets.keyFrame(TestSecrets.keyA))
            #expect(await eventually { client.sessionKey != nil && idle.pending == 1 })
            idle.fire()
            let second = try #require(await transports.waitFor(2))
            #expect(query(second.request)["ticket"] == TestSecrets.ticketA)
            second.opened()
            #expect(await eventually { client.connectionState == .connected })
            await client.rotateCredentials()
            let third = try #require(await transports.waitFor(3))
            #expect(query(third.request)["ticket"] == TestSecrets.ticketB)
            client.disconnect()
        }

        @Test("A disconnect while the ticket is being fetched opens no socket and reports nothing")
        func disconnectDuringTicket() async throws {
            StubURLProtocol.reset()
            StubURLProtocol.script([StubURLProtocol.Stub(statusCode: 200, body: TestSecrets.ticketBody(TestSecrets.ticketA), delay: .milliseconds(300))],
                                   forPathSuffix: "/reconnect-ticket")
            let transports = FakeTransportFactory()
            let errors = Capture<[LiveSyncError]>([])
            let client = try await clientHoldingKey(transports: transports)
            client.onError = { errors.value.append($0) }
            #expect(await eventually { StubURLProtocol.requests(withPathSuffix: "/reconnect-ticket").count == 1 })
            client.disconnect()
            try? await Task.sleep(for: .milliseconds(500))
            #expect(transports.count == 1)
            // Only the drop that started the reconnect; nothing about the ticket that was cut short.
            #expect(errors.value.allSatisfy { $0 == .socketFailure(description: "dropped") }, "\(errors.value)")
        }

        @Test("Against a service that issues no keys, no ticket is ever asked for")
        func noKeysNoTickets() async throws {
            StubURLProtocol.reset()
            let transports = FakeTransportFactory()
            let client = try makeTestClient(transports: transports, reconnection: policy)
            client.connect()
            for n in 1...3 {
                let t = try #require(await transports.waitFor(n)); t.opened()
                t.end(error: .socketFailure(description: "dropped"))
            }
            #expect(await transports.waitFor(4) != nil)
            #expect(StubURLProtocol.requests(withPathSuffix: "/reconnect-ticket").isEmpty)
            client.disconnect()
        }

        // MARK: Refusals

        @Test("A refused handshake refreshes the API key once and retries at once; later refusals back off without refreshing")
        func handshakeRefusal() async throws {
            StubURLProtocol.reset()
            let credentials = FakeCredentialSource(); let transports = FakeTransportFactory(); let clock = ManualClock()
            let client = try makeTestClient(credentials: credentials, transports: transports, reconnection: policy, clock: clock)
            client.connect()
            try #require(await transports.waitFor(1)).end(error: .httpFailure(statusCode: 403, responseBody: nil))
            let second = try #require(await transports.waitFor(2))
            #expect(await credentials.invalidations == 1)
            #expect(clock.slept.isEmpty, "the first refusal retries at once")
            second.end(error: .httpFailure(statusCode: 403, responseBody: nil))
            let third = try #require(await transports.waitFor(3))
            #expect(clock.slept.count == 1)
            #expect(await credentials.invalidations == 1, "a second refusal must not refresh again")
            third.opened()
            third.end(error: .httpFailure(statusCode: 403, responseBody: nil))
            #expect(await transports.waitFor(4) != nil)
            #expect(await credentials.invalidations == 2, "an open socket earns the next refusal its own refresh")
            client.disconnect()
        }

        @Test("A handshake 401 still refreshes the API key every time")
        func handshake401() async throws {
            StubURLProtocol.reset()
            let credentials = FakeCredentialSource(); let transports = FakeTransportFactory()
            let client = try makeTestClient(credentials: credentials, transports: transports, reconnection: policy)
            client.connect()
            try #require(await transports.waitFor(1)).end(error: .httpFailure(statusCode: 401, responseBody: nil))
            try #require(await transports.waitFor(2)).end(error: .httpFailure(statusCode: 401, responseBody: nil))
            #expect(await transports.waitFor(3) != nil)
            #expect(await credentials.invalidations == 2)
            client.disconnect()
        }

        @Test("A refused context post refreshes the API key once and posts again; a second refusal closes the socket without another refresh")
        func contextRefusal() async throws {
            StubURLProtocol.reset(statusCode: 200, body: TestSecrets.ticketBody(TestSecrets.ticketA))
            StubURLProtocol.script([status(403), status(403)], forPathSuffix: "/context")
            let credentials = FakeCredentialSource(); let transports = FakeTransportFactory(); let clock = ManualClock()
            let client = try makeTestClient(credentials: credentials, transports: transports, reconnection: policy, clock: clock)
            client.connect()
            let first = try #require(await transports.waitFor(1)); first.opened()
            first.frame(TestSecrets.keyFrame(TestSecrets.keyA))
            #expect(await eventually { client.sessionKey != nil })
            do {
                try await client.sendContext(scopes: ["accounts"])
                Issue.record("the second refusal should reach the caller")
            } catch let error as LiveSyncError {
                guard case .httpFailure(403, _) = error else { Issue.record("\(error)"); return }
            }
            #expect(await eventually { first.closed })
            #expect(StubURLProtocol.requests(withPathSuffix: "/context").count == 2)
            #expect(await credentials.invalidations == 1)
            #expect(await transports.waitFor(2) != nil)
            #expect(await credentials.invalidations == 1, "the loop must not refresh again after the post already did")
            client.disconnect()
        }

        // MARK: Waiting for the key

        @Test("A fresh connection holds its first context post until the key arrives, and the post carries it")
        func holdUntilKey() async throws {
            StubURLProtocol.reset()
            let credentials = FakeCredentialSource(); let transports = FakeTransportFactory(); let wait = HeldClock()
            let client = try makeTestClient(credentials: credentials, transports: transports, keyWaitClock: wait)
            try await client.sendContext(scopes: ["accounts"])
            client.connect()
            let t = try #require(await transports.waitFor(1)); t.opened()
            #expect(await eventually { wait.pending == 1 })
            #expect(wait.requested == [.milliseconds(2500)])
            try? await Task.sleep(for: .milliseconds(50))
            #expect(StubURLProtocol.requests(withPathSuffix: "/context").isEmpty, "nothing posts during the hold")
            // A post the host makes during the hold waits for it too.
            let hostPost = Task { try await client.sendContext(scopes: ["payments"]) }
            try? await Task.sleep(for: .milliseconds(50))
            #expect(StubURLProtocol.requests(withPathSuffix: "/context").isEmpty)
            t.frame(TestSecrets.keyFrame(TestSecrets.keyA))
            try await hostPost.value
            let posts = StubURLProtocol.requests(withPathSuffix: "/context")
            #expect(!posts.isEmpty)
            #expect(posts.allSatisfy { $0.value(forHTTPHeaderField: "nlx-session-key") == TestSecrets.keyA })
            #expect(await credentials.invalidations == 0)
            client.disconnect()
        }

        @Test("When no key comes, the post goes out without one, and later connections to that service do not wait")
        func holdTimesOut() async throws {
            StubURLProtocol.reset()
            let transports = FakeTransportFactory(); let wait = HeldClock()
            let client = try makeTestClient(transports: transports, reconnection: policy, keyWaitClock: wait)
            try await client.sendContext(scopes: ["accounts"])
            client.connect()
            let first = try #require(await transports.waitFor(1)); first.opened()
            #expect(await eventually { wait.pending == 1 })
            #expect(StubURLProtocol.requests(withPathSuffix: "/context").isEmpty)
            wait.fire()
            #expect(await eventually { StubURLProtocol.requests(withPathSuffix: "/context").count == 1 })
            #expect(StubURLProtocol.requests(withPathSuffix: "/context").first?.value(forHTTPHeaderField: "nlx-session-key") == nil)
            first.end(error: .socketFailure(description: "dropped"))
            let second = try #require(await transports.waitFor(2)); second.opened()
            #expect(await eventually { StubURLProtocol.requests(withPathSuffix: "/context").count == 2 })
            #expect(wait.requested.count == 1, "the second connection did not wait again")
            client.disconnect()
        }

        @Test("A key that arrives before the socket reports open means there is nothing to wait for")
        func keyBeforeOpen() async throws {
            StubURLProtocol.reset()
            let transports = FakeTransportFactory(); let wait = HeldClock()
            let client = try makeTestClient(transports: transports, keyWaitClock: wait)
            try await client.sendContext(scopes: ["accounts"])
            client.connect()
            let t = try #require(await transports.waitFor(1))
            t.frame(TestSecrets.keyFrame(TestSecrets.keyA))
            #expect(await eventually { client.sessionKey != nil })
            t.opened()
            #expect(await eventually { StubURLProtocol.requests(withPathSuffix: "/context").count == 1 })
            #expect(wait.requested.isEmpty)
            client.disconnect()
        }

        @Test("A connection made with a ticket never waits for a key: the service issues none on it")
        func ticketConnectionDoesNotHold() async throws {
            StubURLProtocol.reset()
            StubURLProtocol.script([ticket(TestSecrets.ticketA)], forPathSuffix: "/reconnect-ticket")
            let transports = FakeTransportFactory(); let wait = HeldClock()
            let client = try makeTestClient(transports: transports, reconnection: policy, keyWaitClock: wait)
            client.connect()
            let first = try #require(await transports.waitFor(1))
            first.frame(TestSecrets.keyFrame(TestSecrets.keyA))
            #expect(await eventually { client.sessionKey != nil })
            first.end(error: .socketFailure(description: "dropped"))
            try await client.sendContext(scopes: ["accounts"])
            let second = try #require(await transports.waitFor(2))
            #expect(query(second.request)["ticket"] == TestSecrets.ticketA)
            second.opened()
            #expect(await eventually { StubURLProtocol.requests(withPathSuffix: "/context").count == 1 })
            #expect(wait.requested.isEmpty)
            client.disconnect()
        }

        @Test("A post sent without the key, refused because the key arrived meanwhile, is sent again with it and no refresh")
        func keyArrivesMidFlight() async throws {
            StubURLProtocol.reset()
            StubURLProtocol.script([StubURLProtocol.Stub(statusCode: 403, delay: .milliseconds(200))], forPathSuffix: "/context")
            let credentials = FakeCredentialSource(); let transports = FakeTransportFactory()
            let client = try makeTestClient(credentials: credentials, transports: transports)   // the hold elapses at once
            try await client.sendContext(scopes: ["accounts"])
            client.connect()
            let t = try #require(await transports.waitFor(1)); t.opened()
            #expect(await eventually { StubURLProtocol.requests(withPathSuffix: "/context").count == 1 })
            t.frame(TestSecrets.keyFrame(TestSecrets.keyA))
            #expect(await eventually { StubURLProtocol.requests(withPathSuffix: "/context").count == 2 })
            #expect(StubURLProtocol.requests(withPathSuffix: "/context").last?.value(forHTTPHeaderField: "nlx-session-key") == TestSecrets.keyA)
            try? await Task.sleep(for: .milliseconds(50))
            #expect(await credentials.invalidations == 0)
            #expect(!t.closed)
            client.disconnect()
        }

        @Test("A held post whose connection ended, or whose contact ended, never goes out")
        func heldPostAbandoned() async throws {
            for endsHow in ["socket", "teardown"] {
                StubURLProtocol.reset()
                let credentials = FakeCredentialSource(); let transports = FakeTransportFactory(); let wait = HeldClock()
                let client = try makeTestClient(credentials: credentials, transports: transports, reconnection: policy, keyWaitClock: wait)
                try await client.sendContext(scopes: ["accounts"])
                client.connect()
                let first = try #require(await transports.waitFor(1)); first.opened()
                #expect(await eventually { wait.pending == 1 })
                if endsHow == "socket" { first.end(error: .socketFailure(description: "dropped")) } else { await client.teardown() }
                try? await Task.sleep(for: .milliseconds(100))
                #expect(StubURLProtocol.requests(withPathSuffix: "/context").isEmpty, "\(endsHow)")
                #expect(await credentials.invalidations == 0, "\(endsHow)")
                client.disconnect()
            }
        }

        // MARK: One client per conversation

        @Test("A newer client for the same conversation takes over; the older one stops and is told")
        func newerClientTakesOver() async throws {
            StubURLProtocol.reset()
            let registry = LiveSyncConversationRegistry()
            let ta = FakeTransportFactory(), tb = FakeTransportFactory()
            let older = try makeTestClient(transports: ta, registry: registry)
            let newer = try makeTestClient(transports: tb, registry: registry)
            let errors = Capture<[LiveSyncError]>([]); older.onError = { errors.value.append($0) }
            older.connect()
            try #require(await ta.waitFor(1)).opened()
            #expect(await eventually { older.connectionState == .connected })
            newer.connect()
            #expect(older.connectionState == .disconnected)
            #expect(errors.value.contains { if case .invalidConfiguration = $0 { true } else { false } })
            older.connect()
            try? await Task.sleep(for: .milliseconds(50))
            #expect(ta.count == 1, "the replaced client stays stopped while the newer one runs")
            newer.disconnect()
            older.connect()
            #expect(await ta.waitFor(2) != nil, "once the newer one stopped, the older may run again")
            older.disconnect()
        }

        @Test("A host that reconnects whenever its client disconnects does not set off a loop")
        func reconnectOnDisconnectIsBounded() async throws {
            StubURLProtocol.reset()
            let registry = LiveSyncConversationRegistry()
            let a = try makeTestClient(registry: registry)
            let b = try makeTestClient(registry: registry)
            for client in [a, b] {
                client.onConnectionStateChange = { [weak client] state in if state == .disconnected { client?.connect() } }
            }
            a.connect()
            b.connect()
            #expect(b.connectionState != .disconnected)
            #expect(a.connectionState == .disconnected)
            a.onConnectionStateChange = nil; b.onConnectionStateChange = nil
            a.disconnect(); b.disconnect()
        }

        @Test("Returning to the foreground does not take the conversation back from a newer client")
        func foregroundYields() async throws {
            StubURLProtocol.reset()
            let registry = LiveSyncConversationRegistry()
            let ta = FakeTransportFactory(), tb = FakeTransportFactory()
            let older = try makeTestClient(transports: ta, registry: registry)
            let newer = try makeTestClient(transports: tb, registry: registry)
            older.connect()
            _ = try #require(await ta.waitFor(1))
            older.enterBackground()
            newer.connect()
            older.enterForeground()
            try? await Task.sleep(for: .milliseconds(50))
            #expect(ta.count == 1)
            #expect(newer.connectionState != .disconnected)
            newer.disconnect()
        }
    }
}
