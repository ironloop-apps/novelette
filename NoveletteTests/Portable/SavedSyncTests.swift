import XCTest
@testable import Novelette

/// Two devices and a server, all in memory. The server follows the real one's rules (its own tests are
/// with it) as far as these need: what is the same is one,
/// a note written over another replaces it, deleted stays deleted but for a note written since.
final class SavedSyncTests: XCTestCase {
    private final class Server {
        struct Row { var seq: Int; var record: SavedRecord; var deletedAt: Date? }
        var rows: [String: Row] = [:]
        /// Those given out, which a copy of the database has with it.
        var numbers: Set<Int> = []
        /// Goes on as the clock does, also when an older copy is put back.
        private var last = 0
        /// What it can't keep.
        var refuses: (SavedRecord) -> Bool = { _ in false }
        /// What makes it answer 400.
        var breaks: (SavedPush) -> Bool = { _ in false }

        private func put(_ record: SavedRecord, deletedAt: Date? = nil) {
            last += 1
            numbers.insert(last)
            var kept = record
            (kept.noteSeen, kept.since) = (nil, nil)
            rows[record.id] = Row(seq: last, record: kept, deletedAt: deletedAt)
        }

        private func isSame(_ a: SavedRecord, _ b: SavedRecord) -> Bool {
            a.publicationId == b.publicationId && a.resourceId == b.resourceId && a.word == b.word && a.quoteBefore == b.quoteBefore
        }

        private func resolve(_ id: String) -> String { rows[id]?.record.joined ?? id }

        private func later(_ old: SavedRecord, _ new: SavedRecord) -> SavedRecord {
            guard let at = new.noteAt, !(old.noteHas ?? []).contains(at) else { return old }
            if at == old.noteAt, (new.note ?? "") == (old.note ?? "") { return old }
            if let here = old.noteAt, new.noteSeen?.contains(where: { $0.at == here }) != true { return both(old, new) }
            var record = old
            (record.note, record.noteAt) = (new.note, at)
            return timed(record, old, new)
        }

        private func timed(_ record: SavedRecord, _ old: SavedRecord, _ new: SavedRecord) -> SavedRecord {
            var record = record
            let all: [String] = (old.noteHas ?? []) + (new.noteHas ?? []) + [old.noteAt, new.noteAt].compactMap { $0 }
            record.noteHas = Set(all).subtracting([record.noteAt ?? ""]).sorted()
            return record
        }

        private func both(_ old: SavedRecord, _ new: SavedRecord) -> SavedRecord {
            guard old.noteAt != nil || new.noteAt != nil else { return old }
            var record = old
            let over = (new.noteSeen ?? []).map { SavedSyncState.Sent(note: $0.note) }
            let one = SavedSyncLogic.both(old.note, PlaceLogic.date(old.noteAt) ?? .distantPast, new.note, PlaceLogic.date(new.noteAt) ?? .distantPast, over: over)
            record.note = one.note ?? ""
            record.noteAt = SavedSyncLogic.stamp(one.at)
            return timed(record, old, new)
        }

        private func isNoted(_ r: SavedRecord, after when: Date?) -> Bool {
            !(r.note ?? "").isEmpty && SavedSyncLogic.ms(PlaceLogic.date(r.noteAt)) > SavedSyncLogic.ms(when)
        }

