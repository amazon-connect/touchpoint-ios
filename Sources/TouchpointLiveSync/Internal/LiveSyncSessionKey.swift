import Foundation
import TouchpointCore
#if canImport(UIKit)
import UIKit
#endif

/// Live Sync state shared by every client in the process: which client runs each conversation's
/// socket, and the session key the service issued for it.
///
/// A conversation is identified by the API host and the contact ID. Two clients for one contact
/// would each take the socket back from the other (the service keeps only the newest socket and may
/// close the older one), so a newer client takes over and the older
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
    private var keys: [String: LiveSyncSessionKey] = [:]
    /// Hosts where connections for two different conversations waited for a key and none came: an
    /// older service, or one that does not issue keys. Later connections to them do not wait again
    /// until a key arrives. One conversation is not enough: the service can decline a key to one
    /// conversation (it does not know it yet, or its spare keys are used up) and still issue them.
    private var hostsWithoutKeys: Set<String> = []
    private var keylessConversations: [String: Set<String>] = [:]

    /// The device-unlock notification the key holders listen for. Tests post their own.
    private let unlock: (center: NotificationCenter, name: Notification.Name)?

    init(unlock: (center: NotificationCenter, name: Notification.Name)? = LiveSyncSessionKey.deviceUnlock) {
        self.unlock = unlock
    }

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

    /// The one key holder for a conversation, shared by every client for it. A client that brings a
    /// store lends it to a holder created without one.
    func sessionKey(for conversation: String, conversationId: String, store: (any KeychainStore)?,
                    now: @escaping @Sendable () -> Date) -> LiveSyncSessionKey {
        if let existing = keys[conversation] {
            existing.adopt(store)
            return existing
        }
        let key = LiveSyncSessionKey(conversationId: conversationId, store: store, now: now, unlock: unlock)
        keys[conversation] = key
        return key
    }

    /// Whether a connection for `conversation` to `host` need not wait for a key: the host has shown
    /// it issues none, or this conversation already waited in vain (a later key is still taken, and a
    /// post refused meanwhile is sent again with it).
    func expectsNoKey(from host: String, conversation: String) -> Bool {
        hostsWithoutKeys.contains(host) || keylessConversations[host]?.contains(conversation) == true
    }
    func expectsNoKey(from host: String) -> Bool { hostsWithoutKeys.contains(host) }
    func noteNoKey(from host: String, conversation: String) {
        keylessConversations[host, default: []].insert(conversation)
        if keylessConversations[host, default: []].count >= 2 { hostsWithoutKeys.insert(host) }
    }
    func noteKey(from host: String) {
        hostsWithoutKeys.remove(host)
        keylessConversations[host] = nil
    }
}

extension LiveSyncConversationRegistry: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    // Holds secrets: describe and mirror nothing of them.
    nonisolated var description: String { "LiveSyncConversationRegistry" }
    nonisolated var debugDescription: String { description }
    nonisolated var customMirror: Mirror { Mirror(self, children: []) }
}

