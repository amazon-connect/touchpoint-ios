import SwiftUI
import UIKit
import TouchpointCore

/// Acme Bank's palette, invented for the demo.
enum Palette {
    /// Deep teal: the brand colour, used for primary actions and the header bar.
    static let brand = Color(.sRGB, red: 0.00, green: 0.42, blue: 0.45)
    /// A text field's surface: warm sand in light, a dark elevated grey in dark, so the system's
    /// adaptive label reads against it in both.
    static let field = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.17, green: 0.17, blue: 0.18, alpha: 1) : UIColor(red: 0.96, green: 0.93, blue: 0.86, alpha: 1) })
    /// Secondary text that still clears WCAG AA: the system `.secondary` lands near 3.3:1 on white.
    static let muted = Color.primary.opacity(0.72)
    /// Semantic colours carry a light and a dark value. The light `positive` is a forest green at
    /// ~5.8:1 on white. A red deep enough to read on white lands near 2.6:1 on a dark card, which is
    /// why each has a dark value too; those clear AA against the dark grouped-cell background
    /// (positive 8.4:1, negative 6.4:1).
    static let positive = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.35, green: 0.80, blue: 0.50, alpha: 1) : UIColor(red: 0.05, green: 0.46, blue: 0.24, alpha: 1) })
    static let negative = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 1.00, green: 0.45, blue: 0.45, alpha: 1) : UIColor(red: 0.70, green: 0.16, blue: 0.16, alpha: 1) })

    /// The chat surface. Web parity is the bar, so the demo takes the SDK's defaults — the
    /// translucent glass panel, the monochrome alpha ladder — and sets only an accent, which is what
    /// a real integrator does. Web uses the accent sparingly (caret, loader, ripple, selected card),
    /// so the brand teal reads as a signature rather than paint.
    static var chatTheme: TouchpointTheme { TouchpointTheme(accent: brand) }
}
