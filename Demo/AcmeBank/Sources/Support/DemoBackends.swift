// Demo-only, debug-only. The live backend below signs its requests on the device with the
// signed-in demo user's temporary AWS credentials, so a sample can reach a real instance without an
// app server. A production app never signs requests from the device: it authenticates its own users,
// and its own backend calls AWS.
import CryptoKit
import Foundation
import TouchpointCore

/// Offline mode: the credentials are placeholders because `ScriptedChatTransport` never uses them.
struct OfflineBackend: TouchpointBackend {
    func startChatContact(_ request: ChatContactRequest) async throws -> ChatContactCredentials {
        ChatContactCredentials(contactID: "offline-\(UUID().uuidString.lowercased())", participantID: "customer",
                               participantToken: "offline", expiresAt: nil)
    }
    func startVoiceContact(_ request: VoiceContactRequest) async throws -> VoiceContactCredentials {
        throw TouchpointError.invalidConfiguration("the offline demo has no voice; switch to live mode")
    }
    func liveSyncCredentials() async throws -> LiveSyncCredentials {
        throw TouchpointError.invalidConfiguration("the offline demo has no Live Sync; switch to live mode")
    }
}

#if DEBUG
/// Live mode: a `TouchpointBackend` over the demo backend in `Demo/backend`. Every route requires
/// AWS IAM; the credentials are the signed-in demo user's temporary ones (`DemoSignIn`, through the
/// backend's Cognito identity pool), held in memory for the run.
///
/// A real app's backend authenticates its own users rather than giving the device AWS credentials;
/// this shape only lets a sample reach a real Amazon Connect Customer instance without an app server.
struct LiveDemoBackend: TouchpointBackend {
    struct Settings: Equatable, Sendable {
        var endpoint: String = ""
        var region: String = ""
        var hasEndpoint: Bool { URL(string: endpoint)?.host != nil && !region.isEmpty }
    }

    let settings: Settings
    /// The signed-in demo user, whose credentials sign every request.
    var signIn: DemoSignIn?
    /// The contact attributes a call starts with (the screen the customer is on), read when the
    /// call starts. Chat passes its own in `ChatContactRequest`.
    var callAttributes: @Sendable () async -> [String: String] = { [:] }

    func startChatContact(_ request: ChatContactRequest) async throws -> ChatContactCredentials {
        let endpoint = try endpointURL()
        let body = try JSONEncoder().encode(request)
        let (data, response) = try await signedPOST(endpoint: endpoint, path: "/chat/start", body: body)
        guard let http = response as? HTTPURLResponse else { throw TouchpointError.transportFailure("no HTTP response") }
        guard http.statusCode == 200 else {
            throw TouchpointError.httpFailure(statusCode: http.statusCode, responseBody: String(data: data, encoding: .utf8))
        }
        struct Reply: Decodable { let contactId: String; let participantId: String; let participantToken: String; let expiresAt: Date? }
        let r = try JSONDecoder().decode(Reply.self, from: data)
        return ChatContactCredentials(contactID: r.contactId, participantID: r.participantId,
                                      participantToken: r.participantToken, expiresAt: r.expiresAt)
    }

    func startVoiceContact(_ request: VoiceContactRequest) async throws -> VoiceContactCredentials {
        let endpoint = try endpointURL()
        // `request.displayName` is the call's CallKit label (the bank's name), not the customer's, so
        // the agent is sent the customer's name instead. Everything else is kept as it is.
        let attributes = await callAttributes().merging(request.attributes) { _, given in given }
        let body = try JSONEncoder().encode(VoiceContactRequest(displayName: DemoData.customerName, attributes: attributes,
                                                                screenShare: request.screenShare, clientToken: request.clientToken))
        let (data, response) = try await signedPOST(endpoint: endpoint, path: "/voice/start", body: body)
        guard let http = response as? HTTPURLResponse else { throw TouchpointError.transportFailure("no HTTP response") }
        guard http.statusCode == 200 else {
            throw TouchpointError.httpFailure(statusCode: http.statusCode, responseBody: String(data: data, encoding: .utf8))
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TouchpointError.malformedPayload("startVoiceContact reply")
        }
        return try VoiceContactCredentials(fromBackendReply: object)
    }

