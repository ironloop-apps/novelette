import XCTest
@testable import Novelette

/// Two devices and a server, all in memory. The server follows the real one's rules (its own tests are
/// with it) as far as these need: what is the same is one, the later note stands, deleted stays deleted.
final class SavedSyncTests: XCTestCase {
    private final class Server {
        struct Row { var seq: Int; var record: SavedRecord; var deletedAt: Date? }
        var rows: [String: Row] = [:]
        private var last = 0

        private func put(_ record: SavedRecord, deletedAt: Date? = nil) {
            last += 1
            rows[record.id] = Row(seq: last, record: record, deletedAt: deletedAt)
        }

        private func isSame(_ a: SavedRecord, _ b: SavedRecord) -> Bool {
            a.publicationId == b.publicationId && a.resourceId == b.resourceId && a.word == b.word && a.quoteBefore == b.quoteBefore
        }

        private func resolve(_ id: String) -> String { rows[id]?.record.joined ?? id }

        private func later(_ old: SavedRecord, _ new: SavedRecord) -> SavedRecord {
            guard let at = PlaceLogic.date(new.noteAt), SavedSyncLogic.ms(at) > SavedSyncLogic.ms(PlaceLogic.date(old.noteAt)) else { return old }
            var record = old
            (record.note, record.noteAt) = (new.note, new.noteAt)
            return record
        }

        private func both(_ old: SavedRecord, _ new: SavedRecord) -> SavedRecord {
            let a = old.note ?? "", b = new.note ?? ""
            guard !a.isEmpty, !b.isEmpty, a != b else { return later(old, new) }
            var record = old
            let at = max(PlaceLogic.date(old.noteAt) ?? .distantPast, PlaceLogic.date(new.noteAt) ?? .distantPast)
            record.note = a + "\n\n" + b
            record.noteAt = SavedSyncLogic.stamp(at.addingTimeInterval(0.001))
            return record
        }

        func post(_ push: SavedPush) -> SavedPushReply {
            var joined: [String: String] = [:], deleted: [String] = []
            for d in push.deleted {
                let id = resolve(d.id)
                if rows[id]?.record.deleted == true { continue }
                // The text goes; the test keeps it to compare.
                var gone = rows[id]?.record ?? SavedRecord(id: id)
                gone.deleted = true
                put(gone, deletedAt: PlaceLogic.date(d.at))
            }
            for e in push.entries {
                let id = resolve(e.id)
                if let row = rows[id] {
                    if row.record.deleted == true { deleted.append(e.id); continue }
                    let merged = later(row.record, e)
                    if merged != row.record { put(merged) }
                    if id != e.id { joined[e.id] = id }
                } else if let row = rows.values.first(where: { $0.record.joined == nil && isSame($0.record, e) && $0.record.deleted != true }) {
                    var alias = SavedRecord(id: e.id)
                    alias.joined = row.record.id
                    put(alias)
                    put(both(row.record, e))
                    joined[e.id] = row.record.id
                } else if rows.values.contains(where: { isBuried(e, $0) }) {
                    var gone = SavedRecord(id: e.id)
                    gone.deleted = true
                    put(gone)
                    deleted.append(e.id)
                } else {
                    put(e)
                }
            }
            return SavedPushReply(joined: joined, deleted: deleted)
        }

        private func isBuried(_ e: SavedRecord, _ row: Row) -> Bool {
            guard row.record.deleted == true, let at = row.deletedAt, isSame(row.record, e), (e.note ?? "").isEmpty else { return false }
            return SavedSyncLogic.ms(PlaceLogic.date(e.createdAt)) <= SavedSyncLogic.ms(at)
        }

        func get(since asked: Int, limit: Int = 2) -> SavedPage {
            let since = asked > last ? 0 : asked
            let found = rows.values.filter { $0.seq > since }.sorted { $0.seq < $1.seq }
            let items = found.prefix(limit).map { (row: Row) -> SavedRecord in
                guard row.record.deleted == true else { return row.record }
                var gone = SavedRecord(id: row.record.id)
                gone.deleted = true
                return gone
            }
            return SavedPage(items: items, next: found.prefix(limit).last?.seq ?? since, whole: since == 0, more: found.count > limit)
        }
    }

