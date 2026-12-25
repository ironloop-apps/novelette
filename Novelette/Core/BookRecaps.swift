import Foundation

// The server's AI book tools (WNA): per-section recaps, a "previously on" for a place in the
// book and a "who is this" list. All of it is written by a local model from the sections the
// reader has finished, and the server clamps every position to the reader's saved place, so
// none of it can reach past what has been read.

/// The AI recap of one finished section, as it comes on a reading-order item.
struct PublicationRecap: Codable, Hashable {
    var text: String
    var model: String?
    var generatedAt: String?
}

/// GET /publications/{id}/previously.
struct PublicationPreviously: Codable, Hashable {
    struct Section: Codable, Hashable {
        var position: Int
        var label: String?
        var recap: String
    }

    var publicationId: String?
    /// The boundary the server used: sections below it were summarised.
    var before: Int
    var requestedBefore: Int?
    var available: Bool
    /// `previously_on` (one stitched paragraph), `recaps` (the last few raw recaps) or `none`.
    var source: String?
    var text: String
    var model: String?
    var generatedAt: String?
    var sections: [Section]?
}

/// GET /publications/{id}/who.
struct PublicationWho: Codable, Hashable {
    struct Appearance: Codable, Hashable {
        var position: Int
        var label: String?
    }

    struct Item: Codable, Hashable {
        var name: String
        var description: String?
        var firstAppearance: Appearance?
        /// How many finished sections name it.
        var mentions: Int?
        /// Other names the same person goes by, up to the same place.
        var aliases: [String]?
        /// person, group, place, ship or term; missing from older servers.
        var kind: String? = nil
        /// Every way the finished parts write this person, the longest first, for finding them in the
        /// text. A form two people share is not in it.
        var names: [String]? = nil
        /// What the newest part says of them, where that is something else than who they are.
        var latest: Latest? = nil
        /// Dead, missing, captured or away: as far as has been read, never the end of the matter.
        var status: Status? = nil
    }

    struct Latest: Codable, Hashable {
        var text: String
        var position: Int?
        var label: String? = nil
    }

    struct Status: Codable, Hashable {
        var state: String
        var position: Int?
        var place: BookPlace? = nil
    }

    var publicationId: String?
    /// Inclusive: the last finished section the list was built from; -1 when none is finished.
    var upto: Int
    var requestedUpto: Int?
    var items: [Item]?
    /// Who wrote it; missing from older servers.
    var model: String?
}

/// A place in the book the server points at: a sentence of its own, copied letter for letter, or
/// only the section where no sentence says it. It opens as a Find result does.
struct BookPlace: Codable, Hashable, Sendable {
    var position: Int
    var sectionLabel: String? = nil
    var quote: String? = nil
    var locator: PublicationLocator? = nil
}

extension BookPlace {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(position: try c.decode(Int.self, forKey: .position), sectionLabel: try? c.decodeIfPresent(String.self, forKey: .sectionLabel),
                  quote: try? c.decodeIfPresent(String.self, forKey: .quote), locator: try? c.decodeIfPresent(PublicationLocator.self, forKey: .locator))
    }
}

extension PublicationWho.Item {
    /// The newest fields may be missing, or come in another shape than this app knows: then they
    /// are left out, and the people still show.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(name: try c.decode(String.self, forKey: .name), description: try c.decodeIfPresent(String.self, forKey: .description),
                  firstAppearance: try c.decodeIfPresent(PublicationWho.Appearance.self, forKey: .firstAppearance),
                  mentions: try c.decodeIfPresent(Int.self, forKey: .mentions), aliases: try? c.decodeIfPresent([String].self, forKey: .aliases),
                  kind: try c.decodeIfPresent(String.self, forKey: .kind), names: try? c.decodeIfPresent([String].self, forKey: .names),
                  latest: try? c.decodeIfPresent(PublicationWho.Latest.self, forKey: .latest),
                  status: try? c.decodeIfPresent(PublicationWho.Status.self, forKey: .status))
    }
}

/// GET /admin/llm/status, only the parts the app shows.
struct AIStatus: Codable, Hashable {
    var enabled: Bool
    var state: String?
    var model: String?
}