    /// `POST /livesync/credentials`: the deployment key and application API key, from the backend,
    /// so nobody types them on a phone. A 503 means the backend has no Live Sync key configured.
    func liveSyncCredentials() async throws -> LiveSyncCredentials {
        let endpoint = try endpointURL()
        let (data, response) = try await signedPOST(endpoint: endpoint, path: "/livesync/credentials", body: Data("{}".utf8))
        guard let http = response as? HTTPURLResponse else { throw TouchpointError.transportFailure("no HTTP response") }
        guard http.statusCode == 200 else {
            throw TouchpointError.httpFailure(statusCode: http.statusCode, responseBody: String(data: data, encoding: .utf8))
        }
        struct Reply: Decodable { let deploymentKey: String; let apiKey: String; let expiresAt: Date? }
        let r = try JSONDecoder().decode(Reply.self, from: data)
        return LiveSyncCredentials(deploymentKey: r.deploymentKey, apiKey: r.apiKey, expiresAt: r.expiresAt)
    }

    private func endpointURL() throws -> URL {
        guard settings.hasEndpoint, let url = URL(string: settings.endpoint) else {
            throw TouchpointError.invalidConfiguration("live mode needs the demo backend's settings in LiveConfig.plist")
        }
        return url
    }

    /// The signed-in demo user's temporary credentials.
    private func credentials() async throws -> DemoAWSCredentials {
        guard let signIn else { throw TouchpointError.invalidConfiguration("live mode needs a signed-in demo user") }
        do { return try await signIn.credentials() } catch let failure as DemoSignIn.Failure {
            throw TouchpointError.invalidConfiguration(failure.errorDescription ?? "sign-in failed")
        }
    }

    // MARK: SigV4 (execute-api)

    private func signedPOST(endpoint: URL, path: String, body: Data) async throws -> (Data, URLResponse) {
        let creds = try await credentials()
        let url = endpoint.appending(path: path)
        // Canonical URI is the full request path (the endpoint may carry a stage prefix), and the
        // host header carries a non-default port.
        let canonicalPath = url.path().isEmpty ? "/" : url.path()
        let hostHeader = url.port.map { "\(url.host() ?? ""):\($0)" } ?? (url.host() ?? "")
        var headers = ["content-type": "application/json", "host": hostHeader]
        let signed = SigV4.sign(method: "POST", path: canonicalPath, headers: headers, body: body,
                                region: settings.region, service: "execute-api",
                                accessKeyID: creds.accessKeyID, secretAccessKey: creds.secretAccessKey,
                                sessionToken: creds.sessionToken, date: Date())
        headers = signed
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = body
        for (k, v) in headers where k != "host" { req.setValue(v, forHTTPHeaderField: k) }
        return try await URLSession.shared.data(for: req)
    }
}

/// AWS Signature Version 4 for a request with no query string, the only shape the demo backend
/// takes. The date and the credentials are inputs, so a test can check it against AWS's published
/// test suite (`SigV4Tests`).
enum SigV4 {
    /// `headers` (lowercase names, `host` included) plus `x-amz-date`, `x-amz-security-token` when
    /// there is a session token, and `authorization`. Every header given is signed.
    static func sign(method: String, path: String, headers: [String: String], body: Data,
                     region: String, service: String, accessKeyID: String, secretAccessKey: String,
                     sessionToken: String, date: Date) -> [String: String] {
        var headers = headers
        let amz = stamp(date, "yyyyMMdd'T'HHmmss'Z'"), day = stamp(date, "yyyyMMdd")
        headers["x-amz-date"] = amz
        if !sessionToken.isEmpty { headers["x-amz-security-token"] = sessionToken }
        let names = headers.keys.sorted()
        let signedNames = names.joined(separator: ";")
        let canonicalHeaders = names.map { "\($0):\(headers[$0] ?? "")\n" }.joined()
        let canonical = [method, path, "", canonicalHeaders, signedNames, hex(SHA256.hash(data: body))].joined(separator: "\n")
        let scope = "\(day)/\(region)/\(service)/aws4_request"
        let toSign = ["AWS4-HMAC-SHA256", amz, scope, hex(SHA256.hash(data: Data(canonical.utf8)))].joined(separator: "\n")
        var key = hmac(Data("AWS4\(secretAccessKey)".utf8), day)
        for part in [region, service, "aws4_request"] { key = hmac(key, part) }
        let signature = hex(HMAC<SHA256>.authenticationCode(for: Data(toSign.utf8), using: SymmetricKey(data: key)))
        headers["authorization"] = "AWS4-HMAC-SHA256 Credential=\(accessKeyID)/\(scope), SignedHeaders=\(signedNames), Signature=\(signature)"
        return headers
    }

    private static func hmac(_ key: Data, _ message: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: SymmetricKey(data: key)))
    }
    private static func hex<D: Sequence>(_ d: D) -> String where D.Element == UInt8 { d.map { String(format: "%02x", $0) }.joined() }
    private static func stamp(_ d: Date, _ format: String) -> String {
        let f = DateFormatter(); f.dateFormat = format; f.timeZone = TimeZone(identifier: "UTC"); f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: d)
    }
}
#endif
