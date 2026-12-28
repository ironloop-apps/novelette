import Foundation

// Portable Foundation-only models and pure rules for the four AI discovery features:
// Find in Book / Search Inside Books, the people's ties, What to Read Next, and Year in Books.

// MARK: - Find in Book / Search Inside Books

/// GET /api/v1/publications/{id}/find?q=&limit= and GET /api/v1/find?q=&limit=.
struct BookFindIndex: Codable, Hashable {
    var indexed: Int
    var total: Int
}

struct BookFindResult: Codable, Hashable {
    var publicationId: String?
    var title: String?
    var position: Int?
    var sectionLabel: String?
    var snippet: String
    var sentence: String?
    var score: Double?
    var match: String?
    var locator: PublicationLocator?
}

/// Going through what was found on the page itself, one after the other, in the order of the list.
struct FindSteps: Equatable {
    var at: Int
    var count: Int

    /// nil where there is nowhere to step to.
    init?(at: Int?, count: Int) {
        guard let at, count > 1, (0..<count).contains(at) else { return nil }
        (self.at, self.count) = (at, count)
    }

    /// The result that way; nil at either end, so it is plain when all of them have been seen.
    func result(_ direction: Int) -> Int? {
        let to = at + (direction < 0 ? -1 : 1)
        return (0..<count).contains(to) ? to : nil
    }

    var title: String { "\(at + 1) of \(count)" }
}

struct BookFindResponse: Codable, Hashable {
    var query: String?
    var mode: String?
    var booksSearched: Int?
    var results: [BookFindResult]?
    var index: BookFindIndex?
}

struct BookFindGroup: Hashable, Identifiable {
    var publicationId: String
    var title: String
    var results: [BookFindResult]

    var id: String { publicationId }
}

enum FindLogic {
    /// Trims whitespace and returns nil when blank.
    static func validate(_ query: String) -> String? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// True when the server reports more sections total than currently indexed.
    static func isIndexBuilding(_ index: BookFindIndex?) -> Bool {
        guard let index, index.total > 0 else { return false }
        return index.indexed < index.total
    }

    /// Groups cross-book results by `publicationId` in order of first appearance.
    static func groupedByBook(_ results: [BookFindResult]) -> [BookFindGroup] {
        var groups: [BookFindGroup] = []
        var indexById: [String: Int] = [:]
        for result in results {
            let pubId = result.publicationId ?? ""
            let title = result.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayTitle = (title?.isEmpty == false ? title : nil) ?? "Untitled"
            if let idx = indexById[pubId] {
                groups[idx].results.append(result)
            } else {
                indexById[pubId] = groups.count
                groups.append(BookFindGroup(publicationId: pubId, title: displayTitle, results: [result]))
            }
        }
        return groups
    }

    /// Finds the range(s) inside `snippet` to emphasise for `sentence` or `highlight`,
    /// tolerating leading/trailing ellipses and differing whitespace.
    static func emphasisRanges(in snippet: String, sentence: String?, highlight: String?) -> [Range<String.Index>] {
        guard !snippet.isEmpty else { return [] }
        let candidates = [sentence, highlight].compactMap { raw -> String? in
            guard let raw else { return nil }
            let cleaned = stripEllipsis(raw)
            return cleaned.isEmpty ? nil : cleaned
        }
        guard !candidates.isEmpty else { return [] }

        let normSnippet = normalizeWithMap(snippet)
        guard !normSnippet.text.isEmpty else { return [] }

        for candidate in candidates {
            let normCandidate = collapseWhitespace(candidate)
            guard !normCandidate.isEmpty else { continue }
            if let range = matchNormalized(normCandidate, in: normSnippet) {
                return [range]
            }
        }

        // If the snippet itself was truncated with an ellipsis, look for a substantial core overlap
        // from the candidate sentence/highlight at an ellipsis edge.
        let trimmedSnippet = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasEdgeEllipsis = trimmedSnippet.hasPrefix("…") || trimmedSnippet.hasPrefix("...")
            || trimmedSnippet.hasSuffix("…") || trimmedSnippet.hasSuffix("...")
        if hasEdgeEllipsis {
            let strippedSnippet = stripEllipsis(trimmedSnippet)
            let normCore = normalizeWithMap(strippedSnippet)
            if !normCore.text.isEmpty {
                for candidate in candidates {
                    let normCandidate = collapseWhitespace(candidate)
                    if normCandidate.contains(normCore.text), normCore.text.count >= 12,
                       let start = normCore.starts.first, let end = normCore.ends.last {
                        return [start..<end]
                    }
                    if let partial = edgeOverlapRange(candidate: normCandidate, in: normSnippet, minLength: 12) {
                        return [partial]
                    }
                }
            }
        }

        return []
    }

