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
    /// The title of the chapter named, as the server gave it with what the reader saw: an id can be
    /// a place in the source's list, and another chapter's once one is put in before it.
    var title: String?
    /// Set once a mark has been retargeted against a refreshed list after `applied: false`, so it
    /// is re-sent at most once.
    var retried: Bool?
    /// True once this mark waited through a failed send, so its own clock time is kept.
    var delayed: Bool?

    static func chapter(_ id: String, novel: String?, read: Bool, title: String? = nil) -> ReadMark {
        ReadMark(chapterId: id, read: read, novelId: novel, at: stamp(), id: UUID().uuidString, title: title)
    }

    static func novel(_ id: String, through: String?, read: Bool, title: String? = nil) -> ReadMark {
        ReadMark(read: read, novelId: id, throughId: through, at: stamp(), id: UUID().uuidString, title: title)
    }

    static func stamp() -> String { ISO8601DateFormatter().string(from: Date()) }

    /// Whether this mark, coming after `earlier`, leaves nothing of it. The same id under another
    /// title may be another chapter: then both are sent.
    func replaces(_ earlier: ReadMark) -> Bool {
        let another = title != nil && earlier.title != nil && title != earlier.title
        if let chapterId { return earlier.chapterId == chapterId && !another }
        guard let novelId, earlier.novelId == novelId else { return false }
        return throughId == nil || (earlier.chapterId == nil && earlier.throughId == throughId && earlier.read == read && !another)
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

    /// False if the list has another title for a chapter marked and none by the mark's own: which
    /// it is now, only the server can say, so that one isn't shown.
    @discardableResult
    static func apply(_ marks: [ReadMark], to list: inout [ChapterSummary]) -> Bool {
        guard !marks.isEmpty, !list.isEmpty else { return true }
        let order = serverOrder(list)
        let ids = Dictionary(list.indices.map { (list[$0].id, $0) }, uniquingKeysWith: { a, _ in a })
        var placed = true
        // The chapter with the id, unless another title says it is another one now.
        func place(_ id: String, _ title: String?) -> Int? {
            let here = ids[id]
            guard let title, here.map({ list[$0].title != title }) ?? true else { return here }
            let titled = list.indices.filter { list[$0].title == title }
            if titled.count != 1 { placed = false }
            return titled.count == 1 ? titled[0] : nil
        }
        for mark in marks {
            func set(_ i: Int) { list[i].lastReadAt = mark.read ? list[i].lastReadAt ?? mark.at ?? ReadMark.stamp() : nil }
            if let chapter = mark.chapterId {
                if let i = place(chapter, mark.title) { set(i) }
            } else if let through = mark.throughId {
                guard let last = place(through, mark.title).map({ order(list[$0]) }) else { continue }
                for i in list.indices where order(list[i]) <= last { set(i) }
            } else {
                for i in list.indices { set(i) }
            }
        }
        return placed
    }

    /// Moves a mark that the server couldn't place onto the unique chapter in `list` with the
    /// same title, if any.
    static func retarget(_ mark: ReadMark, in list: [ChapterSummary]) -> ReadMark? {
        guard mark.retried != true, let title = mark.title else { return nil }
        let matches = list.filter { $0.title == title }
        guard matches.count == 1 else { return nil }
        var updated = mark
        if mark.chapterId != nil { updated.chapterId = matches[0].id }
        else if mark.throughId != nil { updated.throughId = matches[0].id }
        else { return nil }
        updated.retried = true
        return updated
    }

    static func unread(in list: [ChapterSummary]) -> Int {
        let order = serverOrder(list)
        guard let last = list.filter(\.isRead).map(order).max() else { return list.count }
        return list.filter { order($0) > last }.count
    }

    /// Whether the list kept here is older than what the Library says of the novel: chapters came out,
    /// or were read on another device. `place`: the chapter reading goes on at.
    static func isBehind(_ list: [ChapterSummary], unread: Int?, place: String?) -> Bool {
        if list.isEmpty { return true }
        if let unread, unread != self.unread(in: list) { return true }
        // As many read elsewhere as came out leave the count alone.
        guard let place else { return false }
        let order = serverOrder(list)
        guard let there = list.first(where: { $0.id == place }).map(order) else { return true }
        return there > (resume(in: list).map(order) ?? list.map(order).min() ?? there)
    }

    /// Where reading goes on: the chapter after the furthest one read, or that one at the end.
    static func resume(in list: [ChapterSummary]) -> ChapterSummary? {
        let order = serverOrder(list)
        guard let last = list.filter(\.isRead).max(by: { order($0) < order($1) }) else { return nil }
        return list.filter { order($0) > order(last) }.min { order($0) < order($1) } ?? last
    }

    /// Everything up to a chapter, or from it on, itself included: by the server's order, as the marks
    /// themselves go. By number, "up to here" took other chapters where numbering starts over with
    /// every volume.
    static func upTo(_ id: String, in list: [ChapterSummary]) -> [ChapterSummary] {
        let order = serverOrder(list)
        guard let here = list.first(where: { $0.id == id }).map(order) else { return [] }
        return list.filter { order($0) <= here }
    }
    static func from(_ id: String, in list: [ChapterSummary]) -> [ChapterSummary] {
        let order = serverOrder(list)
        guard let here = list.first(where: { $0.id == id }).map(order) else { return [] }
        return list.filter { order($0) >= here }
    }

    /// How many chapters on from one to another, back when negative; nil when either isn't listed.
    static func distance(from: String, to: String, in list: [ChapterSummary]) -> Int? {
        let order = serverOrder(list)
        let sorted = list.sorted { order($0) < order($1) }
        guard let a = sorted.firstIndex(where: { $0.id == from }), let b = sorted.firstIndex(where: { $0.id == to }) else { return nil }
        return b - a
    }

    /// Which of the places known here a chapter opened from elsewhere is away from; nil when it is at
    /// one of them, or next to it. The novel's page and the Library each have theirs, and after reading
    /// on another device one may be older: the one further on is the newer.
    static func home(of places: [String], opening id: String, in list: [ChapterSummary]) -> String? {
        let away = places.compactMap { place in distance(from: place, to: id, in: list).map { (place, $0) } }
        guard !away.contains(where: { abs($0.1) <= 1 }) else { return nil }
        return away.min { $0.1 < $1.1 }?.0
    }

    /// The place left for a passage saved in `id`, however near: opening one never moves it. The later
    /// of two places, as above.
    static func left(of places: [String], for id: String, in list: [ChapterSummary]) -> String? {
        places.compactMap { place in distance(from: place, to: id, in: list).map { (place, $0) } }.min { $0.1 < $1.1 }?.0
    }

    /// The chapter after this one, or before it.
    static func neighbour(of id: String, forward: Bool, in list: [ChapterSummary]) -> ChapterSummary? {
        let order = serverOrder(list)
        guard let here = list.first(where: { $0.id == id }).map(order) else { return nil }
        return forward ? list.filter { order($0) > here }.min { order($0) < order($1) }
            : list.filter { order($0) < here }.max { order($0) < order($1) }
    }

    /// The nearest chapter that way that is on this device.
    static func nearest(to id: String, forward: Bool, in list: [ChapterSummary], held: (String) -> Bool) -> ChapterSummary? {
        let order = serverOrder(list)
        guard let here = list.first(where: { $0.id == id }).map(order) else { return nil }
        let that = list.filter { forward ? order($0) > here : order($0) < here }.sorted { order($0) < order($1) }
        return forward ? that.first { held($0.id) } : that.last { held($0.id) }
    }

    /// The next chapters to read, from where reading goes on, leaving out those `held` already:
    /// asking twice for ten gets twenty.
    static func ahead(_ count: Int, in list: [ChapterSummary], held: (String) -> Bool) -> [ChapterSummary] {
        let order = serverOrder(list)
        let last = list.filter(\.isRead).map(order).max() ?? -.infinity
        return Array(list.filter { order($0) > last && !held($0.id) }.sorted { order($0) < order($1) }.prefix(count))
    }

    /// "Next N" is `ahead`; `Int.max` is "Unread Chapters": every one not read, those skipped earlier
    /// too, leaving out those `held` already.
    static func wanted(ahead count: Int, in list: [ChapterSummary], held: (String) -> Bool) -> [ChapterSummary] {
        guard count == .max else { return ahead(count, in: list, held: held) }
        let order = serverOrder(list)
        return list.filter { !$0.isRead && !held($0.id) }.sorted { order($0) < order($1) }
    }

    /// What is missing of the next `count` chapters to read. Unlike `ahead`, asking again adds nothing
    /// until some have been read.
    static func missing(ofNext count: Int, in list: [ChapterSummary], held: (String) -> Bool) -> [ChapterSummary] {
        ahead(count, in: list) { _ in false }.filter { !held($0.id) }
    }

    /// The fewest marks that say the same: one for a whole novel or all of it up to a chapter, else
    /// one a chapter. Only reading has an "up to": the server's opposite takes the same end back.
    static func marks(for chosen: [ChapterSummary], of all: [ChapterSummary], novel: String, read: Bool) -> [ReadMark] {
        let order = serverOrder(all)
        let ids = Set(chosen.map(\.id))
        if ids.count > 1, let last = chosen.max(by: { order($0) < order($1) }) {
            // Up to the last one known here, not simply all: chapters that came out since weren't meant.
            if read, all.filter({ order($0) <= order(last) }).allSatisfy({ ids.contains($0.id) }) {
                return [.novel(novel, through: last.id, read: true, title: last.title)]
            }
            if !read, all.allSatisfy({ ids.contains($0.id) }) { return [.novel(novel, through: nil, read: false)] }
        }
        return chosen.sorted { order($0) < order($1) }.map { .chapter($0.id, novel: novel, read: read, title: $0.title) }
    }
}
