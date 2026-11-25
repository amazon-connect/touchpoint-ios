import Foundation
import Observation
import TouchpointCore
import TouchpointVoice

/// Voice for the demo: "Call us" places a WebRTC call to the Connect instance
/// through CallKit, with the system call UI's mute and end working alongside ours.
///
/// Its own `TouchpointSession` over the same broker as chat — a session has one active contact and the
/// chat one may be mid-conversation. The call lands on the backend's voice flow, so the AI agent that
/// drives the screens is the one who answers.
@MainActor
@Observable
final class VoiceCoordinator {
    private(set) var call: TouchpointVoiceCall?
    private(set) var state: VoiceCallState = .idle
    private(set) var lastError: String?
    /// Set when the microphone is denied: the dock shows `PermissionDenialView` with a Settings link.
    private(set) var permissionDenial: PermissionDenial?
    private(set) var isMuted = false
    var isAvailable: Bool { configure != nil }

    /// The contact the call just created. Live Sync binds to it so the assistant can drive the screens.
    var onContactStarted: ((String) -> Void)?
    /// The call that `onContactStarted` reported has ended.
    var onContactEnded: (() -> Void)?
    private var contactStarted = false

    /// Retained so the contact id is readable once the call reaches `.connected`; a second call
    /// replaces the contact, so this is re-read on every connection rather than cached.
    private var session: TouchpointSession?

    /// Builds the session + transport for a call. Set by the support coordinator in live mode.
    private var configure: (@MainActor () async throws -> (TouchpointSession, VoiceTransport))?

    func enable(_ configure: @escaping @MainActor () async throws -> (TouchpointSession, VoiceTransport)) {
        self.configure = configure
    }

    /// Leaving live mode: end any call, drop the facade (and the live session and broker it holds),
    /// and hide the button. Without this a later offline run could place a real call on stale credentials.
    func disable() async {
        await call?.shutdown()
        call = nil
        session = nil
        configure = nil
        onContactStarted = nil
        onContactEnded = nil
        contactStarted = false
        state = .idle
        permissionDenial = nil
        // Offline mode hides the microphone, so `startCall` — the only thing that clears this —
        // becomes unreachable; a live-mode error would otherwise sit in the dock forever.
        lastError = nil
    }

    /// The customer chose to keep typing instead of granting the microphone.
    func dismissDenial() { permissionDenial = nil }

    var isInCall: Bool {
        switch state { case .idle, .ended: false; default: true }
    }

    /// Set while a start is in flight, so a second tap during `configure()` doesn't start a second call.
    private var starting = false

    func startCall() async {
        guard !starting else { return }
        starting = true
        defer { starting = false }
        lastError = nil
        permissionDenial = nil
        do {
            if call == nil {
                guard let configure else { lastError = "Voice mode needs live mode — Settings → Support mode."; return }
                let (session, voice) = try await configure()
                self.session = session
                // The host opts in to the SDK asking for the microphone at the moment of the call —
                // the natural moment, and the demo has no earlier onboarding screen for it. Screen
                // sharing too: the demo backend allows it on `StartWebRTCContact` when asked, and the
                // rail offers it only once the agent opens a session.
                let c = TouchpointVoiceCall(session: session, transport: voice, displayName: Brand.bankName,
                                            permissionPolicy: PermissionPolicy(mayRequest: [.microphone]),
                                            allowsScreenShare: true)
                c.onStateChange = { [weak self] s in
                    guard let self else { return }
                    self.state = s
                    print("[voice] state → \(s)")
                    // A call that connects supersedes an earlier error. Not on `.ended`: a failed
                    // start reports its error and then ends, and the error must stay on screen.
                    if s == .connected { self.lastError = nil }
                    // Bind Live Sync here, not after `start()`. `start()` returns once CallKit has
                    // accepted the request; the contact itself is created later, when CallKit
                    // activates the audio session and `session.startVoice` runs in its own task, so
                    // `contactID` is still nil when `start()` returns. `.connected` is the first state
                    // at which the contact is guaranteed to exist. Every start is a fresh
                    // StartWebRTCContact with a new id, so this fires per call.
                    if s == .connected, let id = self.session?.contactID {
                        print("[voice] contact \(id)")
                        self.contactStarted = true
                        self.onContactStarted?(id)
                    }
                    if case .ended = s, self.contactStarted {
                        self.contactStarted = false
                        self.onContactEnded?()
                    }
                }
                c.onMuteChange = { [weak self] m in self?.isMuted = m }
                c.onError = { [weak self] e in self?.lastError = Self.describe(e); print("[voice] error: \(e)") }
                call = c
            }
            try await call?.start()
        } catch TouchpointError.permissionDenied(.microphone) {
            permissionDenial = call?.permissionDenial ?? PermissionDenial(.microphone)
            print("[voice] microphone denied")
        } catch {
            lastError = Self.describe(error)
            print("[voice] start failed: \(error)")
        }
    }

    func endCall() async {
        try? await call?.end()
    }

    func toggleMute() async {
        guard let call else { return }
        do { try await call.setMuted(!call.isMuted) } catch { lastError = Self.describe(error) }
        // `isMuted` follows the facade's `onMuteChange`, which fires when CallKit has performed the action.
    }

    private static func describe(_ error: Error) -> String {
        if let e = error as? TouchpointError {
            switch e {
            case .invalidConfiguration(let m): return m
            case .httpFailure(let code, _): return "backend returned \(code)"
            case .permissionDenied(let p): return "\(p.rawValue) permission denied"
            case .transportFailure(let m): return m
            default: return "\(e)"
            }
        }
        return "\(type(of: error))"
    }
}
