import Foundation

// The texts a reader asks for with one tap: "I'm Lost" (the scene they are in), "After the Last
// Page" (the ending of a finished book) and "What to Read Next" (their unread books, compared).
// The server writes them and holds the spoiler rules; here are their shapes and wording.

/// POST …/lost, …/afterword and /recommendations/next, then GET /briefs/{id} until it is written.
struct BookBrief: Codable, Hashable, Identifiable {
    struct Part: Codable, Hashable {
        var title: String
        var text: String
    }

    struct Pick: Codable, Hashable, Identifiable {
        var publicationId: String
        var title: String
        var author: String?
        var cover: String?
        var estHours: Double?
        var why: String
        var caution: String?
        var id: String { publicationId }
    }

    var id: String
    var kind: String
    var publicationId: String?
    var status: String
    var parts: [Part]?
    var books: [Pick]?
    var model: String?
    var error: String?
    var createdAt: String?
    var answeredAt: String?

    var isDone: Bool { status.lowercased() == "done" }
}

enum BriefKind: String {
    case lost, afterword, nextRead

    /// Its name in the server's messages and pushes.
    var serverName: String { self == .nextRead ? "next_read" : rawValue }

    var title: String {
        switch self {
        case .lost: return "I'm Lost"
        case .afterword: return "After the Last Page"
        case .nextRead: return "What to Read Next"
        }
    }

    var working: String {
        switch self {
        case .lost: return "Reading back over the last pages…"
        case .afterword: return "Looking back over the whole book…"
        case .nextRead: return "Comparing the books you haven't read…"
        }
    }

    /// Under the text: what it was made from.
    var basis: String {
        switch self {
        case .lost: return "Only from what you've read, up to this page. AI can make mistakes."
        case .afterword: return "Only about this book. AI can make mistakes."
        case .nextRead: return "From the books you've finished, rated and dropped. AI can make mistakes."
        }
    }
}

enum BriefLogic {
    /// A paragraph, or a line of a list with the name it opens with, if any.
    enum Line: Equatable {
        case paragraph(String)
        case item(lead: String?, text: String)
    }

    static func lines(_ text: String) -> [Line] {
        text.split(whereSeparator: \.isNewline).compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { return nil }
            guard let mark = line.first, "-•*".contains(mark), line.dropFirst().first == " " else { return .paragraph(line) }
            let body = line.dropFirst().trimmingCharacters(in: .whitespaces)
            // "Wren: a mapmaker" leads with the name; a colon deep in a sentence is only a colon.
            if let colon = body.firstIndex(of: ":"), body.distance(from: body.startIndex, to: colon) <= 40 {
                let rest = body[body.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty { return .item(lead: String(body[..<colon]), text: rest) }
            }
            return .item(lead: nil, text: body)
        }
    }

    static func attribution(_ brief: BookBrief) -> String {
        RecapLogic.modelName(brief.model).map { "Written by AI · \($0)" } ?? "Written by AI"
    }

    /// Why there is no text, in the reader's words.
    static func message(for error: APIError, kind: BriefKind) -> String {
        switch error {
        case .network: return "Can't connect right now. This needs a connection the first time."
        case .unauthorized: return "Unauthorized — check the API key in Settings."
        case .status(409):
            switch kind {
            case .lost: return "There's nothing to explain yet. Read a little further first."
            case .afterword: return "This opens once you've finished the book, so it can't give the ending away."
            case .nextRead: return "There aren't enough unread books in your library to compare yet."
            }
        case .status(403): return "This is turned off in Settings, under Book AI."
        case .status(404): return "This isn't available yet."
        case .status(429): return "Too many requests this hour. Try again later."
        case .status(501): return "Book AI isn't set up yet."
        default: return "Couldn't write this right now."
        }
    }

    /// "About 5 hours", or nil when the server couldn't tell.
    static func readingTime(_ hours: Double?) -> String? {
        guard let hours, hours > 0 else { return nil }
        if hours < 1.25 { return "About an hour" }
        return "About \(Int(hours.rounded())) hours"
    }
}

// MARK: Who is this?

enum WhoLogic {
    /// For a name that isn't in the list: names are gathered from finished chapters only.
    static func notMet(_ selection: String) -> String {
        "“\(selection.trimmingCharacters(in: .whitespacesAndNewlines))” isn't among the people of the chapters you've finished. Someone new in the chapter you're reading is added overnight, once you've finished it."
    }

