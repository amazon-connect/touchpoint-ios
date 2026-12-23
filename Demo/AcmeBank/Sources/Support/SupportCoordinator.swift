import Foundation
import Observation
import TouchpointChat
import TouchpointVoice
import TouchpointCore
import UIKit
import UserNotifications

/// Builds and owns the Touchpoint session for the Support dock. This is the integration an app
/// would write: a backend, a broker, a store, a transport, one session — and, the host's own
/// choice, a local notification when support replies while the chat is not on screen.
@MainActor
@Observable
final class SupportCoordinator {
    enum Mode: String, CaseIterable, Identifiable, Codable {
        /// Scripted agent, no network. The default; what the UI test runs against.
        case offline
        /// A real Amazon Connect agent through the demo backend (Demo/backend). Debug builds only.
        case live
        var id: String { rawValue }
        var label: String {
            switch self {
            case .offline: "Offline (scripted agent)"
            case .live: "Live (Amazon Connect)"
            }
        }
    }

    private(set) var session: TouchpointSession? {
        didSet {
            guard session !== oldValue else { return }
            sessionGeneration &+= 1
        }
    }
    /// Bumps whenever `session` becomes a different object; the dock keys its view on it.
    private(set) var sessionGeneration = 0
    private(set) var mode: Mode
    private(set) var lastError: String?
    /// The last chat start failed: the panel shows the error and Try again, not an empty chat.
    private(set) var startFailed = false
    /// Which host screen the customer is on, sent as a contact attribute so the AI agent knows where
    /// the customer is. Live Sync re-advertises on each change.
    var currentScreen = "accounts"

    /// Whether the conversation is on screen right now — the app knows (dock expanded, not mini, no
    /// full-screen call). Set by the app; a reply while it is on screen needs no notification.
    var isConversationOnScreen: @MainActor () -> Bool = { false }
    /// Opens the dock: a notification tap lands the customer in the conversation. Set by the app.
    var onOpenConversation: @MainActor () -> Void = {}
    /// How many local notifications this run has asked the system to post — shown in Settings and
    /// read by a UI test (XCUITest cannot read a banner reliably). A request is counted even when
    /// notifications are off, so the count is the app's policy, not what the system displayed.
    private(set) var requestedNotifications = 0
    /// A notification tap for a conversation the current session does not hold — the app was
    /// relaunched since it was posted. Held until the session exists, then resumed.
    private(set) var pendingResumeContactID: String?
    /// Live Sync rides on the contact: once a chat or call starts, its contact id binds the Live Sync
    /// client. Set by the app at launch.
    weak var liveSync: LiveSyncCoordinator?
    /// Voice calling. Enabled in live mode with a second session over the same broker.
    weak var voice: VoiceCoordinator?
    /// The Connect instance's access URL, for opening Connect Views (`LiveConfig.plist`); without it
    /// the guide card stays closed.
    let viewRendering: ConnectViewRendering? = {
        guard let url = DemoEnvironment.values["ACME_CONNECT_INSTANCE_URL"], !url.isEmpty else { return nil }
        return try? ConnectViewRendering(instanceURL: url)
    }()
    #if DEBUG
    var liveSettings = LiveDemoBackend.Settings()
    /// The demo user's sign-in against the backend's Cognito pools. The sign-in screen signs a demo
    /// user in, and the live backend signs its requests with that user's temporary credentials.
    private(set) var signIn: DemoSignIn?
    #endif

    private let keychain = SecurityFrameworkKeychainStore(service: "com.acmebank.demo")
    private var store: ConversationStore?
    private var startTask: Task<Void, Never>?

    init(mode: Mode = .offline) {
        var mode = mode
        var cognito: DemoSignIn.Configuration?
        #if DEBUG
        var settings = LiveDemoBackend.Settings()
        // Live mode needs the whole backend configuration — endpoint, Region and the Cognito ids —
        // from `LiveConfig.plist` (or the launch environment). Anything missing keeps the demo offline.
        let env = DemoEnvironment.values
        if let endpoint = env["ACME_LIVE_ENDPOINT"], !endpoint.isEmpty,
           let region = env["ACME_LIVE_REGION"], !region.isEmpty,
           let config = DemoSignIn.Configuration(env: env, region: region),
           !ProcessInfo.processInfo.arguments.contains("-uiTesting") {
            settings = LiveDemoBackend.Settings(endpoint: endpoint, region: region)
            if settings.hasEndpoint { cognito = config; mode = .live }
        }
        #endif
        self.mode = mode
        #if DEBUG
        liveSettings = settings
        if let cognito { signIn = DemoSignIn(configuration: cognito) }
        #endif
    }