    // MARK: Local plain-text fallback

    struct LocalBook {
        var publicationId: String
        var title: String
        var revisionId: String
        var items: [PublicationReadingOrderItem]
        var navigation: [PublicationNavigationItem] = []
        var book: Publication? = nil
        var locator: PublicationLocator? = nil
        var sectionPosition: Int? = nil
    }

    enum LocalReach: Equatable {
        case none
        case upTo(position: Int, maxProgression: Double?)
        case all
    }

    struct LocalSearchOutput: Equatable {
        var results: [BookFindResult]
        var booksSearched: Int
    }

    /// A place is the top of its page, and that page has been seen too: about a page of text more, as
    /// a share of its section (never of a whole book in one file).
    private static func reach(_ progression: Double, in item: PublicationReadingOrderItem) -> Double {
        guard let length = item.resource.textLength, length > 0 else { return min(1, max(0, progression)) }
        return min(1, max(0, progression) + min(0.05, 1200 / Double(length)))
    }

    /// How far a book may be searched on this device without spoiling unread text.
    static func localReach(
        book: Publication?,
        locator: PublicationLocator?,
        sectionPosition: Int?,
        in items: [PublicationReadingOrderItem],
        revisionId: String
    ) -> LocalReach {
        if book?.finished == true { return .all }
        if let locator {
            if let pos = BookActions.position(of: locator, in: items),
               let idx = items.firstIndex(where: { $0.position == pos }) {
                return .upTo(position: pos, maxProgression: reach(locator.progression ?? 0, in: items[idx]))
            }
            if let total = locator.totalProgression, total > 0 {
                let lengths = items.map { max(1, $0.resource.textLength ?? 1) }
                if let found = PlaceLogic.section(at: total, lengths: lengths) {
                    return .upTo(position: items[found.index].position, maxProgression: reach(found.progression, in: items[found.index]))
                }
            }
        }
        if let total = book?.totalProgression, total > 0 {
            let lengths = items.map { max(1, $0.resource.textLength ?? 1) }
            if let found = PlaceLogic.section(at: total, lengths: lengths) {
                return .upTo(position: items[found.index].position, maxProgression: reach(found.progression, in: items[found.index]))
            }
        }
        // Only the section is known, not how far into it.
        if let sectionPosition { return .upTo(position: sectionPosition, maxProgression: 0) }
        return .none
    }

    /// Searches downloaded book content up to each book's read place using plain case/diacritic-insensitive matching.
    static func searchLocal(
        query: String,
        books: [LocalBook],
        singleBook: Bool,
        limit: Int = 20,
        perBookLimit: Int = 5
    ) -> LocalSearchOutput? {
        guard !books.isEmpty, let valid = validate(query) else { return nil }
        let cap = max(1, limit)
        let bookCap = singleBook ? cap : max(1, perBookLimit)
        var allResults: [BookFindResult] = []
        for entry in books {
            guard allResults.count < cap else { break }
            let reach = localReach(
                book: entry.book,
                locator: entry.locator,
                sectionPosition: entry.sectionPosition,
                in: entry.items,
                revisionId: entry.revisionId
            )
            guard reach != .none else { continue }
            let remaining = cap - allResults.count
            let hits = searchBook(
                query: valid,
                book: entry,
                reach: reach,
                limit: min(bookCap, remaining)
            )
            allResults.append(contentsOf: hits)
        }
        return LocalSearchOutput(results: allResults, booksSearched: books.count)
    }

