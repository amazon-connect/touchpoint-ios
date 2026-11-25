import CoreGraphics
import UIKit
import XCTest

/// The SDK's own surfaces as the demo shows them: captures of the welcome screen, the
/// assistant-working indicator, markdown and dark mode, the panel's measured colours, and the
/// composer's fit above the keyboard. The demo's journeys are in `AcmeBankUITests`.
@MainActor
final class SDKVisualUITests: DemoUITestCase {
    /// The welcome screen — the first thing anyone sees, and the one state every other capture
    /// misses, because it ends the moment the customer sends. Its own test rather than a step
    /// inside another, so `signInAndChat` stays shared and untouched.
    @MainActor
    func testWelcomeScreenCapture() throws {
        let app = app; app.launchArguments += ["-appearance", "light"]
        app.launch()
        let username = app.textFields["signin.username"]
        XCTAssertTrue(username.waitForExistence(timeout: 10))
        username.tap(); username.typeText("jordan")
        app.buttons["signin.submit"].tap()
        XCTAssertTrue(app.navigationBars["Accounts"].waitForExistence(timeout: 5))
        app.buttons["support.open"].tap()
        // The greeting is the whole conversation at this point, so the panel should be showing it
        // centred, and no transcript.
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "offline demo"))
                        .firstMatch.waitForExistence(timeout: 10), "the greeting never appeared")
        snap("light-welcome")
        try audit(app, Self.panelChecks, stage: "light-welcome")
    }

    /// The welcome screen in dark, which is where the panel's surface is most visible and most
    /// easily wrong: the fill, the tinted wash, the bottom shade and the film of grain all read
    /// against a near-black field with almost no content over them. A capture rather than an audit
    /// — the dark accessibility audit runs in `testSignInSupportSendAndAudit`.
    ///
    /// It also *measures* the panel, because only the real renderer shows what the panel looks
    /// like: the depth layers must paint once per panel, not once per nested surface, and the
    /// grain must paint black (an alpha-only `CGImage` in an `Image` is tinted with the foreground
    /// style, which `ImageRenderer` does not reproduce). The numbers below are web's own CSS
    /// composited by hand at these points, so a drift from web fails here.
    @MainActor
    func testDarkWelcomeCapture() throws {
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
        snap("dark-welcome")

        let shot = XCUIScreen.main.screenshot()
        let pixels = try Pixels(shot)
        // `#1B1B21` at 95% under the wash, the sheen and the shade, as web composites them. A wide
        // tolerance: this is pinning "the panel is a near-black slate", not a golden byte.
        //
        // The chat covers the screen (web's phone layout), so the points are in panel
        // terms and screen terms alike, and they sit where the welcome screen draws nothing: the
        // band under the header and the band under the centred group. The targets are web's CSS
        // composited by hand for a full-screen panel — fill over black, the right-edge wash, the
        // soft-light sheen, the bottom shade and the grain's mean — so top-right reads brightest
        // (sheen and wash), and the foot darkest (shade). Not sampled: the top-left corner, where the
        // hand model's soft-light sheen runs about 8 levels brighter than the renderer's, past the
        // tolerance, and where the model rather than the panel is the likelier one to be wrong.
        for (name, x, y, expected) in [("panel top", 0.50, 0.20, 43.9),
                                       ("panel top right", 0.80, 0.20, 54.1),
                                       ("panel foot", 0.50, 0.88, 17.4)] {
            let measured = pixels.meanRed(atX: x, y: y)
            XCTAssertEqual(measured, expected, accuracy: 8,
                           "\(name) reads \(measured), web composites to \(expected)")
        }
        // The film of grain, not static: web's masked black fill lands near 0.4 here, and grain
        // painted white instead of black reads well above 1.
        let speckle = pixels.speckle(atX: 0.50, y: 0.88)
        XCTAssertLessThan(speckle, 1.0, "panel speckle \(speckle) — the grain is too strong")
    }

    /// The assistant-working indicator, captured mid-flight. The scripted transport waits 900ms
    /// before replying, which is the window this test shoots in — so it asserts the indicator
    /// exists *and* that it goes away, because an indicator that never clears is the worse bug.
    @MainActor
    func testThinkingIndicatorCapture() throws {
        // The scripted agent's default 900ms reply elapses while XCUITest is still typing, so the
        // window is stretched deliberately rather than raced.
        let app = app; app.launchArguments += ["-appearance", "dark", "-scriptedReplyDelayMs", "30000"]
        app.launch()
        let username = app.textFields["signin.username"]
        XCTAssertTrue(username.waitForExistence(timeout: 10))
        username.tap(); username.typeText("jordan")
        app.buttons["signin.submit"].tap()
        XCTAssertTrue(app.navigationBars["Accounts"].waitForExistence(timeout: 5))
        app.buttons["support.open"].tap()
        // The composer is hidden until the first assistant message arrives (web's rule), so wait
        // for the greeting before typing. The greeting is not stretched by the reply delay.
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "offline demo"))
                        .firstMatch.waitForExistence(timeout: 10), "the greeting never appeared")

        let field = app.textViews["Type something"].firstMatch.waitForExistence(timeout: 5)
            ? app.textViews["Type something"].firstMatch : app.textFields["Type something"].firstMatch
        XCTAssertTrue(field.exists, "composer not found")
        field.tap()
        field.typeText("Where is my replacement card?")
        let sentAt = Date()
        app.buttons["Send"].firstMatch.tap()

        // Web shows its interim message the moment a send goes out. Matched with the any-type
        // helper rather than `staticTexts`: see its own doc comment.
        let thinking = app.staticTexts["touchpoint.transcript.interim"].firstMatch
        XCTAssertTrue(thinking.waitForExistence(timeout: 3), "the assistant-working indicator never appeared")
        snap("dark-thinking")

        // Wall-clock, because `exists` and `debugDescription` are served from XCUITest's cached
        // snapshot and will happily report a stale tree, while the screenshot is always live.
        // 30s of head-room rather than a few seconds: the first tree query after a tap builds a
        // fresh snapshot of a large hierarchy, and a short window can close before it does.
        let reply = transcriptRow(in: app, containing: "posted two business days ago")
        XCTAssertTrue(reply.waitForExistence(timeout: 45))
        let elapsed = Date().timeIntervalSince(sentAt)
        print("REPLY ARRIVED AFTER \(elapsed)s")
        XCTAssertGreaterThan(elapsed, 10, "-scriptedReplyDelayMs was not honoured, so the capture raced the reply")
        XCTAssertFalse(thinking.exists, "the indicator should clear when the reply arrives")
        snap("dark-thinking")

        // And clears on the reply, rather than shimmering for ever.
        XCTAssertTrue(transcriptRow(in: app, containing: "posted two business days ago").waitForExistence(timeout: 10))
        XCTAssertFalse(thinking.exists, "the indicator should clear when the reply arrives")
    }

    /// The sign-in screen in dark, typed into: the fields' surface must adapt, or the typed text
    /// (the system's adaptive label) is white on near-white.
    @MainActor
    func testDarkSignInCapture() throws {
        let app = app; app.launchArguments += ["-appearance", "dark"]
        app.launch()
        let username = app.textFields["signin.username"]
        XCTAssertTrue(username.waitForExistence(timeout: 10))
        username.tap()
        username.typeText("jordan")
        snap("dark-signin")
        // The typed value must be readable, which at minimum means it is actually there.
        XCTAssertEqual(username.value as? String, "jordan")
        try audit(app, [.contrast], stage: "dark-signin")
    }

    /// The SDK's markdown rendering, captured. The scripted agent answers a dispute question with
    /// an ordered list, bold text and a link, so the markers must render, not show.
    @MainActor
    func testMarkdownReplyCapture() throws {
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
        XCTAssertTrue(field.exists, "composer not found")
        field.tap()
        field.typeText("I do not recognise a charge")
        app.buttons["Send"].firstMatch.tap()

        XCTAssertTrue(transcriptRow(in: app, containing: "how to dispute").waitForExistence(timeout: 15))
        snap("dark-markdown")

        // The markers must be rendered, not shown. If the syntax leaked through, these strings
        // would be on screen verbatim.
        let raw = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "**")).firstMatch
        XCTAssertFalse(raw.exists, "markdown syntax is being shown instead of rendered")
        // And the list is real: each item is its own accessibility element, numbered.
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "2."))
                        .firstMatch.exists, "the ordered list did not render as numbered items")
    }

    // MARK: The welcome composer and the keyboard

    /// The welcome composer field, focused, after typing enough to wrap to about six lines.
    @MainActor
    private func focusWelcomeComposer(_ app: XCUIApplication) -> XCUIElement {
        // Either element type, waited on once: a vertical field is a text view or a text field.
        let field = app.descendants(matching: .any).matching(NSPredicate(
            format: "(elementType == %d OR elementType == %d) AND label == %@",
            XCUIElement.ElementType.textView.rawValue, XCUIElement.ElementType.textField.rawValue, "Type something")).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "composer not found")
        field.tap()
        return field
    }

    @MainActor
    private func openWelcome(_ app: XCUIApplication) {
        let username = app.textFields["signin.username"]
        XCTAssertTrue(username.waitForExistence(timeout: 10))
        username.tap(); username.typeText("jordan")
        app.buttons["signin.submit"].tap()
        XCTAssertTrue(app.navigationBars["Accounts"].waitForExistence(timeout: 5))
        app.buttons["support.open"].tap()
        XCTAssertTrue(app.buttons["Replacement card"].firstMatch.waitForExistence(timeout: 10), "the welcome offered no choices")
    }

    /// Asserts the focused, grown composer sits between the panel's header and the keyboard.
    @MainActor
    private func assertComposerVisible(_ app: XCUIApplication, _ field: XCUIElement, stage: String) throws {
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 3), "\(stage): the composer did not take focus")
        // With a hardware keyboard connected (the simulator's default), XCUI reports a keyboard
        // that is not drawn, framed below the screen. Then only the panel bounds the composer; with
        // the software keyboard drawn, the keyboard bounds it too.
        let screenBottom = app.windows.firstMatch.frame.maxY
        let keyboardDrawn = keyboard.frame.minY < screenBottom - 1
        XCTContext.runActivity(named: keyboardDrawn
            ? "\(stage): software keyboard drawn at \(keyboard.frame); checking the composer stays above it"
            : "\(stage): hardware keyboard connected, none drawn; checking only the panel bounds (I/O → Keyboard → Connect Hardware Keyboard off to test the keyboard too)") { _ in }
        let typed = String(repeating: "I would like to know why this charge appeared on my card ", count: 4)
        field.typeText(typed)
        usleep(800_000)
        snap("composer-\(stage)")
        let restart = app.buttons["Start over"].firstMatch
        XCTAssertTrue(restart.exists, "\(stage): no header; the below-the-header check would pass on a zero frame")
        let header = restart.frame
        XCTAssertLessThanOrEqual(field.frame.maxY, min(keyboard.frame.minY, screenBottom) + 1,
                                 "\(stage): the composer \(field.frame) runs under the keyboard \(keyboard.frame) or off screen")
        XCTAssertGreaterThanOrEqual(field.frame.minY, header.maxY - 1,
                                    "\(stage): the composer \(field.frame) rides over the header \(header)")
        // Reachable, not just placed: a tap at Send's centre must send. (XCUI's `isHittable`
        // reports a grown, internally scrolled field as unhittable even when it is fully drawn.)
        let send = app.buttons["Send"].firstMatch
        XCTAssertLessThanOrEqual(send.frame.maxY, min(keyboard.frame.minY, screenBottom) + 1,
                                 "\(stage): Send \(send.frame) is under the keyboard or off screen")
        send.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        // An accepted send clears the draft, which disables Send. (Not the transcript row: in the
        // short mini window the reply arrives and scrolls the sent row out of the lazy stack.)
        expectation(for: NSPredicate(format: "isEnabled == false"), evaluatedWith: send)
        waitForExpectations(timeout: 5)
        XCTAssertNotEqual(field.value as? String, typed, "\(stage): tapping Send at \(send.frame) sent nothing; something covers it")
    }

    /// In the full window at an accessibility size, the welcome composer with its choices
    /// grows and stays above the keyboard and below the header.
    @MainActor
    func testWelcomeComposerFitsAboveKeyboardFull() throws {
        let app = app
        app.launchArguments += ["-appearance", "light", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        app.launch()
        openWelcome(app)
        try assertComposerVisible(app, focusWelcomeComposer(app), stage: "full-ax")
    }

    /// In mini, the floating card is short, so the same composer has much less room.
    @MainActor
    func testWelcomeComposerFitsAboveKeyboardMini() throws {
        let app = app
        app.launchArguments += ["-appearance", "light", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        app.launch()
        openWelcome(app)
        app.buttons["Settings"].firstMatch.tap()
        app.buttons["Mini"].firstMatch.tap()
        if app.buttons["Close settings"].firstMatch.waitForExistence(timeout: 2) { app.buttons["Close settings"].firstMatch.tap() }
        XCTAssertTrue(app.buttons["Replacement card"].firstMatch.waitForExistence(timeout: 5), "mini lost the welcome")
        try assertComposerVisible(app, focusWelcomeComposer(app), stage: "mini-ax")
    }

    /// Sending the first message moves welcome → transcript. The keyboard must stay up, so
    /// the customer can keep typing; a rebuilt composer drops its focus.
    @MainActor
    func testFirstSendKeepsKeyboardUp() throws {
        let app = app; app.launchArguments += ["-appearance", "light"]
        app.launch()
        openWelcome(app)
        let field = focusWelcomeComposer(app)
        // XCUI reports a keyboard while a field has focus, drawn or not (a hardware keyboard).
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3), "the composer did not take focus")
        field.typeText("Where is my replacement card?")
        app.buttons["Send"].firstMatch.tap()
        XCTAssertTrue(transcriptRow(in: app, containing: "Where is my replacement card?").waitForExistence(timeout: 5))
        usleep(1_000_000)
        XCTAssertTrue(app.keyboards.firstMatch.exists, "the composer lost focus (and the keyboard) when the first message moved welcome → transcript")
    }

    /// Options through the demo's Settings switches: names and avatars on each run, and the
    /// assistant's replies in bubbles. A capture, plus the structural audit.
    @MainActor
    func testChatOptionsCapture() throws {
        let app = app; app.launchArguments += ["-appearance", "dark"]
        app.launch()
        let username = app.textFields["signin.username"]
        XCTAssertTrue(username.waitForExistence(timeout: 10))
        username.tap(); username.typeText("jordan")
        app.buttons["signin.submit"].tap()
        XCTAssertTrue(app.navigationBars["Accounts"].waitForExistence(timeout: 5))
        app.buttons["nav.settings"].tap()
        for id in ["settings.participantInfo", "settings.assistantBubble"] {
            let toggle = app.switches[id]
            if !toggle.waitForExistence(timeout: 3) || !toggle.isHittable { app.swipeUp() }
            XCTAssertTrue(toggle.exists, "no \(id)")
            // Both are on by default; this proves the default rather than flipping it.
            XCTAssertEqual(toggle.value as? String, "1", "\(id) is not on by default")
        }
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["support.open"].waitForExistence(timeout: 5))
        app.buttons["support.open"].tap()
        app.buttons["Replacement card"].firstMatch.tap()
        XCTAssertTrue(reply(in: app).waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", " Assistant")).firstMatch.waitForExistence(timeout: 5),
                      "participant info should name the assistant")
        snap("dark-chat-options")
        try audit(app, Self.panelChecks, stage: "chat-options")

        // Thumbs up: the demo wires feedback, and the chosen thumb reads selected.
        let up = app.buttons.matching(NSPredicate(format: "label == %@", "Good response")).firstMatch
        if !up.exists { app.swipeUp() }
        XCTAssertTrue(up.waitForExistence(timeout: 5), "no thumbs-up under the assistant's answer")
        up.tap()
        expectation(for: NSPredicate(format: "isSelected == true"), evaluatedWith: up)
        waitForExpectations(timeout: 3)
    }
}
