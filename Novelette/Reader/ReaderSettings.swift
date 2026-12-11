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
        case slide, curl, none
        var id: String { rawValue }
        var label: String { self == .none ? "Instant" : rawValue.capitalized }
    }

    enum TapZonePreset: String, Codable, CaseIterable, Identifiable {
        case edge, kindle, lShape, leftRight, disabled
        var id: String { rawValue }
        var label: String {
            switch self {
            case .edge: return "Edges"
            case .kindle: return "Kindle"
            case .lShape: return "L-shape"
            case .leftRight: return "Left / Right"
            case .disabled: return "Off"
            }
        }
    }

    enum TapZoneInversion: String, Codable, CaseIterable, Identifiable {
        case none, horizontal, vertical, both
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
    }

    enum PageBreak: String, Codable, CaseIterable, Identifiable {
        case fill, preferSentences, keepSentences
        var id: String { rawValue }
        var label: String {
            switch self {
            case .fill: return "Fill pages"
            case .preferSentences: return "Prefer sentence ends"
            case .keepSentences: return "Keep sentences whole"
            }
        }
    }

    enum Readout: String, Codable, CaseIterable, Identifiable {
        case page, percent, chapterTime, bookTime
        var id: String { rawValue }
    }

    struct ThemeColors: Codable, Equatable { var background: String?; var text: String? }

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
    /// Space after a paragraph, in ems.
    var paragraphSpacing: Double = 0.82
    /// Extra tracking, in points.
    var letterSpacing: Double = 0
    /// Text column width as a fraction of the screen, per orientation.
    var widthPortrait: Double = 1
    var widthLandscape: Double = 0.7
    /// Per-theme background and text overrides (hex).
    var themeColors: [String: ThemeColors] = [:]
    /// Seconds before the controls hide themselves; 0 keeps them until tapped.
    var autoHide: Double = 3.5
    var markReadOnNext = true
    /// Scroll mode: mark read after scrolling to the end. Paged mode: on reaching the last page.
    var markReadAtBottom = true
    var markReadOnLastPage = true
    /// Scroll mode: swipe left or right to change chapter.
    var swipeChapters = true
    /// Paged mode: a thin progress bar along the bottom, separate from the page number.
    var pagedProgressBar = true
    var swipe = true
    var rightToLeft = false
    var tapZones: TapZonePreset = .edge
    var tapInversion: TapZoneInversion = .none
    var pageBreak: PageBreak = .preferSentences
    /// iPad landscape: two facing pages.
    var spread = false
    var spreadCoverAlone = true
    var preloadNext = true
    var showCopyButton = false
    var scrollProgress = true
    /// Books: the whole book as one document, or one section at a time.
    var wholeBook = false
    var readout: Readout = .page

    init() {}

    // Settings saved by an older build lack newer keys; every field falls back to its default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ReaderSettings()
        func v<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback }
        font = v(.font, d.font); fontSize = v(.fontSize, d.fontSize); lineSpacing = v(.lineSpacing, d.lineSpacing)
        margin = v(.margin, d.margin); justify = v(.justify, d.justify); theme = v(.theme, d.theme); mode = v(.mode, d.mode)
        turn = v(.turn, d.turn); tapToTurn = v(.tapToTurn, d.tapToTurn); markReadAtEnd = v(.markReadAtEnd, d.markReadAtEnd)
        keepAwake = v(.keepAwake, d.keepAwake); showProgress = v(.showProgress, d.showProgress)
        paragraphSpacing = v(.paragraphSpacing, d.paragraphSpacing); letterSpacing = v(.letterSpacing, d.letterSpacing)
        widthPortrait = v(.widthPortrait, d.widthPortrait); widthLandscape = v(.widthLandscape, d.widthLandscape)
        themeColors = v(.themeColors, d.themeColors); autoHide = v(.autoHide, d.autoHide)
        markReadOnNext = v(.markReadOnNext, d.markReadOnNext)
        // The single "mark read at end" switch from earlier builds seeds both of its successors.
        markReadAtBottom = v(.markReadAtBottom, markReadAtEnd); markReadOnLastPage = v(.markReadOnLastPage, markReadAtEnd)
        swipeChapters = v(.swipeChapters, d.swipeChapters); pagedProgressBar = v(.pagedProgressBar, d.pagedProgressBar); swipe = v(.swipe, d.swipe); rightToLeft = v(.rightToLeft, d.rightToLeft)
        tapZones = v(.tapZones, d.tapZones); tapInversion = v(.tapInversion, d.tapInversion); pageBreak = v(.pageBreak, d.pageBreak)
        spread = v(.spread, d.spread); spreadCoverAlone = v(.spreadCoverAlone, d.spreadCoverAlone); preloadNext = v(.preloadNext, d.preloadNext)
        showCopyButton = v(.showCopyButton, d.showCopyButton); scrollProgress = v(.scrollProgress, d.scrollProgress)
        wholeBook = v(.wholeBook, d.wholeBook); readout = v(.readout, d.readout)
        // Before tap layouts existed, turning edge taps off meant no tap zones.
        if !tapToTurn, (try? c.decodeIfPresent(TapZonePreset.self, forKey: .tapZones)) == nil { tapZones = .disabled }
    }

    /// The column width fraction for a view of this size.
    func widthFraction(for size: CGSize) -> CGFloat { CGFloat(size.width > size.height ? widthLandscape : widthPortrait) }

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

