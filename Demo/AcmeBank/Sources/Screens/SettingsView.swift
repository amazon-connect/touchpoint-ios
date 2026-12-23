import SwiftUI
import TouchpointLiveSync
import UserNotifications

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(SupportCoordinator.self) private var support
    @Environment(LiveSyncCoordinator.self) private var liveSync

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                if let consent = liveSync.consent {
                    LabeledContent("Sharing with the assistant", value: consent.decision == .granted ? "On" : "Off")
                    LiveSyncConsentRevokeButton(controller: consent)
                    Button("Ask me again") { Task { await consent.reset() } }
                } else {
                    Text("You'll be asked before anything is shared with the assistant.")
                        .font(.footnote).foregroundStyle(Palette.muted)
                }
            } header: {
                Text("Live Sync")
            } footer: {
                Text("When on, the assistant can see which screen you're on and use the actions it offers, such as opening a charge or filling in a form. You always submit yourself.")
            }

            Section {
                Toggle("Minimise chat when the assistant acts", isOn: $model.collapseOnAssistantAction)
                    .accessibilityIdentifier("settings.collapseOnAction")
                // The SDK's customization options, so a device test can see them.
                Toggle("Show names and avatars in chat", isOn: $model.showParticipantInfo)
                    .accessibilityIdentifier("settings.participantInfo")
                Toggle("Assistant replies in bubbles", isOn: $model.assistantBubble)
                    .accessibilityIdentifier("settings.assistantBubble")
                Toggle("Message times", isOn: $model.messageTimestamps)
                    .accessibilityIdentifier("settings.messageTimestamps")
            } header: {
                Text("Support chat")
            } footer: {
                Text("When the assistant changes the screen for you, the chat steps aside so you can see what changed. Reopen it from Support.")
            }

            Section {
                Button("Allow notifications for support replies") {
                    Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
                }
                Text("Notifications requested this session: \(support.requestedNotifications)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("settings.requestedNotifications")
            } header: {
                Text("Notifications")
            } footer: {
                Text("When support replies while the chat is minimised or you're elsewhere in the app, \(Brand.bankName) posts a notification. Replies that arrive while the app is closed are shown when you come back.")
            }

            #if DEBUG
            Section {
                Picker("Mode", selection: Binding(
                    get: { support.mode },
                    set: { newMode in Task { await support.setMode(newMode) } }
                )) {
                    ForEach(SupportCoordinator.Mode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("Support mode (debug)")
            } footer: {
                Text("Offline needs nothing. Live reaches your own Amazon Connect Customer instance through the demo backend (LiveConfig.plist).")
            }

            Section {
                if liveSync.isConfigured {
                    LabeledContent("State", value: "\(liveSync.state)")
                    LabeledContent("Dispatch", value: liveSync.dispatch == .enabled ? "enabled" : "suspended")
                    LabeledContent("Advertised", value: liveSync.aggregator.advertised.names.joined(separator: ", "))
                    ForEach(liveSync.log.suffix(12).reversed()) { entry in
                        Text("\(entry.at.formatted(date: .omitted, time: .standard))  \(entry.text)")
                            .font(.caption.monospaced()).lineLimit(3)
                    }
                } else {
                    Text(support.mode == .live
                         ? "Sign in as your demo user to enable."
                         : "Live Sync needs live mode (Support mode, above).")
                        .font(.footnote).foregroundStyle(Palette.muted)
                }
            } header: {
                Text("Live Sync (debug)")
            } footer: {
                Text("Chat and \"Call us\" bind Live Sync to the contact they create.")
            }

            Section {
                Button("Simulate relaunch") {
                    Task { await support.simulateRelaunch() }
                }
                .accessibilityIdentifier("settings.simulateRelaunch")
                if let error = support.lastError {
                    Text(error).font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text("Relaunch (debug)")
            } footer: {
                Text("Drops the session as if the app had been terminated — the contact is not ended — then reopens the conversation the way a tap on its notification would after a relaunch: from the device store, before any network call.")
            }
            #endif

            Section {
                Button("Sign out", role: .destructive) {
                    // The call, the chat, the stored transcript, Live Sync consent and keys
                    // (`SupportCoordinator.signOut`), then what is on screen (`AppModel.signOut`).
                    Task { await support.signOut() }
                    model.signOut()
                }
                .accessibilityIdentifier("settings.signOut")
            }
        }
        .navigationTitle("Settings")
        .onAppear { support.currentScreen = "settings" }
    }
}
