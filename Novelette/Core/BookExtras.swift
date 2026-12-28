import Foundation

// The server's second set of AI book tools (WNA): a series' "story so far", word-bank
// enrichment, the two recommendation shelves, and "Get it" for a book not in the library.
// Wire shapes first, then the app's rules for them, kept here so they are unit tested.

// MARK: Series "story so far"

/// GET /publications/{id}/series-recap. Only ever the EARLIER volumes, never the book itself.
struct SeriesRecap: Codable, Hashable {
    struct Series: Codable, Hashable {
        var key: String?
        var title: String
        var volume: Double?
    }

    struct Volume: Codable, Hashable {
        var publicationId: String?
        var title: String
        var author: String?
        var volume: Double?
        /// "full" or "read-so-far" (the reader stopped partway, so only that much is told).
        var coverage: String?
        /// "ready" or "pending"; "listed" for one only known to be there (SeriesLogic.joined).
        var status: String?
        var recap: String?
        var model: String?
        var generatedAt: String?

        var isReady: Bool { status == "ready" && !(recap ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var partial: Bool { coverage == "read-so-far" }
        var isListed: Bool { status == "listed" }
    }

    struct StorySoFar: Codable, Hashable {
        var text: String
        var model: String?
        var generatedAt: String?
    }

    var publicationId: String?
    var series: Series?
    var available: Bool
    var items: [Volume]?
    var storySoFar: StorySoFar?
}

enum SeriesState: Equatable {
    /// Not a later volume, or no earlier volume in the library: show nothing.
    case none
    /// Earlier volumes are in the library, with nothing to tell of them.
    case listed
    /// Earlier volumes exist but nothing has been written yet.
    case pending
    case ready
}

enum SeriesLogic {
    static func state(_ r: SeriesRecap?) -> SeriesState {
        guard let r, r.available, !(r.items ?? []).isEmpty else { return .none }
        if hasStory(r) || (r.items ?? []).contains(where: \.isReady) { return .ready }
        return (r.items ?? []).allSatisfy(\.isListed) ? .listed : .pending
    }

    /// The recaps with the volumes nothing is told of, as the page of an unopened book knows them:
    /// one list of what came before.
    static func joined(_ r: SeriesRecap?, _ before: BookBefore?) -> SeriesRecap? {
        guard let before, let earlier = before.earlier, !earlier.isEmpty else { return r }
        let told = r.flatMap { $0.available ? $0.items : nil } ?? []
        let known = Set(told.compactMap(\.publicationId))
        let rest = earlier.filter { !known.contains($0.publicationId) }
        guard !rest.isEmpty else { return r }
        var out = r ?? SeriesRecap(available: true)
        out.available = true
        if out.series == nil, let title = before.seriesTitle { out.series = .init(title: title, volume: before.seriesPosition) }
        let all = told + rest.map { SeriesRecap.Volume(publicationId: $0.publicationId, title: $0.title, volume: $0.position,
                                                       coverage: $0.finished == true ? "full" : nil, status: "listed") }
        out.items = all.enumerated().sorted { a, b in
            let (x, y) = (a.element.volume ?? .infinity, b.element.volume ?? .infinity)
            return x == y ? a.offset < b.offset : x < y
        }.map(\.element)
        return out
    }