    /// The same question for Ask the Book, which knows the chapter being read up to this page.
    static func question(_ selection: String) -> String {
        "Who is \(selection.trimmingCharacters(in: .whitespacesAndNewlines))?"
    }

    /// True when the selected words look like a name (start with a capital and are not simply
    /// the start of a sentence followed by small words), so "Who Is This?" can lead the menu.
    static func looksLikeName(_ selection: String) -> Bool {
        let trimmed = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isNewline) else { return false }
        let tokens = trimmed.split(whereSeparator: \.isWhitespace)
        guard (1...6).contains(tokens.count) else { return false }
        func startsWithCapital(_ token: Substring) -> Bool {
            token.first(where: \.isLetter)?.isUppercase == true
        }
        guard startsWithCapital(tokens[0]) else { return false }
        let firstLower = words(String(tokens[0]))
        if tokens.count == 1 {
            guard let word = firstLower.first, word.count > 1 || tokens[0].count > 1 else { return false }
            return !nonNameSingleWords.contains(word)
        }
        // Multi-word: reject sentence starts followed only by small words, or clauses with non-connector small words.
        var hasSecondCapital = false
        for token in tokens.dropFirst() {
            if startsWithCapital(token) {
                hasSecondCapital = true
            } else {
                let lowered = words(String(token))
                guard lowered.count == 1, nameConnectors.contains(lowered[0]) else { return false }
            }
        }
        return hasSecondCapital
    }

    private static let nonNameSingleWords: Set<String> = [
        "the", "a", "an", "and", "or", "but", "nor", "so", "yet", "for", "of", "in", "on", "at", "to", "by",
        "if", "as", "when", "then", "while", "where", "why", "how", "what", "who", "whom", "whose", "which",
        "i", "he", "she", "it", "we", "you", "they", "his", "her", "its", "our", "your", "their",
        "this", "that", "these", "those", "there", "here", "not", "no", "yes",
    ]

    private static let nameConnectors: Set<String> = [
        "the", "of", "and", "de", "da", "di", "du", "del", "la", "le", "van", "von", "der", "den",
    ]

    enum Match: Equatable {
        case found([PublicationWho.Item])
        /// Nobody by that name in the parts the reader has finished.
        case unknown
        /// More than a name was selected.
        case notAName
    }

    private static let titles: Set<String> = [
        "mr", "mister", "mrs", "ms", "miss", "dr", "doctor", "professor", "prof", "sir", "lady", "lord", "captain", "capt", "commander",
        "colonel", "general", "major", "sergeant", "lieutenant", "admiral", "king", "queen", "prince", "princess",
        "monsieur", "madame", "mademoiselle", "m", "mme", "mlle", "uncle", "aunt", "the", "a", "an", "and", "of",
    ]

    private static let shortTitles = ["dr": "doctor", "prof": "professor", "capt": "captain", "mister": "mr"]

    /// Words compared without case, accents, punctuation or a possessive, and titles in one spelling.
    static func words(_ text: String) -> [String] {
        let plain = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "’", with: "'")
        return plain.split { !($0.isLetter || $0.isNumber || $0 == "'" || $0 == "-") }.compactMap { raw in
            var w = raw.trimmingCharacters(in: CharacterSet(charactersIn: "'-"))
            if w.hasSuffix("'s") { w.removeLast(2) }
            return w.isEmpty ? nil : shortTitles[w] ?? w
        }
    }

    /// "M. Poirot" is Monsieur, "Mary M. Smith" is an initial.
    private static func isTitle(_ words: [String], _ i: Int) -> Bool {
        titles.contains(words[i]) && (words[i] != "m" || (i == 0 && words.count > 1))
    }

    private static func bare(_ words: [String]) -> [String] {
        let kept = words.indices.filter { !isTitle(words, $0) }.map { words[$0] }
        return kept.isEmpty ? words : kept
    }

    private static func titlesIn(_ words: [String]) -> Set<String> {
        Set(words.indices.filter { isTitle(words, $0) }.map { words[$0] })
    }

    /// Finds who a selection names: the whole name or another name of theirs first, then a part of
    /// one ("Halloway"), then a name inside a longer selection ("said Wren").
    static func find(_ selection: String, in items: [PublicationWho.Item]) -> Match {
        let all = words(selection)
        guard !all.isEmpty, all.count <= 12 else { return .notAName }
        func names(_ item: PublicationWho.Item) -> [[String]] { ([item.name] + (item.aliases ?? [])).map(words) }

        let exact = items.filter { names($0).contains(all) }
        if !exact.isEmpty { return .found(exact) }
        // A bare title or article ("The" from "The harbour master") never names someone on its own.
        let wanted = all.indices.filter { !isTitle(all, $0) }.map { all[$0] }
        guard !wanted.isEmpty else { return .unknown }
        // "Mrs Halloway" is not the Mr Halloway already met.
        // Someone who has been both, "Prince Hal" and "King Henry", is still the Prince Henry.
        let given = titlesIn(all)
        let items = items.filter { item in
            let theirs = names(item).map(titlesIn)
            return !theirs.contains { titlesConflict(given, $0) }
                || theirs.contains { !given.isDisjoint(with: $0.subtracting(articles)) }
        }
        // "Doctor Brandt" is the doctor before it is his sister.
        func titledFirst(_ found: [PublicationWho.Item]) -> [PublicationWho.Item] {
            let titled = found.filter { names($0).contains { !given.isDisjoint(with: titlesIn($0).subtracting(articles)) } }
            return titled + found.filter { !titled.contains($0) }
        }
        let untitled = items.filter { names($0).contains { bare($0) == wanted } }
        if !untitled.isEmpty { return .found(titledFirst(untitled)) }
        let part = items.filter { names($0).contains { Set(wanted).isSubset(of: Set($0)) } }
        if !part.isEmpty { return .found(Array(titledFirst(ranked(part)).prefix(4))) }
        let capitals = capitalised(selection), runs = capitalisedRuns(selection)
        let inside = items.filter { item in
            ([item.name] + (item.aliases ?? [])).contains { name in
                let parts = Set(bare(words(name)))
                guard parts.isSubset(of: Set(wanted)) else { return false }
                // "the rose garden" is not Rose.
                guard parts.intersection(capitalised(name)).isSubset(of: capitals) else { return false }
                guard parts.count == 1, let only = parts.first, capitalised(name).contains(only) else { return true }
                return runs.contains { run in mayBe(item, called: only, in: words(run), others: items.filter { $0 != item }) }
            }
        }
        // "said Wren", "asked Halloway about the Hall": each capitalised run by itself.
        var hits = ranked(inside)
        for run in runs where words(run) != all {
            if case .found(let more) = find(run, in: items) { hits += more.filter { !hits.contains($0) } }
        }
        if !hits.isEmpty { return .found(Array(hits.prefix(4))) }
        // "the Brandts": the family. Without "the" only from a surname: "Lucas" is not Luca.
        if wanted.count == 1, let name = wanted.first, name.count > 3, name.hasSuffix("s"), capitals.contains(name) {
            let stem = String(name.dropLast())
            let family = items.filter { names($0).contains { all.contains("the") ? $0.contains(stem) : $0.count > 1 && $0.last == stem } }
            if !family.isEmpty { return .found(Array(ranked(family).prefix(4))) }
        }
        return all.count > 6 ? .notAName : .unknown
    }

    /// Whether someone known here by one name can be the fuller name selected: "Lena" for "Lena
    /// Brandt". Not when their other names or description give a different surname or first name,
    /// nor when somebody else goes by the first name alone ("Anna Marlow" is Anna, not Mr Marlow;
    /// "Lin Feng" is still Feng beside a Lin Mei).
    private static func mayBe(_ item: PublicationWho.Item, called name: String, in run: [String], others: [PublicationWho.Item]) -> Bool {
        guard let at = run.firstIndex(of: name) else { return false }
        func meant(_ i: Int) -> Bool { !isTitle(run, i) && run[i].count > 1 && !openers.contains(run[i]) }
        let before = run.indices.last { $0 < at && meant($0) }.map { run[$0] }
        let after = run.indices.first { $0 > at && meant($0) }.map { run[$0] }
        let own = [item.name] + (item.aliases ?? [])
        // Their full names: "Émile Brandt", not "the old sailor".
        let full = own.map { text in bare(words(text)).filter(capitalised(text).contains) }.filter { $0.count > 1 }
        let described = capitalisedRuns(item.description ?? "").map(words)
        if let after, !full.contains(where: { $0.contains(after) }) {
            let surnames = described.compactMap { run -> String? in
                guard let i = run.firstIndex(of: name), i + 1 < run.count else { return nil }
                return run[i + 1]
            }
            guard surnames.contains(after) || (surnames.isEmpty && full.isEmpty) else { return false }
        }
        if let before, !full.contains(where: { $0.contains(before) }) {
            guard full.isEmpty, !others.contains(where: { other in
                ([other.name] + (other.aliases ?? [])).contains { bare(words($0)) == [before] }
            }) else { return false }
        }
        return true
    }

    /// Words with a capital only because a sentence starts there, or that go before any name.
    private static let openers: Set<String> = [
        "then", "but", "when", "said", "asked", "if", "as", "so", "now", "yet", "while", "after", "before", "where", "why", "how",
        "what", "who", "it", "he", "she", "they", "his", "her", "their", "this", "that", "there", "here", "not", "no", "yes", "oh",
        "with", "for", "from", "to", "in", "on", "at", "by", "or", "nor", "like", "only", "even", "still", "perhaps", "poor", "old",
        "young", "dear", "little", "good", "is", "was", "did", "had", "has", "does", "will", "would", "could", "once", "until",
    ]

    private static let articles: Set<String> = ["the", "a", "an", "and", "of"]
    private static let men: Set<String> = ["mr", "sir", "lord", "king", "prince", "monsieur", "m", "uncle"]
    private static let women: Set<String> = ["mrs", "ms", "miss", "lady", "queen", "princess", "madame", "mademoiselle", "mme", "mlle", "aunt"]
    private static let royals: Set<String> = ["king", "queen", "prince", "princess"]

    /// Titles that can't both be the same person's: Mr and Mrs, King and Prince.
    private static func titlesConflict(_ a: Set<String>, _ b: Set<String>) -> Bool {
        if !a.isDisjoint(with: men), !b.isDisjoint(with: women), a.isDisjoint(with: women), b.isDisjoint(with: men) { return true }
        if !a.isDisjoint(with: women), !b.isDisjoint(with: men), a.isDisjoint(with: men), b.isDisjoint(with: women) { return true }
        let mine = a.intersection(royals), theirs = b.intersection(royals)
        return !mine.isEmpty && !theirs.isEmpty && mine.isDisjoint(with: theirs)
    }

    /// The words written with a capital, folded like `words`.
    private static func capitalised(_ text: String) -> Set<String> {
        Set(text.split(whereSeparator: { $0.isWhitespace }).filter { $0.first(where: \.isLetter)?.isUppercase == true }
            .flatMap { words(String($0)) })
    }

    private static func ranked(_ items: [PublicationWho.Item]) -> [PublicationWho.Item] {
        items.enumerated().sorted { ($0.element.mentions ?? 0, -$0.offset) > ($1.element.mentions ?? 0, -$1.offset) }.map(\.element)
    }

    /// "Lena. She", "Lena, Mark" and "Lena's Hall" each name Lena alone; "Dr. Brandt" and "J. Brandt" go on.
    private static func endsName(_ piece: Substring) -> Bool {
        let text = piece.replacingOccurrences(of: "’", with: "'").lowercased()
        if text.hasSuffix("'s") { return true }
        guard let last = text.last, !last.isLetter, !last.isNumber else { return false }
        let letters = text.filter(\.isLetter)
        let abbreviated = last == "." && (letters.count == 1 || titles.contains(letters) || letters == "st" || text.dropLast().contains("."))
        return !abbreviated
    }

    private static func capitalisedRuns(_ text: String) -> [String] {
        var runs: [[Substring]] = [[]]
        for piece in text.split(whereSeparator: { $0.isWhitespace }) {
            if piece.first(where: \.isLetter)?.isUppercase == true { runs[runs.count - 1].append(piece) } else { runs.append([]) }
            if endsName(piece) { runs.append([]) }
        }
        return runs.filter { !$0.isEmpty }.map { $0.joined(separator: " ") }
    }

    private struct TaggedWord {
        var word: String
        var capital: Bool
    }

    private static func taggedWords(_ text: String) -> [TaggedWord] {
        text.split { !($0.isLetter || $0.isNumber || $0 == "'" || $0 == "’" || $0 == "-") }.compactMap { raw in
            let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "'-’"))
            guard !trimmed.isEmpty else { return nil }
            let capital = trimmed.first(where: \.isLetter)?.isUppercase == true
            var w = String(trimmed)
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .replacingOccurrences(of: "’", with: "'")
            if w.hasSuffix("'s") { w.removeLast(2) }
            guard !w.isEmpty else { return nil }
            return TaggedWord(word: shortTitles[w] ?? w, capital: capital)
        }
    }

    /// Glossary people named in `text`, strictly up to `upto` (by first appearance), ordered by
    /// first mention in `text`. Used for Explain (while waiting) and Timeline (person filter).
    static func mentioned(in text: String, from items: [PublicationWho.Item], upto: Int? = nil, includeGroups: Bool = false) -> [PublicationWho.Item] {
        let haystack = taggedWords(text)
        guard !haystack.isEmpty, !items.isEmpty else { return [] }

        var matched: [(item: PublicationWho.Item, at: Int, mentions: Int, order: Int)] = []
        for (order, item) in items.enumerated() {
            if let upto, let first = item.firstAppearance?.position, first > upto { continue }
            if let kind = item.kind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !kind.isEmpty {
                let allowed = includeGroups ? (kind == "person" || kind == "group") : kind == "person"
                guard allowed else { continue }
            }
            let isGroup = item.kind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "group"
            let forms = [item.name] + (item.aliases ?? [])
            var earliest: Int?

            for form in forms {
                let needle = taggedWords(form)
                guard !needle.isEmpty else { continue }
                if needle.count <= haystack.count {
                    for i in 0...(haystack.count - needle.count) {
                        var matches = true
                        for j in 0..<needle.count {
                            if haystack[i + j].word != needle[j].word { matches = false; break }
                            if needle.count == 1 && needle[j].capital && !haystack[i + j].capital { matches = false; break }
                        }
                        if matches {
                            if needle.count == 1 && (titles.contains(needle[0].word) || openers.contains(needle[0].word)) {
                                continue
                            }
                            earliest = min(earliest ?? i, i)
                            break
                        }
                    }
                }
                // For multi-word person names ("Wren Halloway"), also match a capitalized name part ("Wren").
                if earliest == nil, !isGroup, needle.count >= 2 {
                    let parts = needle.filter { $0.capital && $0.word.count >= 2 && !titles.contains($0.word) && !openers.contains($0.word) }
                    for (i, tok) in haystack.enumerated() where tok.capital && parts.contains(where: { $0.word == tok.word }) {
                        earliest = min(earliest ?? i, i)
                        break
                    }
                }
            }
            if let at = earliest {
                matched.append((item, at, item.mentions ?? 0, order))
            }
        }
        return matched.sorted {
            if $0.at != $1.at { return $0.at < $1.at }
            if $0.mentions != $1.mentions { return $0.mentions > $1.mentions }
            return $0.order < $1.order
        }.map(\.item)
    }
}