    #if DEBUG
    /// Whether the sign-in screen must sign a demo user in for real: live mode.
    var requiresSignIn: Bool { mode == .live && signIn != nil }
    /// Whether a demo user is signed in now (meaningful only when `requiresSignIn`).
    private(set) var hasSignedInUser = false

    /// Signs a demo user in. Throws with a message for the sign-in screen.
    func signInUser(username: String, password: String) async throws {
        guard let signIn else { return }
        hasSignedInUser = false
        try await signIn.signIn(username: username, password: password)
        hasSignedInUser = true
        // From now on the SDK asks the backend for the Live Sync keys when Live Sync connects.
        liveSync?.useBackendKeys(liveBackend())
    }

    private func signOutUser() async {
        hasSignedInUser = false
        // Consent, the Live Sync keys and any pending prompt first: `useBackendKeys(nil)` drops the
        // consent controller.
        await liveSync?.signOut()
        liveSync?.useBackendKeys(nil)
        await signIn?.signOut()
    }

    /// The live backend, signing as the signed-in user when there is one.
    private func liveBackend() -> LiveDemoBackend {
        var live = LiveDemoBackend(settings: liveSettings)
        live.signIn = signIn
        live.callAttributes = { [weak self] in
            await MainActor.run { ["screen": self?.currentScreen ?? "", "app": "AcmeBank", "platform": "ios"] }
        }
        return live
    }
    #endif

    /// Builds the session at launch so a notification tap that arrives before the user opens
    /// Support resumes at once rather than waiting for the build. Call from the app's `onAppear`.
    func prepare() async {
        _ = try? await ensureSession()
    }

    /// Switches mode. An in-flight start is awaited, then the existing contact, if any, is ended —
    /// a transport belongs to one mode, and an orphaned start would be a real contact nobody owns.
    func setMode(_ newMode: Mode) async {
        guard newMode != mode else { return }
        await startTask?.value
        await session?.end()
        session = nil
        pendingResumeContactID = nil
        await voice?.disable()          // leaving live mode: no instance to call, no stale credentials to reuse
        mode = newMode
        _ = try? await ensureSession()
    }

    /// Starts a chat unless one is live or about to be. Idempotent for the dock's expand action.
    func openChat() async {
        lastError = nil
        startFailed = false
        await startTask?.value
        do {
            let session = try await ensureSession()
            // A held notification tap means a resume is about to run; starting a new contact on top
            // of it would race `resume` on one session.
            guard !session.isActive, pendingResumeContactID == nil else { return }
            let task = Task { @MainActor [weak self] in
                do {
                    // Ask for notifications in context — the customer has just opened support — and
                    // never as a condition of chatting (App Store 4.5.4): either answer starts the
                    // chat. Declining only loses the "support replied" notification.
                    await Self.requestNotificationPermissionIfUndetermined()
                    try await session.startChat(ChatContactRequest(
                        displayName: DemoData.customerName,
                        attributes: ["screen": self?.currentScreen ?? "", "app": "AcmeBank", "platform": "ios"]))
                    // The contact exists: bind Live Sync to it so the assistant can drive the screens.
                    if let id = session.contactID, let ls = self?.liveSync, ls.isConfigured, self?.mode == .live {
                        ls.bind(contactID: id, session: session)
                    }
                } catch {
                    self?.lastError = Self.describe(error)
                    self?.startFailed = true
                    #if DEBUG
                    // A refused refresh signs the session out inside DemoSignIn; follow it here.
                    if let signIn = self?.signIn, !(await signIn.isSignedIn) { self?.hasSignedInUser = false }
                    #endif
                }
            }
            startTask = task
            await task.value
            startTask = nil
        } catch {
            lastError = Self.describe(error)
            startFailed = true
        }
    }

    func endChat() async {
        await startTask?.value
        await session?.end()
    }

    /// Sign-out, per the SDK's security guide, so the next user on the device inherits nothing. The
    /// call and the chat end first: `deleteAllConversations()` throws while a contact is active.
    func signOut() async {
        await voice?.endCall()
        await endChat()
        #if DEBUG
        await signOutUser()
        #endif
        do { try await session?.deleteAllConversations() } catch { lastError = Self.describe(error) }
    }

