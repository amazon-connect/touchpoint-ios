import CoreGraphics
import UIKit
import XCTest

/// What the offline UI tests share: an app launched under `-uiTesting`, a screenshot helper, the
/// sign-in-and-chat steps and the accessibility audit.
@MainActor
class DemoUITestCase: XCTestCase {
    var app: XCUIApplication { let a = XCUIApplication(); a.launchArguments = ["-uiTesting"]; return a }

    static let panelChecks: XCUIAccessibilityAuditType = [.hitRegion, .sufficientElementDescription, .textClipped, .trait]

    /// The bank the demo presents as: the app's home-screen name.
    @MainActor
    static func bankName(_ app: XCUIApplication) -> String { app.label }

    /// Keeps the current screen in the result bundle, so a failure can be looked at, not just read
    /// about.
    func snap(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = "acme-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// The scripted reply to the message `signInAndChat` sends: the newest row, so always on screen.
    /// A transcript row, matched by the words in it. **Any** element type and `matching` rather
    /// than `containing`: the SDK combines a message's sender, body and delivery state into one
    /// accessibility element, so the words live on the element itself — not on a descendant, which
    /// is what `containing` looks for — and that element is not a bare static text.
    func transcriptRow(in app: XCUIApplication, containing text: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", text))
            .firstMatch
    }

    func reply(in app: XCUIApplication) -> XCUIElement {
        transcriptRow(in: app, containing: "posted two business days ago")
    }

    /// Sign in, open Support, send one message, wait for the scripted reply.
    @MainActor
    func signInAndChat(_ app: XCUIApplication) {
        let username = app.textFields["signin.username"]
        XCTAssertTrue(username.waitForExistence(timeout: 5))
        username.tap()
        username.typeText("jordan")
        app.buttons["signin.submit"].tap()
        XCTAssertTrue(app.navigationBars["Accounts"].waitForExistence(timeout: 5))
        app.buttons["support.open"].tap()
        // The SDK composer is labelled "Message"; its send button "Send".
        let field = app.textViews["Type something"].firstMatch.waitForExistence(timeout: 5)
            ? app.textViews["Type something"].firstMatch : app.textFields["Type something"].firstMatch
        XCTAssertTrue(field.exists, "composer not found")
        field.tap()
        field.typeText("Where is my replacement card?")
        app.buttons["Send"].firstMatch.tap()
        XCTAssertTrue(transcriptRow(in: app, containing: "replacement card").waitForExistence(timeout: 5))
        XCTAssertTrue(transcriptRow(in: app, containing: "posted two business days ago").waitForExistence(timeout: 10))
        snap("after-send")
    }

    func audit(_ app: XCUIApplication, _ types: XCUIAccessibilityAuditType, stage: String) throws {
        // Every issue is printed with its element so a failure says *what* to fix; nothing is ignored.
        try app.performAccessibilityAudit(for: types) { issue in
            let element = issue.element.map { "\($0.elementType.rawValue) '\($0.label)' id='\($0.identifier)' \($0.frame)" } ?? "no element"
            print("ACCESSIBILITY AUDIT <\(stage)> [\(issue.auditType)] \(issue.compactDescription) — \(element)")
            return false
        }
    }

    /// The tail of `signInAndChat`, for a test that has already signed in (and, with
    /// `openSupport: false`, already opened Support).
    @MainActor
    func signInAndChatFromAccounts(_ app: XCUIApplication, openSupport: Bool = true) {
        if openSupport {
            XCTAssertTrue(app.navigationBars["Accounts"].waitForExistence(timeout: 5))
            app.buttons["support.open"].tap()
        }
        let field = app.textViews["Type something"].firstMatch.waitForExistence(timeout: 5)
            ? app.textViews["Type something"].firstMatch : app.textFields["Type something"].firstMatch
        XCTAssertTrue(field.exists, "composer not found")
        field.tap()
        field.typeText("Where is my replacement card?")
        app.buttons["Send"].firstMatch.tap()
        XCTAssertTrue(transcriptRow(in: app, containing: "replacement card").waitForExistence(timeout: 5))
        XCTAssertTrue(transcriptRow(in: app, containing: "posted two business days ago").waitForExistence(timeout: 10))
    }
}

/// Enough pixel access to measure a panel. Not a snapshot comparison: properties are asserted,
/// so an OS bump that shifts a glyph by a pixel does not fail the build.
struct Pixels {
    let bytes: [UInt8], width: Int, height: Int

    @MainActor
    init(_ shot: XCUIScreenshot) throws {
        let image = shot.image
        let cg = try XCTUnwrap(image.cgImage)
        width = cg.width; height = cg.height
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let ctx = try XCTUnwrap(CGContext(data: &buffer, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        bytes = buffer
    }

    private func luma(_ x: Int, _ y: Int) -> Double {
        let i = (y * width + x) * 4
        return 0.2126 * Double(bytes[i]) + 0.7152 * Double(bytes[i + 1]) + 0.0722 * Double(bytes[i + 2])
    }

    /// Mean red channel over a small box. Red rather than luminance because web's target values
    /// are quoted per channel and the panel's blue runs higher than its red and green.
    func meanRed(atX fx: Double, y fy: Double, radius: Int = 14) -> Double {
        let x0 = Int(Double(width) * fx), y0 = Int(Double(height) * fy)
        var total = 0.0, n = 0.0
        for y in (y0 - radius)..<(y0 + radius) {
            for x in (x0 - radius)..<(x0 + radius) {
                total += Double(bytes[(y * width + x) * 4]); n += 1
            }
        }
        return total / n
    }

    /// Mean difference between horizontally adjacent pixels: isolates high-frequency speckle
    /// from the panel's genuine gradients, which a standard deviation cannot separate.
    func speckle(atX fx: Double, y fy: Double, radius: Int = 30) -> Double {
        let x0 = Int(Double(width) * fx), y0 = Int(Double(height) * fy)
        var total = 0.0, n = 0.0
        for y in (y0 - radius)..<(y0 + radius) {
            for x in (x0 - radius)..<(x0 + radius) {
                total += abs(luma(x, y) - luma(x - 1, y)); n += 1
            }
        }
        return total / n
    }
}