        func post(_ push: SavedPush) -> SavedPushReply {
            var joined: [String: String] = [:], deleted: [String] = [], refused: [String] = []
            for d in push.deleted {
                let id = resolve(d.id)
                if rows[id]?.record.deleted == true { continue }
                if let row = rows[id], isNoted(row.record, after: PlaceLogic.date(d.at)) { put(row.record); continue }
                // The text goes; the test keeps it to compare.
                var gone = rows[id]?.record ?? SavedRecord(id: id)
                gone.deleted = true
                put(gone, deletedAt: PlaceLogic.date(d.at))
            }
            for e in push.entries {
                if refuses(e) { refused.append(e.id); continue }
                let id = resolve(e.id)
                if let row = rows[id] {
                    if row.record.deleted == true {
                        if isNoted(e, after: row.deletedAt) {
                            var back = e
                            back.id = id
                            put(back)
                            if id != e.id { joined[e.id] = id }
                        } else {
                            deleted.append(e.id)
                        }
                        continue
                    }
                    let merged = later(row.record, e)
                    if merged != row.record { put(merged) }
                    if id != e.id { joined[e.id] = id }
                } else if let row = rows.values.first(where: { $0.record.joined == nil && isSame($0.record, e) && $0.record.deleted != true }) {
                    var alias = SavedRecord(id: e.id)
                    alias.joined = row.record.id
                    put(alias)
                    put(both(row.record, e))
                    joined[e.id] = row.record.id
                } else if let row = rows.values.first(where: { $0.seq > (e.since ?? 0) && isBuried(e, $0) }) {
                    var gone = SavedRecord(id: e.id)
                    gone.deleted = true
                    put(gone, deletedAt: row.deletedAt)
                    deleted.append(e.id)
                } else {
                    put(e)
                }
            }
            return SavedPushReply(joined: joined, deleted: deleted, refused: refused)
        }

        private func isBuried(_ e: SavedRecord, _ row: Row) -> Bool {
            guard row.record.deleted == true, let at = row.deletedAt, isSame(row.record, e), (e.note ?? "").isEmpty else { return false }
            return SavedSyncLogic.ms(PlaceLogic.date(e.createdAt)) <= SavedSyncLogic.ms(at)
        }