    private final class Device {
        let server: Server
        var entries: [WordbankEntry] = []
        var state = SavedSyncState()
        var removed: [UUID] = []

        init(_ server: Server) { self.server = server }

        func save(_ text: String, _ minute: Double, note: String? = nil) {
            var e = SavedSyncTests.highlight(text, minute)
            if let note { (e.note, e.noteAt) = (note, SavedSyncTests.at(minute)) }
            entries.insert(e, at: 0)
        }

        func write(_ note: String, on text: String, _ minute: Double) {
            guard let i = entries.firstIndex(where: { $0.word == text }) else { return }
            let at = SavedSyncLogic.editTime(after: entries[i], now: SavedSyncTests.at(minute))
            (entries[i].note, entries[i].noteAt) = (SavedPassages.note(note), at)
        }

        func delete(_ text: String, _ minute: Double) {
            let ids = entries.filter { $0.word == text }.map(\.id)
            entries.removeAll { $0.word == text }
            SavedSyncLogic.deleted(ids, now: SavedSyncTests.at(minute), &state)
        }

        private func push() {
            var rounds = 0
            while let push = SavedSyncLogic.next(entries, state) {
                let news = SavedSyncLogic.pushed(push, server.post(push), &entries, &state)
                removed += news.removed
                rounds += 1
                XCTAssertLessThan(rounds, 20, "it goes on sending")
                if rounds >= 20 { return }
            }
        }

        /// As SavedSync does it.
        func sync(now: Date = SavedSyncTests.at(100)) {
            _ = SavedSyncLogic.mend(&entries, &state, now: now)
            push()
            if SavedSyncLogic.isCheckDue(state, now: now) { state.since = 0 }
            var seen: Set<String>?
            while true {
                let page = server.get(since: state.since)
                let items = page.items ?? []
                if page.whole == true { seen = [] }
                seen?.formUnion(items.map(\.id))
                removed += SavedSyncLogic.received(items, &entries, &state).removed
                state.since = page.next
                if page.more != true || items.isEmpty { break }
            }
            if let seen { SavedSyncLogic.checked(seen, &state, now: now) }
            push()
        }

        var shows: [String] { entries.map { $0.word + "|" + ($0.note ?? "") }.sorted() }
    }

    fileprivate static func at(_ minute: Double) -> Date { Date(timeIntervalSince1970: 1_796_000_000.123 + minute * 60) }

    fileprivate static func highlight(_ text: String, _ minute: Double) -> WordbankEntry {
        WordbankEntry(kind: .passage, word: text, sentence: text, publicationId: "b1", publicationTitle: "Notes", resourceId: "r1", progression: 0.2,
                      quoteBefore: "before " + text, quoteHighlight: text, quoteAfter: "after", createdAt: at(minute))
    }

    /// Every way to mix two lists that keeps each in its own order, as which list the next step is from.
    private func orders(_ a: Int, _ b: Int) -> [[Bool]] {
        if a == 0 { return [Array(repeating: false, count: b)] }
        if b == 0 { return [Array(repeating: true, count: a)] }
        let first = orders(a - 1, b).map { [true] + $0 }
        let second = orders(a, b - 1).map { [false] + $0 }
        return first + second
    }

    private typealias Step = (Device) -> Void

    /// Both devices act and come online in every order; both end up showing one of `ends`.
    private func inEveryOrder(_ name: String, known: [String] = [], pad: [Step], phone: [Step], ends: [[String]]) {
        for order in orders(pad.count, phone.count) {
            let server = Server()
            let one = Device(server), other = Device(server)
            for text in known { one.save(text, 0) }
            if !known.isEmpty { one.sync(); other.sync() }
            var i = 0, j = 0
            for isPad in order {
                if isPad { pad[i](one); i += 1 } else { phone[j](other); j += 1 }
            }
            for _ in 0..<2 { one.sync(); other.sync() }
            let which = order.map { $0 ? "A" : "B" }.joined()
            XCTAssertEqual(one.shows, other.shows, "\(name), \(which)")
            XCTAssertTrue(ends.contains(one.shows), "\(name), \(which): \(one.shows)")
            XCTAssertEqual(Set(one.entries.map(\.id)), Set(other.entries.map(\.id)), "\(name), \(which): under one id")
            XCTAssertNil(SavedSyncLogic.next(one.entries, one.state), "\(name), \(which): nothing left to send")
        }
    }

