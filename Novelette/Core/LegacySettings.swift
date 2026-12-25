import Foundation

/// The React Native app's app lock and reader settings, from the file store it kept them in
/// (AsyncStorage). Taken over once, by an update in place: a lock that goes off by itself leaves
/// the library open to whoever is handed the device.
enum LegacySettings {
    /// UserDefaults: what is still to be done, a `Step`. Missing until this has been looked at.
    static let stepKey = "legacy.settings"
    enum Step: String {
        /// This app has only just taken over from the old one: set along with its sign-in.
        case first
        /// Not just now, and the old store couldn't be read yet (the device was locked).
        case later
        /// To ask once whether the lock should be on.
        case ask
        case done
    }

    /// The keys, and the files their values go to when they are long: the MD5 of the key.
    static let lockKey = "@lock/v1/enabled", graceKey = "@lock/v1/grace", readerKey = "@webnovel-reader/preferences/v1"
    private static let files = [lockKey: "2a3e624cdb465b0c3268309643a2f0c5", graceKey: "d670b45ba8e87189d6dcb14e06f8309d",
                                readerKey: "3209f77059de069fc6e126efa3081906"]
    private static let folder = "RCTAsyncLocalStorage_V1"

    enum Store: Equatable {
        case missing
        case unreadable
        case found([String: String])
    }

