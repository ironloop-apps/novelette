import Foundation

// What kind of read an unopened book is, on its page. Written from its description, tags and
// opening alone, so it has nothing to give away; content notes stay behind a tap.

/// GET and POST /publications/{id}/before.
struct BookBefore: Codable, Hashable {
    struct Earlier: Codable, Hashable {
        var publicationId: String
        var title: String
        var position: Double?
        var finished: Bool?
    }

    /// ready, writing, none or failed.
    var status: String
    var kind: String?
    /// easy, moderate or demanding.
    var demand: String?
    var why: String?
    var contentNotes: [String]?
    /// At the reader's own pace; 0 when that isn't known.
    var hours: Double?
    var seriesTitle: String?
    var seriesPosition: Double?
    /// The volumes before it that are in the library.
    var earlier: [Earlier]?
    /// One of them isn't.
    var missingEarlier: Bool?
    var model: String?
    var writtenAt: String?

    var isReady: Bool { status == "ready" }
    var isWriting: Bool { status == "writing" }
    /// Nothing yet, and nobody asked for it.
    var isMissing: Bool { !isReady && !isWriting }
}

enum BeforeLogic {
    /// Only for a book nobody has begun.
    static func offered(_ book: Publication) -> Bool { book.finished != true && (book.totalProgression ?? 0) <= 0 }

    static func demand(_ raw: String?) -> String? {
        switch raw {
        case "easy": return "Easy Going"
        case "moderate": return "Takes Some Attention"
        case "demanding": return "Demanding"
        default: return nil
        }
    }

    /// What the page says at once: how long, how hard, and whether a volume before it is missing.
    enum Fact: Hashable {
        case time(String), demand(String), order(String)

        var text: String {
            switch self {
            case .time(let text), .demand(let text), .order(let text): return text
            }
        }
        var icon: String {
            switch self {
            case .time: return "clock"
            case .demand: return "gauge.with.needle"
            case .order: return "books.vertical"
            }
        }
    }

    static func facts(_ before: BookBefore) -> [Fact] {
        [BriefLogic.readingTime(before.hours).map(Fact.time), demand(before.demand).map(Fact.demand), order(before).map(Fact.order)].compactMap { $0 }
    }

    /// What an unopened book's page came up with, over what can be tapped. It stays as it was then:
    /// what comes later goes to the foot of the page, so that no row moves under a finger.
    struct Opened: Equatable {
        var facts: [Fact] = []
        /// What kind of read it is was written already.
        var written = false
        /// The volumes before it were known.
        var series = false

        init(_ before: BookBefore? = nil, series: Bool = false) {
            facts = before.map(BeforeLogic.facts) ?? []
            written = before?.isReady == true
            self.series = series
        }

        var hasLines: Bool { written || !facts.isEmpty }

        /// What has come since, for the foot of the page.
        func late(_ now: BookBefore?) -> (facts: [Fact], written: Bool) {
            let shown = Set(facts.map(\.icon))
            return (now.map(BeforeLogic.facts)?.filter { !shown.contains($0.icon) } ?? [], now?.isReady == true && !written)
        }
    }

    /// The content notes known of a book, each once, behind their one button: from its tags, and
    /// from its opening while it is unopened.
    static func notes(_ tagged: [String]?, _ before: BookBefore?) -> [String] {
        var seen: Set<String> = []
        return ((tagged ?? []) + (before?.isReady == true ? before?.contentNotes ?? [] : [])).filter {
            let key = $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !key.isEmpty && seen.insert(key).inserted
        }
    }

    /// What to know about the volumes before it; nil for a first one.
    static func order(_ before: BookBefore) -> String? {
        guard (before.seriesPosition ?? 0) > 1 else { return nil }
        let earlier = before.earlier ?? []
        let unread = earlier.filter { $0.finished != true }
        if before.missingEarlier == true { return "An earlier book isn't in your library." }
        if earlier.isEmpty { return nil }
        // Finished: nothing to mind.
        return unread.isEmpty ? nil : "You haven't finished every book before it."
    }
}