    private let sync: Step = { $0.sync() }

    // MARK: Two devices

    func testTheFirstTimeJoinsBothLists() {
        inEveryOrder("lists", pad: [{ $0.save("both", 1) }, { $0.save("pad", 2) }, sync], phone: [{ $0.save("both", 3) }, { $0.save("phone", 4) }, sync],
                     ends: [["both|", "pad|", "phone|"]])
        inEveryOrder("notes", pad: [{ $0.save("both", 1, note: "one") }, sync], phone: [{ $0.save("both", 2, note: "two") }, sync],
                     ends: [["both|one\n\ntwo"], ["both|two\n\none"]])
    }

    func testDeletedOnOneIsDeletedOnBoth() {
        inEveryOrder("offline for long", known: ["line", "other"], pad: [{ $0.delete("line", 10) }, sync], phone: [{ $0.write("mine", on: "other", 11) }, sync],
                     ends: [["other|mine"]])
        inEveryOrder("never seen before", pad: [{ $0.save("line", 1) }, sync, { $0.delete("line", 10) }, sync], phone: [{ $0.save("line", 2) }, sync], ends: [[]])
        inEveryOrder("on both", known: ["line"], pad: [{ $0.delete("line", 10) }, sync], phone: [{ $0.delete("line", 12) }, sync], ends: [[]])
    }

    func testHighlightedAgainAfterDeleting() {
        inEveryOrder("again", known: ["line"], pad: [{ $0.delete("line", 10) }, { $0.save("line", 12) }, sync], phone: [sync, sync], ends: [["line|"]])
    }

    func testTheLaterNoteStands() {
        inEveryOrder("both write", known: ["line"], pad: [{ $0.write("early", on: "line", 10) }, sync], phone: [{ $0.write("late", on: "line", 20) }, sync],
                     ends: [["line|late"]])
        inEveryOrder("cleared", known: ["line"], pad: [{ $0.write("early", on: "line", 10) }, sync], phone: [{ $0.write("", on: "line", 20) }, sync, sync],
                     ends: [["line|"]])
    }

    // MARK: One device

    func testNothingIsSentTwice() {
        let device = Device(Server())
        device.save("line", 1, note: "mine")
        device.sync()
        XCTAssertNil(SavedSyncLogic.next(device.entries, device.state))
        XCTAssertFalse(SavedSyncLogic.isCheckDue(device.state, now: Self.at(100)))
        XCTAssertTrue(SavedSyncLogic.isCheckDue(device.state, now: Self.at(100).addingTimeInterval(8 * 86_400)), "once a week all of it is gone through")
    }

    func testDeletionsGoFirst() {
        var state = SavedSyncState()
        SavedSyncLogic.deleted((0..<501).map { _ in UUID() }, now: Self.at(1), &state)
        let push = SavedSyncLogic.next([Self.highlight("line", 2)], state)
        XCTAssertEqual(push?.deleted.count, 500)
        XCTAssertEqual(push?.entries.count, 0, "one highlighted again would count as the one deleted")
    }

    func testWhatChangesOnTheWayIsSentNext() throws {
        let device = Device(Server())
        device.save("line", 1)
        let push = try XCTUnwrap(SavedSyncLogic.next(device.entries, device.state))
        let reply = device.server.post(push)
        device.write("written meanwhile", on: "line", 5)
        _ = SavedSyncLogic.pushed(push, reply, &device.entries, &device.state)
        XCTAssertEqual(SavedSyncLogic.next(device.entries, device.state)?.entries.first?.note, "written meanwhile")
        device.delete("line", 6)
        _ = SavedSyncLogic.pushed(push, reply, &device.entries, &device.state)
        XCTAssertEqual(SavedSyncLogic.next(device.entries, device.state)?.deleted.count, 1, "deleted while it was sent")
    }

