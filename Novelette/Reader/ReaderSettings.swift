import SwiftUI
import UIKit


/// Resolved colours for one reader theme.
struct ReaderPalette: Equatable {
    var background: UIColor
    var text: UIColor
    var secondary: UIColor
    var element: UIColor
    var isDark: Bool

    static func resolve(_ theme: ReaderSettings.Theme, systemDark: Bool) -> ReaderPalette {
        switch theme {
        case .system: return resolve(systemDark ? .dark : .light, systemDark: systemDark)
        case .light:
            return ReaderPalette(background: UIColor(white: 0.99, alpha: 1), text: UIColor(white: 0.1, alpha: 1),
                                 secondary: UIColor(white: 0.45, alpha: 1), element: UIColor(white: 0.94, alpha: 1), isDark: false)
        case .sepia:
            return ReaderPalette(background: UIColor(red: 0.96, green: 0.92, blue: 0.84, alpha: 1),
                                 text: UIColor(red: 0.25, green: 0.19, blue: 0.13, alpha: 1),
                                 secondary: UIColor(red: 0.5, green: 0.42, blue: 0.33, alpha: 1),
                                 element: UIColor(red: 0.91, green: 0.86, blue: 0.76, alpha: 1), isDark: false)
        case .dark:
            return ReaderPalette(background: UIColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1),
                                 text: UIColor(white: 0.86, alpha: 1), secondary: UIColor(white: 0.56, alpha: 1),
                                 element: UIColor(white: 0.18, alpha: 1), isDark: true)
        case .black:
            return ReaderPalette(background: .black, text: UIColor(white: 0.78, alpha: 1),
                                 secondary: UIColor(white: 0.5, alpha: 1), element: UIColor(white: 0.12, alpha: 1), isDark: true)
        }
    }
}

extension UIColor {
    convenience init?(hexString: String) {
        let hex = hexString.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard hex.count == 6, let v = UInt64(hex, radix: 16) else { return nil }
        self.init(red: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }

    func mixed(with other: UIColor, _ amount: CGFloat) -> UIColor {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return UIColor(red: r1 + (r2 - r1) * amount, green: g1 + (g2 - g1) * amount, blue: b1 + (b2 - b1) * amount, alpha: 1)
    }
}

extension ReaderSettings {
    /// The theme's colours with any custom background/text applied.
    func palette(systemDark: Bool) -> ReaderPalette {
        let resolvedTheme = theme == .system ? (systemDark ? Theme.dark : .light) : theme
        var p = ReaderPalette.resolve(resolvedTheme, systemDark: systemDark)
        if let custom = themeColors[resolvedTheme.rawValue] {
            if let bg = custom.background.flatMap(UIColor.init(hexString:)) { p.background = bg; p.element = bg.mixed(with: p.text, 0.08) }
            if let fg = custom.text.flatMap(UIColor.init(hexString:)) { p.text = fg; p.secondary = fg.withAlphaComponent(0.6) }
        }
        return p
    }

    // MARK: Resolved values

    func uiFont(size: CGFloat? = nil, bold: Bool = false, italic: Bool = false) -> UIFont {
        let size = size ?? CGFloat(fontSize)
        let base: UIFont
        switch font {
        case .literata:
            let name = "Literata-" + (bold ? (italic ? "BoldItalic" : "Bold") : (italic ? "Italic" : "Regular"))
            base = UIFont(name: name, size: size) ?? .systemFont(ofSize: size)
            return base
        case .atkinson:
            let name = "AtkinsonHyperlegible-" + (bold ? (italic ? "BoldItalic" : "Bold") : (italic ? "Italic" : "Regular"))
            base = UIFont(name: name, size: size) ?? .systemFont(ofSize: size)
            return base
        case .newYork:
            let d = UIFontDescriptor.preferredFontDescriptor(withTextStyle: .body).withDesign(.serif) ?? UIFont.systemFont(ofSize: size).fontDescriptor
            base = UIFont(descriptor: d, size: size)
        case .system:
            base = .systemFont(ofSize: size)
        }
        var traits: UIFontDescriptor.SymbolicTraits = []
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        guard !traits.isEmpty, let d = base.fontDescriptor.withSymbolicTraits(traits) else { return base }
        return UIFont(descriptor: d, size: size)
    }
}