    static func hasStory(_ r: SeriesRecap) -> Bool {
        !(r.storySoFar?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// "1", "2.5": volumes are whole for nearly every series.
    static func volumeLabel(_ v: Double?) -> String? {
        guard let v else { return nil }
        return v == v.rounded() ? String(Int(v)) : String(format: "%g", v)
    }

    /// "Book 2 of The Lighthouse Years".
    static func placement(_ r: SeriesRecap) -> String? {
        guard let series = r.series else { return nil }
        if let n = volumeLabel(series.volume) { return "Book \(n) of \(series.title)" }
        return series.title
    }

    /// "Books 1–2" / "Book 1": the earlier volumes the recap covers.
    static func covered(_ r: SeriesRecap) -> String? {
        let numbers = (r.items ?? []).compactMap { volumeLabel($0.volume) }
        guard let first = numbers.first, let last = numbers.last else { return nil }
        return numbers.count == 1 ? "Book \(first)" : "Books \(first)–\(last)"
    }

    /// On opening a book: offer the story so far when this book has nothing of its own to recap
    /// yet (never read, or "previously on" has nothing) and the earlier books have something.
    static func shouldOffer(_ r: SeriesRecap?, neverRead: Bool, returning: Bool, previouslyHasContent: Bool) -> Bool {
        guard state(r) == .ready, !previouslyHasContent else { return false }
        return neverRead || returning
    }
}

// MARK: Word bank

/// One word sent to the server to be explained (POST /wordbank/words). Passages never are.
struct SyncWord: Codable, Hashable {
    var id: String
    var kind: String = "word"
    var word: String
    var lemma: String?
    var sentence: String
    var publicationId: String?
    var resourceId: String?
    var progression: Double?
    var createdAt: String?
}

struct WordEnrichment: Codable, Hashable {
    var meaning: String?
    var sense: String?
    var example: String?
    var hook: String?
    var model: String?
    var generatedAt: String?

    var isEmpty: Bool { [meaning, sense, example, hook].allSatisfy { ($0 ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
}

/// A synced word as the server has it (GET /wordbank/words).
struct RemoteWord: Codable, Hashable {
    var id: String
    var word: String?
    var status: String?
    var updatedAt: String?
    var enrichment: WordEnrichment?
}

/// What this device knows about syncing: what was last sent for each word (so only new and
/// edited words go up), deletions still to send, and each word's enrichment.
struct WordbankSyncState: Codable, Equatable {
    var sent: [String: String] = [:]
    var pendingDeletes: [String] = []
    var remote: [String: RemoteWord] = [:]
    var since: String?
}

enum WordbankSyncLogic {
    static let batch = 200

    /// What identifies a word's content: a change to any of these is an edit to send again.
    static func fingerprint(_ w: SyncWord) -> String {
        [w.word, w.lemma ?? "", w.sentence].joined(separator: "\u{1F}")
    }

    /// Words new or changed since they were last sent, in batches the server accepts.
    static func uploads(_ words: [SyncWord], state: WordbankSyncState) -> [[SyncWord]] {
        let due = words.filter { state.sent[$0.id] != fingerprint($0) }
        return stride(from: 0, to: due.count, by: batch).map { Array(due[$0..<min($0 + batch, due.count)]) }
    }

    static func markSent(_ words: [SyncWord], in state: inout WordbankSyncState) {
        for w in words { state.sent[w.id] = fingerprint(w) }
    }

    /// A word deleted here: its sync record goes, and the server is told if it ever had it.
    static func deleted(_ id: String, in state: inout WordbankSyncState) {
        if state.sent.removeValue(forKey: id) != nil, !state.pendingDeletes.contains(id) { state.pendingDeletes.append(id) }
        state.remote.removeValue(forKey: id)
    }

    /// Folds a page of server answers in. A word deleted here meanwhile stays gone, and the
    /// next fetch asks only for what changed after the newest answer seen.
    static func merge(_ items: [RemoteWord], into state: inout WordbankSyncState, known: Set<String>) {
        for item in items where known.contains(item.id) {
            if let old = state.remote[item.id], let a = RecapLogic.date(old.updatedAt), let b = RecapLogic.date(item.updatedAt), a > b { continue }
            state.remote[item.id] = item
        }
        let newest = items.compactMap { RecapLogic.date($0.updatedAt) }.max()
        if let newest, newest > (RecapLogic.date(state.since) ?? .distantPast) {
            state.since = items.first { RecapLogic.date($0.updatedAt) == newest }?.updatedAt
        }
    }

    /// How many ids one question about words by id carries.
    static let askBatch = 100

    /// Words sent to the server that have no answer here yet, in batches to ask for by id. The list comes
    /// newest first and at most 500 at a time, and then goes on from the newest: the older words' answers
    /// on a device with more of them than that never come that way.
    static func unanswered(_ ids: [String], state: WordbankSyncState) -> [[String]] {
        let due = ids.filter { state.sent[$0] != nil && state.remote[$0] == nil }
        return stride(from: 0, to: due.count, by: askBatch).map { Array(due[$0..<min($0 + askBatch, due.count)]) }
    }

    enum Display: Equatable { case ready(WordEnrichment), pending, failed, notSynced }

    static func display(_ id: String, state: WordbankSyncState) -> Display {
        guard let remote = state.remote[id] else { return state.sent[id] == nil ? .notSynced : .pending }
        switch remote.status {
        case "ready":
            if let e = remote.enrichment, !e.isEmpty { return .ready(e) }
            return .pending
        case "failed": return .failed
        default: return .pending
        }
    }
}

// MARK: Shelves

/// GET /recommendations/books: a library book to read next.
struct BookRecommendation: Codable, Hashable {
    var publicationId: String
    var rank: Int?
    var reason: String?
    var model: String?
    var generatedAt: String?
    var title: String?
    var author: String?
    var cover: String?
}

/// GET /recommendations/discover: a book not in the library, from Hardcover.
struct DiscoverBook: Codable, Hashable {
    var hardcoverId: Int
    var slug: String?
    var url: String?
    var title: String
    var author: String?
    var year: Int?
    var cover: String?
    var rating: Double?
    var tags: [String]?
    /// "want-to-read" or "similar".
    var source: String?
    var rank: Int?
    var reason: String?
    var model: String?
    var generatedAt: String?
    /// Hardcover's synopsis.
    var description: String?
    /// From the server's AI pass over the synopsis: content notes and a two-sentence feel.
    var contentNotes: [String]?
    var vibe: String?
    /// On You Might Like: how far it is from what the reader knows ("close", "sideways", "new"), and
    /// the named idea it shares there with a few others. Absent from an older server.
    var lane: String?
    var idea: String?
    /// In the whole pool: which volume of which series it is, where the server knows. Absent from an older one.
    var seriesTitle: String?
    var seriesPosition: Double?
}

/// You Might Like by idea: what is close to books they loved, then each idea a step to the side
/// under its own name, then what is new to them.
struct DiscoverSection: Identifiable, Equatable {
    struct Group: Identifiable, Equatable {
        /// The idea's name; nil for books without one.
        var idea: String?
        var books: [DiscoverBook]
        var id: String { (idea ?? "").lowercased() }
    }
    var id: String
    var title: String
    var groups: [Group]

    /// Nil when the server names no lanes: the picks are one plain list then. Books keep the order they came in.
    static func sections(_ picks: [DiscoverBook]) -> [DiscoverSection]? {
        guard picks.contains(where: { $0.lane != nil }) else { return nil }
        func name(_ b: DiscoverBook) -> String? {
            let idea = b.idea?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return idea.isEmpty ? nil : idea.capitalizedFirst
        }
        /// By idea, in the order each first comes; books without one lead.
        func groups(_ books: [DiscoverBook]) -> [Group] {
            var plain: [DiscoverBook] = [], ideas: [Group] = []
            for b in books {
                guard let idea = name(b) else { plain.append(b); continue }
                if let i = ideas.firstIndex(where: { $0.id == idea.lowercased() }) { ideas[i].books.append(b) }
                else { ideas.append(Group(idea: idea, books: [b])) }
            }
            return (plain.isEmpty ? [] : [Group(idea: nil, books: plain)]) + ideas
        }
        var out: [DiscoverSection] = []
        let close = picks.filter { $0.lane == "close" }
        if !close.isEmpty { out.append(DiscoverSection(id: "close", title: "Closest to What You Love", groups: [Group(idea: nil, books: close)])) }
        let sideways = groups(picks.filter { $0.lane == "sideways" })
        for g in sideways where g.idea != nil {
            out.append(DiscoverSection(id: "idea." + g.id, title: g.idea ?? "", groups: [Group(idea: nil, books: g.books)]))
        }
        let new = groups(picks.filter { $0.lane == "new" })
        if !new.isEmpty { out.append(DiscoverSection(id: "new", title: "Somewhere New", groups: new)) }
        // Without a name, or of a lane this app doesn't know: still shown.
        let other = picks.filter { b in !["close", "new"].contains(b.lane ?? "") && !(b.lane == "sideways" && name(b) != nil) }
        if !other.isEmpty { out.append(DiscoverSection(id: "other", title: "More Picks", groups: [Group(idea: nil, books: other)])) }
        return out
    }
}

/// Where a pool book came from, as the server names it, with the label the app shows.
enum DiscoverSource: String, CaseIterable, Identifiable {
    case wantToRead = "want-to-read", series, similar, author, genrePopular = "genre-popular", genreNew = "genre-new", ai
    var id: String { rawValue }
    var label: String {
        switch self {
        case .wantToRead: return "On Your Want to Read"
        case .series: return "Next in Your Series"
        case .similar: return "Like Books You Loved"
        case .author: return "More by Authors You Like"
        case .genrePopular: return "Popular in Your Genres"
        case .genreNew: return "New in Your Genres"
        case .ai: return "Suggested by AI"
        }
    }
}

/// The You Might Like page's filters over the whole pool.
enum DiscoverFilter {
    /// Books from one source (nil: all), with a tag (case-insensitive, nil: any), matching a
    /// search over title and author; in the pool's own order.
    static func apply(_ books: [DiscoverBook], source: String?, tag: String?, query: String) -> [DiscoverBook] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return books.filter { b in
            if let source, b.source != source { return false }
            if let tag, !(b.tags ?? []).contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) { return false }
            if !q.isEmpty {
                let hay = [b.title, b.author ?? ""]
                if !hay.contains(where: { $0.localizedCaseInsensitiveContains(q) }) { return false }
            }
            return true
        }
    }

    /// The tags worth offering as filters: the most common first (ties by name), at most `limit`,
    /// only tags at least two books share.
    static func topTags(_ books: [DiscoverBook], limit: Int = 12) -> [String] {
        var counts: [String: (name: String, n: Int)] = [:]
        for b in books {
            for t in Set((b.tags ?? []).map { $0.trimmingCharacters(in: .whitespaces) }) where !t.isEmpty {
                let k = t.lowercased()
                counts[k] = (counts[k]?.name ?? t, (counts[k]?.n ?? 0) + 1)
            }
        }
        return counts.values.filter { $0.n >= 2 }
            .sorted { $0.n != $1.n ? $0.n > $1.n : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .prefix(limit).map(\.name)
    }

    /// The sources present in the pool, in the menu's order.
    static func sources(_ books: [DiscoverBook]) -> [DiscoverSource] {
        let present = Set(books.compactMap(\.source))
        return DiscoverSource.allCases.filter { present.contains($0.rawValue) }
    }
}

struct RecommendationList<T: Codable & Hashable>: Codable, Hashable {
    var generatedAt: String?
    var items: [T]?
}

enum ShelfLogic {
    /// "4.1 ★" style rating: one decimal, nothing for a missing or zero rating.
    static func rating(_ r: Double?) -> String? {
        guard let r, r > 0 else { return nil }
        return String(format: "%.1f", r)
    }

    /// Library suggestions without the ones the reader has turned down or already started reading.
    static func next(_ items: [BookRecommendation], dismissed: Set<String>, inLibrary: Set<String>) -> [BookRecommendation] {
        items.filter { !dismissed.contains($0.publicationId) && inLibrary.contains($0.publicationId) }
            .sorted { ($0.rank ?? .max) < ($1.rank ?? .max) }
    }

    /// Started and not finished, the last one read first (ISO times sort as text; unknown last).
    static func reading(_ books: [Publication], limit: Int = 20) -> [Publication] {
        let started = books.filter { ($0.totalProgression ?? 0) > 0 && $0.finished != true }
        return Array(started.sorted { ($0.lastReadAt ?? "") > ($1.lastReadAt ?? "") }.prefix(limit))
    }

    /// "42% read" under a Continue cover.
    static func progressLabel(_ book: Publication) -> String? {
        guard let p = book.totalProgression, p > 0 else { return nil }
        return "\(max(1, Int((p * 100).rounded())))% read"
    }

    /// The reader's zoom source id for a Continue cover.
    static func continueZoomSource(_ id: String) -> String { "continue." + id }
    /// And of one of the next books, which can be among the others too.
    static func nextZoomSource(_ id: String) -> String { "next." + id }

    /// Opened before, be it only at its cover: it has a place to continue from, so everything that goes by
    /// that place is there.
    static func isBegun(_ book: Publication) -> Bool { book.finished == true || book.totalProgression != nil }

    static func discover(_ items: [DiscoverBook], dismissed: Set<Int>) -> [DiscoverBook] {
        items.filter { !dismissed.contains($0.hardcoverId) }.sorted { ($0.rank ?? .max) < ($1.rank ?? .max) }
    }

    /// Under a cover on the shelf, two short lines: the idea it belongs to, as a reason of two
    /// sentences would only be cut off there. See All has the reason.
    static func discoverShelfLine(_ b: DiscoverBook) -> String? {
        if let idea = b.idea?.trimmingCharacters(in: .whitespacesAndNewlines), !idea.isEmpty { return idea.capitalizedFirst }
        return discoverSubtitle(b)
    }

    /// How many You Might Like has on the shelf; the rest are in See All.
    static let discoverShelfCount = 12

    /// "On your Want to Read list" or the AI's reason.
    static func discoverSubtitle(_ b: DiscoverBook) -> String? {
        if let reason = b.reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty { return reason.capitalizedFirst }
        return b.source == "want-to-read" ? "On your Want to Read list" : nil
    }
}

extension String {
    /// The AI's reasons come in lower case ("gothic horror with…"); a subtitle starts with a capital.
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

// MARK: Get it

struct GetCandidate: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var author: String?
    var format: String?
    var size: String?
    var sizeBytes: Int?
    var seeders: Int?
    var leechers: Int?
    var freeleech: Bool?
    var vip: Bool?
    var language: String?
    var added: String?
}

struct GetRequest: Codable, Hashable, Identifiable {
    struct Pick: Codable, Hashable { var candidateId: String?; var title: String? }
    var id: String
    var title: String
    var author: String?
    var hardcoverId: Int?
    var status: String
    var candidates: [GetCandidate]?
    var pick: Pick?
    var detail: String?
    var error: String?
    var publicationId: String?
    var createdAt: String?
    var updatedAt: String?
}

enum GetLogic {
    enum Phase: Equatable {
        case searching, choose, notFound, adding, sent, ingesting, available, failed, timeout, cancelled, unknown
    }

    static func phase(_ r: GetRequest) -> Phase {
        switch r.status {
        case "searching": return .searching
        case "choose": return .choose
        case "not_found": return .notFound
        case "adding": return .adding
        case "sent": return .sent
        case "ingesting": return .ingesting
        case "available": return .available
        case "failed": return .failed
        case "timeout": return .timeout
        case "cancelled": return .cancelled
        default: return .unknown
        }
    }

    /// Still moving on the server: worth showing in the Books shelf and polling.
    static func inFlight(_ r: GetRequest) -> Bool {
        [.searching, .adding, .sent, .ingesting].contains(phase(r))
    }

    /// Waiting on the reader (a pick) or the server; either way not finished.
    static func open(_ r: GetRequest) -> Bool { inFlight(r) || phase(r) == .choose }

    /// The server has no download percentage (the client isn't visible to it): a spinner, not a bar.
    static func indeterminate(_ r: GetRequest) -> Bool { inFlight(r) }

    /// Only a request nothing was sent for can be called off.
    static func cancellable(_ r: GetRequest) -> Bool { [.searching, .choose, .notFound].contains(phase(r)) }

    /// Said before a download when the copy isn't an EPUB, the only kind Books opens. Nothing is
    /// said when the listing doesn't name a format.
    static func formatWarning(_ c: GetCandidate) -> String? {
        let formats = (c.format ?? "").uppercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard !formats.isEmpty, !formats.contains("EPUB") else { return nil }
        return "This copy is \(formats.joined(separator: "/")). Only EPUBs open in Books, so it may never appear there."
    }

    /// Whether the request is for this book: Hardcover's number when both have one, else the title.
    static func isFor(_ r: GetRequest, hardcoverId: Int?, title: String) -> Bool {
        if let a = r.hardcoverId, let b = hardcoverId { return a == b }
        return r.title.caseInsensitiveCompare(title) == .orderedSame
    }

    /// The list with `r` in it: in place of its older state, or of an earlier search for the same
    /// book that sent nothing; otherwise first.
    static func adding(_ r: GetRequest, to list: [GetRequest]) -> [GetRequest] {
        var out = list
        if let i = out.firstIndex(where: { $0.id == r.id }) {
            out[i] = r
        } else if let i = out.firstIndex(where: { !inFlight($0) && isFor($0, hardcoverId: r.hardcoverId, title: r.title) }) {
            out[i] = r
        } else {
            out.insert(r, at: 0)
        }
        return out
    }

    /// The open requests the server lists, newest first. A search nobody picked from is let go
    /// after a day, and only the newest one for a book counts.
    static func current(_ server: [GetRequest], now: Date = Date()) -> [GetRequest] {
        let dayAgo = ISO8601DateFormatter().string(from: now.addingTimeInterval(-86_400))
        var out: [GetRequest] = []
        for r in server.sorted(by: { ($0.createdAt ?? "") > ($1.createdAt ?? "") }) where open(r) {
            if phase(r) == .choose {
                if let made = r.createdAt, made < dayAgo { continue }
                if out.contains(where: { isFor($0, hardcoverId: r.hardcoverId, title: r.title) }) { continue }
            }
            out.append(r)
        }
        return out
    }

    /// Waiting for the reader first, then on their way, then finished.
    static func ordered(_ list: [GetRequest]) -> [GetRequest] {
        func rank(_ r: GetRequest) -> Int { phase(r) == .choose ? 0 : inFlight(r) ? 1 : 2 }
        return list.enumerated().sorted { a, b in
            (rank(a.element), a.offset) < (rank(b.element), b.offset)
        }.map(\.element)
    }

    /// Two lines for several requests at once: the main fact, then the rest.
    static func summary(_ list: [GetRequest]) -> (title: String, detail: String) {
        func books(_ n: Int) -> String { n == 1 ? "1 book" : "\(n) books" }
        let moving = list.filter(inFlight).count
        let choose = list.filter { phase($0) == .choose }.count
        let arrived = list.filter { phase($0) == .available }.count
        let failed = list.count - moving - choose - arrived
        var facts: [(String, String)] = []
        if moving > 0 { facts.append(("\(books(moving)) on the way", "")) }
        if choose > 0 { facts.append(("Choose a copy for \(books(choose))", "\(choose) to choose")) }
        if arrived > 0 { facts.append(("\(books(arrived)) in your library", "\(arrived) arrived")) }
        if failed > 0 { facts.append(("Couldn't get \(books(failed))", "\(failed) not found or failed")) }
        guard let first = facts.first else { return ("", "") }
        let rest = facts.dropFirst().map(\.1).joined(separator: " · ")
        return (first.0, rest.isEmpty ? list.map(\.title).joined(separator: ", ") : rest)
    }

    static func headline(_ r: GetRequest) -> String {
        switch phase(r) {
        case .searching: return "Searching…"
        case .choose: return "Choose a copy"
        case .notFound: return "No copies found"
        case .adding: return "Starting download…"
        case .sent: return "Downloading to your library"
        case .ingesting: return "Adding to your library"
        case .available: return "In your library"
        case .failed: return "Couldn't get it"
        case .timeout: return "Didn't arrive in time"
        case .cancelled: return "Cancelled"
        case .unknown: return r.status.capitalizedFirst
        }
    }

    /// One short line under the headline; the server's error for failures.
    static func explanation(_ r: GetRequest) -> String? {
        switch phase(r) {
        case .sent: return "This can take a while. You can leave this screen; the book appears in Books when it's ready."
        case .ingesting: return "The download finished; it's being added to Books."
        case .notFound: return "Nothing matched this title. Search again later, or add the book on the server."
        case .timeout: return "The download didn't reach the library within six hours. Check the server."
        case .failed: return r.error.map(cleanError) ?? r.detail
        default: return nil
        }
    }

    /// Server errors carry internals ("Process exited with status 2: …"); keep the first clause.
    static func cleanError(_ e: String) -> String {
        let first = e.split(separator: ":").first.map(String.init) ?? e
        return first.trimmingCharacters(in: .whitespaces).capitalizedFirst
    }

    /// EPUBs first (the reader opens them), then the best seeded.
    static func sorted(_ candidates: [GetCandidate]) -> [GetCandidate] {
        candidates.enumerated().sorted { a, b in
            let ea = a.element.format?.lowercased() == "epub", eb = b.element.format?.lowercased() == "epub"
            if ea != eb { return ea }
            let sa = a.element.seeders ?? 0, sb = b.element.seeders ?? 0
            if sa != sb { return sa > sb }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// "EPUB · 7.0 MiB · ENG": the facts that decide a pick, in one line.
    static func facts(_ c: GetCandidate) -> String {
        [c.format?.uppercased(), c.size, c.language].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