        func get(since asked: Int, limit: Int = 2) -> SavedPage {
            let since = numbers.contains(asked) ? asked : 0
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
        var refused: [UUID] = []

        init(_ server: Server) { self.server = server }

        func save(_ text: String, _ minute: Double, note: String? = nil) {
            var e = SavedSyncTests.highlight(text, minute)
            if let note { (e.note, e.noteAt) = (note, SavedSyncTests.at(minute)) }
            entries.insert(e, at: 0)
            SavedSyncLogic.made(e.id, &state)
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
            var run = SavedRun()
            while let push = SavedSyncLogic.next(entries, state, run) {
                rounds += 1
                XCTAssertLessThan(rounds, 30, "it goes on sending")
                if rounds >= 30 { return }
                SavedSyncLogic.sending(push, &state)
                if server.breaks(push) {
                    SavedSyncLogic.turnedDown(push, &run)
                    continue
                }
                refused += SavedSyncLogic.taken(&run, &state).refused
                let news = SavedSyncLogic.pushed(push, server.post(push), &entries, &state)
                removed += news.removed
                refused += news.refused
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

    func testTwoNotesWrittenApartAreBothKept() {
        inEveryOrder("both write", known: ["line"], pad: [{ $0.write("early", on: "line", 10) }, sync], phone: [{ $0.write("late", on: "line", 20) }, sync],
                     ends: [["line|early\n\nlate"], ["line|late\n\nearly"]])
        inEveryOrder("cleared unseen", known: ["line"], pad: [{ $0.write("early", on: "line", 10) }, sync], phone: [{ $0.write("", on: "line", 20) }, sync],
                     ends: [["line|early"]])
    }

    func testANoteWrittenOverAnotherReplacesIt() {
        let server = Server(), pad = Device(server), phone = Device(server)
        pad.save("line", 1, note: "PAD")
        phone.save("line", 2, note: "PHONE")
        pad.sync()
        phone.sync()
        // The iPad hasn't seen the phone's yet.
        pad.write("PAD again", on: "line", 10)
        pad.sync()
        phone.sync()
        XCTAssertEqual(pad.shows, phone.shows)
        XCTAssertTrue(pad.shows[0].contains("PHONE") && pad.shows[0].contains("PAD again"), pad.shows[0])
        phone.write("tidied up", on: "line", 20)
        phone.sync()
        pad.sync()
        XCTAssertEqual(pad.shows, ["line|tidied up"])
        pad.write("", on: "line", 30)
        pad.sync()
        phone.sync()
        XCTAssertEqual(phone.shows, ["line|"])
    }

    /// The first push fails and the list still comes down: what isn't sent yet is not lost to the other's.
    func testAnotherNoteComesBeforeThisOneIsSent() {
        let server = Server(), pad = Device(server), phone = Device(server)
        pad.save("line", 1)
        pad.sync()
        phone.sync()
        phone.write("phone", on: "line", 10)
        phone.sync()
        pad.write("pad", on: "line", 8)
        let news = SavedSyncLogic.received(server.get(since: pad.state.since, limit: 50).items ?? [], &pad.entries, &pad.state)
        XCTAssertTrue(news.changed)
        XCTAssertEqual(pad.shows, ["line|phone\n\npad"])
        pad.sync()
        phone.sync()
        XCTAssertEqual(phone.shows, ["line|phone\n\npad"])
        XCTAssertEqual(pad.shows, phone.shows)
    }

    /// The server took a note and its answer was lost: written again, it isn't another's.
    func testALostAnswerDoublesNoNote() throws {
        let server = Server(), device = Device(server)
        device.save("line", 1)
        device.sync()
        device.write("first", on: "line", 5)
        let push = try XCTUnwrap(SavedSyncLogic.next(device.entries, device.state))
        SavedSyncLogic.sending(push, &device.state)
        _ = server.post(push)
        device.write("second", on: "line", 6)
        device.sync()
        XCTAssertEqual(device.shows, ["line|second"])
        XCTAssertEqual(server.rows.values.first?.record.note, "second")
    }

    /// Two entries turn out to be one while a note on the one that goes isn't sent yet.
    func testAnUnsentNoteGoesOverToTheOneThatStays() {
        var kept = Self.highlight("line", 1), other = Self.highlight("line", 2)
        (kept.note, kept.noteAt) = ("theirs", Self.at(20))
        (other.note, other.noteAt) = ("mine", Self.at(15))
        var entries = [other, kept], state = SavedSyncState()
        state.sent[kept.id.uuidString] = SavedSyncState.Sent(note: "theirs", noteAt: Self.at(20))
        state.sent[other.id.uuidString] = SavedSyncState.Sent(note: "older", noteAt: Self.at(10))
        let news = SavedSyncLogic.received([SavedRecord(id: other.id.uuidString, joined: kept.id.uuidString)], &entries, &state)
        XCTAssertEqual(news.joined, [SavedNews.Joined(from: other.id, into: kept.id)])
        XCTAssertEqual(entries.map(\.id), [kept.id])
        XCTAssertEqual(entries.first?.note, "theirs\n\nmine")
        XCTAssertEqual(SavedSyncLogic.next(entries, state)?.entries.first?.noteSeen, [SavedNote(note: "theirs", at: SavedSyncLogic.stamp(Self.at(20)))])
    }

    /// The answer to a note was lost, and the other device tidied up what had become of the two: what it took
    /// out stays out, whether the note is sent again first or the other's comes down first.
    func testWhatWasTidiedUpStaysOut() throws {
        for isPullFirst in [false, true] {
            let server = Server(), pad = Device(server), phone = Device(server)
            pad.save("line", 1)
            pad.sync()
            phone.sync()
            pad.write("a", on: "line", 5)
            pad.sync()
            phone.write("b", on: "line", 6)
            let push = try XCTUnwrap(SavedSyncLogic.next(phone.entries, phone.state))
            SavedSyncLogic.sending(push, &phone.state)
            _ = server.post(push)
            pad.sync()
            XCTAssertEqual(pad.shows, ["line|a\n\nb"])
            pad.write("c", on: "line", 10)
            pad.sync()
            if isPullFirst {
                _ = SavedSyncLogic.received(server.get(since: phone.state.since, limit: 50).items ?? [], &phone.entries, &phone.state)
                XCTAssertEqual(phone.shows, ["line|c"])
            }
            phone.sync()
            pad.sync()
            XCTAssertEqual(phone.shows, ["line|c"])
            XCTAssertEqual(pad.shows, phone.shows)
        }
    }

    /// One's own note is written again before the joined one came down: it takes the place of what it was.
    func testOnesOwnPartIsReplaced() {
        for isPullFirst in [false, true] {
            let server = Server(), pad = Device(server), phone = Device(server)
            pad.save("line", 1)
            pad.sync()
            phone.sync()
            phone.write("ok", on: "line", 5)
            phone.sync()
            pad.write("look into it", on: "line", 6)
            pad.sync()
            XCTAssertEqual(pad.shows, ["line|ok\n\nlook into it"], "not the ok inside a word")
            phone.write("ok then", on: "line", 7)
            if isPullFirst {
                _ = SavedSyncLogic.received(server.get(since: phone.state.since, limit: 50).items ?? [], &phone.entries, &phone.state)
            }
            phone.sync()
            pad.sync()
            XCTAssertEqual(phone.shows, ["line|ok then\n\nlook into it"])
            XCTAssertEqual(pad.shows, phone.shows)
        }
    }

    func testTwoNotesInOne() {
        func one(_ a: String, _ b: String, over: String...) -> String? {
            SavedSyncLogic.both(a, Self.at(1), b, Self.at(2), over: over.map { SavedSyncState.Sent(note: $0) }).note
        }
        XCTAssertEqual(one("one", "two"), "one\n\ntwo")
        XCTAssertEqual(one("one\n\ntwo", "two"), "one\n\ntwo")
        XCTAssertEqual(one("two", "one\n\ntwo"), "one\n\ntwo")
        XCTAssertEqual(one("one", ""), "one")
        XCTAssertEqual(one("one\n\nb\n\ntwo", "b2", over: "b"), "one\n\nb2\n\ntwo")
        XCTAssertEqual(one("one\n\nb\n\ntwo", "", over: "b"), "one\n\ntwo")
        XCTAssertEqual(one("b", "b2", over: "b"), "b2")
        XCTAssertEqual(one("one\n\nb", "one\n\nb2", over: "b"), "one\n\nb2")
        XCTAssertEqual(one("one", "b2", over: "b"), "one\n\nb2")
    }

    /// Another device's note came in while the sheet was open.
    func testANoteWrittenInASheetLeftOpen() {
        var e = Self.highlight("line", 1)
        XCTAssertEqual(SavedSyncLogic.written("new", over: "", on: e), "new")
        e.note = "old"
        XCTAssertEqual(SavedSyncLogic.written("new", over: "old", on: e), "new")
        XCTAssertNil(SavedSyncLogic.written(" ", over: "old", on: e))
        e.note = "theirs"
        XCTAssertEqual(SavedSyncLogic.written("new", over: "old", on: e), "theirs\n\nnew")
        XCTAssertEqual(SavedSyncLogic.written("", over: "old", on: e), "theirs", "cleared, but not that one")
        e.note = "theirs\n\nold"
        XCTAssertEqual(SavedSyncLogic.written("new", over: "old", on: e), "theirs\n\nnew")
    }

    // MARK: Deletions, notes and clocks

    func testANoteWrittenAfterTheDeletionBringsItBack() {
        inEveryOrder("later", known: ["line"], pad: [{ $0.delete("line", 10) }, sync], phone: [{ $0.write("kept", on: "line", 11) }, sync], ends: [["line|kept"]])
        inEveryOrder("earlier", known: ["line"], pad: [{ $0.delete("line", 10) }, sync], phone: [{ $0.write("before", on: "line", 9) }, sync], ends: [[]])
    }

    /// The deletion comes down before the note is sent: the server decides, not this device.
    func testAnUnsentNoteOnADeletedOne() {
        for (minute, end) in [(11.0, ["line|mine"]), (9.0, [])] as [(Double, [String])] {
            let server = Server(), pad = Device(server), phone = Device(server)
            pad.save("line", 1)
            pad.sync()
            phone.sync()
            pad.delete("line", 10)
            pad.sync()
            phone.write("mine", on: "line", minute)
            let news = SavedSyncLogic.received(server.get(since: phone.state.since, limit: 50).items ?? [], &phone.entries, &phone.state)
            XCTAssertTrue(news.removed.isEmpty)
            XCTAssertEqual(phone.shows, ["line|mine"])
            phone.sync()
            pad.sync()
            XCTAssertEqual(phone.shows, end)
            XCTAssertEqual(pad.shows, end)
            XCTAssertTrue(pad.state.deletes.isEmpty)
        }
    }

    func testHighlightedAgainWithASlowClock() {
        let server = Server(), pad = Device(server), phone = Device(server)
        pad.save("line", 1)
        pad.sync()
        phone.sync()
        pad.delete("line", 60)
        pad.sync()
        phone.sync()
        XCTAssertEqual(phone.shows, [])
        phone.save("line", 45)
        phone.sync()
        pad.sync()
        XCTAssertEqual(phone.shows, ["line|"], "it had heard of the deletion")
        XCTAssertEqual(pad.shows, phone.shows)
    }

    /// Made before the device heard of the deletion, and sent only after: it goes with it.
    func testMadeBeforeItHeardOfTheDeletion() {
        let server = Server(), pad = Device(server), phone = Device(server)
        pad.save("other", 0)
        pad.sync()
        phone.sync()
        phone.save("line", 1)
        pad.save("line", 2)
        pad.sync()
        pad.delete("line", 10)
        pad.sync()
        // Its push fails and its pull doesn't.
        phone.state.since = server.get(since: phone.state.since, limit: 50).next
        phone.sync()
        pad.sync()
        XCTAssertEqual(phone.shows, ["other|"])
        XCTAssertEqual(pad.shows, phone.shows)
    }

    // MARK: What the server doesn't take

    /// Every request is answered with an error, for days: that says nothing about what was sent.
    func testAServerThatTurnsDownEverything() {
        let server = Server(), pad = Device(server), phone = Device(server)
        pad.save("old", 0)
        pad.save("gone", 1)
        pad.sync()
        phone.sync()
        server.breaks = { _ in true }
        pad.delete("gone", 2)
        for (i, text) in ["a", "b", "c"].enumerated() { pad.save(text, Double(i + 3)) }
        for day in 0..<20 { pad.sync(now: Self.at(100).addingTimeInterval(Double(day) * 86_400)) }
        XCTAssertTrue(pad.refused.isEmpty)
        XCTAssertNil(pad.state.refused)
        XCTAssertEqual(pad.state.deletes.count, 1, "the server never heard of it")
        XCTAssertTrue(pad.state.gone.isEmpty)
        server.breaks = { _ in false }
        pad.sync()
        phone.sync()
        XCTAssertEqual(phone.shows, ["a|", "b|", "c|", "old|"])
    }

    /// With nothing to compare with, nothing is said of it; it is asked again.
    func testTheOnlyOneIsNeverGivenUp() {
        let server = Server(), pad = Device(server)
        server.breaks = { $0.entries.contains { $0.word == "bad" } }
        pad.save("bad", 1)
        for _ in 0..<3 { pad.sync() }
        XCTAssertTrue(pad.refused.isEmpty)
        XCTAssertNotNil(SavedSyncLogic.next(pad.entries, pad.state))
        pad.save("good", 2)
        pad.sync()
        XCTAssertEqual(pad.refused.count, 1)
        XCTAssertEqual(server.rows.count, 1)
    }

    /// A deletion that isn't taken holds up nothing, and isn't taken for done.
    func testADeletionThatIsNotTaken() {
        let server = Server(), pad = Device(server)
        pad.save("line", 1)
        pad.save("other", 2)
        pad.sync()
        server.breaks = { !$0.deleted.isEmpty }
        pad.delete("line", 3)
        pad.save("new", 4)
        pad.sync()
        XCTAssertEqual(server.rows.count, 3)
        XCTAssertEqual(pad.state.deletes.count, 1)
        XCTAssertTrue(pad.state.gone.isEmpty)
        XCTAssertEqual(pad.shows, ["new|", "other|"])
    }

    func testWhatCantBeKeptIsSaidOnce() {
        let server = Server(), pad = Device(server), phone = Device(server)
        server.refuses = { ($0.note ?? "").count > 10 }
        pad.save("long", 1, note: "far too long a note")
        pad.save("line", 2)
        for _ in 0..<3 { pad.sync() }
        phone.sync()
        XCTAssertEqual(pad.refused, pad.entries.filter { $0.word == "long" }.map(\.id))
        XCTAssertEqual(phone.shows, ["line|"])
        XCTAssertNil(SavedSyncLogic.next(pad.entries, pad.state), "not sent again as it is")
        pad.write("shorter", on: "long", 5)
        pad.sync()
        phone.sync()
        XCTAssertEqual(phone.shows, ["line|", "long|shorter"])
        XCTAssertEqual(pad.refused.count, 1)
    }

    /// One entry makes the whole request fail: the others go up all the same.
    func testOneThatBreaksTheRequest() {
        let server = Server(), pad = Device(server), phone = Device(server)
        server.breaks = { $0.entries.contains { $0.word == "bad" } }
        pad.save("gone", 0)
        pad.sync()
        pad.delete("gone", 1)
        for (i, text) in ["a", "b", "bad", "c", "d", "e"].enumerated() { pad.save(text, Double(i + 2)) }
        for _ in 0..<2 { pad.sync() }
        phone.sync()
        XCTAssertEqual(phone.shows, ["a|", "b|", "c|", "d|", "e|"])
        XCTAssertEqual(pad.refused.count, 1)
        XCTAssertEqual(pad.shows.count, 6, "it stays here")
        pad.sync(now: Self.at(100).addingTimeInterval(8 * 86_400))
        XCTAssertEqual(pad.refused.count, 1, "asked again once a week, and said once")
        XCTAssertNil(SavedSyncLogic.next(pad.entries, pad.state))
        XCTAssertTrue(pad.state.deletes.isEmpty)
        // A newer server takes it.
        server.breaks = { _ in false }
        pad.sync(now: Self.at(100).addingTimeInterval(16 * 86_400))
        phone.sync()
        XCTAssertEqual(phone.shows.count, 6)
        XCTAssertTrue(SavedSyncLogic.isAboutContents(400))
        XCTAssertFalse(SavedSyncLogic.isAboutContents(429), "that is about now")
    }

    func testTheNoticeOfWhatCantBeSent() {
        let one = Self.highlight("a line", 1), other = Self.highlight(String(repeating: "long ", count: 30), 2)
        XCTAssertNil(SavedSyncLogic.notice(ofRefused: [], in: [one]))
        XCTAssertEqual(SavedSyncLogic.notice(ofRefused: [one.id], in: [one, other])?.hasPrefix("\u{201C}a line\u{201D} couldn't be sent"), true)
        XCTAssertLessThan(SavedSyncLogic.notice(ofRefused: [other.id], in: [one, other])?.count ?? 999, 120)
        XCTAssertEqual(SavedSyncLogic.notice(ofRefused: [one.id, other.id], in: [one, other])?.hasPrefix("2 saved"), true)
    }

    func testTheListStaysInOrder() {
        var entries = [5.0, 3, 1].map { Self.highlight("\($0)", $0) }
        var state = SavedSyncState()
        let new = [2.0, 6, 0, 4].map { SavedSyncLogic.record(Self.highlight("\($0)", $0)) }
        let gone = SavedRecord(id: entries[1].id.uuidString, deleted: true)
        let news = SavedSyncLogic.received(new + [gone], &entries, &state)
        XCTAssertEqual(entries.map(\.word), ["6.0", "5.0", "4.0", "2.0", "1.0", "0.0"])
        XCTAssertEqual(news.removed.count, 1)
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
        let server = Server(), device = Device(server), other = Device(server)
        device.save("old", 1)
        device.sync()
        other.sync()
        let copy = (rows: server.rows, numbers: server.numbers)
        device.save("new", 2)
        device.delete("old", 3)
        device.sync()
        other.sync()
        (server.rows, server.numbers) = copy
        // One writes before the other looks.
        device.save("since", 4)
        device.sync()
        other.sync()
        XCTAssertTrue(other.shows.contains("since|"))
        for _ in 0..<2 { device.sync(); other.sync() }
        XCTAssertEqual(device.shows, ["new|", "since|"])
        XCTAssertEqual(other.shows, device.shows)
        let left = server.rows.values.filter { $0.record.deleted != true }.map { $0.record.word ?? "" }
        XCTAssertEqual(left.sorted(), ["new", "since"], "sent again, and the deleted one deleted")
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
