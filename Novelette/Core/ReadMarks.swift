import Foundation

/// One read mark on its way to the server: a chapter, or a whole novel (up to a chapter, if one is
/// named). Stored on the device until the server has it.
struct ReadMark: Codable, Equatable {
    /// Marks stored by earlier versions have only these two.
    var chapterId: String?
    var read: Bool
    var novelId: String?
    /// For a novel: chapters up to and including this one; nil means all of them.
    var throughId: String?
    var at: String?
    var id: String?

    static func chapter(_ id: String, novel: String?, read: Bool) -> ReadMark {
        ReadMark(chapterId: id, read: read, novelId: novel, at: stamp(), id: UUID().uuidString)
    }

    static func novel(_ id: String, through: String?, read: Bool) -> ReadMark {
        ReadMark(read: read, novelId: id, throughId: through, at: stamp(), id: UUID().uuidString)
    }

    static func stamp() -> String { ISO8601DateFormatter().string(from: Date()) }

    /// Its own time, for one that waited: read on a train on Monday is Monday in History. One sent
    /// at once goes by the server's clock, as this device's may be off.
    func lateTime(now: Date = Date()) -> String? {
        guard let at, let made = ISO8601DateFormatter().date(from: at), now.timeIntervalSince(made) > 120 else { return nil }
        return at
    }

    /// Whether this mark, coming after `earlier`, leaves nothing of it.
    func replaces(_ earlier: ReadMark) -> Bool {
        if let chapterId { return earlier.chapterId == chapterId }
        guard let novelId, earlier.novelId == novelId else { return false }
        return throughId == nil || (earlier.chapterId == nil && earlier.throughId == throughId && earlier.read == read)
    }
}

/// What read marks do to a novel's chapters, worked out the way the server does: unread means
/// after the furthest chapter read, and reading goes on at the one after it.
enum ReadMarks {
    /// The server's order. Numbers can disagree with it (side stories, a source's renumbering).
    private static func serverOrder(_ list: [ChapterSummary]) -> (ChapterSummary) -> Double {
        let indexed = list.allSatisfy { $0.chapterIndex != nil }
        return { indexed ? Double($0.chapterIndex ?? 0) : $0.number }
    }

    static func apply(_ marks: [ReadMark], to list: inout [ChapterSummary]) {
        guard !marks.isEmpty, !list.isEmpty else { return }
        let order = serverOrder(list)
        let places = Dictionary(list.indices.map { (list[$0].id, $0) }, uniquingKeysWith: { a, _ in a })
        for mark in marks {
            func set(_ i: Int) { list[i].lastReadAt = mark.read ? list[i].lastReadAt ?? mark.at ?? ReadMark.stamp() : nil }
            if let chapter = mark.chapterId {
                if let i = places[chapter] { set(i) }
            } else if let through = mark.throughId {
                guard let last = places[through].map({ order(list[$0]) }) else { continue }
                for i in list.indices where order(list[i]) <= last { set(i) }
            } else {
                for i in list.indices { set(i) }
            }
        }
    }

    static func unread(in list: [ChapterSummary]) -> Int {
        let order = serverOrder(list)
        guard let last = list.filter(\.isRead).map(order).max() else { return list.count }
        return list.filter { order($0) > last }.count
    }

    /// Where reading goes on: the chapter after the furthest one read, or that one at the end.
    static func resume(in list: [ChapterSummary]) -> ChapterSummary? {
        let order = serverOrder(list)
        guard let last = list.filter(\.isRead).max(by: { order($0) < order($1) }) else { return nil }
        return list.filter { order($0) > order(last) }.min { order($0) < order($1) } ?? last
    }

    /// The chapter after this one, or before it.
    static func neighbour(of id: String, forward: Bool, in list: [ChapterSummary]) -> ChapterSummary? {
        let order = serverOrder(list)
        guard let here = list.first(where: { $0.id == id }).map(order) else { return nil }
        return forward ? list.filter { order($0) > here }.min { order($0) < order($1) }
            : list.filter { order($0) < here }.max { order($0) < order($1) }
    }

    /// The next chapters to read, from where reading goes on, leaving out those `held` already:
    /// asking twice for ten gets twenty.
    static func ahead(_ count: Int, in list: [ChapterSummary], held: (String) -> Bool) -> [ChapterSummary] {
        let order = serverOrder(list)
        let last = list.filter(\.isRead).map(order).max() ?? -.infinity
        return Array(list.filter { order($0) > last && !held($0.id) }.sorted { order($0) < order($1) }.prefix(count))
    }

    /// The fewest marks that say the same: one for a whole novel or all of it up to a chapter, else
    /// one a chapter. Only reading has an "up to": the server's opposite takes the same end back.
    static func marks(for chosen: [ChapterSummary], of all: [ChapterSummary], novel: String, read: Bool) -> [ReadMark] {
        let order = serverOrder(all)
        let ids = Set(chosen.map(\.id))
        if ids.count > 1, let last = chosen.max(by: { order($0) < order($1) }) {
            // Up to the last one known here, not simply all: chapters that came out since weren't meant.
            if read, all.filter({ order($0) <= order(last) }).allSatisfy({ ids.contains($0.id) }) {
                return [.novel(novel, through: last.id, read: true)]
            }
            if !read, all.allSatisfy({ ids.contains($0.id) }) { return [.novel(novel, through: nil, read: false)] }
        }
        return chosen.sorted { order($0) < order($1) }.map { .chapter($0.id, novel: novel, read: read) }
    }
}
