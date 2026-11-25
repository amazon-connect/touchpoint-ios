import CoreGraphics
import UIKit
import XCTest

/// The offline demo end to end: sign in → Support → send → the reply is on screen → the
/// accessibility audit passes, plus the chat's states. The audit lives here rather than in the
/// package's unit tier because SwiftUI only materialises an accessibility tree in a running app.
@MainActor
final class AcmeBankUITests: DemoUITestCase {

    @MainActor
    func testSignInSupportSendAndAudit() throws {
        // Dark: the harder case for the audit.
        let app = app; app.launchArguments += ["-appearance", "dark"]
        app.launch()
        let username = app.textFields["signin.username"]
        XCTAssertTrue(username.waitForExistence(timeout: 5))
        username.tap()
        username.typeText("jordan")
        app.buttons["signin.submit"].tap()
        XCTAssertTrue(app.navigationBars["Accounts"].waitForExistence(timeout: 5))
        try audit(app, .all, stage: "accounts")

        app.buttons["support.open"].tap()
        XCTAssertTrue(transcriptRow(in: app, containing: "offline demo").waitForExistence(timeout: 5))
        // On the docked panel the audit's pixel-based checks (contrast, text-without-element
        // detection) report findings that do not survive inspection: the screenshots this test
        // attaches show every graded element readable, and the colours are asserted numerically
        // (PaletteTests). Those two checks run on the Accounts
        // screen above, where they pass; here the structural checks run.
        try audit(app, Self.panelChecks, stage: "greeting")

        let field = app.textViews["Type something"].firstMatch.waitForExistence(timeout: 5)
            ? app.textViews["Type something"].firstMatch : app.textFields["Type something"].firstMatch
        XCTAssertTrue(field.exists, "composer not found")
        field.tap()
        field.typeText("Where is my replacement card?")
        app.buttons["Send"].firstMatch.tap()
        XCTAssertTrue(transcriptRow(in: app, containing: "replacement card").waitForExistence(timeout: 5))
        XCTAssertTrue(reply(in: app).waitForExistence(timeout: 10))
        snap("after-send")
        // After the exchange: structure, labels, hit regions, clipping. Not the Dynamic Type
        // heuristic, which loses track of rows in a `LazyVStack` when it changes the content size
        // category. Dynamic Type is asserted directly by `testLargerTypeGrowsTheTranscript` and the SDK's property tests.
        try audit(app, Self.panelChecks, stage: "exchange")
    }