    private static func searchBook(
        query: String,
        book: LocalBook,
        reach: LocalReach,
        limit: Int
    ) -> [BookFindResult] {
        var results: [BookFindResult] = []
        let labels = sectionLabels(navigation: book.navigation, order: book.items)
        for (index, item) in book.items.enumerated() {
            guard results.count < limit else { break }
            let limitProg: Double?
            switch reach {
            case .none:
                return []
            case .all:
                limitProg = nil
            case .upTo(let maxPos, let maxProg):
                if item.position > maxPos { continue }
                limitProg = (item.position == maxPos) ? maxProg : nil
            }
            guard let html = item.resource.contentHtml, !html.isEmpty else { continue }
            let plain = plainText(from: html)
            guard !plain.isEmpty else { continue }

            let totalCount = plain.count
            let searchEnd: String.Index
            if let limitProg, limitProg < 1.0 {
                let offset = min(totalCount, max(0, Int((Double(totalCount) * limitProg).rounded(.up))))
                searchEnd = plain.index(plain.startIndex, offsetBy: offset)
            } else {
                searchEnd = plain.endIndex
            }
            guard plain.startIndex < searchEnd else { continue }

            let label = item.navigationTitle ?? labels[index]
            var cursor = plain.startIndex
            while results.count < limit,
                  let found = plain.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: cursor..<searchEnd) {
                let charOffset = plain.distance(from: plain.startIndex, to: found.lowerBound)
                let progression = totalCount > 0 ? Double(charOffset) / Double(totalCount) : 0
                let matched = String(plain[found])
                let snippet = makeSnippet(in: plain, around: found, upTo: searchEnd)
                let locator = PublicationLocator(
                    revisionId: book.revisionId,
                    resourceId: item.resource.id,
                    href: item.resource.href,
                    progression: progression,
                    highlight: matched
                )
                results.append(BookFindResult(
                    publicationId: book.publicationId,
                    title: book.title,
                    position: item.position,
                    sectionLabel: label,
                    snippet: snippet,
                    sentence: nil,
                    score: nil,
                    match: "plain",
                    locator: locator
                ))
                cursor = found.upperBound
            }
        }
        return results
    }

    /// Extracts plain text from an EPUB XHTML section, preserving word boundaries across block tags.
    static func plainText(from html: String) -> String { paragraphs(from: html).joined(separator: " ") }

    /// The same, paragraph by paragraph; empty ones are left out.
    static func paragraphs(from html: String) -> [String] {
        guard !html.isEmpty else { return [] }
        var stripped = html
        for tag in ["style", "script"] {
            if let regex = try? NSRegularExpression(pattern: "<\(tag)\\b[^>]*>[\\s\\S]*?</\(tag)>", options: [.caseInsensitive]) {
                stripped = regex.stringByReplacingMatches(in: stripped, range: NSRange(stripped.startIndex..., in: stripped), withTemplate: " ")
            }
        }
        let blockTags: Set<String> = [
            "p", "div", "li", "blockquote", "h1", "h2", "h3", "h4", "h5", "h6",
            "tr", "td", "th", "dt", "dd", "section", "article", "header", "footer", "aside", "pre", "br", "hr",
        ]
        var found: [String] = [], out = ""
        func flush() {
            guard !out.isEmpty else { return }
            let text = InlineHTML.collapse(InlineHTML.decodeEntities(out)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { found.append(text) }
            out = ""
        }
        var i = stripped.startIndex
        while i < stripped.endIndex {
            if stripped[i] == "<", let close = stripped[i...].firstIndex(of: ">") {
                let inner = stripped[stripped.index(after: i)..<close].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let name = String(inner.drop { $0 == "/" }.prefix { $0.isLetter || $0.isNumber })
                if blockTags.contains(name) { flush() }
                i = stripped.index(after: close)
            } else {
                out.append(stripped[i])
                i = stripped.index(after: i)
            }
        }
        flush()
        return found
    }

    /// `limit`: how far has been read; the words after a match may already be further on.
    private static func makeSnippet(in text: String, around range: Range<String.Index>, upTo limit: String.Index) -> String {
        let beforeLimit = 60
        let afterLimit = 80
        let distBefore = text.distance(from: text.startIndex, to: range.lowerBound)
        var start = distBefore > beforeLimit ? text.index(range.lowerBound, offsetBy: -beforeLimit) : text.startIndex
        var end = text.index(range.upperBound, offsetBy: afterLimit, limitedBy: limit) ?? limit

        if start > text.startIndex, let space = text[start..<range.lowerBound].firstIndex(of: " "),
           text.distance(from: start, to: space) <= 16 {
            start = text.index(after: space)
        }
        if end < text.endIndex, let space = text[range.upperBound..<end].lastIndex(of: " "),
           text.distance(from: space, to: end) <= 16 {
            end = space
        }
        let prefix = start > text.startIndex ? "…" : ""
        let suffix = end < text.endIndex ? "…" : ""
        return prefix + String(text[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines) + suffix
    }

    private static func sectionLabels(navigation: [PublicationNavigationItem], order: [PublicationReadingOrderItem]) -> [Int: String] {
        var titlesByResource: [String: String] = [:]
        func collect(_ list: [PublicationNavigationItem]) {
            for item in list {
                if let resource = item.resourceId, titlesByResource[resource] == nil {
                    titlesByResource[resource] = item.title
                }
                collect(item.children ?? [])
            }
        }
        collect(navigation)
        var result: [Int: String] = [:]
        var current: String?
        for (index, item) in order.enumerated() {
            if let title = titlesByResource[item.resource.id] { current = title }
            if let current { result[index] = current }
        }
        return result
    }

    private struct NormalizedMap {
        var text: String
        var starts: [String.Index]
        var ends: [String.Index]
    }

    private static func stripEllipsis(_ s: String) -> String {
        var value = s.trimmingCharacters(in: .whitespacesAndNewlines)
        var changed = true
        while changed {
            changed = false
            for token in ["…", "..."] {
                if value.hasPrefix(token) {
                    value = String(value.dropFirst(token.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    changed = true
                }
                if value.hasSuffix(token) {
                    value = String(value.dropLast(token.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    changed = true
                }
            }
        }
        return value
    }

    private static func collapseWhitespace(_ s: String) -> String {
        var out = ""
        var inSpace = false
        for ch in s {
            if ch.isWhitespace {
                if !out.isEmpty && !inSpace {
                    out.append(" ")
                    inSpace = true
                }
            } else {
                out.append(ch)
                inSpace = false
            }
        }
        if out.last == " " { out.removeLast() }
        return out
    }

    private static func normalizeWithMap(_ s: String) -> NormalizedMap {
        var chars: [Character] = []
        var starts: [String.Index] = []
        var ends: [String.Index] = []
        var inSpace = false
        var idx = s.startIndex
        while idx < s.endIndex {
            let next = s.index(after: idx)
            let ch = s[idx]
            if ch.isWhitespace {
                if !chars.isEmpty && !inSpace {
                    chars.append(" ")
                    starts.append(idx)
                    ends.append(next)
                    inSpace = true
                } else if inSpace, !ends.isEmpty {
                    ends[ends.count - 1] = next
                }
            } else {
                chars.append(ch)
                starts.append(idx)
                ends.append(next)
                inSpace = false
            }
            idx = next
        }
        if chars.last == " " {
            chars.removeLast()
            starts.removeLast()
            ends.removeLast()
        }
        return NormalizedMap(text: String(chars), starts: starts, ends: ends)
    }

    private static func matchNormalized(_ needle: String, in haystack: NormalizedMap) -> Range<String.Index>? {
        let optionsList: [String.CompareOptions] = [[], [.caseInsensitive], [.caseInsensitive, .diacriticInsensitive]]
        for options in optionsList {
            if let r = haystack.text.range(of: needle, options: options) {
                let lo = haystack.text.distance(from: haystack.text.startIndex, to: r.lowerBound)
                let hi = haystack.text.distance(from: haystack.text.startIndex, to: r.upperBound)
                if lo < hi, hi <= haystack.starts.count {
                    return haystack.starts[lo]..<haystack.ends[hi - 1]
                }
            }
        }
        return nil
    }

    private static func edgeOverlapRange(candidate: String, in haystack: NormalizedMap, minLength: Int) -> Range<String.Index>? {
        guard candidate.count >= minLength else { return nil }
        // Check longest suffix of candidate matching prefix of core snippet, or prefix of candidate matching suffix.
        let words = candidate.split(separator: " ").map(String.init)
        guard words.count >= 2 else { return nil }
        for count in stride(from: words.count - 1, through: 2, by: -1) {
            let prefix = words.prefix(count).joined(separator: " ")
            if prefix.count >= minLength, let range = matchNormalized(prefix, in: haystack) {
                return range
            }
            let suffix = words.suffix(count).joined(separator: " ")
            if suffix.count >= minLength, let range = matchNormalized(suffix, in: haystack) {
                return range
            }
        }
        return nil
    }
}

// MARK: - Who is what to whom

/// GET /api/v1/publications/{id}/relations.
struct PublicationRelations: Codable, Hashable {
    struct Node: Codable, Hashable {
        var name: String
        var description: String?
        var firstAppearance: PublicationWho.Appearance?
        /// person or group; missing from older servers.
        var kind: String? = nil
    }

    struct Edge: Codable, Hashable {
        var a: String
        var b: String
        var kind: String
        var label: String?
        var directed: Bool?
        var since: PublicationWho.Appearance?
        /// `a` belongs to the group `b`; without it, somebody who works for a group is only hired.
        var member: Bool? = nil
        /// Where the book shows it.
        var place: BookPlace? = nil
        /// How two relatives stand besides being family, where that is worth a word.
        var now: Change? = nil
        /// What really changed between them, oldest first, ending with how they stand now.
        var history: [Change]? = nil
    }

    struct Change: Codable, Hashable {
        var kind: String
        var label: String?
        var position: Int?
        /// It ran from b to a.
        var reversed: Bool? = nil
    }

    var publicationId: String?
    var upto: Int
    var requestedUpto: Int?
    var nodes: [Node]?
    var edges: [Edge]?
}

extension PublicationRelations.Edge {
    /// The newest fields may be missing, or come in another shape than this app knows; the tie
    /// itself still shows.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(a: try c.decode(String.self, forKey: .a), b: try c.decode(String.self, forKey: .b), kind: try c.decode(String.self, forKey: .kind),
                  label: try c.decodeIfPresent(String.self, forKey: .label), directed: try c.decodeIfPresent(Bool.self, forKey: .directed),
                  since: try c.decodeIfPresent(PublicationWho.Appearance.self, forKey: .since),
                  member: try? c.decodeIfPresent(Bool.self, forKey: .member), place: try? c.decodeIfPresent(BookPlace.self, forKey: .place),
                  now: try? c.decodeIfPresent(PublicationRelations.Change.self, forKey: .now),
                  history: try? c.decodeIfPresent([PublicationRelations.Change].self, forKey: .history))
    }
}

enum RelationKind: String, CaseIterable, Hashable, Codable {
    case family
    case romance
    case ally
    case mentor
    case worksFor = "works-for"
    case rival
    case enemy
    case other

    init(raw: String) {
        self = RelationKind(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) ?? .other
    }

    /// Stable display order: family, romance, ally, mentor, works-for, rival, enemy, other.
    var sortOrder: Int {
        switch self {
        case .family: return 0
        case .romance: return 1
        case .ally: return 2
        case .mentor: return 3
        case .worksFor: return 4
        case .rival: return 5
        case .enemy: return 6
        case .other: return 7
        }
    }

    var sectionTitle: String {
        switch self {
        case .family: return "Family"
        case .romance: return "Romance"
        case .ally: return "Allies"
        case .mentor: return "Mentors"
        case .worksFor: return "Works for"
        case .rival: return "Rivals"
        case .enemy: return "Enemies"
        case .other: return "Other"
        }
    }

    var shortLabel: String {
        switch self {
        case .family: return "family"
        case .romance: return "romance"
        case .ally: return "ally"
        case .mentor: return "mentor"
        case .worksFor: return "works for"
        case .rival: return "rival"
        case .enemy: return "enemy"
        case .other: return "other"
        }
    }
}

enum RelationsLogic {
    private static func key(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// The same people under one name each: a tie told of "Holt" is Edwin Holt's, when People
    /// says so. Without this somebody stands on the map twice, each time with half their ties.
    static func canonical(_ relations: PublicationRelations, who: PublicationWho?) -> PublicationRelations {
        var names: [String: String] = [:]
        var shared: Set<String> = []
        for item in who?.items ?? [] {
            for alias in Set((item.aliases ?? []).map(key)) {
                if let other = names[alias], key(other) != key(item.name) { shared.insert(alias) }
                names[alias] = item.name
            }
        }
        // "The captain" of two people is nobody in particular; a name of one's own always counts.
        for alias in shared { names[alias] = nil }
        for item in who?.items ?? [] { names[key(item.name)] = item.name }
        func name(_ n: String) -> String { names[key(n)] ?? n }

        var out = relations
        out.edges = relations.edges?.map { var e = $0; e.a = name(e.a); e.b = name(e.b); return e }
        // Under their own name first: that node describes them best.
        let nodes = relations.nodes ?? []
        var seen: Set<String> = []
        let kept = (nodes.filter { key(name($0.name)) == key($0.name) } + nodes.filter { key(name($0.name)) != key($0.name) })
            .compactMap { node -> PublicationRelations.Node? in
                var node = node
                node.name = name(node.name)
                return seen.insert(key(node.name)).inserted ? node : nil
            }
        if relations.nodes != nil { out.nodes = kept }
        return out
    }
}

/// Points, sizes and boxes for the maps, in doubles: laid out off the main thread and on Linux.
enum MapShape {
    struct Point: Hashable, Sendable {
        var x: Double
        var y: Double
    }

    struct Size: Hashable, Sendable {
        var width: Double
        var height: Double
    }

    struct Rect: Hashable, Sendable {
        var x: Double
        var y: Double
        var width: Double
        var height: Double

        var minX: Double { x }
        var maxX: Double { x + width }
        var minY: Double { y }
        var maxY: Double { y + height }
        var midX: Double { x + width / 2 }
        var midY: Double { y + height / 2 }

        init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }
        init(centre: Point, size: Size) { self.init(x: centre.x - size.width / 2, y: centre.y - size.height / 2, width: size.width, height: size.height) }

        func intersects(_ other: Rect, gap: Double = 0) -> Bool {
            minX < other.maxX + gap && maxX + gap > other.minX && minY < other.maxY + gap && maxY + gap > other.minY
        }
    }
}

// MARK: - What to Read Next

/// GET /api/v1/pick?mood=&limit=8.
struct MoodPickItem: Codable, Hashable, Identifiable {
    var publicationId: String
    var title: String
    var author: String?
    var cover: String?
    var lengthChars: Int?
    var estHours: Double?
    var reason: String?

    var id: String { publicationId }
}

struct MoodPickResponse: Codable, Hashable {
    var mood: String?
    var items: [MoodPickItem]?
    var model: String?
    var pending: Bool?
    var fallback: Bool?
    var limited: Bool?
    var error: String?
}

enum MoodPhase: Equatable {
    case idle
    case loading
    case pending
    case ready
    case limited
    case failed(String)
}

struct MoodState: Equatable {
    var draft: String = ""
    var activeMood: String = ""
    var items: [MoodPickItem] = []
    var model: String?
    var pending: Bool = false
    var fallback: Bool = false
    var limited: Bool = false
    var serverError: String?
    var networkError: String?
    var isLoading: Bool = false

    var shouldPoll: Bool {
        pending && !activeMood.isEmpty && !limited
    }

    var phase: MoodPhase {
        if isLoading && items.isEmpty { return .loading }
        if limited && items.isEmpty { return .limited }
        if let err = networkError ?? serverError, items.isEmpty { return .failed(err) }
        if pending { return .pending }
        if !items.isEmpty { return .ready }
        return .idle
    }

    mutating func beginFetch(mood: String) {
        let isNewMood = mood != activeMood
        activeMood = mood
        draft = mood
        isLoading = true
        networkError = nil
        serverError = nil
        if isNewMood {
            items = []
            model = nil
            pending = false
            fallback = false
            limited = false
        }
    }

    mutating func apply(_ response: MoodPickResponse, for requestedMood: String) {
        guard requestedMood == activeMood else { return }
        isLoading = false
        networkError = nil
        items = response.items ?? []
        model = response.model
        pending = response.pending ?? false
        fallback = response.fallback ?? false
        limited = response.limited ?? false
        serverError = response.error?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? response.error : nil
    }

    mutating func applyFailure(_ message: String, for requestedMood: String) {
        guard requestedMood == activeMood else { return }
        isLoading = false
        if items.isEmpty {
            networkError = message
            pending = false
        }
    }
}

/// What to Read Next, in one sheet: the comparison, the same for a mood, and the shelf's picks.
enum NextReadLogic {
    enum Content: Equatable {
        /// The verdict and the books compared.
        case compared
        /// The books for the mood chosen.
        case mood
        /// Only moods are on: one has to be chosen first.
        case choose
    }

    static func content(compares: Bool, moods: Bool, mood: String) -> Content {
        if moods, !mood.isEmpty { return .mood }
        return compares ? .compared : .choose
    }

    /// The shelf's picks without the books compared as the sheet opened.
    static func others(_ shelf: [BookRecommendation], compared: [BookBrief.Pick]) -> [BookRecommendation] {
        let shown = Set(compared.map(\.publicationId))
        return shelf.filter { !shown.contains($0.publicationId) }
    }
}

enum MoodLogic {
    /// The mood in the reader's own words, where one is chosen that isn't on a chip.
    static func own(_ mood: String) -> String? { mood.isEmpty || presets.contains(mood) ? nil : mood }

    static let presets: [String] = [
        "Something short for the weekend",
        "Dark and tense",
        "Light and funny",
        "A clever mystery",
        "Big ideas, big scale",
        "Cosy and warm",
    ]

    static func validate(_ mood: String) -> String? {
        let trimmed = mood.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Formats estimated reading hours as "about 3 hours", "about 1 hour", or "under an hour".
    static func hoursText(_ hours: Double?) -> String? {
        guard let hours, hours.isFinite, hours > 0 else { return nil }
        if hours < 0.75 { return "under an hour" }
        let rounded = Int(hours.rounded())
        if rounded <= 1 { return "about 1 hour" }
        return "about \(rounded) hours"
    }
}

// MARK: - Year in Books (Wrapped)

/// GET /api/v1/wrapped?year=YYYY&scope=books.
struct WrappedBook: Codable, Hashable, Identifiable {
    var publicationId: String
    var title: String
    var author: String?
    var cover: String?
    var startedAt: String?
    var finishedAt: String?
    var rating: Double?
    var chars: Int?
    var pages: Int?

    var id: String { publicationId }
}

struct WrappedResponse: Codable, Hashable {
    struct Period: Codable, Hashable {
        var key: String?
        var kind: String?
        var from: String?
        var to: String?
    }

    struct VolumeStats: Codable, Hashable {
        var chars: Int?
        var pages: Int?
        var pagesEstimated: Bool?
    }

    struct Streak: Codable, Hashable {
        var days: Int?
        var from: String?
        var to: String?
    }

    struct BusiestMonth: Codable, Hashable {
        var month: String?
        var readingDays: Int?
        var booksFinished: Int?
    }

    struct RankedCount: Codable, Hashable {
        var name: String
        var count: Int?
    }

    struct Summary: Codable, Hashable {
        var status: String?
        var text: String?
    }

    var period: Period?
    var booksFinished: [WrappedBook]?
    var booksStarted: [WrappedBook]?
    var pagesOrChars: VolumeStats?
    var hoursRead: Double?
    var readingDays: Int?
    var longestStreak: Streak?
    var busiestMonth: BusiestMonth?
    var topGenres: [RankedCount]?
    var topAuthors: [RankedCount]?
    var longestBook: WrappedBook?
    var fastestFinish: WrappedBook?
    var topRated: [WrappedBook]?
    var summary: Summary?
}

enum WrappedLogic {
    private static let decimalFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        // Not en_US_POSIX: on Apple platforms it leaves the thousands separators out.
        f.locale = Locale(identifier: "en_US")
        return f
    }()

    static func formatInt(_ value: Int) -> String {
        decimalFormatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    static func hasFinishedBooks(_ wrapped: WrappedResponse?) -> Bool {
        !(wrapped?.booksFinished ?? []).isEmpty
    }

    /// How many years back the stepper looks for one with finished books: the server lists no years,
    /// so each is asked for.
    static let yearsLookedBack = 8

    /// The nearest year before `year` known to have finished books.
    static func earlierYear(before year: Int, in cache: [Int: WrappedResponse]) -> Int? {
        cache.filter { $0.key < year && hasFinishedBooks($0.value) }.keys.max()
    }

    static func hoursText(_ hours: Double?) -> String? {
        guard let hours, hours.isFinite, hours > 0 else { return nil }
        if hours < 1 {
            let mins = max(1, Int((hours * 60).rounded()))
            return "\(mins) min"
        }
        if hours >= 10 || hours == hours.rounded() {
            let whole = Int(hours.rounded())
            return whole == 1 ? "1 hr" : "\(formatInt(whole)) hrs"
        }
        return String(format: "%.1f hrs", hours)
    }

    static func daysText(_ days: Int?) -> String? {
        guard let days, days > 0 else { return nil }
        return days == 1 ? "1 day" : "\(formatInt(days)) days"
    }

    static func pagesStat(_ stats: WrappedResponse.VolumeStats?) -> (value: String, label: String)? {
        if let pages = stats?.pages, pages > 0 {
            let formatted = formatInt(pages)
            if stats?.pagesEstimated == true {
                return ("~\(formatted)", "Est. Pages")
            }
            return (formatted, "Pages")
        }
        if let chars = stats?.chars, chars > 0 {
            if chars >= 10_000 {
                return ("\(formatInt(Int((Double(chars) / 1000.0).rounded())))k", "Characters")
            }
            return (formatInt(chars), "Characters")
        }
        return nil
    }

    static func longestSubtitle(_ book: WrappedBook) -> String? {
        var parts: [String] = []
        if let author = book.author, !author.isEmpty { parts.append(author) }
        if let pages = book.pages, pages > 0 {
            parts.append("\(formatInt(pages)) pages")
        } else if let chars = book.chars, chars > 0 {
            parts.append("\(formatInt(chars)) chars")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func fastestSubtitle(_ book: WrappedBook) -> String? {
        var parts: [String] = []
        if let author = book.author, !author.isEmpty { parts.append(author) }
        if let start = RecapLogic.date(book.startedAt), let end = RecapLogic.date(book.finishedAt), end >= start {
            let interval = end.timeIntervalSince(start)
            let days = Int(interval / 86_400)
            if days >= 1 {
                parts.append(days == 1 ? "1 day" : "\(days) days")
            } else {
                let hours = max(1, Int((interval / 3600).rounded()))
                parts.append(hours == 1 ? "1 hour" : "\(hours) hours")
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func monthName(_ key: String?) -> String? {
        guard let key = key?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return nil }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM"
        guard let date = parser.date(from: key) else { return key }
        let out = DateFormatter()
        out.locale = Locale(identifier: "en_US_POSIX")
        out.dateFormat = "MMMM"
        return out.string(from: date)
    }

    /// "10–18 Aug", "28 Aug – 3 Sep", from the server's yyyy-MM-dd days.
    static func dayRange(from: String?, to: String?) -> String? {
        let read = DateFormatter()
        read.locale = Locale(identifier: "en_US_POSIX")
        read.timeZone = TimeZone(identifier: "UTC")
        read.dateFormat = "yyyy-MM-dd"
        func text(_ date: Date, _ format: String) -> String {
            let out = DateFormatter()
            out.locale = read.locale
            out.timeZone = read.timeZone
            out.dateFormat = format
            return out.string(from: date)
        }
        guard let from, let first = read.date(from: from) else { return nil }
        guard let to, let last = read.date(from: to), last > first else { return text(first, "d MMM") }
        if text(first, "MMM yyyy") == text(last, "MMM yyyy") { return "\(text(first, "d"))–\(text(last, "d MMM"))" }
        return "\(text(first, "d MMM")) – \(text(last, "d MMM"))"
    }

    enum SummaryDisplay: Equatable {
        case done(String)
        case pending
        case hidden
    }

    static func summaryDisplay(_ summary: WrappedResponse.Summary?) -> SummaryDisplay {
        guard let summary else { return .hidden }
        // The text decides, whatever word the server uses for "finished" ("ready" today).
        if let text = summary.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            return .done(text)
        }
        let status = summary.status?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if status == "pending" || status == "queued" || status == "running" {
            return .pending
        }
        return .hidden
    }
}
