import Foundation

// Saved words, highlights and their notes, in step between the reader's devices. Each device keeps its
// own list and works from it alone. When there is a connection it sends what was saved, noted and
// deleted here, then takes in what the server has from the others. The rules are here, apart from the
// sending, so they are tested without Xcode.

/// An entry as the server has it (POST and GET /saved). Of one deleted, or the same as another, only that.
struct SavedRecord: Codable, Hashable {
    var id: String
    var kind: String?
    var word: String?
    var lemma: String?
    var sentence: String?
    var publicationId: String?
    var publicationTitle: String?
    var resourceId: String?
    var href: String?
    var progression: Double?
    var quoteBefore: String?
    var quoteHighlight: String?
    var quoteAfter: String?
    var chapter: ChapterSpot?
    var createdAt: String?
    /// With `noteAt`: the note as it was then, none meaning it was cleared. Without: nothing is said of it.
    var note: String?
    var noteAt: String?
    var placeLost: Bool?
    var deleted: Bool?
    /// The entry this one is the same as.
    var joined: String?
}

/// What one request sends.
struct SavedPush: Codable, Equatable {
    struct Deletion: Codable, Hashable {
        var id: String
        var at: String
    }
    var entries: [SavedRecord] = []
    var deleted: [Deletion] = []
}

struct SavedPushReply: Codable {
    /// Of those sent: the id each goes by from now on.
    var joined: [String: String]?
    /// Of those sent: deleted on another device.
    var deleted: [String]?
}

struct SavedPage: Codable {
    var items: [SavedRecord]?
    var next: Int
    /// It began at the beginning.
    var whole: Bool?
    var more: Bool?
}

/// What this device knows of the server's list.
struct SavedSyncState: Codable, Equatable {
    /// The note the server has of an entry, and when it was written.
    struct Sent: Codable, Equatable {
        var note: String?
        var noteAt: Date?
    }
    var sent: [String: Sent] = [:]
    /// Deleted here, and the server doesn't know yet.
    var deletes: [String: Date] = [:]
    /// Deleted here, and it does. Kept for a server that is put back to an older copy of itself.
    var gone: [String: Date] = [:]
    /// The server's count as far as it has been read.
    var since = 0
    /// When the whole list was last gone through.
    var checkedAt: Date?
}

/// What came of an exchange that others have to hear of.
struct SavedNews: Equatable {
    struct Joined: Equatable {
        var from: UUID
        var into: UUID
    }
    /// Deleted on another device.
    var removed: [UUID] = []
    var joined: [Joined] = []
    /// Something was added or changed.
    var changed = false

    var isEmpty: Bool { removed.isEmpty && joined.isEmpty && !changed }

    mutating func add(_ other: SavedNews) {
        removed += other.removed
        joined += other.joined
        changed = changed || other.changed
    }
}

enum SavedSyncLogic {
    static let batch = 100
    static let deletions = 500
    /// How often the whole list is gone through, to mend what was missed.
    static let checkEvery: TimeInterval = 7 * 86_400

    // MARK: Times