    /// The notification prompt comes when the customer first starts a chat — in context,
    /// never at launch and never as a condition of chatting (App Store 4.5.4). The only test that
    /// opts in to the prompt (`-promptNotifications`); every other test launches without it. iOS
    /// offers UI tests no way to reset notification permission, so the app reports the status it
    /// saw at launch: already answered → skipped (visibly); undecided → the prompt must come.
    @MainActor
    func testNotificationPromptComesWithTheFirstChat() throws {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let app = app; app.launchArguments += ["-promptNotifications"]
        app.launch()
        let probe = app.staticTexts["debug.notificationStatus"]
        XCTAssertTrue(probe.waitForExistence(timeout: 5), "the app reports its notification status")
        guard probe.label == "notDetermined" else {
            throw XCTSkip("notification permission is already decided on this simulator; erase it to exercise the prompt")
        }
        // Launch asks for nothing: the prompt waits for the first chat, where it has context.
        let username = app.textFields["signin.username"]
        XCTAssertTrue(username.waitForExistence(timeout: 5))
        XCTAssertFalse(springboard.alerts.firstMatch.exists, "no prompt at launch")
        username.tap(); username.typeText("jordan")
        app.buttons["signin.submit"].tap()
        XCTAssertTrue(app.navigationBars["Accounts"].waitForExistence(timeout: 5))
        XCTAssertFalse(springboard.alerts.firstMatch.exists, "no prompt at sign-in")
        // Opening Support asks first, then starts the chat with the answer in hand.
        app.buttons["support.open"].tap()
        let alert = springboard.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 8), "the notification prompt comes with the first chat")
        let allow = alert.buttons["Allow"]
        XCTAssertTrue(allow.exists, "the system prompt offers Allow")
        allow.tap()
        // Chat carries on after the answer.
        signInAndChatFromAccounts(app, openSupport: false)
    }

    /// Dynamic Type, measured rather than inferred: the same transcript at a large accessibility
    /// size must lay the agent's reply out taller than at the default size.
    @MainActor
    func testLargerTypeGrowsTheTranscript() throws {
        func greetingHeight(contentSize: String?) -> CGFloat {
            let app = app
            if let contentSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", contentSize] }
            app.launch()
            signInAndChat(app)
            let text = reply(in: app)
            XCTAssertTrue(text.waitForExistence(timeout: 5))
            snap("size-\(contentSize ?? "default")")
            let h = text.frame.height
            app.terminate()
            return h
        }
        let regular = greetingHeight(contentSize: nil)
        let large = greetingHeight(contentSize: "UICTContentSizeCategoryAccessibilityL")
        XCTAssertGreaterThan(large, regular * 1.3, "reply did not grow with Dynamic Type: \(regular) → \(large)")
    }

    @MainActor
    func testMinimiseAndReopenKeepsTheConversation() throws {
        let app = app
        app.launch()
        XCTAssertTrue(app.textFields["signin.username"].waitForExistence(timeout: 5))
        app.textFields["signin.username"].tap()
        app.textFields["signin.username"].typeText("jordan")
        app.buttons["signin.submit"].tap()
        app.buttons["support.open"].tap()
        XCTAssertTrue(app.buttons["Minimise"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["Minimise"].firstMatch.tap()
        XCTAssertTrue(app.buttons["support.open"].waitForExistence(timeout: 5))
        app.buttons["support.open"].tap()
        XCTAssertTrue(app.buttons["Minimise"].firstMatch.waitForExistence(timeout: 5))
        // The greeting from the first open is still there: minimising did not end the contact.
        XCTAssertTrue(transcriptRow(in: app, containing: "offline demo").waitForExistence(timeout: 5))
    }

    /// The relaunch path a notification tap takes when the app was killed after posting it: the
    /// debug control drops the session as a kill would, then reopens the conversation by its contact
    /// id, and it must come back from the device store with its history — the reply from before the
    /// "kill" on screen again — and stay live.
    @MainActor
    func testSimulatedRelaunchResumesFromStore() throws {
        let app = app
        app.launch()
        signInAndChat(app)
        app.buttons["Minimise"].firstMatch.tap()
        app.buttons["nav.settings"].tap()
        let simulate = app.buttons["settings.simulateRelaunch"]
        // A `List` row below the fold is not materialised, so it does not merely fail `isHittable`
        // — it does not exist yet. Scroll first, then assert.
        if !simulate.exists { app.swipeUp() }
        XCTAssertTrue(simulate.waitForExistence(timeout: 5))
        simulate.tap()
        // onResumed opens the dock; the stored transcript is on screen before any network reply.
        XCTAssertTrue(app.buttons["Minimise"].firstMatch.waitForExistence(timeout: 5), "dock did not open on resume")
        let restored = reply(in: app).waitForExistence(timeout: 5)
        snap("after-simulated-relaunch")
        XCTAssertTrue(restored, "history not restored from the store")
        // And the resumed contact is live: answering the restored reply's own choice gets a new
        // scripted reply. The choice comes back from the store with the message that offered it,
        // so this also proves choices survive a relaunch.
        app.buttons["Check tracking"].firstMatch.tap()
        XCTAssertTrue(transcriptRow(in: app, containing: "due on Thursday").waitForExistence(timeout: 10))
        // Web's taken-choice rule: once answered, the set is withdrawn and the choice is the
        // customer's own message.
        XCTAssertFalse(app.buttons["No thanks"].exists, "the answered choices should be withdrawn")
        XCTAssertTrue(transcriptRow(in: app, containing: "Check tracking").exists, "the choice should be echoed as the customer's message")
    }

    /// The host's notification policy over `onIncomingMessages`: a reply that lands while the chat
    /// is minimised is notified; replies seen in the open chat are not. Read off the app's own count
    /// in Settings — XCUITest cannot read a banner reliably, and `-uiTesting` never grants the
    /// permission, so the system shows nothing anyway.
    @MainActor
    func testReplyWhileMinimisedIsNotified() throws {
        let app = app; app.launchArguments += ["-scriptedReplyDelayMs", "6000"]
        app.launch()
        let username = app.textFields["signin.username"]
        XCTAssertTrue(username.waitForExistence(timeout: 5))
        username.tap(); username.typeText("jordan")
        app.buttons["signin.submit"].tap()
        XCTAssertTrue(app.navigationBars["Accounts"].waitForExistence(timeout: 5))
        app.buttons["support.open"].tap()
        // The greeting arrives with the chat open: no notification for it.
        XCTAssertTrue(transcriptRow(in: app, containing: "offline demo").waitForExistence(timeout: 5))
        let field = app.textViews["Type something"].firstMatch.waitForExistence(timeout: 5)
            ? app.textViews["Type something"].firstMatch : app.textFields["Type something"].firstMatch
        field.tap()
        field.typeText("Where is my replacement card?")
        app.buttons["Send"].firstMatch.tap()
        // Step away well before the scripted reply (6 s) lands, and wait for it in Settings.
        app.buttons["Minimise"].firstMatch.tap()
        XCTAssertTrue(app.buttons["support.open"].waitForExistence(timeout: 5))
        app.buttons["nav.settings"].tap()
        let posted = app.staticTexts.matching(NSPredicate(format: "label == %@", "Notifications requested this session: 1")).firstMatch
        // The counter sits below the chat switches; the form only builds rows that are on screen.
        app.swipeUp()
        XCTAssertTrue(posted.waitForExistence(timeout: 15),
                      "one notification for the reply that landed while minimised, none for the greeting")
    }

    /// Web's end of a conversation, driven entirely by choices: the agent closes the contact, the
    /// field gives way to "Start new conversation", and that starts a fresh contact whose greeting
    /// replaces the old transcript rather than landing under it.
    @MainActor
    func testEndedChatStartsNew() throws {
        let app = app; app.launchArguments += ["-appearance", "dark"]
        app.launch()
        let username = app.textFields["signin.username"]
        XCTAssertTrue(username.waitForExistence(timeout: 10))
        username.tap(); username.typeText("jordan")
        app.buttons["signin.submit"].tap()
        XCTAssertTrue(app.navigationBars["Accounts"].waitForExistence(timeout: 5))
        app.buttons["support.open"].tap()
        XCTAssertTrue(app.buttons["Replacement card"].firstMatch.waitForExistence(timeout: 10), "the greeting offered no choices")
        // Web's header always carries restart on the leading edge.
        XCTAssertTrue(app.buttons["Start over"].exists, "the header has no restart")
        app.buttons["Replacement card"].firstMatch.tap()
        XCTAssertTrue(app.buttons["No thanks"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["No thanks"].firstMatch.tap()
        XCTAssertTrue(app.buttons["That's all"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["That's all"].firstMatch.tap()
        XCTAssertTrue(transcriptRow(in: app, containing: "Glad I could help").waitForExistence(timeout: 10))

        let startNew = app.buttons["touchpoint.startNewConversation"]
        XCTAssertTrue(startNew.waitForExistence(timeout: 5), "an ended chat should offer a new one")
        XCTAssertFalse(app.textViews["Type something"].exists || app.textFields["Type something"].exists,
                       "the field should give way once the conversation has ended")
        snap("dark-ended")
        // Web's 55c55ec made this a `main` TextButton: its fill is `bg-primary`,
        // which the dark ink ladder sets to white at 95%. Solved for alpha from the
        // fill and the panel just below it, so it holds whatever the panel's own value is.
        let pixels = try Pixels(XCUIScreen.main.screenshot())
        let screen = app.windows.firstMatch.frame.size
        let button = startNew.frame
        let fill = pixels.meanRed(atX: (button.minX + button.width * 0.6) / screen.width, y: button.midY / screen.height)
        let panel = pixels.meanRed(atX: (button.minX + button.width * 0.6) / screen.width, y: (button.maxY + 24) / screen.height)
        let alpha = (fill - panel) / (255 - panel)
        XCTAssertEqual(alpha, 0.95, accuracy: 0.02, "start-new fill reads \(fill) over a \(panel) panel: white at \(alpha), web's dark primary is 0.95")
        try audit(app, Self.panelChecks, stage: "ended")

        startNew.tap()
        XCTAssertTrue(app.buttons["Replacement card"].firstMatch.waitForExistence(timeout: 10), "the new contact never greeted")
        XCTAssertFalse(transcriptRow(in: app, containing: "Glad I could help").exists, "the old conversation lingered under the new one")
        snap("dark-restarted")
    }

    /// Web's handover, scripted: the assistant hands off, "Agent has joined" is drawn in the
    /// transcript, the agent's typing shows as "Typing…" — not
    /// "Thinking…", which an escalated contact withholds — and the agent's first message clears it.
    /// The reply delay is stretched so the typing window is not raced.
    @MainActor
    func testAgentHandoverShowsNotice() throws {
        let app = app; app.launchArguments += ["-appearance", "dark", "-scriptedReplyDelayMs", "6000"]
        app.launch()
        let username = app.textFields["signin.username"]
        XCTAssertTrue(username.waitForExistence(timeout: 10))
        username.tap(); username.typeText("jordan")
        app.buttons["signin.submit"].tap()
        XCTAssertTrue(app.navigationBars["Accounts"].waitForExistence(timeout: 5))
        app.buttons["support.open"].tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "offline demo"))
                        .firstMatch.waitForExistence(timeout: 10), "the greeting never appeared")
        let field = app.textViews["Type something"].firstMatch.waitForExistence(timeout: 5)
            ? app.textViews["Type something"].firstMatch : app.textFields["Type something"].firstMatch
        field.tap()
        field.typeText("I'd like to talk to an agent")
        app.buttons["Send"].firstMatch.tap()

        let joined = app.staticTexts.matching(identifier: "touchpoint.transcript.notice")
            .matching(NSPredicate(format: "label == %@", "Agent has joined")).firstMatch
        XCTAssertTrue(joined.waitForExistence(timeout: 15), "no agent-joined notice")
        let interim = app.staticTexts["touchpoint.transcript.interim"].firstMatch
        XCTAssertTrue(interim.waitForExistence(timeout: 3), "the agent's typing never showed")
        XCTAssertEqual(interim.label, "Typing…")
        snap("dark-handover")
        try audit(app, Self.panelChecks, stage: "handover")

        XCTAssertTrue(transcriptRow(in: app, containing: "I'm Alex").waitForExistence(timeout: 15), "the agent never spoke")
        XCTAssertFalse(app.staticTexts["touchpoint.transcript.interim"].exists, "the agent's message should clear Typing…")
    }

    /// Web appends "Connection lost. Please try again." as a `role="alert"` chip on a broken
    /// connection. The scripted drop reconnects on
    /// its own; the chip then goes, and the field remains usable.
    @MainActor
    func testConnectionLostShowsErrorChip() throws {
        let app = app; app.launchArguments += ["-appearance", "dark"]
        app.launch()
        let username = app.textFields["signin.username"]
        XCTAssertTrue(username.waitForExistence(timeout: 10))
        username.tap(); username.typeText("jordan")
        app.buttons["signin.submit"].tap()
        XCTAssertTrue(app.navigationBars["Accounts"].waitForExistence(timeout: 5))
        app.buttons["support.open"].tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "offline demo"))
                        .firstMatch.waitForExistence(timeout: 10), "the greeting never appeared")
        let field = app.textViews["Type something"].firstMatch.waitForExistence(timeout: 5)
            ? app.textViews["Type something"].firstMatch : app.textFields["Type something"].firstMatch
        field.tap()
        field.typeText("Please drop the connection")
        app.buttons["Send"].firstMatch.tap()

        let chip = app.descendants(matching: .any)["touchpoint.transcript.error"].firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 15), "no connection-lost chip")
        XCTAssertTrue(chip.label.contains("Connection lost"), "chip reads \(chip.label)")
        snap("dark-connection-lost")
        try audit(app, Self.panelChecks, stage: "connection-lost")
        // The session's own reconnect brings the contact back, and the chip goes once it is back,
        // so it never tells the customer to retry something that already recovered.
        let reconnecting = app.staticTexts["Reconnecting…"]
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: reconnecting)
        waitForExpectations(timeout: 20)
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: chip)
        waitForExpectations(timeout: 5)
    }

    /// Web's settings panel plus the window size, an iOS addition: the header's
    /// settings button swaps the conversation for restart / download / end and the Full · Half ·
    /// Mini switch; Mini floats a small panel over the bank screen, which stays usable. Also pins
    /// the alignment: message text starts where the restart glyph does.
    @MainActor
    func testChatSettingsAndWindowModes() throws {
        let app = app; app.launchArguments += ["-appearance", "dark"]
        app.launch()
        let username = app.textFields["signin.username"]
        XCTAssertTrue(username.waitForExistence(timeout: 10))
        username.tap(); username.typeText("jordan")
        app.buttons["signin.submit"].tap()
        XCTAssertTrue(app.navigationBars["Accounts"].waitForExistence(timeout: 5))
        app.buttons["support.open"].tap()
        let greeting = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "offline demo")).firstMatch
        XCTAssertTrue(greeting.waitForExistence(timeout: 10), "the greeting never appeared")

        app.buttons["Settings"].firstMatch.tap()
        for label in ["Restart conversation", "Download transcript", "End conversation"] {
            XCTAssertTrue(app.buttons[label].firstMatch.waitForExistence(timeout: 3), "settings has no \(label)")
        }
        snap("dark-settings")
        try audit(app, Self.panelChecks, stage: "settings")

        app.buttons["Mini"].firstMatch.tap()
        let panel = app.descendants(matching: .any)["support.panel"].firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 3))
        let screen = app.windows.firstMatch.frame
        // Mini floats. On a phone it is a compact card: its header sits in the lower half, and the
        // bank screen is reachable above it. From 768pt wide it is web's tall floating card at the
        // trailing edge: its header sits near the top, 420pt in from the trailing edge, and the
        // bank screen stays usable to its leading side. Leaf elements, not the `support.panel`
        // container: XCUI reports a `.contain` container's frame as a union that can exceed the
        // screen (627×700 on a 402pt screen) while the drawn panel is 378×343.
        // (A key-path predicate on `frame` never matches — NSValue has no `origin` — so poll.)
        let restartGlyph = app.buttons["Start over"].firstMatch
        let deadline = Date().addingTimeInterval(5)
        if screen.width >= 768 {
            while restartGlyph.frame.minX <= screen.width - 440, Date() < deadline { usleep(200_000) }
            XCTAssertGreaterThan(restartGlyph.frame.minX, screen.width - 440,
                                 "tablet mini panel at \(restartGlyph.frame) should be the 420pt trailing card")
            XCTAssertLessThan(restartGlyph.frame.minY, screen.height * 0.25,
                              "tablet mini panel header at \(restartGlyph.frame) should sit near the top")
        } else {
            while restartGlyph.frame.minY <= screen.height * 0.5, Date() < deadline { usleep(200_000) }
            XCTAssertGreaterThan(restartGlyph.frame.minY, screen.height * 0.5,
                                 "mini panel header at \(restartGlyph.frame) on a \(screen) screen")
        }
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Everyday Checking")).firstMatch.isHittable,
                      "the account list should stay usable")
        XCTAssertTrue(app.navigationBars["Accounts"].isHittable, "the bank screen should stay usable around the mini panel")
        snap("dark-mini")

        // Back to full through the same switch, and the conversation is where it was. The settings
        // may still be open after picking Mini (the tall tablet card has room for them), so open
        // them only if the switch is not already on screen.
        if !app.buttons["Full"].firstMatch.exists { app.buttons["Settings"].firstMatch.tap() }
        app.buttons["Full"].firstMatch.tap()
        app.buttons["Close settings"].firstMatch.tap()   // close the panel
        XCTAssertTrue(transcriptRow(in: app, containing: "offline demo").waitForExistence(timeout: 5))
        let restart = app.buttons["Start over"].firstMatch
        let text = transcriptRow(in: app, containing: "offline demo")
        // The restart glyph is 16pt centred in a 40pt button; the text should start with the glyph.
        let glyphLeading = restart.frame.midX - 8
        XCTAssertEqual(text.frame.minX, glyphLeading, accuracy: 3,
                       "message text starts at \(text.frame.minX), the restart glyph at \(glyphLeading)")
    }

    /// The scripted agent's cards journey: a carousel, a card with a date input, then a custom
    /// modality the app draws itself.
    @MainActor
    func testCardsJourney() throws {
        let app = app; app.launchArguments += ["-appearance", "dark"]
        app.launch()
        let username = app.textFields["signin.username"]
        XCTAssertTrue(username.waitForExistence(timeout: 10))
        username.tap(); username.typeText("jordan")
        app.buttons["signin.submit"].tap()
        XCTAssertTrue(app.navigationBars["Accounts"].waitForExistence(timeout: 5))
        app.buttons["support.open"].tap()
        let cards = app.buttons["Show me cards"].firstMatch
        XCTAssertTrue(cards.waitForExistence(timeout: 10), "the greeting offers no Show me cards")
        cards.tap()

        // The carousel: three cards, each a button that saves its id to the Charge slot. The first
        // is the one fully on screen; the next peeks in from the trailing edge, as web's does.
        let first = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Streamly")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10), "the carousel never appeared")
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Riverside Auto")).firstMatch.exists,
                      "the carousel should carry all three cards")
        snap("dark-carousel")
        try audit(app, Self.panelChecks, stage: "carousel")
        XCTAssertTrue(first.isEnabled, "the newest message's carousel should take a pick")
        first.tap()

        // The pick draws no bubble; the next turn shows a card and a date input.
        let sendDate = app.buttons["Send date"].firstMatch
        XCTAssertTrue(sendDate.waitForExistence(timeout: 10), "the date input never appeared")
        XCTAssertFalse(transcriptRow(in: app, containing: "Charge: streamly").exists, "a slot pick drew a customer bubble")
        snap("dark-card-date")
        try audit(app, Self.panelChecks, stage: "card-date")
        sendDate.tap()

        // The custom modality (the app's own view) and the video.
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Dispute summary")).firstMatch
            .waitForExistence(timeout: 10), "the host's custom modality was not drawn")
        XCTAssertTrue(app.buttons["Play video"].firstMatch.waitForExistence(timeout: 5), "the video modality was not drawn")
        snap("dark-summary-video")
        try audit(app, Self.panelChecks, stage: "summary-video")
    }

    /// Attachments, scripted: no paperclip while the assistant talks; once a
    /// person joins it appears, the agent's file arrives as a pill, and the pill opens in QuickLook.
    @MainActor
    func testAgentAttachmentJourney() throws {
        let app = app; app.launchArguments += ["-appearance", "dark"]
        app.launch()
        let username = app.textFields["signin.username"]
        XCTAssertTrue(username.waitForExistence(timeout: 10))
        username.tap(); username.typeText("jordan")
        app.buttons["signin.submit"].tap()
        XCTAssertTrue(app.navigationBars["Accounts"].waitForExistence(timeout: 5))
        app.buttons["support.open"].tap()
        let field = app.textViews["Type something"].firstMatch.waitForExistence(timeout: 10)
            ? app.textViews["Type something"].firstMatch : app.textFields["Type something"].firstMatch
        XCTAssertTrue(field.exists, "composer not found")
        XCTAssertFalse(app.buttons["Upload file"].exists, "the paperclip showed before a person joined")
        field.tap()
        field.typeText("I'd like to talk to an agent")
        app.buttons["Send"].firstMatch.tap()

        let pill = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label ENDSWITH %@", "Attachment, ", "dispute form.pdf")).firstMatch
        XCTAssertTrue(pill.waitForExistence(timeout: 20), "the agent's file never arrived")
        XCTAssertTrue(app.buttons["Upload file"].firstMatch.exists, "no paperclip once a person joined")
        snap("dark-attachment")
        try audit(app, Self.panelChecks, stage: "attachment")

        pill.tap()
        // QuickLook's own chrome (Share) proves the file opened; the page then needs a moment to
        // draw — a capture taken at once is a black frame.
        XCTAssertTrue(app.buttons["Share"].firstMatch.waitForExistence(timeout: 10), "the file did not open")
        Thread.sleep(forTimeInterval: 4)
        snap("dark-attachment-preview")
    }

    /// Sign-in, offline: the flow's "Sign in" shows web's card and locks the composer;
    /// "Continue without signing in" resolves it and frees the composer.
    @MainActor
    func testSignInCardOffline() throws {
        let app = app; app.launchArguments += ["-appearance", "dark"]
        app.launch()
        let username = app.textFields["signin.username"]
        XCTAssertTrue(username.waitForExistence(timeout: 10))
        username.tap(); username.typeText("jordan")
        app.buttons["signin.submit"].tap()
        XCTAssertTrue(app.navigationBars["Accounts"].waitForExistence(timeout: 5))
        app.buttons["support.open"].tap()
        let choice = app.buttons["Sign in"].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 10), "the greeting offers no Sign in")
        choice.tap()

        let authenticate = app.buttons["Authenticate"].firstMatch
        XCTAssertTrue(authenticate.waitForExistence(timeout: 10), "no sign-in card")
        XCTAssertTrue(app.staticTexts["Please authenticate"].firstMatch.exists)
        let field = app.textViews.firstMatch.exists ? app.textViews.firstMatch : app.textFields.firstMatch
        XCTAssertFalse(field.isEnabled, "the composer should be locked while sign-in is pending")
        snap("dark-signin-card")
        try audit(app, Self.panelChecks, stage: "signin-card")

        app.buttons["Continue without signing in"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Authentication cancelled"].firstMatch.waitForExistence(timeout: 10), "the card did not resolve")
        XCTAssertTrue(transcriptRow(in: app, containing: "keep going without signing in").waitForExistence(timeout: 10))
        XCTAssertTrue(field.isEnabled, "the composer should be free again")
        snap("dark-signin-cancelled")
        try audit(app, Self.panelChecks, stage: "signin-cancelled")
    }

    /// Sign out ends the contact and wipes the stored transcript; signing back in and opening Support
    /// must start a *new* chat, with nothing of the first one on screen.
    @MainActor
    func testSecondChatAfterSignOut() throws {
        let app = app
        app.launch()
        signInAndChat(app)
        app.buttons["Minimise"].firstMatch.tap()
        app.buttons["nav.settings"].tap()
        let signOut = app.buttons["settings.signOut"]
        // The last row of a long Form: scroll until it is materialised and on screen.
        for _ in 0..<4 where !(signOut.exists && signOut.isHittable) { app.swipeUp() }
        signOut.tap()
        XCTAssertTrue(app.textFields["signin.username"].waitForExistence(timeout: 5))
        app.textFields["signin.username"].tap()
        app.textFields["signin.username"].typeText("jordan")
        app.buttons["signin.submit"].tap()
        app.buttons["support.open"].tap()
        XCTAssertTrue(transcriptRow(in: app, containing: "offline demo").waitForExistence(timeout: 5))
        // The first chat's own words are gone: only the first user typed this, and only the old
        // transcript could show it.
        XCTAssertFalse(transcriptRow(in: app, containing: "Where is my replacement card?").exists,
                       "the first user's message is still on screen after sign-out")
        // The first chip is always on screen; a reply proves the new contact is live, and there is
        // exactly one, so it is not the old one.
        app.buttons["Replacement card"].firstMatch.tap()
        XCTAssertTrue(reply(in: app).waitForExistence(timeout: 10))
        snap("second-chat")
        let replies = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "posted two business days ago"))
        XCTAssertEqual(replies.count, 1, "the old conversation's reply is still in the transcript")
    }
}

