import Foundation
import TouchpointCore

/// Live Sync state shared by every client in the process: which client runs each conversation's
/// socket, and the session key the service issued for it.
///
/// A conversation is identified by the API host and the contact ID. Two clients for one contact
/// would each take the socket back from the other (the service keeps only the newest socket and,
/// once it enforces session keys, closes the older one), so a newer client takes over and the older
/// one stops. A key received by one client is the key every client for that conversation presents,
/// so a client created to replace another does not ask the service for a spare one.
@MainActor
final class LiveSyncConversationRegistry {
    /// The registry every client uses unless a test supplies its own.
    static let shared = LiveSyncConversationRegistry()

    private final class WeakClient {
        weak var client: LiveSyncClient?
        init(_ client: LiveSyncClient) { self.client = client }
    }

    private var owners: [String: WeakClient] = [:]
    private var keys: [String: String] = [:]
    /// Hosts where a connection waited for a key and none came: an older service, or one that does
    /// not issue keys. Later connections to them do not wait again until a key arrives.
    private var hostsWithoutKeys: Set<String> = []

    init() {}

    func owner(of conversation: String) -> LiveSyncClient? { owners[conversation]?.client }

    /// Makes `client` the owner and returns the previous owner, if another one is still alive.
    func claim(_ conversation: String, by client: LiveSyncClient) -> LiveSyncClient? {
        let previous = owners[conversation]?.client
        owners[conversation] = WeakClient(client)
        return previous === client ? nil : previous
    }

    /// Gives up ownership, if `client` still holds it.
    func release(_ conversation: String, by client: LiveSyncClient) {
        if owners[conversation]?.client === client { owners[conversation] = nil }
    }

    func key(for conversation: String) -> String? { keys[conversation] }
    func setKey(_ key: String?, for conversation: String) { keys[conversation] = key }

    func expectsNoKey(from host: String) -> Bool { hostsWithoutKeys.contains(host) }
    func noteNoKey(from host: String) { hostsWithoutKeys.insert(host) }
    func noteKey(from host: String) { hostsWithoutKeys.remove(host) }
}

extension LiveSyncConversationRegistry: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    // Holds secrets: describe and mirror nothing of them.
    nonisolated var description: String { "LiveSyncConversationRegistry" }
    nonisolated var debugDescription: String { description }
    nonisolated var customMirror: Mirror { Mirror(self, children: []) }
}

/// One conversation's session key, as one client sees it: the process-wide copy in the registry,
/// and, when the host passes a store, a Keychain item that survives a relaunch.
///
/// The item is `livesync.sessionKey.v1.<contact ID>`, readable only while the device is unlocked and
/// never migrated. It holds the key and when it was saved; one older than ``maximumAge`` is treated
/// as absent and deleted, since the service forgets the conversation long before. A read that fails
/// (the device is locked) is tried again on the next connection rather than taken as "no key".
@MainActor
final class LiveSyncSessionKey {
    /// Keys and tickets: base64url characters, and a length well inside what a header and a URL take.
    static func isWellFormed(_ value: String) -> Bool {
        (32...512).contains(value.utf8.count) && value.utf8.allSatisfy { byte in
            (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
                || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_")
        }
    }

    static let maximumAge: TimeInterval = 7 * 24 * 3600

    private let conversation: String
    private let item: String
    private let store: (any KeychainStore)?
    private let registry: LiveSyncConversationRegistry
    private let now: @Sendable () -> Date
    private var loaded: Bool
    /// Bumped by every put and clear, so a read that started earlier cannot overwrite either.
    private var generation = 0
    /// Store writes and deletes run one after another, in the order they were asked for.
    private var storeWork: Task<Void, Never>?

    init(conversationId: String, scope: String, store: (any KeychainStore)?,
         registry: LiveSyncConversationRegistry, now: @escaping @Sendable () -> Date) {
        conversation = scope
        item = "livesync.sessionKey.v1.\(conversationId)"
        self.store = store
        self.registry = registry
        self.now = now
        loaded = store == nil
    }

    /// The key held for this conversation, or `nil`.
    var current: String? { registry.key(for: conversation) }

    /// Reads the stored key once, if there is a store and nothing is held yet.
    func load() async {
        guard !loaded, current == nil, let store else { return }
        let started = generation
        let data: Data?
        do {
            data = try await store.get(item)
        } catch {
            return                          // locked device, say: try again next time
        }
        guard generation == started, current == nil else { return }
        loaded = true
        guard let data else { return }
        if let record = try? JSONDecoder().decode(Record.self, from: data),
           Self.isWellFormed(record.sessionKey),
           now().timeIntervalSince(record.savedAt) < Self.maximumAge {
            registry.setKey(record.sessionKey, for: conversation)
        } else {
            enqueue { store in try await store.delete(self.item) }
        }
    }

    /// Holds `key` for this conversation, in memory and in the store.
    func put(_ key: String) {
        generation &+= 1
        loaded = true
        registry.setKey(key, for: conversation)
        guard let data = try? JSONEncoder().encode(Record(sessionKey: key, savedAt: now())) else { return }
        enqueue { store in try await store.set(data, for: self.item, accessibility: .whenUnlockedThisDeviceOnly) }
    }

    /// Forgets the key, in memory and in the store.
    func clear() {
        generation &+= 1
        loaded = true
        registry.setKey(nil, for: conversation)
        enqueue { store in try await store.delete(self.item) }
    }

    /// Waits for the store writes asked for so far. Tests only.
    func settle() async { await storeWork?.value }

    private func enqueue(_ work: @escaping @MainActor (any KeychainStore) async throws -> Void) {
        guard let store else { return }
        let previous = storeWork
        storeWork = Task { @MainActor in
            await previous?.value
            // A store that fails leaves the key in memory only; nothing here reports or logs it.
            try? await work(store)
        }
    }

    private struct Record: Codable {
        let sessionKey: String
        let savedAt: Date
    }
}

extension LiveSyncSessionKey: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    nonisolated var description: String { "LiveSyncSessionKey" }
    nonisolated var debugDescription: String { description }
    nonisolated var customMirror: Mirror { Mirror(self, children: []) }
}