    /// To the millisecond, as they travel: a finer one would never be equal to itself come back.
    static func ms(_ date: Date?) -> Int64 {
        guard let date else { return .min }
        return Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    static func stamp(_ date: Date) -> String {
        let all = max(0, ms(date))
        let whole = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: Double(all / 1000)))
        let part = String(all % 1000)
        let padded = String(repeating: "0", count: 3 - part.count) + part
        return whole.replacingOccurrences(of: "Z", with: "." + padded + "Z")
    }

    /// When an entry's note was written. One from before that was kept is as old as its highlight, so any
    /// edit since is later.
    static func noteTime(_ e: WordbankEntry) -> Date? {
        if let at = e.noteAt { return at }
        return e.note == nil ? nil : e.createdAt
    }

    /// The time of an edit made now. Later than the note it was made to, however slow this device's clock is.
    static func editTime(after e: WordbankEntry, now: Date) -> Date {
        guard let before = noteTime(e) else { return now }
        return max(now, before.addingTimeInterval(0.001))
    }

    // MARK: Sending

    static func record(_ e: WordbankEntry) -> SavedRecord {
        var r = SavedRecord(id: e.id.uuidString)
        r.kind = e.kind.rawValue
        r.word = e.word
        r.lemma = e.lemma
        r.sentence = e.sentence
        r.publicationId = e.publicationId
        r.publicationTitle = e.publicationTitle
        r.resourceId = e.resourceId
        r.href = e.href
        r.progression = e.progression
        r.quoteBefore = e.quoteBefore
        r.quoteHighlight = e.quoteHighlight
        r.quoteAfter = e.quoteAfter
        r.chapter = e.chapter
        r.createdAt = stamp(e.createdAt)
        if let at = noteTime(e) {
            r.note = e.note ?? ""
            r.noteAt = stamp(at)
        }
        return r
    }

    /// The next request: deletions, then what is new or has a later note than the server's. Nil when it
    /// has everything.
    static func next(_ entries: [WordbankEntry], _ state: SavedSyncState) -> SavedPush? {
        var push = SavedPush()
        for id in state.deletes.keys.sorted().prefix(deletions) {
            push.deleted.append(SavedPush.Deletion(id: id, at: stamp(state.deletes[id] ?? Date())))
        }
        // All deletions go before any entry: words highlighted again would count as the ones just deleted.
        if state.deletes.count <= deletions {
            let due = entries.filter { isDue($0, state) }
            push.entries = due.prefix(batch).map(record)
        }
        return push.entries.isEmpty && push.deleted.isEmpty ? nil : push
    }

    private static func isDue(_ e: WordbankEntry, _ state: SavedSyncState) -> Bool {
        guard let sent = state.sent[e.id.uuidString] else { return true }
        return ms(noteTime(e)) > ms(sent.noteAt)
    }

    /// The server has taken `push` in. What changed here meanwhile is still to be sent.
    static func pushed(_ push: SavedPush, _ reply: SavedPushReply, _ entries: inout [WordbankEntry], _ state: inout SavedSyncState) -> SavedNews {
        for d in push.deleted {
            state.gone[d.id] = state.deletes.removeValue(forKey: d.id) ?? PlaceLogic.date(d.at)
        }
        for r in push.entries where state.deletes[r.id] == nil {
            state.sent[r.id] = SavedSyncState.Sent(note: note(r), noteAt: PlaceLogic.date(r.noteAt))
        }
        var news = SavedNews()
        for (from, into) in (reply.joined ?? [:]).sorted(by: { $0.key < $1.key }) {
            join(from, into, &entries, &state, &news)
        }
        for id in reply.deleted ?? [] { remove(id, &entries, &state, &news) }
        return news
    }

    private static func note(_ r: SavedRecord) -> String? { r.note.flatMap(SavedPassages.note) }

    // MARK: Deleting here

    static func deleted(_ ids: [UUID], now: Date, _ state: inout SavedSyncState) {
        for id in ids.map(\.uuidString) {
            state.sent[id] = nil
            if state.deletes[id] == nil { state.deletes[id] = now }
        }
    }

    // MARK: Taking in

    /// One page of what the others did.
    static func received(_ items: [SavedRecord], _ entries: inout [WordbankEntry], _ state: inout SavedSyncState) -> SavedNews {
        var news = SavedNews()
        for r in items {
            // Ids are written one way here; another's would not be found again on the server.
            guard let id = UUID(uuidString: r.id), id.uuidString == r.id else { continue }
            if let into = r.joined {
                join(r.id, into, &entries, &state, &news)
            } else if r.deleted == true {
                remove(r.id, &entries, &state, &news)
            } else if state.deletes[r.id] == nil {
                if let when = state.gone[r.id] {
                    // The server was put back to before it was deleted.
                    state.deletes[r.id] = when
                } else {
                    take(r, id, &entries, &state, &news)
                }
            }
        }
        return news
    }

    private static func take(_ r: SavedRecord, _ id: UUID, _ entries: inout [WordbankEntry], _ state: inout SavedSyncState, _ news: inout SavedNews) {
        let theirs = PlaceLogic.date(r.noteAt)
        if let i = entries.firstIndex(where: { $0.id == id }) {
            let old = entries[i]
            fill(&entries[i], from: r)
            if let theirs, ms(theirs) >= ms(noteTime(old)) {
                entries[i].note = note(r)
                entries[i].noteAt = theirs
            }
            if entries[i] != old { news.changed = true }
        } else {
            guard let new = entry(r, id) else { return }
            // The list is the latest first.
            let at = entries.firstIndex { $0.createdAt < new.createdAt } ?? entries.endIndex
            entries.insert(new, at: at)
            news.changed = true
        }
        state.sent[r.id] = SavedSyncState.Sent(note: note(r), noteAt: theirs)
    }

    private static func entry(_ r: SavedRecord, _ id: UUID) -> WordbankEntry? {
        guard let kind = r.kind.flatMap(WordbankEntry.Kind.init(rawValue:)), let word = r.word else { return nil }
        var e = WordbankEntry(id: id, kind: kind, word: word, sentence: r.sentence ?? "", createdAt: PlaceLogic.date(r.createdAt) ?? Date())
        fill(&e, from: r)
        e.note = note(r)
        e.noteAt = PlaceLogic.date(r.noteAt)
        return e
    }

    /// The server looks places up again when a book's file has changed, so of those its word counts.
    private static func fill(_ e: inout WordbankEntry, from r: SavedRecord) {
        if e.lemma == nil { e.lemma = r.lemma }
        if e.sentence.isEmpty { e.sentence = r.sentence ?? "" }
        if e.publicationTitle == nil { e.publicationTitle = r.publicationTitle }
        if e.chapter == nil { e.chapter = r.chapter }
        if let book = r.publicationId, let resource = r.resourceId {
            e.publicationId = book
            e.resourceId = resource
            e.href = r.href ?? e.href
            e.progression = r.progression ?? e.progression
        }
        if let quote = r.quoteHighlight {
            e.quoteBefore = r.quoteBefore ?? e.quoteBefore
            e.quoteHighlight = quote
            e.quoteAfter = r.quoteAfter ?? e.quoteAfter
        }
        e.placeLost = r.placeLost == true ? true : nil
    }

    private static func remove(_ id: String, _ entries: inout [WordbankEntry], _ state: inout SavedSyncState, _ news: inout SavedNews) {
        state.sent[id] = nil
        state.deletes[id] = nil
        guard let i = entries.firstIndex(where: { $0.id.uuidString == id }) else { return }
        news.removed.append(entries.remove(at: i).id)
    }

    /// Two are one. A note not sent yet and a deletion go over to the one that stays.
    private static func join(_ from: String, _ into: String, _ entries: inout [WordbankEntry], _ state: inout SavedSyncState, _ news: inout SavedNews) {
        guard let intoId = UUID(uuidString: into), from != into else { return }
        let sent = state.sent.removeValue(forKey: from)
        if let when = state.deletes.removeValue(forKey: from) {
            state.deletes[into] = state.deletes[into] ?? when
            state.sent[into] = nil
            if let i = entries.firstIndex(where: { $0.id == intoId }) { news.removed.append(entries.remove(at: i).id) }
        }
        guard let i = entries.firstIndex(where: { $0.id.uuidString == from }) else { return }
        news.joined.append(SavedNews.Joined(from: entries[i].id, into: intoId))
        guard let j = entries.firstIndex(where: { $0.id == intoId }) else {
            entries[i].id = intoId
            if let sent { state.sent[into] = sent }
            return
        }
        let mine = noteTime(entries[i])
        if ms(mine) > ms(sent?.noteAt), ms(mine) > ms(noteTime(entries[j])) {
            entries[j].note = entries[i].note
            entries[j].noteAt = mine
        }
        entries.remove(at: i)
    }

    // MARK: Mending

    /// Before anything is sent. An older version of the app may have been back on this device: it writes
    /// the list without what it doesn't know. A note it dropped is put back, one written in it counts from
    /// now, and an entry it left out is asked for again. So is one this version can't read (see SavedEntries),
    /// which isn't in the list and so isn't sent either. Only what was deleted here is deleted elsewhere.
    static func mend(_ entries: inout [WordbankEntry], _ state: inout SavedSyncState, now: Date) -> Bool {
        var mended = false
        for i in entries.indices where entries[i].noteAt == nil {
            guard let sent = state.sent[entries[i].id.uuidString], let at = sent.noteAt else { continue }
            if entries[i].note == nil {
                entries[i].note = sent.note
                entries[i].noteAt = at
            } else {
                entries[i].noteAt = entries[i].note == sent.note ? at : max(now, at.addingTimeInterval(0.001))
            }
            mended = true
        }
        let here = Set(entries.map(\.id.uuidString))
        let missing = state.sent.keys.filter { !here.contains($0) }
        for id in missing { state.sent[id] = nil }
        if !missing.isEmpty { state.since = 0 }
        return mended
    }

    /// Whether to go through the whole list this time.
    static func isCheckDue(_ state: SavedSyncState, now: Date) -> Bool {
        guard let last = state.checkedAt else { return true }
        return abs(now.timeIntervalSince(last)) > checkEvery
    }

    /// The whole list was gone through and `seen` is all it has. What it lacks was lost there (an older
    /// copy put back): it goes up again.
    static func checked(_ seen: Set<String>, _ state: inout SavedSyncState, now: Date) {
        for id in state.sent.keys.filter({ !seen.contains($0) }) { state.sent[id] = nil }
        state.checkedAt = now
    }
}

