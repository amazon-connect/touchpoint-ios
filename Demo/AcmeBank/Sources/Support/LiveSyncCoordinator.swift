import Foundation
import Observation
import UIKit
import TouchpointCore
import TouchpointLiveSync

/// Live Sync for the demo: binds to a live contact and lets the assistant drive the app
/// through the five dispute actions. **No imperative `sendContext` anywhere in the
/// app**: each screen declares its actions with `.touchpointAction`, the `aggregator` collects what
/// is visible, and the context follows navigation on its own. The contact id comes from the app
/// (a deep link, or the chat contact it started); the debug Settings screen keeps manual entry.
@MainActor
@Observable
final class LiveSyncCoordinator {
    struct LogEntry: Identifiable { let id = UUID(); let at = Date(); let text: String }

    private(set) var client: LiveSyncClient?
    /// The customer's real decision. Created with each client; the root presents the SDK's
    /// sheet while `needsPrompt`. Decisions persist per deployment key in the Keychain.
    private(set) var consent: LiveSyncConsentController?
    private let consentKeychain = SecurityFrameworkKeychainStore(service: "com.acmebank.demo")
    /// A live UI test's consent decision lives apart, so it never carries over to someone using the
    /// app on the same simulator.
    private let testConsentKeychain = SecurityFrameworkKeychainStore(service: "com.acmebank.demo.uitest")
    static let consentPrompt = ConsentPrompt(
        dataDescription: "which screen you're on and what you can do there",
        recipient: "\(Brand.bankName)'s assistant",
        privacyPolicyURL: URL(string: "https://example.com/acme/privacy"))
    /// The one aggregator for the app's view tree, bound at the root with `.touchpointLiveSync`. It
    /// outlives any client: posts forward to whichever client is current, so the tree declares
    /// actions from launch and a (re)connect advertises the screen already on show.
    let aggregator: TouchpointActionAggregator
    private(set) var state: LiveSyncConnectionState = .idle
    /// Connected, or reconnecting after having been — the stretch in which the assistant can drive
    /// the screens. A rebind (a call starting on top of a chat) also stays active through the new
    /// client's connecting, so the support panel's layout does not flip back and forth.
    var isActive: Bool {
        switch state {
        case .connected, .reconnecting: true
        case .connecting, .idle: rebinding
        case .disconnected: false
        }
    }
    /// Set when a live client is replaced; cleared when the new one settles either way.
    private var rebinding = false
    private(set) var dispatch: DispatchState = .enabled
    /// An action marked `confirmationRequired` that the current client holds until the customer
    /// answers. The coordinator owns the client's callback, so every new client (each chat and call
    /// binds one) reports here and the prompt never listens to a replaced client.
    private(set) var pendingConfirmation: LiveSyncClient.PendingConfirmation?
    func answerPendingConfirmation(allow: Bool) {
        guard pendingConfirmation != nil else { return }
        pendingConfirmation = nil
        if allow { client?.confirmPendingAction() } else { client?.cancelPendingAction() }
    }
    private(set) var log: [LogEntry] = []
    var contactID = ""
    /// The contact's session (chat or voice), so the SDK pauses the assistant while a person is on
    /// the contact and tears the client down when the contact ends.
    private weak var session: TouchpointSession?
    /// Whether Live Sync can run: a demo user is signed in, so the backend can provide the keys.
    private(set) var isConfigured = false
    /// A live UI test launched the app (`ACME_UITEST`): its consent decisions stay out of the app's
    /// own keychain.
    private let isUITest = ProcessInfo.processInfo.environment["ACME_UITEST"] == "1"

    /// The app model the assistant drives. Set by the app at launch.
    weak var app: AppModel?

    /// The instance's Region, from `LiveConfig.plist`; no default.
    private var region = ""

    /// Indirection so the aggregator's `post` can target a client created later.
    private final class ClientBox { weak var client: LiveSyncClient? }
    private let box = ClientBox()

    init() {
        let box = self.box
        aggregator = TouchpointActionAggregator(
            // Failed posts and unrouted invocations go to the current client's error handler, which
            // logs them: the first thing to read when the assistant talks but the app doesn't move.
            report: { [box] in box.client?.onError?($0) },
            // Whichever actions the tree marks `confirmationRequired` the current client holds.
            confirmations: { [box] in box.client?.confirmationRequirements = $0 },
            post: { [box] in try await box.client?.sendContext($0) })
        #if DEBUG
        region = DemoEnvironment.values["ACME_LIVE_REGION"] ?? ""
        #endif
    }

    #if DEBUG
    /// The demo backend, once a user signs in: the SDK asks it for the Live Sync keys itself, each
    /// time a client connects (`CredentialBroker` calls `liveSyncCredentials()`), so the app never
    /// fetches, stores or types them.
    private var keySource: (any TouchpointBackend)?

    /// The broker the current client gets its keys from, so sign-out can forget them.
    private var broker: CredentialBroker?

    /// Sets, or on sign-out clears, the backend the SDK gets the Live Sync keys from.
    func useBackendKeys(_ backend: (any TouchpointBackend)?) {
        keySource = backend
        isConfigured = backend != nil && !region.isEmpty
        if backend == nil { dropClient() }
    }

    /// Sign-out, per the SDK's security guide: no decision, key or prompt is left for the next user.
    /// Before `useBackendKeys(nil)`, which drops the consent controller.
    func signOut() async {
        answerPendingConfirmation(allow: false)
        await consent?.reset()                       // the decision is stored per deployment, not per user
        await broker?.invalidateLiveSyncCredentials()
        await client?.teardown()                     // and the contact's session key
        broker = nil
    }
    #endif

