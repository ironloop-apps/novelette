import Foundation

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
    /// iPad: the longest line, in characters, in place of the two above. Nil until it is chosen: then those
    /// hold, up to a comfortable line.
    var lineLength: Int? = nil
    /// Per-theme background and text overrides (hex).
    var themeColors: [String: ThemeColors] = [:]
    /// Seconds before the controls hide themselves; 0 keeps them until tapped.
    var autoHide: Double = 3.5
    var markReadOnNext = true
    /// Scroll mode: mark read after scrolling to the end. Paged mode: on reaching the last page.
    var markReadAtBottom = true
    var markReadOnLastPage = true
    /// Paged mode: a thin progress bar along the bottom, separate from the page number.
    var pagedProgressBar = true
    var swipe = true
    var rightToLeft = false
    var tapZones: TapZonePreset = .edge
    var tapInversion: TapZoneInversion = .none
    var pageBreak: PageBreak = .preferSentences
    /// iPad landscape: two facing pages, as in Books. Renamed from `spread` (off by
    /// default) so settings saved by earlier builds pick up the new default.
    var twoPages = true
    /// Chapters have no cover, so by default a chapter starts on the left page.
    var twoPagesCoverAlone = false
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
        lineLength = try? c.decodeIfPresent(Int.self, forKey: .lineLength)
        themeColors = v(.themeColors, d.themeColors); autoHide = v(.autoHide, d.autoHide)
        markReadOnNext = v(.markReadOnNext, d.markReadOnNext)
        // The single "mark read at end" switch from earlier builds seeds both of its successors.
        markReadAtBottom = v(.markReadAtBottom, markReadAtEnd); markReadOnLastPage = v(.markReadOnLastPage, markReadAtEnd)
        pagedProgressBar = v(.pagedProgressBar, d.pagedProgressBar); swipe = v(.swipe, d.swipe); rightToLeft = v(.rightToLeft, d.rightToLeft)
        tapZones = v(.tapZones, d.tapZones); tapInversion = v(.tapInversion, d.tapInversion); pageBreak = v(.pageBreak, d.pageBreak)
        twoPages = v(.twoPages, d.twoPages); twoPagesCoverAlone = v(.twoPagesCoverAlone, d.twoPagesCoverAlone); preloadNext = v(.preloadNext, d.preloadNext)
        showCopyButton = v(.showCopyButton, d.showCopyButton); scrollProgress = v(.scrollProgress, d.scrollProgress)
        wholeBook = v(.wholeBook, d.wholeBook); readout = v(.readout, d.readout)
        // Before tap layouts existed, turning edge taps off meant no tap zones.
        if !tapToTurn, (try? c.decodeIfPresent(TapZonePreset.self, forKey: .tapZones)) == nil { tapZones = .disabled }
    }

    /// What a change of settings means for a book's page: laid out afresh as another document, its
    /// text set anew in place, its colours swapped, or nothing at all.
    struct BookChange: Equatable { var page = false, text = false, colours = false }

    func bookChange(to new: ReaderSettings) -> BookChange {
        BookChange(page: mode != new.mode || turn != new.turn || swipe != new.swipe || rightToLeft != new.rightToLeft || wholeBook != new.wholeBook,
                   text: font != new.font || fontSize != new.fontSize || lineSpacing != new.lineSpacing || justify != new.justify
                       || paragraphSpacing != new.paragraphSpacing || letterSpacing != new.letterSpacing || margin != new.margin
                       || widthPortrait != new.widthPortrait || widthLandscape != new.widthLandscape || lineLength != new.lineLength || twoPages != new.twoPages,
                   colours: theme != new.theme || themeColors != new.themeColors)
    }

    /// The text sizes the A buttons go through.
    static let fontSizes: ClosedRange<Double> = 13...34
    func fontSize(stepped by: Double) -> Double { min(max(fontSize + by, Self.fontSizes.lowerBound), Self.fontSizes.upperBound) }

    /// The column width fraction for a view of this size.
    func widthFraction(for size: CGSize) -> CGFloat {
        lineLength != nil ? 1 : CGFloat(size.width > size.height ? widthLandscape : widthPortrait)
    }

    /// The widest comfortable text column at this font size, about 70 characters (as
    /// Apple's readable width): on an iPad a full-width line runs past 110.
    var readableWidth: CGFloat {
        let comfortable = CGFloat(fontSize) * 34
        return lineLength.map { comfortable * CGFloat($0) / CGFloat(Self.comfortableLine) } ?? comfortable
    }
    static let comfortableLine = 70

    /// The text column for a screen: the chosen fraction of the available width,
    /// never wider than the readable width.
    func columnWidth(available: CGFloat, size: CGSize) -> CGFloat {
        min(available * widthFraction(for: size), readableWidth)
    }

    // MARK: What sets the width of the text on an iPad

    /// The settings that do something there. On a page wider than a comfortable line neither the margins
    /// nor the two fractions did: the longest line decides, so that is what is offered.
    struct WidthControls: Equatable { var line = false, margins = false, portrait = false, landscape = false }

    private func facingPages(on page: CGSize) -> Bool { mode == .paged && twoPages && page.width > page.height && page.width >= 900 }

    private func room(on page: CGSize) -> CGFloat { page.width - 2 * CGFloat(margin) }

    /// `pages`: the size of the page on screen, or both that it can have.
    func widthControls(on pages: [CGSize]) -> WidthControls {
        var shown = WidthControls()
        for page in pages {
            let room = room(on: page)
            if facingPages(on: page) { shown.margins = true }
            else if lineLength != nil {
                shown.line = true
                if readableWidth >= room { shown.margins = true }
            } else if room * widthFraction(for: page) > readableWidth { shown.line = true }
            else {
                shown.margins = true
                if page.width > page.height { shown.landscape = true } else { shown.portrait = true }
            }
        }
        return shown
    }

    /// A step up or down; nil at the end. No longer than the widest of the pages has room for.
    func lineLength(longer: Bool, on pages: [CGSize]) -> Int? {
        let now = lineLength ?? Self.comfortableLine
        if longer { return fillsTheWidth(on: pages) ? nil : now + 5 }
        return now > 40 ? now - 5 : nil
    }

    func fillsTheWidth(on pages: [CGSize]) -> Bool {
        readableWidth >= pages.filter { !facingPages(on: $0) }.map { room(on: $0) }.max() ?? 0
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

}