    /// The version before this one wrote the list again, without the fields it doesn't know.
    func testAnOlderVersionWasBack() {
        let server = Server(), device = Device(server), other = Device(server)
        device.save("dropped", 1, note: "mine")
        device.save("edited", 2, note: "mine")
        device.save("left out", 3)
        device.sync()
        for i in device.entries.indices { device.entries[i].noteAt = nil; device.entries[i].href = nil }
        device.entries.removeAll { $0.word == "left out" }
        for i in device.entries.indices { device.entries[i].note = device.entries[i].word == "dropped" ? nil : "written in the old one" }
        device.sync()
        other.sync()
        XCTAssertEqual(device.shows, ["dropped|mine", "edited|written in the old one", "left out|"])
        XCTAssertEqual(other.shows, device.shows)
    }

    /// Kept in the file but not in the list: not sent, and not deleted anywhere. What the server has of one
    /// comes down again, and once it can be read here the two are one.
    func testAnEntryThatCantBeRead() throws {
        let server = Server(), device = Device(server), other = Device(server)
        device.save("line", 1, note: "mine")
        device.save("other", 2)
        device.sync()
        other.sync()
        device.save("never sent", 3)
        device.write("written since", on: "line", 4)

        let known = #""kind":"passage""#, strange = #""kind":"clip""#
        var parts: [String] = []
        for e in device.entries {
            let text = String(decoding: try JSONEncoder().encode(e), as: UTF8.self)
            parts.append(e.word == "other" ? text : text.replacingOccurrences(of: known, with: strange))
        }
        let file = "[" + parts.joined(separator: ",") + "]"
        var saved = try JSONDecoder().decode(SavedEntries.self, from: Data(file.utf8))
        XCTAssertEqual(saved.entries.map(\.word), ["other"])
        XCTAssertEqual(saved.unread.count, 2)

        device.entries = saved.entries
        _ = SavedSyncLogic.mend(&device.entries, &device.state, now: Self.at(50))
        XCTAssertNil(SavedSyncLogic.next(device.entries, device.state), "neither sent nor deleted")
        device.sync()
        other.sync()
        XCTAssertEqual(other.shows, ["line|mine", "other|"])
        XCTAssertTrue(other.removed.isEmpty)
        XCTAssertEqual(server.rows.count, 2)
        XCTAssertEqual(device.shows, ["line|mine", "other|"], "the server's copy is shown meanwhile")
        let since = device.state.since
        _ = SavedSyncLogic.mend(&device.entries, &device.state, now: Self.at(60))
        XCTAssertGreaterThan(since, 0)
        XCTAssertEqual(device.state.since, since, "the whole list isn't asked for every time")

        saved.entries = device.entries
        let kept = String(decoding: try JSONEncoder().encode(saved), as: UTF8.self)
        let later = try JSONDecoder().decode(SavedEntries.self, from: Data(kept.replacingOccurrences(of: strange, with: known).utf8))
        XCTAssertTrue(later.unread.isEmpty)
        XCTAssertEqual(later.entries.count, 3, "one of each")
        device.entries = later.entries
        device.sync()
        other.sync()
        XCTAssertEqual(device.shows, ["line|written since", "never sent|", "other|"])
        XCTAssertEqual(other.shows, device.shows)
    }

    /// The whole file couldn't be read: the list starts empty, and that deletes nothing.
    func testADamagedFileDeletesNothing() {
        let server = Server(), device = Device(server), other = Device(server)
        device.save("line", 1, note: "mine")
        device.save("other", 2)
        device.sync()
        other.sync()
        device.entries = []
        device.sync()
        other.sync()
        XCTAssertEqual(device.shows, ["line|mine", "other|"])
        XCTAssertEqual(other.shows, device.shows)
        XCTAssertTrue(other.removed.isEmpty)
    }

    func testAServerPutBackToAnOlderCopy() {
        let server = Server(), device = Device(server)
        device.save("old", 1)
        device.sync()
        let copy = server.rows
        device.save("new", 2)
        device.delete("old", 3)
        device.sync()
        server.rows = copy
        device.sync(now: Self.at(100).addingTimeInterval(8 * 86_400))
        device.sync(now: Self.at(100).addingTimeInterval(8 * 86_400))
        XCTAssertEqual(device.shows, ["new|"])
        XCTAssertEqual(server.rows.values.filter { $0.record.deleted != true }.map { $0.record.word ?? "" }, ["new"], "sent again, and the deleted one deleted")
    }