    /// The system prompt once, the first time a chat starts; later chats see the stored answer.
    /// Declining only loses notifications: chat works the same. Under `-uiTesting` it is asked only
    /// when the launch passes `-promptNotifications`: a system alert over the composer would stall
    /// every other test on a fresh simulator.
    static func requestNotificationPermissionIfUndetermined() async {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-uiTesting"), !args.contains("-promptNotifications") { return }
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
    }

    /// Web's reset: end whatever contact there is and start a new one. Backs
    /// both the header's restart and the "Start new conversation" button an ended chat shows. The
    /// SDK view reloads its transcript for the new contact, so the old conversation does not linger
    /// under the new greeting.
    func restartChat() async {
        await endChat()
        await openChat()
    }

    // MARK: - New-message notifications (the host's decision; the SDK only reports)

    /// `TouchpointSession.onIncomingMessages`: support replied. The SDK posts nothing; this app's
    /// policy is one generic local notification — never the message text, which would show on the
    /// lock screen — unless the conversation is on screen in the foreground, where the transcript
    /// already shows it. A catch-up batch (replies missed while the connection was down) is one
    /// notification too.
    private func handleIncoming(_ incoming: IncomingMessages) {
        let active = UIApplication.shared.applicationState == .active
        guard Self.shouldNotify(appIsActive: active, conversationOnScreen: isConversationOnScreen()) else { return }
        requestedNotifications += 1
        let content = UNMutableNotificationContent()
        content.title = Brand.bankName
        content.body = String(localized: "notification.chat.body")
        content.threadIdentifier = incoming.contactID
        content.userInfo = [Self.contactIDKey: incoming.contactID]
        // One request per contact: a newer reply replaces the older banner rather than stacking.
        let request = UNNotificationRequest(identifier: "chat-\(incoming.contactID)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    /// Pure, so a unit test pins the policy: notify unless the app is in the foreground with the
    /// conversation showing.
    nonisolated static func shouldNotify(appIsActive: Bool, conversationOnScreen: Bool) -> Bool {
        !(appIsActive && conversationOnScreen)
    }

    /// The key the demo puts the contact id under in its notifications' `userInfo`.
    nonisolated static let contactIDKey = "acmeContactId"

    /// A tap on one of this app's notifications. The conversation on screen → just open it. The
    /// app relaunched since it was posted (no live session for that contact) → hold the id until a
    /// session exists, resume it from the store, then open. Never starts a new contact.
    func openFromNotification(contactID: String) async {
        lastError = nil
        await startTask?.value
        if let session, session.isActive, session.contactID == contactID {
            onOpenConversation()
            return
        }
        // One reopen at a time: two quick taps would otherwise both resume, and the second's connect
        // would supersede the first's on the same session. A tap for another conversation in that
        // moment is dropped — fine for a demo; a real app might queue it.
        guard pendingResumeContactID == nil else { return }
        pendingResumeContactID = contactID
        defer { pendingResumeContactID = nil }
        do {
            let session = try await ensureSession()
            if session.isActive, session.contactID != contactID {
                lastError = "A different conversation is open; end it to go back to the one you were notified about."
                return
            }
            if !session.isActive { try await session.resume(contactID: contactID) }
            if mode == .live, let ls = liveSync, ls.isConfigured { ls.bind(contactID: contactID, session: session) }
            onOpenConversation()
        } catch {
            lastError = Self.describe(error)
            // A contact this session already knew has ended: open the dock on its transcript and
            // "Start new conversation". After a relaunch, a conversation that cannot be resumed (its
            // token is gone) leaves the session idle, and an idle dock is a composer with no contact
            // behind it — so the tap lands on the app as it is, and never starts a new contact.
            if case .ended = session?.state { onOpenConversation() }
        }
    }

    /// A debug affordance for the relaunch path: the session object is dropped without ending the
    /// contact (what a kill does — the token stays in the Keychain, the transcript stays in the
    /// store), then the conversation is reopened the way a tap on its notification would after a
    /// relaunch: a fresh session, resumed from the store before any network reply.
    func simulateRelaunch() async {
        await startTask?.value
        guard let session, let contactID = session.contactID, session.isActive else {
            lastError = "Start a chat first, so there is a conversation to reopen."
            return
        }
        self.session = nil                      // deinit cancels the pump; nothing is ended
        await openFromNotification(contactID: contactID)
    }

    // MARK: - Assembly

    /// How long the scripted agent waits before replying. `-scriptedReplyDelayMs <n>` under
    /// `-uiTesting` stretches it, which is the only way to photograph a transient state: the
    /// default 900ms elapses while XCUITest is still typing and tapping, before a capture of the
    /// assistant-working indicator can be taken. A launch argument rather than a sleep in the
    /// test, so the window is deterministic instead of merely longer.
    private static var scriptedReplyDelay: Duration {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("-uiTesting"), let i = args.firstIndex(of: "-scriptedReplyDelayMs"),
              i + 1 < args.endIndex, let ms = Int(args[i + 1]) else { return .milliseconds(900) }
        return .milliseconds(ms)
    }

    /// Concurrent callers (`prepare` from the app, `openChat` from the dock, `openFromNotification`
    /// from a tap) await one build rather than each constructing a session across the `await` gap.
    private var sessionBuild: Task<TouchpointSession, Error>?

    private func ensureSession() async throws -> TouchpointSession {
        if let session { return session }
        if let sessionBuild { return try await sessionBuild.value }
        let build = Task { @MainActor in try await self.buildSession() }
        sessionBuild = build
        defer { sessionBuild = nil }
        return try await build.value
    }

    private func buildSession() async throws -> TouchpointSession {
        if let session { return session }
        let store = try await ensureStore()
        let backend: any TouchpointBackend
        let transport: any ContactTransport
        switch mode {
        case .offline:
            backend = OfflineBackend()
            transport = ScriptedChatTransport(replyDelay: Self.scriptedReplyDelay)
        case .live:
            #if DEBUG
            backend = liveBackend()
            transport = try ConnectChatTransport.live(regionName: liveSettings.region)
            #else
            throw TouchpointError.invalidConfiguration("live mode is available in debug builds only")
            #endif
        }
        let broker = CredentialBroker(backend: backend, keychain: keychain)
        let session = TouchpointSession(broker: broker, store: store, transports: [.chat: transport])
        self.session = session
        session.onIncomingMessages = { [weak self] in self?.handleIncoming($0) }
        // The SDK never prunes on its own: conversations idle past their retention go at launch.
        Task { _ = try? await session.pruneExpiredConversations() }
        #if DEBUG
        if mode == .live {
            // Voice gets its own session (one active contact per session; chat may be mid-conversation)
            // over the same broker and store. Built lazily so a chat-only run never touches Chime.
            let voiceStore = store
            voice?.enable { @MainActor in
                let transport = VoiceTransport()
                return (TouchpointSession(broker: broker, store: voiceStore, transports: [.voice: transport]), transport)
            }
            // "Call us" creates the contact, so bind Live Sync to it the moment it exists. Without the
            // call's session: a call's attendees carry no role, so the session counts every remote
            // party, the AI agent included, as a person and would hold Live Sync for the whole call.
            voice?.onContactStarted = { [weak self] id in
                guard let self, self.mode == .live, let ls = self.liveSync, ls.isConfigured else { return }
                ls.bind(callContactID: id)
            }
            // Nothing tears a call's Live Sync down (it has no session), so the app does, and goes back
            // to the chat if one is still open.
            voice?.onContactEnded = { [weak self] in
                guard let self, let ls = self.liveSync else { return }
                let chat = self.session.flatMap { $0.isActive ? $0 : nil }
                Task { await ls.callEnded(chatContactID: chat?.contactID, chatSession: chat) }
            }
        }
        #endif
        return session
    }

    private var storeBuild: Task<ConversationStore, Error>?

    private func ensureStore() async throws -> ConversationStore {
        if let store { return store }
        if let storeBuild { return try await storeBuild.value }
        let build = Task { @MainActor in try await self.buildStore() }
        storeBuild = build
        defer { storeBuild = nil }
        return try await build.value
    }

    private func buildStore() async throws -> ConversationStore {
        if let store { return store }
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let store = try await ConversationStore(containerURL: base.appending(path: "Touchpoint", directoryHint: .isDirectory), keychain: keychain)
        self.store = store
        return store
    }

    private static func describe(_ error: Error) -> String {
        if let e = error as? TouchpointError {
            switch e {
            case .invalidConfiguration(let why): return why
            case .contactNotFound: return "That conversation is no longer on this device."
            case .httpFailure(let code, _): return "The demo backend refused the request (HTTP \(code)). Its README's Troubleshooting section lists the causes."
            case .transportFailure(let why): return why
            default: return "Something went wrong (\(String(describing: e).prefix(60)))."
            }
        }
        return String(describing: type(of: error))
    }
}