/// One section's recap, placed under a contents row.
struct SectionRecap: Hashable {
    var position: Int
    var text: String
    var model: String?
    var line: String? = nil
}

/// What a reader-menu entry for an AI tool can do right now, and the short line that says why not.
enum AIEntryState: Equatable {
    case ready
    case loading
    /// The feature is on but nothing has been written for this place yet.
    case notYet
    /// The reader hasn't finished a section, so there is nothing to summarise.
    case nothingRead
    case offline
    case failed

    enum Wanted { case recap, names }

    /// The same said in full, where there is room for it: in the sheet that waits for the answer.
    func reason(_ wanted: Wanted) -> String {
        switch (self, wanted) {
        case (.ready, _), (.loading, .recap): return "Getting the recap…"
        case (.loading, .names): return "Getting the names…"
        case (.notYet, .recap): return "The last chapters' recap hasn't been written yet."
        case (.notYet, .names): return "The people of the chapters you've finished haven't been written down yet."
        case (.nothingRead, .recap): return "There's a recap here once you've finished a chapter."
        case (.nothingRead, .names): return "The people are gathered once you've finished a chapter."
        case (.offline, _): return "Can't connect right now."
        case (.failed, _): return "Couldn't load right now."
        }
    }

    func subtitle(names: Bool) -> String? {
        switch self {
        case .ready: return nil
        case .loading: return "Loading…"
        // One short line each: a menu is narrow, and a second line pushes the entries apart.
        case .notYet: return "Not written yet"
        case .nothingRead: return "Finish a chapter first"
        // A failed request can be this device offline or the server down; either way it's out of reach.
        case .offline: return "Can't connect"
        case .failed: return "Couldn't load right now"
        }
    }
}

enum RecapLogic {
    /// "qwen3:30b-a3b-instruct-2507-q4_K_M" → "Qwen3 30B": the family and size people know a
    /// model by; the quantisation and tuning tags are noise in a one-line label.
    static func modelName(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let base = raw.split(separator: "/").last.map(String.init) ?? raw
        let parts = base.split(separator: ":", maxSplits: 1).map(String.init)
        var family = parts[0]
        if let first = family.first { family = first.uppercased() + family.dropFirst() }
        guard parts.count == 2 else { return family }
        let size = parts[1].split(separator: "-").first.map(String.init) ?? ""
        // A size looks like "30b", "8b", "1.5b" or "70b"; anything else ("latest") is left out.
        let digits = size.dropLast()
        if size.lowercased().hasSuffix("b"), !digits.isEmpty, digits.allSatisfy({ $0.isNumber || $0 == "." }) {
            return family + " " + digits + "B"
        }
        return family
    }

    /// The small line naming the writer of a summary.
    static func attribution(_ model: String?) -> String {
        if let name = modelName(model) { return "Summarized by AI · \(name)" }
        return "Summarized by AI"
    }

    /// A server or app timestamp, with any number of fraction digits (the server writes up to nine).
    static func date(_ text: String?) -> Date? {
        guard var text, !text.isEmpty else { return nil }
        if let dot = text.firstIndex(of: ".") {
            let afterDot = text.index(after: dot)
            let end = text[afterDot...].firstIndex { !$0.isNumber } ?? text.endIndex
            let digits = text[afterDot..<end]
            text = String(text[..<dot]) + "." + String((digits + "000").prefix(3)) + String(text[end...])
        }
        return WireDate.parse(text)
    }

    /// The most recent of several "last read" stamps (this device's saved place, the server's).
    static func latest(_ stamps: [String?]) -> Date? {
        stamps.compactMap { date($0) }.max()
    }

    /// Two days away from a book is long enough to want reminding where the story is.
    static let returnGap: TimeInterval = 2 * 86_400

