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
        case .network: return "Can't reach the server. This needs a connection the first time."
        case .unauthorized: return "Unauthorized — check the API key in Settings."
        case .status(409):
            switch kind {
            case .lost: return "There's nothing to explain yet. Read a little further first."
            case .afterword: return "This opens once you've finished the book, so it can't give the ending away."
            case .nextRead: return "There aren't enough unread books in your library to compare yet."
            }
        case .status(403): return "This is turned off in Settings, under Book AI."
        case .status(404): return "Your server doesn't have this yet. Update it and try again."
        case .status(429): return "Too many requests this hour. Try again later."
        case .status(501): return "Your server has no AI set up."
        default: return "The server couldn't write this right now."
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
    enum Match: Equatable {
        case found([PublicationWho.Item])
        /// Nobody by that name in the parts the reader has finished.
        case unknown
        /// More than a name was selected.
        case notAName
    }

    private static let titles: Set<String> = [
        "mr", "mrs", "ms", "miss", "dr", "doctor", "professor", "prof", "sir", "lady", "lord", "captain", "commander",
        "colonel", "general", "major", "sergeant", "lieutenant", "admiral", "king", "queen", "prince", "princess",
        "monsieur", "madame", "mademoiselle", "m", "mme", "mlle", "uncle", "aunt", "the", "a", "an", "and", "of",
    ]

    /// Words compared without case, accents, punctuation or a possessive.
    static func words(_ text: String) -> [String] {
        let plain = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "’", with: "'")
        return plain.split { !($0.isLetter || $0.isNumber || $0 == "'" || $0 == "-") }.compactMap { raw in
            var w = raw.trimmingCharacters(in: CharacterSet(charactersIn: "'-"))
            if w.hasSuffix("'s") { w.removeLast(2) }
            return w.isEmpty ? nil : w
        }
    }

    private static func bare(_ words: [String]) -> [String] {
        let kept = words.filter { !titles.contains($0) }
        return kept.isEmpty ? words : kept
    }

    /// Finds who a selection names: the whole name or another name of theirs first, then a part of
    /// one ("Halloway"), then a name inside a longer selection ("said Wren").
    static func find(_ selection: String, in items: [PublicationWho.Item]) -> Match {
        let all = words(selection)
        guard !all.isEmpty, all.count <= 12 else { return .notAName }
        let wanted = bare(all)
        func names(_ item: PublicationWho.Item) -> [[String]] { ([item.name] + (item.aliases ?? [])).map(words) }

        let exact = items.filter { names($0).contains(all) }
        if !exact.isEmpty { return .found(exact) }
        // "Mrs Halloway" is not the Mr Halloway already met.
        let given = Set(all).intersection(titles)
        let items = items.filter { item in !names(item).contains { titlesConflict(given, Set($0)) } }
        // "Doctor Brandt" is the doctor before it is his sister.
        func titledFirst(_ found: [PublicationWho.Item]) -> [PublicationWho.Item] {
            let titled = found.filter { names($0).contains { !given.isDisjoint(with: Set($0).subtracting(articles)) } }
            return titled + found.filter { !titled.contains($0) }
        }
        let untitled = items.filter { names($0).contains { bare($0) == wanted } }
        if !untitled.isEmpty { return .found(titledFirst(untitled)) }
        let part = items.filter { names($0).contains { Set(wanted).isSubset(of: Set($0)) } }
        if !part.isEmpty { return .found(Array(titledFirst(ranked(part)).prefix(4))) }
        let capitals = capitalised(selection)
        let inside = items.filter { item in
            ([item.name] + (item.aliases ?? [])).contains { name in
                let parts = Set(bare(words(name)))
                guard parts.isSubset(of: Set(wanted)) else { return false }
                // "the rose garden" is not Rose.
                guard parts.intersection(capitalised(name)).isSubset(of: capitals) else { return false }
                // "Anna Jones" is not the Anna already met; "Then Anna" is.
                return parts.count > 1 || !wanted.dropFirst().contains { capitals.contains($0) && !parts.contains($0) }
            }
        }
        // "said Wren", "asked Halloway about the Hall": each capitalised run by itself.
        var hits = ranked(inside)
        for run in capitalisedRuns(selection) where words(run) != all {
            if case .found(let more) = find(run, in: items) { hits += more.filter { !hits.contains($0) } }
        }
        if !hits.isEmpty { return .found(Array(hits.prefix(4))) }
        // "the Brandts": the family.
        if wanted.count == 1, let name = wanted.first, name.count > 3, name.hasSuffix("s"), capitals.contains(name) {
            let family = items.filter { names($0).contains { $0.contains(String(name.dropLast())) } }
            if !family.isEmpty { return .found(Array(ranked(family).prefix(4))) }
        }
        return all.count > 6 ? .notAName : .unknown
    }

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

    private static func capitalisedRuns(_ text: String) -> [String] {
        var runs: [[Substring]] = [[]]
        for piece in text.split(whereSeparator: { $0.isWhitespace }) {
            if piece.first(where: \.isLetter)?.isUppercase == true { runs[runs.count - 1].append(piece) } else { runs.append([]) }
        }
        return runs.filter { !$0.isEmpty }.map { $0.joined(separator: " ") }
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
        case .network: return "Can't reach the server."
        case .status(409): return "Finish or rate a book first, so there's something to go on."
        case .status(404): return "Your server doesn't have this yet. Update it and try again."
        case .status(403): return "Recommendations are turned off in Settings, under Book AI."
        case .status(429): return "Too many new lists this hour. Try again later."
        case .status(501): return "Your server has no AI set up."
        default: return failed
        }
    }

    static let failed = "Couldn't make new recommendations. The list you had is unchanged."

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