// MARK: New recommendations

/// GET and POST /recommendations/refresh.
struct RecommendationsRefresh: Codable, Hashable {
    var state: String
    var error: String?
    var askedAt: String?
    var updatedAt: String?
    var model: String?

    var isWorking: Bool { state == "queued" || state == "running" }
    var failed: Bool { state == "failed" }
}

enum RefreshLogic {
    static func message(for error: APIError) -> String {
        switch error {
        case .network: return "Can't connect right now."
        case .status(409): return "Finish or rate a book first, so there's something to go on."
        case .status(404): return "New Picks aren't available yet."
        case .status(403): return "Recommendations are turned off in Settings, under Book AI."
        case .status(429): return "Too many new lists this hour. Try again later."
        case .status(501): return "Book AI isn't set up yet."
        default: return failed
        }
    }

    static let failed = "Couldn't make new picks. The list you had is unchanged."

    /// "Updated just now", "Updated 3 hours ago", "Updated yesterday", then the date.
    static func updated(_ stamp: String?, now: Date = Date()) -> String? {
        guard let date = RecapLogic.date(stamp) else { return nil }
        let seconds = now.timeIntervalSince(date)
        func count(_ n: Int, _ unit: String) -> String { "Updated \(n) \(unit)\(n == 1 ? "" : "s") ago" }
        switch seconds {
        case ..<90: return "Updated just now"
        case ..<3600: return count(Int(seconds / 60), "minute")
        case ..<86_400: return count(Int(seconds / 3600), "hour")
        case ..<(14 * 86_400): return count(Int(seconds / 86_400), "day")
        default:
            let f = DateFormatter()
            f.dateStyle = .medium
            f.timeStyle = .none
            return "Updated \(f.string(from: date))"
        }
    }
}