extension WordbankSyncLogic {
    /// Deleted on another device: the server has no need to hear of it.
    static func forget(_ id: String, in state: inout WordbankSyncState) {
        state.sent[id] = nil
        state.remote[id] = nil
    }

    /// Two words are one: what is known of the one that goes is the other's.
    static func join(_ from: String, into: String, in state: inout WordbankSyncState) {
        if let sent = state.sent.removeValue(forKey: from), state.sent[into] == nil { state.sent[into] = sent }
        guard var remote = state.remote.removeValue(forKey: from), state.remote[into] == nil else { return }
        remote.id = into
        state.remote[into] = remote
    }
}

extension PracticeState {
    /// Two words are one: answers not sent yet are the other's.
    mutating func join(_ from: String, into: String) {
        if var word = words.removeValue(forKey: from), words[into] == nil {
            word.card.id = into
            words[into] = word
        }
        for i in unsent.indices where unsent[i].wordId == from { unsent[i].wordId = into }
        if last?.wordId == from { last?.wordId = into }
    }
}

extension PlaceLogic {
    /// The same place in this copy of a book: after an import its sections have new ids, and their files
    /// keep their names.
    static func inCopy(_ place: PublicationLocator, _ resources: [PublicationResource]) -> PublicationLocator {
        guard let id = SavedPassages.section(place.resourceId, href: place.href, in: resources) else { return place }
        var here = place
        here.resourceId = id
        return here
    }
}

extension SavedPassages {
    static func section(_ id: String, href: String?, in resources: [PublicationResource]) -> String? {
        if resources.contains(where: { $0.id == id }) { return id }
        guard let href else { return nil }
        return resources.first { $0.href == href }?.id
    }

    /// Highlights by the sections of this copy of the book, which may be an older or a newer one than they
    /// were saved in. One whose words the new file doesn't have keeps the section it was in.
    static func placed(_ list: [WordbankEntry], in resources: [PublicationResource]) -> [WordbankEntry] {
        list.map { (entry: WordbankEntry) -> WordbankEntry in
            guard entry.placeLost != true, let resource = entry.resourceId,
                  let here = section(resource, href: entry.href, in: resources) else { return entry }
            var placed = entry
            placed.resourceId = here
            return placed
        }
    }
}
