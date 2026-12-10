import SwiftUI
import UIKit

struct ReaderSettings: Codable, Equatable {
    enum Font: String, Codable, CaseIterable, Identifiable {
        case literata, newYork, atkinson, system
        var id: String { rawValue }
        var label: String {
            switch self {
            case .literata: return "Literata"
            case .newYork: return "New York"
            case .atkinson: return "Atkinson"
            case .system: return "San Francisco"
            }
        }
    }

    enum Theme: String, Codable, CaseIterable, Identifiable {
        case system, light, sepia, dark, black
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
    }

    enum Mode: String, Codable, CaseIterable, Identifiable {
        case paged, scroll
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
    }

    enum Turn: String, Codable, CaseIterable, Identifiable {
        case slide, curl
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
    }

    var font: Font = .literata
    var fontSize: Double = 19
    var lineSpacing: Double = 1.55
    var margin: Double = 22
    var justify = true
    var theme: Theme = .system
    var mode: Mode = .paged
    var turn: Turn = .slide
    /// Tapping the left third goes back, the right third forward, the middle toggles chrome.
    var tapToTurn = true
    var markReadAtEnd = true
    var keepAwake = true
    var showProgress = true

    static let storageKey = "reader.settings.v1"

    static func load(_ defaults: UserDefaults = .standard) -> ReaderSettings {
        guard let data = defaults.data(forKey: storageKey),
              let value = try? JSONDecoder().decode(ReaderSettings.self, from: data) else { return ReaderSettings() }
        return value
    }

    func save(_ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.storageKey) }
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