    private func dropClient() {
        pendingConfirmation = nil
        client?.onConnectionStateChange = nil
        client?.disconnect()
        client = nil
        box.client = nil
        consent = nil
        state = .idle
        rebinding = false
        boundToCall = false
    }

    /// Whether the current client is bound to a call, which binds without its session.
    private(set) var boundToCall = false

    /// Binds to the contact the app just started, with the session running it.
    func bind(contactID: String, session: TouchpointSession?) {
        self.contactID = contactID
        self.session = session
        boundToCall = false
        connect()
    }

    /// Binds to a call. A call binds without its session: the SDK can't yet tell the AI agent on a
    /// call from a person, so with the session it would hold every action for the whole call. So the
    /// app ends the binding itself, with `callEnded`.
    func bind(callContactID: String) {
        bind(contactID: callContactID, session: nil)
        boundToCall = true
    }

    /// The call ended: closes its Live Sync, which no session tears down, and goes back to the chat if
    /// one is still open.
    func callEnded(chatContactID: String?, chatSession: TouchpointSession?) async {
        guard boundToCall else { return }
        let ended = client
        dropClient()
        await ended?.teardown()
        note("call ended")
        if let chatContactID, let chatSession { bind(contactID: chatContactID, session: chatSession) }
    }

    func connect() {
        guard isConfigured, !contactID.isEmpty else { note("not configured or no contact id"); return }
        // Detach before disconnecting: the old client's `.disconnected` would otherwise land here
        // and drop `isActive` for the moment before the new one reports.
        rebinding = isActive
        client?.onConnectionStateChange = nil
        client?.disconnect()
        #if DEBUG
        guard let keySource else { note("no signed-in user"); return }
        // The SDK fetches the keys from the backend when the socket opens, and again if they're rejected.
        let broker = CredentialBroker(backend: keySource, keychain: InMemoryKeychainStore())
        self.broker = broker
        do {
            let config = try LiveSyncConfiguration(region: region, conversationId: contactID,
                                                   channel: LiveSyncChannel(locale: Locale(identifier: "en_US")))
            // Consent starts held, and the socket stays closed until the customer agrees.
            // The conversation's session key is kept in the Keychain, so a relaunch reuses it rather
            // than asking the service for another (it issues only a few per conversation).
            let c = LiveSyncClient(configuration: config, credentials: broker, consent: .held, autoConnect: false,
                                   session: session, sessionKeyStore: isUITest ? testConsentKeychain : consentKeychain)
            let controller = LiveSyncConsentController(
                client: c, store: ConsentStore(keychain: isUITest ? testConsentKeychain : consentKeychain, deploymentID: "acme-dispute"),
                prompt: Self.consentPrompt)
            consent = controller
            c.onConnectionStateChange = { [weak self] s in
                guard let self else { return }
                self.state = s
                if s != .connecting, s != .idle { self.rebinding = false }
                self.note("state → \(s)")
            }
            c.onDispatchStateChange = { [weak self] s, reason in self?.dispatch = s; self?.note("dispatch → \(s) (\(reason.map { "\($0)" } ?? "resumed"))") }
            c.onError = { [weak self] e in
                guard let self else { return }
                // A new client that cannot get going never reports `.disconnected` while it retries.
                switch e {
                case .credentialVendingFailed, .invalidConfiguration: self.rebinding = false
                default: break
                }
                self.note("error: \(e)")
            }
            pendingConfirmation = nil
            c.onPendingConfirmationChange = { [weak self] p in self?.pendingConfirmation = p }
            c.onNavigation = { [weak self] nav in self?.note("navigation \(nav.kind) \(nav.destination ?? "")") }
            // The view tree's declarations route through the one aggregator; the new client
            // advertises the screen already on show.
            c.onAction = { [aggregator] in try aggregator.route($0) }
            // Consent revoked then granted again (Settings → Ask me again) leaves the client with no
            // context, and it rejects every action it has not been told about: advertise the screen.
            c.onContextNeeded = { [aggregator] in aggregator.readvertise() }
            box.client = c
            client = c
            // The old client's last state no longer describes anything; only `rebinding` carries
            // `isActive` until this one reports.
            state = .idle
            aggregator.readvertise()
            note("waiting for consent for contact \(contactID.prefix(8))…")
            Task { @MainActor [weak self, weak c, weak controller] in
                guard let c, let controller else { return }
                await controller.load()
                self?.connectWhenGranted(c, controller)
            }
        } catch {
            // The old client was already disconnected above; nothing is live.
            state = .disconnected
            rebinding = false
            client = nil
            box.client = nil
            note("configuration error: \(error)")
        }
        #endif
    }

    func disconnect() { client?.disconnect(); note("disconnected by user") }

    #if DEBUG
    /// Opens the socket once the customer has agreed, and again after a revoke and a new grant
    /// (Settings → Ask me again). Nothing reaches the assistant before that.
    private func connectWhenGranted(_ c: LiveSyncClient, _ controller: LiveSyncConsentController) {
        guard client === c else { return }   // a newer contact replaced this client
        if controller.decision == .granted, state == .idle || state == .disconnected {
            c.connect()
            note("connecting for contact \(contactID.prefix(8))…")
        }
        // Weak, so a replaced client and its controller are released rather than kept by the observer.
        withObservationTracking { _ = controller.decision } onChange: { [weak self, weak c, weak controller] in
            Task { @MainActor in
                guard let c, let controller else { return }
                self?.connectWhenGranted(c, controller)
            }
        }
    }
    #endif

    private func note(_ text: String) {
        log.append(LogEntry(text: text))
        if log.count > 200 { log.removeFirst(log.count - 200) }
    }
}