    /// The paragraphs a "previously on" shows: the stitched paragraph, or each recent
    /// section's recap under its name.
    static func blocks(_ p: PublicationPreviously) -> [(label: String?, text: String)] {
        if p.source != "previously_on", let sections = p.sections, !sections.isEmpty {
            return sections.map { ($0.label?.isEmpty == false ? $0.label : nil, $0.recap) }
                .filter { !$0.1.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        let text = p.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? [] : [(nil, text)]
    }

    static func hasContent(_ p: PublicationPreviously?) -> Bool {
        guard let p, p.available else { return false }
        return !blocks(p).isEmpty
    }

    /// Recaps placed under the contents rows. A contents row covers its own section and every
    /// spine section after it up to the next row, so recaps of sections the contents doesn't
    /// list still show, under the row the reader knows them by. Several rows pointing into the
    /// same section give it to the first. Only sections before `before` (the reader's place)
    /// are used, whatever the data holds.
    static func recapsByRow(rows: [(id: String, resourceId: String?)], order: [PublicationReadingOrderItem],
                            before: Int? = nil) -> [String: [SectionRecap]] {
        var indexOf: [String: Int] = [:]
        for (i, item) in order.enumerated() where indexOf[item.resource.id] == nil { indexOf[item.resource.id] = i }
        // Each row's starting index in the spine, first row winning a shared start.
        var starts: [(index: Int, row: String)] = []
        var taken = Set<Int>()
        for row in rows {
            guard let resource = row.resourceId, let i = indexOf[resource], !taken.contains(i) else { continue }
            taken.insert(i)
            starts.append((i, row.id))
        }
        starts.sort { $0.index < $1.index }
        guard !starts.isEmpty else { return [:] }
        var out: [String: [SectionRecap]] = [:]
        for (i, item) in order.enumerated() {
            guard let recap = item.recap, !recap.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            if let before, item.position >= before { continue }
            guard let owner = starts.last(where: { $0.index <= i }) else { continue }
            out[owner.row, default: []].append(SectionRecap(position: item.position, text: recap.text, model: recap.model, line: item.line))
        }
        return out
    }

    /// Names whose name (first) or description matches, ignoring case and accents.
    static func filter(_ items: [PublicationWho.Item], query: String) -> [PublicationWho.Item] {
        let q = fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !q.isEmpty else { return items }
        let byName = items.filter { fold($0.name).contains(q) }
        let byText = items.filter { !fold($0.name).contains(q) && fold($0.description ?? "").contains(q) }
        return byName + byText
    }

    private static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// The state of the "Previously On" entry from the last fetch.
    static func previouslyState(_ p: PublicationPreviously?, error: APIError?, loading: Bool) -> AIEntryState {
        if hasContent(p) { return .ready }
        if loading { return .loading }
        if let error { return error.isOffline ? .offline : .failed }
        guard let p else { return .loading }
        return p.before <= 0 ? .nothingRead : .notYet
    }

    /// The state of the "Who's Who" entry from the last fetch.
    static func whoState(_ w: PublicationWho?, error: APIError?, loading: Bool) -> AIEntryState {
        if let w, !(w.items ?? []).isEmpty { return .ready }
        if loading { return .loading }
        if let error { return error.isOffline ? .offline : .failed }
        guard let w else { return .loading }
        return w.upto < 0 ? .nothingRead : .notYet
    }

    /// A saved answer may stand in for the server (offline) only if it was built for this
    /// revision and from no further than the place now asked about, so it can't spoil.
    static func cacheUsable(cachedBoundary: Int, cachedRevision: String, wanted: Int, revision: String) -> Bool {
        cachedRevision == revision && cachedBoundary <= wanted
    }

    /// "First in Part 1". How often they come up is counted in the book's files, which say nothing to a reader.
    static func appearanceLine(_ item: PublicationWho.Item, label: (Int) -> String?) -> String? {
        guard let first = item.firstAppearance else { return nil }
        let name = first.label?.isEmpty == false ? first.label : label(first.position)
        return name.map { "First in \($0)" }
    }
}

enum BookTagLogic {
    static func normalized(_ tag: String) -> String {
        tag.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    static func hasTag(_ book: Publication, _ tag: String) -> Bool {
        let needle = normalized(tag)
        guard !needle.isEmpty else { return false }
        return (book.tags ?? []).contains { normalized($0) == needle }
    }

    /// True when at least one other book in the library carries this tag.
    static func hasOtherBooks(for tag: String, excluding bookId: String, in books: [Publication]) -> Bool {
        books.contains { $0.id != bookId && hasTag($0, tag) }
    }

    /// Books in the library with this tag, sorted by title.
    static func matching(tag: String, in books: [Publication]) -> [Publication] {
        books.filter { hasTag($0, tag) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}