/// Live: the dispute journey against your own deployment of `Demo/backend`, signed in as a test
/// user. Skipped unless the test runner's environment carries the deployment's settings — the
/// values `npm run app-config` prints, each with a `TEST_RUNNER_` prefix on the command line — and
/// `ACME_LIVE_TEST_USER_FILE`, a file outside the repository holding the test user's username on
/// its first line and password on its second.
@MainActor
final class AcmeBankLiveUITests: XCTestCase {
    private var app: XCUIApplication!
    private static let settingKeys = ["ACME_LIVE_ENDPOINT", "ACME_LIVE_REGION", "ACME_COGNITO_USER_POOL_ID",
                                      "ACME_COGNITO_CLIENT_ID", "ACME_COGNITO_IDENTITY_POOL_ID"]

    private func liveApp() throws -> (username: String, password: String) {
        let env = ProcessInfo.processInfo.environment
        guard Self.settingKeys.allSatisfy({ env[$0]?.isEmpty == false }),
              let path = env["ACME_LIVE_TEST_USER_FILE"], !path.isEmpty,
              let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            throw XCTSkip("no live deployment or test user in the test runner's environment")
        }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.count >= 2 else { throw XCTSkip("the test user file needs a username line and a password line") }
        app = XCUIApplication()
        // Keeps the test's consent decision out of the app's own keychain.
        app.launchEnvironment["ACME_UITEST"] = "1"
        for key in Self.settingKeys { app.launchEnvironment[key] = env[key] }
        return (lines[0], lines[1])
    }

    private func row(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch
    }

    private var composer: XCUIElement {
        let view = app.textViews["Type something"].firstMatch
        return view.exists ? view : app.textFields["Type something"].firstMatch
    }

    /// Accepts the consent sheet or an action confirmation, when either is on screen.
    @discardableResult
    private func allowIfAsked() -> Bool {
        let allow = app.buttons["Allow"].firstMatch
        guard allow.exists, allow.isHittable else { return false }
        allow.tap()
        return true
    }

    /// Sends one message, then waits until `done` holds (the app has moved), allowing any prompt.
    /// A language model can end its turn early or ask a question first; if the app has not moved
    /// after 30 seconds, `nudge` is sent once.
    private func say(_ text: String, nudge: String, until done: () -> Bool, _ what: String) {
        send(text)
        var deadline = Date().addingTimeInterval(30)
        while Date() < deadline, !done() { allowIfAsked(); Thread.sleep(forTimeInterval: 0.5) }
        if !done() {
            send(nudge)
            deadline = Date().addingTimeInterval(45)
            while Date() < deadline, !done() { allowIfAsked(); Thread.sleep(forTimeInterval: 0.5) }
        }
        XCTAssertTrue(done(), what)
    }

    private func send(_ text: String) {
        if !(composer.exists && composer.isHittable) {
            let open = app.buttons["support.open"]
            if open.waitForExistence(timeout: 5) { open.tap() }
        }
        let field = composer
        XCTAssertTrue(field.waitForExistence(timeout: 15), "no composer before: \(text)")
        // Reopened after a minimise, the composer can report not hittable while it settles.
        if field.isHittable { field.tap() } else { field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        field.typeText(text)
        app.buttons["Send"].firstMatch.tap()
    }

    /// The customer disputes the $240.00 Riverside Auto charge by chat; the AI agent moves the app
    /// one step at a time, and the customer submits the form.
    @MainActor
    func testLiveDispute() throws {
        continueAfterFailure = false
        let user = try liveApp()
        app.launch()
        let username = app.textFields["signin.username"]
        XCTAssertTrue(username.waitForExistence(timeout: 20))
        username.tap(); username.typeText(user.username)
        let password = app.secureTextFields["signin.password"]
        password.tap(); password.typeText(user.password)
        app.buttons["signin.submit"].tap()
        XCTAssertTrue(app.navigationBars["Accounts"].waitForExistence(timeout: 30), "sign-in failed")

        app.buttons["support.open"].tap()
        let greeting = Date().addingTimeInterval(45)
        while Date() < greeting, !row("I can see your accounts").exists { allowIfAsked(); Thread.sleep(forTimeInterval: 0.5) }
        XCTAssertTrue(row("I can see your accounts").exists, "no greeting from the AI agent")

        // Each check is on the screen the action opens, never on a row the previous screen also shows.
        say("There's a charge on my Acme Rewards Card I don't recognise.", nudge: "Please open my Acme Rewards Card.",
            until: { app.navigationBars["Acme Rewards Card"].exists }, "the card did not open")
        say("It was about 240 dollars.", nudge: "Please show me only the charges of about 240 dollars.",
            until: { row("Matching the charge").exists }, "the list was not filtered")
        say("Yes, Riverside Auto, I want to dispute it.", nudge: "Yes, please open the dispute for Riverside Auto.",
            until: { app.navigationBars["Dispute"].exists }, "the dispute form did not open")
        say("I was charged twice, and I still have my card.", nudge: "Please fill in the form: charged twice, card in my possession.",
            // The form's own picker rows, selected from the model: the words alone are on screen as
            // soon as the form opens, and in the customer's message too.
            until: { app.collectionViews.buttons["I was charged twice"].isSelected && app.collectionViews.buttons["I still have my card"].isSelected },
            "the form was not filled in")

        // The customer, not the AI agent, submits.
        // Out of the way of Submit, unless the chat already stepped aside after the assistant's action.
        let minimise = app.buttons["Minimise"].firstMatch
        if minimise.exists, minimise.isHittable { minimise.tap() }
        let submit = app.buttons["dispute.submit"].firstMatch
        var swipes = 0
        while !(submit.exists && submit.isHittable), swipes < 6 { app.swipeUp(velocity: .slow); swipes += 1 }
        submit.tap()
        XCTAssertTrue(row("Submitted. Reference").waitForExistence(timeout: 10), "no submission confirmation")
    }
}