    func testTimes() {
        let date = Date(timeIntervalSince1970: 1_796_000_000.0070001)
        XCTAssertTrue(SavedSyncLogic.stamp(date).hasSuffix(".007Z"), SavedSyncLogic.stamp(date))
        XCTAssertEqual(SavedSyncLogic.ms(PlaceLogic.date(SavedSyncLogic.stamp(date))), SavedSyncLogic.ms(date))
        var e = Self.highlight("line", 50)
        XCTAssertNil(SavedSyncLogic.noteTime(e))
        e.note = "from before"
        XCTAssertEqual(SavedSyncLogic.noteTime(e), e.createdAt)
        XCTAssertGreaterThan(SavedSyncLogic.editTime(after: e, now: Self.at(1)), e.createdAt, "a clock that runs behind")
    }

    // MARK: Words and places

    func testAnotherDevicesWordTakesOverWhatIsKnown() {
        var words = WordbankSyncState()
        words.sent["b"] = "print"
        words.remote["b"] = RemoteWord(id: "b", word: "wan", status: "ready")
        WordbankSyncLogic.join("b", into: "a", in: &words)
        XCTAssertEqual(words.sent, ["a": "print"])
        XCTAssertEqual(words.remote["a"]?.id, "a")
        XCTAssertTrue(words.pendingDeletes.isEmpty, "nothing is deleted on the server")
        WordbankSyncLogic.forget("a", in: &words)
        XCTAssertEqual(words, WordbankSyncState())

        var practice = PracticeState()
        practice.take(PracticeCard(id: "b", word: "wan", meaning: "pale"))
        practice.answer("b", .good, answerId: "x", now: Self.at(1))
        practice.join("b", into: "a")
        XCTAssertEqual(practice.words["a"]?.card.id, "a")
        XCTAssertNil(practice.words["b"])
        XCTAssertEqual(practice.unsent.map(\.wordId), ["a"], "the answer isn't lost")
    }

    func testPlacesInAnotherCopyOfTheBook() {
        func file(_ id: String, _ href: String) -> PublicationResource { PublicationResource(id: id, href: href) }
        var e = Self.highlight("line", 1)
        e.href = "c1.xhtml"
        let new = [file("n0", "c0.xhtml"), file("n1", "c1.xhtml")]
        XCTAssertEqual(SavedPassages.placed([e], in: new)[0].resourceId, "n1", "imported again")
        XCTAssertEqual(SavedPassages.placed([e], in: [file("r1", "other.xhtml")])[0].resourceId, "r1", "the copy it was saved in")
        e.placeLost = true
        XCTAssertEqual(SavedPassages.placed([e], in: new)[0].resourceId, "r1", "its words aren't there")
        XCTAssertEqual(SavedPassages.place(e), .lost)
        XCTAssertFalse(e.opens)
        XCTAssertTrue(SavedPassages.lostNotice(e)?.contains("new file") == true)
        XCTAssertNil(SavedPassages.lostNotice(Self.highlight("line", 1)))
        let place = PublicationLocator(revisionId: "", resourceId: "r1", href: "c1.xhtml", progression: 0.5)
        XCTAssertEqual(PlaceLogic.inCopy(place, new).resourceId, "n1")
        XCTAssertEqual(PlaceLogic.inCopy(place, []).resourceId, "r1")
    }

    /// A place found again comes down with the new section; what this device alone knows stays.
    func testTheServersPlaceIsTaken() {
        let device = Device(Server())
        device.save("line", 1, note: "mine")
        device.sync()
        var record = SavedSyncLogic.record(device.entries[0])
        (record.resourceId, record.href, record.progression, record.quoteHighlight) = ("n1", "c1.xhtml", 0.7, "\u{201C}line\u{201D}")
        let news = SavedSyncLogic.received([record], &device.entries, &device.state)
        XCTAssertTrue(news.changed)
        let e = device.entries[0]
        XCTAssertEqual([e.resourceId, e.href, e.quoteHighlight, e.word, e.note], ["n1", "c1.xhtml", "\u{201C}line\u{201D}", "line", "mine"])
        XCTAssertTrue(SavedSyncLogic.received([record], &device.entries, &device.state).isEmpty, "the same again is no news")
        XCTAssertTrue(SavedSyncLogic.received([SavedRecord(id: "not-one-of-ours", kind: "word", word: "x")], &device.entries, &device.state).isEmpty)
    }
}