    /// Looks in Application Support, in the folder named after the app, then in Documents, where
    /// older versions of the store were.
    static func store(applicationSupport: URL?, documents: URL?) -> Store {
        var places: [URL] = []
        if let applicationSupport {
            let inside = (try? FileManager.default.contentsOfDirectory(at: applicationSupport, includingPropertiesForKeys: nil)) ?? []
            places += inside.sorted { $0.path < $1.path }.map { $0.appendingPathComponent(folder) }
        }
        if let documents { places.append(documents.appendingPathComponent(folder)) }
        guard let place = places.first(where: { FileManager.default.fileExists(atPath: $0.appendingPathComponent("manifest.json").path) }) else { return .missing }
        guard let data = try? Data(contentsOf: place.appendingPathComponent("manifest.json")),
              let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .unreadable }
        var values: [String: String] = [:]
        for (key, file) in files {
            guard let value = manifest[key] else { continue }
            if let text = value as? String {
                values[key] = text
            } else if let data = try? Data(contentsOf: place.appendingPathComponent(file)) {
                values[key] = String(decoding: data, as: UTF8.self)
            } else {
                return .unreadable
            }
        }
        return .found(values)
    }

    struct Plan: Equatable {
        /// Turn the lock on, with this many seconds of grace.
        var lock: Int?
        var reader: ReaderSettings?
        var next: Step
    }

    /// `lockChosen`, `readerChosen`: set in this app already, which always stands.
    static func plan(_ store: Store, step: Step?, lockChosen: Bool, readerChosen: Bool) -> Plan {
        if step == .done { return Plan(next: .done) }
        if step == .ask { return Plan(next: lockChosen ? .done : .ask) }
        let first = step == .first
        switch store {
        case .missing:
            // Signed in from the old app, or its store was there earlier: whether it was locked can't be known.
            return Plan(next: (first || step == .later) && !lockChosen ? .ask : .done)
        case .unreadable:
            return Plan(next: first ? .first : .later)
        case .found(let values):
            let locked = values[lockKey] == "1" && !lockChosen
            // This app has been in use without them for a while. Its looks are what they read with by
            // now, and a lock appearing out of nowhere would puzzle: that one is asked about.
            guard first else { return Plan(next: locked ? .ask : .done) }
            return Plan(lock: locked ? grace(values[graceKey]) : nil,
                        reader: readerChosen ? nil : values[readerKey].flatMap { reader(Data($0.utf8)) },
                        next: .done)
        }
    }

    /// One of the waits Settings offers; the old app's own default otherwise.
    static func grace(_ stored: String?) -> Int {
        stored.flatMap { Double($0) }.flatMap { value in [0, 60, 300, 900].first { Double($0) == value } } ?? 60
    }

    /// The old reader settings that mean the same here; the rest keep this app's defaults. Two
    /// don't: page animation and two pages side by side were off unless asked for, so "off"
    /// was nobody's choice.
    static func reader(_ data: Data) -> ReaderSettings? {
        guard let old = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var new = ReaderSettings()
        func number(_ key: String, _ range: ClosedRange<Double>, _ set: (Double) -> Void) {
            guard let value = old[key] as? Double, value.isFinite else { return }
            set(min(max(value, range.lowerBound), range.upperBound))
        }
        func flag(_ key: String, _ set: (Bool) -> Void) { if let value = old[key] as? Bool { set(value) } }
        func pick<T>(_ key: String, _ options: [String: T], _ set: (T) -> Void) {
            if let name = old[key] as? String, let value = options[name] { set(value) }
        }
        pick("fontFamily", ["serif": ReaderSettings.Font.newYork, "literata": .literata, "atkinson": .atkinson, "sans": .system, "rounded": .system]) { new.font = $0 }
        number("fontSize", 14...30) { new.fontSize = $0 }
        number("lineHeight", 1.2...2.1) { new.lineSpacing = $0 }
        number("margin", 12...48) { new.margin = $0 }
        number("widthPortrait", 0.5...1) { new.widthPortrait = $0 }
        number("widthLandscape", 0.5...1) { new.widthLandscape = $0 }
        number("letterSpacing", -0.5...3) { new.letterSpacing = $0 }
        number("paragraphSpacing", 0.3...1.5) { new.paragraphSpacing = $0 }
        pick("paragraphSpacing", ["tight": 0.48, "normal": 0.82, "relaxed": 1.18]) { new.paragraphSpacing = $0 }
        pick("theme", ["system": ReaderSettings.Theme.system, "light": .light, "dark": .dark, "sepia": .sepia]) { new.theme = $0 }
        for (theme, value) in old["themeColors"] as? [String: Any] ?? [:] where ReaderSettings.Theme(rawValue: theme) != nil {
            guard let entry = value as? [String: Any] else { continue }
            let colours = ReaderSettings.ThemeColors(background: hex(entry["background"]), text: hex(entry["text"]))
            if colours.background != nil || colours.text != nil { new.themeColors[theme] = colours }
        }
        pick("textAlign", ["left": false, "justify": true]) { new.justify = $0 }
        number("autoHideDelay", 0...5000) { new.autoHide = $0 / 1000 }
        flag("markReadOnNext") { new.markReadOnNext = $0 }
        flag("markReadAtBottom") { new.markReadAtBottom = $0 }
        flag("markReadOnLastPage") { new.markReadOnLastPage = $0 }
        flag("swipeNavigation") { new.swipe = $0 }
        flag("keepAwake") { new.keepAwake = $0 }
        // Anything but paged was scrolling there.
        if let mode = old["readerMode"] as? String { new.mode = mode == "paged" ? .paged : .scroll }
        pick("readingDirection", ["ltr": false, "rtl": true]) { new.rightToLeft = $0 }
        pick("tapZonePreset", Dictionary(uniqueKeysWithValues: ReaderSettings.TapZonePreset.allCases.map { ($0.rawValue, $0) })) { new.tapZones = $0 }
        pick("tapZoneInversion", Dictionary(uniqueKeysWithValues: ReaderSettings.TapZoneInversion.allCases.map { ($0.rawValue, $0) })) { new.tapInversion = $0 }
        pick("pageBreakMode", ["fill": ReaderSettings.PageBreak.fill, "prefer-sentences": .preferSentences, "keep-sentences": .keepSentences]) { new.pageBreak = $0 }
        if old["pagedSpread"] as? Bool == true { flag("spreadCoverAlone") { new.twoPagesCoverAlone = $0 } }
        flag("preloadNextPagedChapter") { new.preloadNext = $0 }
        flag("showCopyChapterText") { new.showCopyButton = $0 }
        pick("pagedProgress", ["hidden": false, "standard": true]) { new.pagedProgressBar = $0 }
        pick("scrollProgress", ["hidden": false, "standard": true]) { new.scrollProgress = $0 }
        flag("wholeBook") { new.wholeBook = $0 }
        if old["showPageNumber"] as? Bool == false { new.readout = .percent }
        pick("progressReadout", Dictionary(uniqueKeysWithValues: ReaderSettings.Readout.allCases.map { ($0.rawValue, $0) })) { new.readout = $0 }
        return new
    }

    private static func hex(_ value: Any?) -> String? {
        guard let text = value as? String, text.count == 7, text.hasPrefix("#"), text.dropFirst().allSatisfy(\.isHexDigit) else { return nil }
        return text
    }
}
