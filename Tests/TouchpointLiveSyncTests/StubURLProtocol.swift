import Foundation

/// Captures outbound requests and replays a canned response, so context requests can be asserted on
/// without touching the network.
final class StubURLProtocol: URLProtocol {
    struct Stub: Sendable {
        var statusCode: Int = 200
        var body: Data = Data()
        /// Answer with a bare `URLResponse` rather than an `HTTPURLResponse` (a non-HTTP response must not read as success).
        var nonHTTP: Bool = false
        /// Fail the request with this error instead of answering (a network failure).
        var failure: URLError.Code?
        /// Answer only after this long, so a test can act while the request is in flight.
        var delay: Duration?
        /// Answer only once this gate opens, so a test decides exactly when the request completes.
        var gate: StubGate?
    }

    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var stub = Stub()
        private var requests: [URLRequest] = []
        /// Answers for requests whose path ends with the key, taken in order; then the default stub.
        private var scripted: [String: [Stub]] = [:]

        var recordedRequests: [URLRequest] { lock.withLock { requests } }

        func reset(stub: Stub) {
            lock.withLock {
                self.stub = stub
                requests = []
                scripted = [:]
            }
        }

        func script(_ stubs: [Stub], forPathSuffix suffix: String) {
            lock.withLock { scripted[suffix, default: []].append(contentsOf: stubs) }
        }

        func record(_ request: URLRequest) -> Stub {
            lock.withLock {
                requests.append(request)
                let path = request.url?.path ?? ""
                if let suffix = scripted.keys.first(where: { path.hasSuffix($0) }), var queue = scripted[suffix], !queue.isEmpty {
                    let next = queue.removeFirst()
                    scripted[suffix] = queue
                    return next
                }
                return stub
            }
        }
    }

    private static let state = State()

    static func reset(statusCode: Int = 200, body: Data = Data(), nonHTTP: Bool = false) {
        state.reset(stub: Stub(statusCode: statusCode, body: body, nonHTTP: nonHTTP))
    }

    static var recordedRequests: [URLRequest] { state.recordedRequests }

    /// Queues answers for requests whose path ends with `suffix` (for example `/reconnect-ticket`),
    /// used in order before the default stub applies again. Cleared by `reset`.
    static func script(_ stubs: [Stub], forPathSuffix suffix: String) {
        state.script(stubs, forPathSuffix: suffix)
    }

    /// The recorded requests whose path ends with `suffix`.
    static func requests(withPathSuffix suffix: String) -> [URLRequest] {
        state.recordedRequests.filter { ($0.url?.path ?? "").hasSuffix(suffix) }
    }

    /// The session configuration that routes through this stub.
    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        // `URLProtocol` strips the body from the request it hands us, so read it back from the stream.
        var captured = request
        if captured.httpBody == nil, let stream = captured.httpBodyStream {
            captured.httpBody = Data(reading: stream)
        }
        let stub = Self.state.record(captured)
        if let gate = stub.gate {
            // URLProtocol is not Sendable; the gate only hands the answer back once, as asyncAfter does.
            nonisolated(unsafe) let protocolInstance = self
            gate.whenOpen { protocolInstance.answer(stub) }
            return
        }
        guard let delay = stub.delay else { answer(stub); return }
        let seconds = Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [self] in answer(stub) }
    }

    private let stopped = NSLock()
    private var isStopped = false

    private func answer(_ stub: Stub) {
        // A request URLSession already gave up on (cancelled) must not be answered.
        guard stopped.withLock({ !isStopped }) else { return }
        if let failure = stub.failure {
            client?.urlProtocol(self, didFailWithError: URLError(failure))
            return
        }

        let response: URLResponse = stub.nonHTTP
            ? URLResponse(url: request.url!, mimeType: "application/json", expectedContentLength: stub.body.count, textEncodingName: nil)
            : HTTPURLResponse(
                url: request.url!,
                statusCode: stub.statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { stopped.withLock { isStopped = true } }
}

extension Data {
    fileprivate init(reading stream: InputStream) {
        self.init()
        stream.open()
        defer { stream.close() }
        let size = 4096
        var buffer = [UInt8](repeating: 0, count: size)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: size)
            guard read > 0 else { break }
            append(contentsOf: buffer[0..<read])
        }
    }
}

/// Holds a stubbed answer until the test opens it.
final class StubGate: @unchecked Sendable {
    private let lock = NSLock()
    private var open = false
    private var waiting: [@Sendable () -> Void] = []
    private var _arrived = 0
    var arrived: Int { lock.withLock { _arrived } }

    func whenOpen(_ answer: @escaping @Sendable () -> Void) {
        let now: Bool = lock.withLock {
            _arrived += 1
            if open { return true }
            waiting.append(answer)
            return false
        }
        if now { answer() }
    }

    var hasWaiter: Bool { lock.withLock { !waiting.isEmpty } }

    func release() {
        let answers = lock.withLock { open = true; defer { waiting = [] }; return waiting }
        for answer in answers { answer() }
    }
}
