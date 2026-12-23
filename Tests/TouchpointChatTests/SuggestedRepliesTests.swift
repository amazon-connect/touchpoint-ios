import SwiftUI
import Testing
import TouchpointCore
@testable import TouchpointChat

#if canImport(UIKit)

/// The suggested replies, as web's stacked full-width rows.
@Suite("Suggested replies")
@MainActor
struct SuggestedRepliesTests {
    private func render(_ view: some View, width: CGFloat) -> CGSize {
        let renderer = ImageRenderer(content: view.frame(width: width))
        renderer.scale = 2
        return renderer.uiImage?.size ?? .zero
    }

    @Test("Replies wrap rather than scroll: the same set is taller in a narrow container")
    func wraps() {
        let replies = ["I forgot my password", "I forgot my username", "What's Access Card?"]
        let wide = render(TouchpointSuggestedReplies(replies) { _ in }, width: 700)
        let narrow = render(TouchpointSuggestedReplies(replies) { _ in }, width: 200)
        #expect(wide.height > 0)
        #expect(narrow.height > wide.height, "narrow \(narrow.height) should exceed wide \(wide.height) — it did not wrap")
    }

    @Test("Right-to-left mirrors each row: the label on the trailing side, the send glyph on the leading side")
    func rtlMirrors() {
        // Rows are full width, so the row itself says nothing about direction. The label does: a
        // longer label adds ink on the side the label sits, and the glyph stays put. Only the text
        // and the glyph are counted (alpha over 0.5), not the group's faint fill and hairline.
        func centroid(_ label: String, _ direction: LayoutDirection) -> Double {
            let view = TouchpointSuggestedReplies([label]) { _ in }
                .frame(width: 390)
                .environment(\.layoutDirection, direction)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            guard let cg = renderer.uiImage?.cgImage else { return 0.5 }
            let width = cg.width, height = cg.height
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            guard let ctx = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0.5 }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            var weighted = 0.0, mass = 0.0
            for y in 0..<height {
                for x in 0..<width where Double(bytes[(y * width + x) * 4 + 3]) / 255 > 0.5 {
                    weighted += Double(x); mass += 1
                }
            }
            return mass > 0 ? weighted / mass / Double(width) : 0.5
        }
        let short = "ok", long = "ok, that sounds good to me"
        let ltrShort = centroid(short, .leftToRight), ltrLong = centroid(long, .leftToRight)
        let rtlShort = centroid(short, .rightToLeft), rtlLong = centroid(long, .rightToLeft)
        #expect(ltrLong < ltrShort - 0.05, "LTR: a longer label should add ink on the left: \(ltrShort) → \(ltrLong)")
        #expect(rtlLong > rtlShort + 0.05, "RTL: a longer label should add ink on the right: \(rtlShort) → \(rtlLong)")
        // Mirror images of each other.
        #expect(abs(ltrLong + rtlLong - 1) < 0.02, "LTR \(ltrLong) and RTL \(rtlLong) should mirror")
    }

    @Test("Once a reply is chosen only that row stays, still drawn, as on web")
    func chosenStaysVisible() {
        let replies = ["one", "two"]
        #expect(TouchpointSuggestedReplies.visible(replies, chosen: "one") == ["one"])
        #expect(TouchpointSuggestedReplies.visible(replies, chosen: nil) == replies)
        let open = render(TouchpointSuggestedReplies(replies) { _ in }, width: 390)
        let chosen = render(TouchpointSuggestedReplies(replies, chosen: "one") { _ in }, width: 390)
        let single = render(TouchpointSuggestedReplies(["one"]) { _ in }, width: 390)
        #expect(chosen.height > 0, "the chosen reply must still be drawn")
        #expect(chosen.height == single.height, "chosen \(chosen.height) should be one row, \(single.height)")
        #expect(open.height > chosen.height)
    }

    @Test("Every reply the host offers gets a pill, and the row grows with the count")
    func allRepliesDrawn() {
        let one = render(TouchpointSuggestedReplies(["only"]) { _ in }, width: 200)
        let many = render(TouchpointSuggestedReplies(["only", "second", "third", "fourth"]) { _ in }, width: 200)
        #expect(many.height > one.height)
    }
}

#endif