/// Where a tap lands decides what it does. Layouts follow established readers; an
/// inversion or right-to-left reading mirrors the whole layout rather than swapping
/// the meaning of a zone in place.
enum TapZones {
    enum Action: String { case previous, chrome, next }
    struct Zone { var action: Action; var rect: CGRect }

    private static func base(_ preset: ReaderSettings.TapZonePreset) -> [Zone] {
        func z(_ a: Action, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> Zone { Zone(action: a, rect: CGRect(x: x, y: y, width: w, height: h)) }
        switch preset {
        case .edge:
            return [z(.next, 0, 0, 0.25, 1), z(.chrome, 0.25, 0, 0.5, 2.0 / 3), z(.previous, 0.25, 2.0 / 3, 0.5, 1.0 / 3), z(.next, 0.75, 0, 0.25, 1)]
        case .kindle:
            return [z(.chrome, 0, 0, 1, 1.0 / 3), z(.previous, 0, 1.0 / 3, 1.0 / 3, 2.0 / 3), z(.next, 1.0 / 3, 1.0 / 3, 2.0 / 3, 2.0 / 3)]
        case .lShape:
            return [z(.previous, 0, 0, 1, 1.0 / 3), z(.previous, 0, 1.0 / 3, 1.0 / 3, 1.0 / 3), z(.chrome, 1.0 / 3, 1.0 / 3, 1.0 / 3, 1.0 / 3),
                    z(.next, 2.0 / 3, 1.0 / 3, 1.0 / 3, 1.0 / 3), z(.next, 0, 2.0 / 3, 1, 1.0 / 3)]
        case .leftRight:
            return [z(.previous, 0, 0, 0.25, 1), z(.chrome, 0.25, 0, 0.5, 1), z(.next, 0.75, 0, 0.25, 1)]
        case .disabled:
            return []
        }
    }

    static func zones(_ settings: ReaderSettings) -> [Zone] {
        let inversion = settings.tapInversion
        let horizontal = (inversion == .horizontal || inversion == .both) != settings.rightToLeft
        let vertical = inversion == .vertical || inversion == .both
        return base(settings.tapZones).map { zone in
            var r = zone.rect
            if horizontal { r.origin.x = 1 - r.minX - r.width }
            if vertical { r.origin.y = 1 - r.minY - r.height }
            return Zone(action: zone.action, rect: r)
        }
    }

    /// The action for a normalised point; with zones off every tap shows the controls.
    static func action(at point: CGPoint, _ settings: ReaderSettings) -> Action {
        zones(settings).first { $0.rect.insetBy(dx: -0.0001, dy: -0.0001).contains(point) }?.action ?? .chrome
    }
}
