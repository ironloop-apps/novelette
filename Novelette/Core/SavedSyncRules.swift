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
    /// Only sent: the `noteAt` of each note this one was written over. One written without having seen the
    /// server's is kept beside it. Left out where this device knows nothing of the server's.
    var noteSeen: [String]?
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
    /// How far this device has heard of the others: what it saves after it heard of a deletion is new, even
    /// where its clock says otherwise.
    var since = 0

    var count: Int { entries.count + deleted.count }
}

struct SavedPushReply: Codable {
    /// Of those sent: the id each goes by from now on.
    var joined: [String: String]?
    /// Of those sent: deleted on another device.
    var deleted: [String]?
    /// Of those sent: what it can't keep, as a text is too long.
    var refused: [String]?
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
        /// Of notes that were sent without an answer: the server may have those too.
        var tried: [Date]?
    }
    var sent: [String: Sent] = [:]
    /// Deleted here, and the server doesn't know yet.
    var deletes: [String: Date] = [:]
    /// Deleted here, and it does. Kept for a server that is put back to an older copy of itself, however
    /// old: so none of these is ever safe to forget, but one that came back with a later note.
    var gone: [String: Date] = [:]
    /// What the server can't keep, by the time of its note then: sent again only with another note.
    var refused: [String: Int64]?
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
    /// Can't be sent. Said once of each.
    var refused: [UUID] = []
    /// Something was added or changed.
    var changed = false

    var isEmpty: Bool { removed.isEmpty && joined.isEmpty && refused.isEmpty && !changed }

    mutating func add(_ other: SavedNews) {
        removed += other.removed
        joined += other.joined
        refused += other.refused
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
        let whole = PlaceLogic.seconds.string(from: Date(timeIntervalSince1970: Double(all / 1000)))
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

    /// Two notes written apart are both kept, `a` first. Where neither has all of it, the result is a moment
    /// later than both, so every device takes it. The server does the same.
    static func both(_ a: String?, _ aAt: Date, _ b: String?, _ bAt: Date) -> (note: String?, at: Date) {
        let first = a ?? "", second = b ?? ""
        let isSecondLater: Bool = ms(bAt) > ms(aAt)
        let later: String = isSecondLater ? second : first
        let laterAt: Date = isSecondLater ? bAt : aAt
        let all: String
        if second.isEmpty || first.contains(second) {
            all = first
        } else if first.isEmpty || second.contains(first) {
            all = second
        } else {
            all = first + "\n\n" + second
        }
        let at: Date = all == later ? laterAt : laterAt.addingTimeInterval(0.001)
        return (SavedPassages.note(all), at)
    }

    /// The note to keep of one written here over `before`, which may not be the entry's any more.
    static func written(_ note: String, over before: String, on e: WordbankEntry) -> String? {
        let new = SavedPassages.note(note)
        guard let now = e.note, now != SavedPassages.note(before) else { return new }
        return both(now, e.createdAt, new, e.createdAt).note
    }

    // MARK: Sending

    /// `sent`: what the server is known to have of it.
    static func record(_ e: WordbankEntry, over sent: SavedSyncState.Sent? = nil) -> SavedRecord {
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
            if let sent {
                var seen: [Date] = sent.tried ?? []
                if let before = sent.noteAt { seen.append(before) }
                r.noteSeen = seen.map(stamp)
            }
        }
        return r
    }

    /// The next request: deletions, then what is new or has a later note than the server's. Nil when it
    /// has everything. `most`: how much of it at once, after the server took nothing of more.
    static func next(_ entries: [WordbankEntry], _ state: SavedSyncState, most: Int? = nil) -> SavedPush? {
        var push = SavedPush(since: state.since)
        for id in state.deletes.keys.sorted().prefix(most ?? deletions) {
            push.deleted.append(SavedPush.Deletion(id: id, at: stamp(state.deletes[id] ?? Date())))
        }
        // All deletions go before any entry: words highlighted again would count as the ones just deleted.
        if state.deletes.count <= push.deleted.count {
            var room: Int = batch
            if let most { room = most - push.deleted.count }
            for e in entries {
                if push.entries.count >= room { break }
                let sent = state.sent[e.id.uuidString]
                if isDue(e, sent, state) { push.entries.append(record(e, over: sent)) }
            }
        }
        return push.count == 0 ? nil : push
    }

    private static func isDue(_ e: WordbankEntry, _ sent: SavedSyncState.Sent?, _ state: SavedSyncState) -> Bool {
        let at: Int64 = ms(noteTime(e))
        if let refused = state.refused?[e.id.uuidString] { return at > refused }
        guard let sent else { return true }
        return at > ms(sent.noteAt)
    }

    /// `push` is on its way, and maybe its answer never comes: the notes in it are then known for this
    /// device's own.
    static func sending(_ push: SavedPush, _ state: inout SavedSyncState) {
        for r in push.entries {
            guard var sent = state.sent[r.id], let at = PlaceLogic.date(r.noteAt) else { continue }
            let tried: [Date] = sent.tried ?? []
            if tried.contains(at) { continue }
            sent.tried = tried + [at]
            state.sent[r.id] = sent
        }
    }

    /// Whether an answer says that what was sent can't be taken, and not that it can't be just now.
    static func isAboutContents(_ status: Int) -> Bool { [400, 413, 422].contains(status) }

    /// The server took nothing of `push`, for what is in it: half as much next, down to the one it is about,
    /// which is left out from then on.
    static func turnedDown(_ push: SavedPush, _ most: inout Int?, _ state: inout SavedSyncState) -> SavedNews {
        var news = SavedNews()
        guard push.count <= 1 else {
            most = push.count / 2
            return news
        }
        for d in push.deleted { state.gone[d.id] = state.deletes.removeValue(forKey: d.id) }
        for r in push.entries { refuse(r, &state, &news) }
        return news
    }

    /// It took this much: more again next.
    static func more(than most: Int?) -> Int? {
        guard let most, most < batch else { return nil }
        return most * 2
    }

    private static func refuse(_ r: SavedRecord, _ state: inout SavedSyncState, _ news: inout SavedNews) {
        // Deleted here meanwhile.
        guard state.deletes[r.id] == nil, let id = UUID(uuidString: r.id) else { return }
        var refused: [String: Int64] = state.refused ?? [:]
        if refused[r.id] == nil { news.refused.append(id) }
        refused[r.id] = ms(PlaceLogic.date(r.noteAt))
        state.refused = refused
    }

    /// What a person is told of those.
    static func notice(ofRefused ids: [UUID], in entries: [WordbankEntry]) -> String? {
        let list = entries.filter { ids.contains($0.id) }
        guard let first = list.first else { return nil }
        if list.count > 1 { return "\(list.count) saved words and highlights couldn't be sent to your other devices. They stay on this one." }
        let words = first.word.trimmingCharacters(in: .whitespacesAndNewlines)
        let short: String = words.count > 40 ? String(words.prefix(40)) + "\u{2026}" : words
        return "\u{201C}\(short)\u{201D} couldn't be sent to your other devices. It stays on this one."
    }

    /// The server has taken `push` in. What changed here meanwhile is still to be sent.
    static func pushed(_ push: SavedPush, _ reply: SavedPushReply, _ entries: inout [WordbankEntry], _ state: inout SavedSyncState) -> SavedNews {
        for d in push.deleted {
            state.gone[d.id] = state.deletes.removeValue(forKey: d.id) ?? PlaceLogic.date(d.at)
        }
        var news = SavedNews()
        let refused = Set<String>(reply.refused ?? [])
        for r in push.entries where state.deletes[r.id] == nil {
            if refused.contains(r.id) {
                refuse(r, &state, &news)
            } else {
                state.refused?[r.id] = nil
                state.sent[r.id] = SavedSyncState.Sent(note: note(r), noteAt: PlaceLogic.date(r.noteAt))
            }
        }
        var list = SavedList(entries)
        for (from, into) in (reply.joined ?? [:]).sorted(by: { $0.key < $1.key }) {
            join(from, into, &list, &state, &news)
        }
        for id in reply.deleted ?? [] { remove(id, &list, &state, &news) }
        if list.isChanged { entries = list.all }
        return news
    }

    private static func note(_ r: SavedRecord) -> String? { r.note.flatMap(SavedPassages.note) }

    // MARK: Deleting here

    static func deleted(_ ids: [UUID], now: Date, _ state: inout SavedSyncState) {
        for id in ids.map(\.uuidString) {
            state.sent[id] = nil
            state.refused?[id] = nil
            if state.deletes[id] == nil { state.deletes[id] = now }
        }
    }

    // MARK: Taking in

    /// One page of what the others did.
    static func received(_ items: [SavedRecord], _ entries: inout [WordbankEntry], _ state: inout SavedSyncState) -> SavedNews {
        var news = SavedNews()
        var list = SavedList(entries)
        for r in items {
            // Ids are written one way here; another's would not be found again on the server.
            guard let id = UUID(uuidString: r.id), id.uuidString == r.id else { continue }
            if let into = r.joined {
                join(r.id, into, &list, &state, &news)
            } else if r.deleted == true {
                remove(r.id, &list, &state, &news)
            } else if state.deletes[r.id] == nil {
                if let when = state.gone[r.id], !isNoted(r, after: when) {
                    // The server was put back to before it was deleted.
                    state.deletes[r.id] = when
                } else {
                    state.gone[r.id] = nil
                    take(r, id, &list, &state, &news)
                }
            }
        }
        if list.isChanged { entries = list.all }
        return news
    }

    /// Whether another device wrote a note on it after it was deleted here. Then it is back.
    private static func isNoted(_ r: SavedRecord, after when: Date) -> Bool {
        note(r) != nil && ms(PlaceLogic.date(r.noteAt)) > ms(when)
    }

    private static func take(_ r: SavedRecord, _ id: UUID, _ list: inout SavedList, _ state: inout SavedSyncState, _ news: inout SavedNews) {
        let theirs = PlaceLogic.date(r.noteAt)
        let before = state.sent[r.id]
        if let old = list[id] {
            var e = old
            fill(&e, from: r)
            if let theirs {
                let mine = noteTime(old)
                if let mine, let before, ms(mine) > ms(before.noteAt), !isSeen(theirs, before) {
                    // One written here isn't sent yet, and another device wrote one meanwhile.
                    let one = both(note(r), theirs, old.note, mine)
                    e.note = one.note
                    e.noteAt = one.at
                } else if ms(theirs) >= ms(mine) {
                    e.note = note(r)
                    e.noteAt = theirs
                }
            }
            if e != old {
                list.put(e)
                news.changed = true
            }
        } else {
            guard let new = entry(r, id) else { return }
            list.add(new)
            news.changed = true
        }
        state.sent[r.id] = SavedSyncState.Sent(note: note(r), noteAt: theirs, tried: before?.tried)
    }

    private static func isSeen(_ at: Date, _ sent: SavedSyncState.Sent) -> Bool {
        if ms(at) == ms(sent.noteAt) { return true }
        return (sent.tried ?? []).contains { ms($0) == ms(at) }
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

    private static func remove(_ id: String, _ list: inout SavedList, _ state: inout SavedSyncState, _ news: inout SavedNews) {
        let sent = state.sent.removeValue(forKey: id)
        state.deletes[id] = nil
        guard let known = UUID(uuidString: id), let e = list[known] else { return }
        // A note was written here that the server doesn't have: it is sent, and the server says whether it was
        // written after the deletion.
        if e.note != nil, ms(noteTime(e)) > ms(sent?.noteAt) { return }
        list.remove(known)
        news.removed.append(known)
    }

    /// Two are one. A note not sent yet and a deletion go over to the one that stays.
    private static func join(_ from: String, _ into: String, _ list: inout SavedList, _ state: inout SavedSyncState, _ news: inout SavedNews) {
        guard let fromId = UUID(uuidString: from), let intoId = UUID(uuidString: into), fromId != intoId else { return }
        let sent = state.sent.removeValue(forKey: from)
        if let when = state.deletes.removeValue(forKey: from) {
            state.deletes[into] = state.deletes[into] ?? when
            state.sent[into] = nil
            if list[intoId] != nil {
                list.remove(intoId)
                news.removed.append(intoId)
            }
        }
        guard let old = list[fromId] else { return }
        news.joined.append(SavedNews.Joined(from: fromId, into: intoId))
        guard var kept = list[intoId] else {
            list.rename(fromId, to: intoId)
            if let sent { state.sent[into] = sent }
            return
        }
        if old.note != nil, let mine = noteTime(old), ms(mine) > ms(sent?.noteAt) {
            let one = both(kept.note, noteTime(kept) ?? .distantPast, old.note, mine)
            kept.note = one.note
            kept.noteAt = one.at
            list.put(kept)
        }
        list.remove(fromId)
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

/// The list while a page of changes is worked in: each entry is found by its id at once, and the list is put
/// together again only at the end. All of it is on the main thread, and a first page can be long.
private struct SavedList {
    private var entries: [WordbankEntry?]
    private var places: [UUID: Int] = [:]
    /// Those from here on are new, in no order.
    private let known: Int
    private(set) var isChanged = false

    init(_ list: [WordbankEntry]) {
        entries = list
        known = list.count
        places.reserveCapacity(list.count)
        for (i, e) in list.enumerated() where places[e.id] == nil { places[e.id] = i }
    }

    subscript(id: UUID) -> WordbankEntry? {
        guard let i = places[id] else { return nil }
        return entries[i]
    }

    /// In the place of the one with its id.
    mutating func put(_ e: WordbankEntry) {
        guard let i = places[e.id] else { return }
        entries[i] = e
        isChanged = true
    }

    mutating func add(_ e: WordbankEntry) {
        places[e.id] = entries.count
        entries.append(e)
        isChanged = true
    }

    mutating func remove(_ id: UUID) {
        guard let i = places.removeValue(forKey: id) else { return }
        entries[i] = nil
        isChanged = true
    }

    mutating func rename(_ id: UUID, to new: UUID) {
        guard let i = places.removeValue(forKey: id) else { return }
        entries[i]?.id = new
        places[new] = i
        isChanged = true
    }

    /// The latest first: a new one comes before the first that is older.
    var all: [WordbankEntry] {
        let new: [WordbankEntry] = entries[known...].compactMap { $0 }.sorted { $0.createdAt > $1.createdAt }
        var out: [WordbankEntry] = []
        out.reserveCapacity(entries.count)
        var i = 0
        for case let e? in entries[..<known] {
            while i < new.count, new[i].createdAt > e.createdAt {
                out.append(new[i])
                i += 1
            }
            out.append(e)
        }
        out += new[i...]
        return out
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