/// One conversation's session key: held in memory for the life of the process and, when a host
/// passes a store, in a Keychain item that survives a relaunch.
///
/// The item is `livesync.sessionKey.v1.<contact ID>`, readable only while the device is unlocked and
/// never migrated. It holds the key and when it was saved. When read, an item older than
/// ``maximumAge`` (or dated implausibly far in the future) is treated as absent and deleted: the
/// service has forgotten the conversation by then. A read that fails (the device is locked) is tried
/// again on the next connection rather than taken as "no key". A delete that fails while the device
/// is locked is tried again when it unlocks.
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
    /// How far in the future a saved time may be before it is distrusted (a clock corrected since).
    static let clockSkewAllowance: TimeInterval = 24 * 3600

    /// The key held for this conversation, or `nil`.
    private(set) var current: String?

    private let item: String
    private var store: (any KeychainStore)?
    private let now: @Sendable () -> Date
    private var loaded: Bool
    /// Bumped by every put and clear, so a read that started earlier cannot overwrite either.
    private var generation = 0
    /// Store writes and deletes run one after another, in the order they were asked for.
    private var storeWork: Task<Void, Never>?
    private let unlockObserver = ObserverTokens()
    /// The notification that says the device unlocked. Injected so tests can post it.
    private let unlock: (center: NotificationCenter, name: Notification.Name)?

    init(conversationId: String, store: (any KeychainStore)?, now: @escaping @Sendable () -> Date,
         unlock: (center: NotificationCenter, name: Notification.Name)? = LiveSyncSessionKey.deviceUnlock) {
        item = "livesync.sessionKey.v1.\(conversationId)"
        self.store = store
        self.now = now
        self.unlock = unlock
        loaded = store == nil
    }

    static var deviceUnlock: (center: NotificationCenter, name: Notification.Name)? {
        #if canImport(UIKit) && !os(watchOS)
        (.default, UIApplication.protectedDataDidBecomeAvailableNotification)
        #else
        nil
        #endif
    }

    /// Takes `store` if this holder has none yet, so the key it holds or later reads is kept there.
    func adopt(_ store: (any KeychainStore)?) {
        guard self.store == nil, let store else { return }
        self.store = store
        if let current {
            put(current)
        } else {
            loaded = false
        }
    }

    /// Reads the stored key, if there is a store, nothing is held, and no read has succeeded yet.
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
        if let record = try? JSONDecoder().decode(Record.self, from: data), Self.isWellFormed(record.sessionKey) {
            let age = now().timeIntervalSince(record.savedAt)
            if age < Self.maximumAge, age > -Self.clockSkewAllowance {
                current = record.sessionKey
                return
            }
        }
        enqueue { store, item in try await store.delete(item) }
    }

    /// Holds `key` for this conversation, in memory and in the store.
    func put(_ key: String) {
        generation &+= 1
        loaded = true
        current = key
        guard let data = try? JSONEncoder().encode(Record(sessionKey: key, savedAt: now())) else { return }
        enqueue { store, item in try await store.set(data, for: item, accessibility: .whenUnlockedThisDeviceOnly) }
    }

    /// Forgets the key, in memory and in the store.
    func clear() {
        generation &+= 1
        loaded = true
        current = nil
        deleteItem()
    }

    /// Deletes the item, asking again each time the device unlocks if it is refused, until it
    /// succeeds or a key is held again.
    private func deleteItem() {
        enqueue { [weak self] store, item in
            do {
                try await store.delete(item)
            } catch {
                self?.retryDeleteWhenUnlocked()
            }
        }
    }

    /// Waits for the store work asked for so far. Tests only.
    func settle() async { await storeWork?.value }

    private func enqueue(_ work: @escaping @MainActor (any KeychainStore, String) async throws -> Void) {
        guard let store else { return }
        let previous = storeWork
        let item = item
        storeWork = Task { @MainActor in
            await previous?.value
            // A store that fails leaves the key in memory only; nothing here reports or logs it.
            try? await work(store, item)
        }
    }

    /// A cleared key must not be read back after a relaunch. A delete refused while the device is
    /// locked is asked again once it unlocks, unless a key has been put since.
    private func retryDeleteWhenUnlocked() {
        // One observer serves every clear: on unlock it deletes the item unless a key is held again,
        // in which case the item holds that key.
        guard let unlock, current == nil, unlockObserver.isEmpty else { return }
        unlockObserver.add(unlock.center.addObserver(forName: unlock.name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.unlockObserver.removeAll()
                guard self.current == nil else { return }
                self.deleteItem()
            }
        })
    }

    private struct Record: Codable {
        let sessionKey: String
        let savedAt: Date
    }

    deinit { unlockObserver.removeAll() }
}

extension LiveSyncSessionKey: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    nonisolated var description: String { "LiveSyncSessionKey" }
    nonisolated var debugDescription: String { description }
    nonisolated var customMirror: Mirror { Mirror(self, children: []) }
}
