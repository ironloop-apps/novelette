import Foundation
@testable import Novelette

/// Highlights and saved words on two devices: added, changed, noted, deleted, pushes answered
/// partly or not at all, pages of news in between, and restarts at any moment.
@MainActor
final class SavedArea: Area {
    static let title = "Saved"

    static let startDays: [(Int, Int, Int)] = [(2027, 1, 11), (2027, 6, 15)]
    static let skews: [TimeInterval] = [0, 5, -5, 120, -120]

    // day, iPad clock skew, starting entries, page limit (2 or 3)
    static let setup = [startDays.count, skews.count, 3, 2]

    enum Do: Int, CaseIterable {
        case save, writeNote, clearNote, delete, pushStep, pullPage, sync, restart,
             oldVersion, badEntry, serverRestore, serverLimit, toggleNet, wait, passagesCheck
    }

    static let ops: [Op] = Do.allCases.map { d in
        switch d {
        case .save: Op(name: "save", weight: 20, a: 5, b: 3, kind: "save", choosesFirst: true)
        case .writeNote: Op(name: "writeNote", weight: 18, a: 5, b: 5, kind: "note", choosesFirst: true)
        case .clearNote: Op(name: "clearNote", weight: 7, a: 5, kind: "clear", choosesFirst: true)
        case .delete: Op(name: "delete", weight: 10, a: 5, kind: "delete", choosesFirst: true)
        case .pushStep: Op(name: "pushStep", weight: 14, a: 5, kind: "push")
        case .pullPage: Op(name: "pullPage", weight: 14, a: 2, kind: "pull")
        case .sync: Op(name: "sync", weight: 12, kind: "sync")
        case .restart: Op(name: "restart", weight: 8, kind: "restart")
        case .oldVersion: Op(name: "oldVersion", weight: 3, a: 3, kind: "oldVersion")
        case .badEntry: Op(name: "badEntry", weight: 3, a: 2, kind: "badEntry")
        case .serverRestore: Op(name: "serverRestore", weight: 2, kind: "restore")
        case .serverLimit: Op(name: "serverLimit", weight: 4, a: 3, kind: "serverLimit")
        case .toggleNet: Op(name: "toggleNet", weight: 5, a: 2, kind: "net")
        case .wait: Op(name: "wait", weight: 10, a: Stage.waits.count)
        case .passagesCheck: Op(name: "passagesCheck", weight: 4)
        }
    }

    init() {}

    // MARK: Server Model

    private struct Server {
        struct Row { var seq: Int; var record: SavedRecord; var deletedAt: Date? }
        var rows: [String: Row] = [:]
        var numbers: Set<Int> = []
        var last = 0
        var pageLimit = 2
        var down = false
        var maxNoteLength: Int? = nil
        var rejectWord: String? = nil
        var backup: (rows: [String: Row], numbers: Set<Int>)?

        mutating func put(_ record: SavedRecord, deletedAt: Date? = nil) {
            last += 1
            numbers.insert(last)
            var kept = record
            kept.noteSeen = nil
            kept.since = nil
            rows[record.id] = Row(seq: last, record: kept, deletedAt: deletedAt)
        }

        private func isSame(_ a: SavedRecord, _ b: SavedRecord) -> Bool {
            a.publicationId == b.publicationId && a.resourceId == b.resourceId && a.word == b.word && a.quoteBefore == b.quoteBefore
        }

        private func resolve(_ id: String) -> String { rows[id]?.record.joined ?? id }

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
            let one = SavedSyncLogic.both(
                old.note, PlaceLogic.date(old.noteAt) ?? .distantPast,
                new.note, PlaceLogic.date(new.noteAt) ?? .distantPast,
                over: over
            )
            record.note = one.note ?? ""
            record.noteAt = SavedSyncLogic.stamp(one.at)
            return timed(record, old, new)
        }

        private func later(_ old: SavedRecord, _ new: SavedRecord) -> SavedRecord {
            guard let at = new.noteAt, !(old.noteHas ?? []).contains(at) else { return old }
            if at == old.noteAt, (new.note ?? "") == (old.note ?? "") { return old }
            if let here = old.noteAt, new.noteSeen?.contains(where: { $0.at == here }) != true { return both(old, new) }
            var record = old
            (record.note, record.noteAt) = (new.note, at)
            return timed(record, old, new)
        }

        private func isNoted(_ r: SavedRecord, after when: Date?) -> Bool {
            !(r.note ?? "").isEmpty && SavedSyncLogic.ms(PlaceLogic.date(r.noteAt)) > SavedSyncLogic.ms(when)
        }

        private func isBuried(_ e: SavedRecord, _ row: Row) -> Bool {
            guard row.record.deleted == true, let at = row.deletedAt, isSame(row.record, e), (e.note ?? "").isEmpty else { return false }
            return SavedSyncLogic.ms(PlaceLogic.date(e.createdAt)) <= SavedSyncLogic.ms(at)
        }

        func refuses(_ r: SavedRecord) -> Bool {
            if let max = maxNoteLength, (r.note ?? "").count > max { return true }
            return false
        }

        func breaks(_ push: SavedPush) -> Bool {
            if let bad = rejectWord, push.entries.contains(where: { $0.word == bad }) { return true }
            return false
        }

        mutating func post(_ push: SavedPush) -> SavedPushReply {
            var joined: [String: String] = [:], deleted: [String] = [], refused: [String] = []
            for d in push.deleted {
                let id = resolve(d.id)
                if rows[id]?.record.deleted == true { continue }
                if let row = rows[id], isNoted(row.record, after: PlaceLogic.date(d.at)) {
                    put(row.record)
                    continue
                }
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

        func get(since asked: Int) -> SavedPage {
            let since = numbers.contains(asked) ? asked : 0
            let found = rows.values.filter { $0.seq > since }.sorted { $0.seq < $1.seq }
            let items = found.prefix(pageLimit).map { (row: Row) -> SavedRecord in
                guard row.record.deleted == true else { return row.record }
                var gone = SavedRecord(id: row.record.id)
                gone.deleted = true
                return gone
            }
            return SavedPage(items: items, next: found.prefix(pageLimit).last?.seq ?? since, whole: since == 0, more: found.count > pageLimit)
        }
    }

    // MARK: Device State

    private final class DeviceState {
        var online = true
        var entries: [WordbankEntry] = []
        var unread: [KeptJSON] = []
        var state = SavedSyncState()
        var run = SavedRun()
        var pullingSeen: Set<String>? = nil
        var isPulling = false
        var refusedIds: Set<UUID> = []

        func copy() -> DeviceState {
            let c = DeviceState()
            c.online = online
            c.entries = entries
            c.unread = unread
            c.state = state
            c.run = run
            c.pullingSeen = pullingSeen
            c.isPulling = isPulling
            c.refusedIds = refusedIds
            return c
        }
    }

    private struct Truth {
        var words: [String] = []
        var concurrentNotes: Set<String> = []
        var noteTouchedBy: [String: Set<Int>] = [:]
        var deletedBy: [String: Set<Int>] = [:]
        var savedAfterSyncBy: [String: Set<Int>] = [:]
        var concurrentDeleteSave: Set<String> = []
        var restoredBackup = false
        /// Versions that don't write when a note was made can't say which is newer.
        var oldVersion = false
        var strangeCount = [0, 0]
        /// Nobody types the very same note twice, so each one is its own.
        var typed = 0
        /// Notes nobody has written over, cleared or deleted, and their word.
        var standing: [String: String] = [:]
        mutating func replaced(_ note: String?) {
            guard let note else { return }
            standing = standing.filter { !note.contains($0.key) }
        }
        mutating func dropped(_ word: String) { standing = standing.filter { $0.value != word } }
    }

    private static let wordPool = ["lantern", "harbour", "ember", "foghorn", "tide"]
    private static let notePool = ["early clue", "storm scene", "tidy note", "very long note that exceeds twenty five chars", "check chapter 2"]

    private var server = Server()
    private var devs: [DeviceState] = []
    private var truth = Truth()
    private var stage: Stage!

    private struct Snapshot {
        let server: Server
        let devs: [DeviceState]
        let truth: Truth
    }

    func snapshot() -> Any { Snapshot(server: server, devs: devs.map { $0.copy() }, truth: truth) }
    func restore(_ snap: Any) {
        guard let s = snap as? Snapshot else { return }
        server = s.server
        devs = s.devs.map { $0.copy() }
        truth = s.truth
    }

    // MARK: Lifecycle

    func play(_ s: Situation, on stage: Stage) async {
        self.stage = stage
        let v = s.setup
        stage.begin(zone: 0, day: Self.startDays[v[0]], minute: 600, skew: Self.skews[v[1]], seed: 29)
        server = Server()
        server.pageLimit = v[3] == 0 ? 2 : 3
        devs = [DeviceState(), DeviceState()]
        truth = Truth()
        let initial = v[2]
        for i in 0..<initial {
            saveEntry(dev: 0, wordIdx: i, kindIdx: i % 2, noteIdx: nil)
        }
        if initial > 0 {
            syncAll(dev: 0)
            syncAll(dev: 1)
            server.backup = (server.rows, server.numbers)
        }
        stage.say(nil, "\(initial) saved initially, page size \(server.pageLimit), iPad skew \(Int(stage.skews[1]))s")
        for (i, step) in s.steps.enumerated() {
            stage.step = i
            stage.pass(20)
            perform(step)
        }
        stage.step = s.steps.count
    }

    func finish(padFirst: Bool) async {
        let order = padFirst ? [1, 0] : [0, 1]
        server.down = false
        server.maxNoteLength = nil
        server.rejectWord = nil
        for d in 0..<2 {
            devs[d].online = true
            devs[d].run = SavedRun()
            // Force a full check if any entries were restored or refused previously so everything settles.
            if SavedSyncLogic.isCheckDue(devs[d].state, now: stage.now(for: d)) {
                devs[d].state.since = 0
            }
        }
        for _ in 0..<4 {
            for d in order { syncAll(dev: d) }
        }
        // If a backup was put back or weekly check became due, do one check pass.
        for d in order {
            if devs[d].state.refused?.isEmpty == false || truth.restoredBackup {
                devs[d].state.since = 0
                syncAll(dev: d)
            }
        }
        for _ in 0..<2 {
            for d in order { syncAll(dev: d) }
        }
    }

    func checkEnd() -> [String: String] {
        var out: [String: String] = [:]
        for d in 0..<2 {
            let pending = SavedSyncLogic.next(devs[d].entries, devs[d].state)
            stage.check("saved.nothingLeft", pending == nil,
                        "After syncing, nothing remains unsent",
                        expected: "nil on \(Stage.deviceNames[d])",
                        got: "\(pending?.count ?? 0) waiting")
            stage.check("saved.deletesEmpty", devs[d].state.deletes.isEmpty,
                        "After syncing, no pending deletions remain",
                        expected: "empty deletes on \(Stage.deviceNames[d])",
                        got: "\(devs[d].state.deletes.keys.sorted())")
            stage.check("saved.unreadKept", devs[d].unread.count == truth.strangeCount[d],
                        "Unreadable entries from newer versions stay untouched in the file",
                        expected: "\(truth.strangeCount[d])", got: "\(devs[d].unread.count)")
        }

        func view(_ d: Int) -> [String] {
            devs[d].entries.map { "\($0.word)|\($0.note ?? "")" }.sorted()
        }
        let v0 = view(0), v1 = view(1)
        stage.check("saved.sameList", v0 == v1,
                    "Once both devices have synced, both show the same words and notes",
                    expected: "\(v0)", got: "\(v1)")

        let ids0 = Set(devs[0].entries.map(\.id)), ids1 = Set(devs[1].entries.map(\.id))
        stage.check("saved.sameIDs", ids0 == ids1,
                    "Joined entries settle under one id on both devices",
                    expected: "\(ids0.count) matching ids", got: "\(ids0.symmetricDifference(ids1).count) differing")

        if !truth.restoredBackup, !truth.oldVersion, devs.allSatisfy({ $0.refusedIds.isEmpty }) {
            let kept = devs.map { $0.entries.compactMap(\.note).joined(separator: "\n") }
            // A word deleted on one device takes the other's note with it, or not: that hangs on their clocks.
            let lost = truth.standing.filter { truth.deletedBy[$0.value] == nil }.keys.sorted()
                .filter { note in kept.contains { !$0.contains(note) } }
            stage.check("saved.noteKept", lost.isEmpty,
                        "A note nobody replaced, cleared or deleted is on both devices in the end",
                        expected: "none lost", got: "\(lost)")
        }

        // After an older copy of the server the order may show until its weekly check; that isn't promised.
        if truth.restoredBackup { return out }
        for item in v0 {
            let parts = item.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let word = parts[0], note = parts.count > 1 ? parts[1] : ""
            if truth.concurrentDeleteSave.contains(word) || truth.deletedBy[word]?.isEmpty == false { continue }
            // Of notes changed on both at once only this is promised: none is lost, both devices show the same.
            if truth.concurrentNotes.contains(word) { continue }
            out["saved.\(word)"] = note
        }
        return out
    }

    // MARK: Operations

    private func perform(_ s: Step) {
        let d = s.dev
        switch Do(rawValue: s.op) {
        case .save:
            saveEntry(dev: d, wordIdx: s.a, kindIdx: s.b, noteIdx: s.b == 2 ? 0 : nil)
        case .writeNote:
            writeNote(dev: d, wordIdx: s.a, noteIdx: s.b)
        case .clearNote:
            clearNote(dev: d, wordIdx: s.a)
        case .delete:
            deleteEntry(dev: d, wordIdx: s.a)
        case .pushStep:
            pushOne(dev: d, mode: s.a)
        case .pullPage:
            pullOnePage(dev: d, allPages: s.a == 1)
        case .sync:
            syncAll(dev: d)
        case .restart:
            restart(dev: d)
        case .oldVersion:
            simulateOldVersion(dev: d, mode: s.a)
        case .badEntry:
            if s.a == 0 {
                let strange = KeptJSON.fields(["id": .text(stage.nextUUID().uuidString), "kind": .text("clip"), "word": .text("audio")])
                devs[d].unread.append(strange)
                truth.strangeCount[d] += 1
                stage.say(d, "has an entry from a newer version in its file")
            } else {
                // Damaged whole file -> starts empty without deleting on server.
                truth.standing = [:]
                devs[d].entries = []
                _ = SavedSyncLogic.mend(&devs[d].entries, &devs[d].state, now: stage.now(for: d))
                stage.say(d, "file was unreadable; mends without deleting server copies")
            }
        case .serverRestore:
            if let b = server.backup {
                server.rows = b.rows
                server.numbers = b.numbers
                truth.restoredBackup = true
                stage.say(nil, "server is put back to an older copy")
            } else {
                server.backup = (server.rows, server.numbers)
                stage.say(nil, "server saves a backup copy")
            }
        case .serverLimit:
            if s.a == 0 {
                server.maxNoteLength = server.maxNoteLength == nil ? 25 : nil
                stage.say(nil, server.maxNoteLength == nil ? "server accepts long notes again" : "server refuses notes over 25 chars")
            } else if s.a == 1 {
                server.rejectWord = server.rejectWord == nil ? Self.wordPool[0] : nil
                stage.say(nil, server.rejectWord == nil ? "server accepts all words" : "server returns 400 for \(Self.wordPool[0])")
            } else {
                server.maxNoteLength = nil
                server.rejectWord = nil
            }
        case .toggleNet:
            if s.a == 0 {
                devs[d].online.toggle()
                stage.say(d, devs[d].online ? "comes online" : "goes offline")
            } else {
                server.down.toggle()
                stage.say(nil, server.down ? "server is away (503)" : "server is back")
            }
        case .wait:
            let w = Stage.waits[s.a % Stage.waits.count]
            stage.say(nil, w.1)
            stage.pass(w.0)
        case .passagesCheck:
            checkPassages(dev: d)
        case .none:
            break
        }
    }

    private func typed(_ note: String) -> String {
        truth.typed += 1
        return "\(note) \(truth.typed)"
    }

    private func saveEntry(dev d: Int, wordIdx: Int, kindIdx: Int, noteIdx: Int?) {
        let word = Self.wordPool[wordIdx % Self.wordPool.count]
        guard !devs[d].entries.contains(where: { $0.word == word }) else { return }
        let now = stage.now(for: d)
        let kind: WordbankEntry.Kind = kindIdx % 2 == 0 ? .passage : .word
        var e = WordbankEntry(
            id: stage.nextUUID(),
            kind: kind,
            word: word,
            sentence: "The \(word) glowed softly.",
            publicationId: "b1",
            publicationTitle: "Harbour",
            resourceId: "r1",
            progression: 0.25 + Double(wordIdx % 5) * 0.1,
            quoteBefore: "before " + word,
            quoteHighlight: word,
            quoteAfter: "after",
            createdAt: now,
            href: "r1.xhtml"
        )
        if let noteIdx {
            let note = typed(Self.notePool[noteIdx % Self.notePool.count])
            e.note = SavedPassages.note(note)
            e.noteAt = now
            truth.standing[note] = word
            truth.noteTouchedBy[word, default: []].insert(d)
            if (truth.noteTouchedBy[word]?.count ?? 0) > 1 { truth.concurrentNotes.insert(word) }
        }
        devs[d].entries.insert(e, at: 0)
        SavedSyncLogic.made(e.id, &devs[d].state)
        if !truth.words.contains(word) { truth.words.append(word) }
        truth.savedAfterSyncBy[word, default: []].insert(d)
        if truth.deletedBy[word]?.contains(1 - d) == true { truth.concurrentDeleteSave.insert(word) }
        stage.say(d, "saves \"\(word)\"\(e.note.map { " with note \"\($0)\"" } ?? "")")
    }

    private func writeNote(dev d: Int, wordIdx: Int, noteIdx: Int) {
        let word = Self.wordPool[wordIdx % Self.wordPool.count]
        guard let i = devs[d].entries.firstIndex(where: { $0.word == word }) else { return }
        let note = typed(Self.notePool[noteIdx % Self.notePool.count])
        let at = SavedSyncLogic.editTime(after: devs[d].entries[i], now: stage.now(for: d))
        truth.replaced(devs[d].entries[i].note)
        truth.standing[note] = word
        devs[d].entries[i].note = SavedPassages.note(note)
        devs[d].entries[i].noteAt = at
        truth.noteTouchedBy[word, default: []].insert(d)
        if (truth.noteTouchedBy[word]?.count ?? 0) > 1 { truth.concurrentNotes.insert(word) }
        stage.say(d, "notes \"\(note)\" on \"\(word)\"")
    }

    private func clearNote(dev d: Int, wordIdx: Int) {
        let word = Self.wordPool[wordIdx % Self.wordPool.count]
        guard let i = devs[d].entries.firstIndex(where: { $0.word == word }) else { return }
        let at = SavedSyncLogic.editTime(after: devs[d].entries[i], now: stage.now(for: d))
        truth.replaced(devs[d].entries[i].note)
        devs[d].entries[i].note = nil
        devs[d].entries[i].noteAt = at
        truth.noteTouchedBy[word, default: []].insert(d)
        if (truth.noteTouchedBy[word]?.count ?? 0) > 1 { truth.concurrentNotes.insert(word) }
        stage.say(d, "clears note on \"\(word)\"")
    }

    private func deleteEntry(dev d: Int, wordIdx: Int) {
        let word = Self.wordPool[wordIdx % Self.wordPool.count]
        let ids = devs[d].entries.filter { $0.word == word }.map(\.id)
        guard !ids.isEmpty else { return }
        devs[d].entries.removeAll { $0.word == word }
        SavedSyncLogic.deleted(ids, now: stage.now(for: d), &devs[d].state)
        truth.dropped(word)
        truth.deletedBy[word, default: []].insert(d)
        if truth.savedAfterSyncBy[word]?.contains(1 - d) == true { truth.concurrentDeleteSave.insert(word) }
        stage.say(d, "deletes \"\(word)\"")
    }

    private func pushOne(dev d: Int, mode: Int) {
        guard devs[d].online, !server.down else { return }
        _ = SavedSyncLogic.mend(&devs[d].entries, &devs[d].state, now: stage.now(for: d))
        guard let push = SavedSyncLogic.next(devs[d].entries, devs[d].state, devs[d].run) else { return }
        SavedSyncLogic.sending(push, &devs[d].state)
        if mode == 3 {
            // Answer lost after server applied it!
            _ = server.post(push)
            stage.say(d, "pushes \(push.count) item(s), answer lost")
            return
        }
        if server.breaks(push) || mode == 4 {
            SavedSyncLogic.turnedDown(push, &devs[d].run)
            stage.say(d, "push of \(push.count) turned down (400)")
            return
        }
        let newsTaken = SavedSyncLogic.taken(&devs[d].run, &devs[d].state)
        let reply = server.post(push)
        let news = SavedSyncLogic.pushed(push, reply, &devs[d].entries, &devs[d].state)
        devs[d].refusedIds.formUnion(newsTaken.refused + news.refused)
        stage.say(d, "pushes \(push.count) item(s)")
    }

    private func pullOnePage(dev d: Int, allPages: Bool) {
        guard devs[d].online, !server.down else { return }
        if !devs[d].isPulling {
            if SavedSyncLogic.isCheckDue(devs[d].state, now: stage.now(for: d)) {
                devs[d].state.since = 0
            }
            devs[d].pullingSeen = nil
            devs[d].isPulling = true
        }
        var pages = 0
        while pages < 30 {
            pages += 1
            let page = server.get(since: devs[d].state.since)
            let items = page.items ?? []
            if page.whole == true, devs[d].pullingSeen == nil { devs[d].pullingSeen = [] }
            devs[d].pullingSeen?.formUnion(items.map(\.id))
            _ = SavedSyncLogic.received(items, &devs[d].entries, &devs[d].state)
            devs[d].state.since = page.next
            if page.more != true || items.isEmpty {
                if let seen = devs[d].pullingSeen {
                    SavedSyncLogic.checked(seen, &devs[d].state, now: stage.now(for: d))
                }
                devs[d].pullingSeen = nil
                devs[d].isPulling = false
                break
            }
            if !allPages { break }
        }
        stage.say(d, allPages ? "pulls all news pages" : "pulls one news page")
    }

    private func syncAll(dev d: Int) {
        guard devs[d].online, !server.down else { return }
        stage.say(d, "syncs")
        _ = SavedSyncLogic.mend(&devs[d].entries, &devs[d].state, now: stage.now(for: d))
        devs[d].run = SavedRun()
        var rounds = 0
        while rounds < 40, let push = SavedSyncLogic.next(devs[d].entries, devs[d].state, devs[d].run) {
            rounds += 1
            SavedSyncLogic.sending(push, &devs[d].state)
            if server.breaks(push) {
                SavedSyncLogic.turnedDown(push, &devs[d].run)
                continue
            }
            let newsTaken = SavedSyncLogic.taken(&devs[d].run, &devs[d].state)
            let reply = server.post(push)
            let news = SavedSyncLogic.pushed(push, reply, &devs[d].entries, &devs[d].state)
            devs[d].refusedIds.formUnion(newsTaken.refused + news.refused)
        }
        stage.check("saved.pushLoop", rounds < 40,
                    "Pushing finishes without getting stuck in a loop",
                    expected: "under 40 rounds", got: "40+ rounds")

        if SavedSyncLogic.isCheckDue(devs[d].state, now: stage.now(for: d)) {
            devs[d].state.since = 0
        }
        var seen: Set<String>? = nil
        var pages = 0
        while pages < 100 {
            pages += 1
            let page = server.get(since: devs[d].state.since)
            let items = page.items ?? []
            if page.whole == true, seen == nil { seen = [] }
            seen?.formUnion(items.map(\.id))
            _ = SavedSyncLogic.received(items, &devs[d].entries, &devs[d].state)
            devs[d].state.since = page.next
            if page.more != true || items.isEmpty { break }
        }
        if let seen { SavedSyncLogic.checked(seen, &devs[d].state, now: stage.now(for: d)) }
        devs[d].pullingSeen = nil
        devs[d].isPulling = false

        // Push again in case pull cleared or revived something.
        devs[d].run = SavedRun()
        rounds = 0
        while rounds < 40, let push = SavedSyncLogic.next(devs[d].entries, devs[d].state, devs[d].run) {
            rounds += 1
            SavedSyncLogic.sending(push, &devs[d].state)
            if server.breaks(push) {
                SavedSyncLogic.turnedDown(push, &devs[d].run)
                continue
            }
            let newsTaken = SavedSyncLogic.taken(&devs[d].run, &devs[d].state)
            let reply = server.post(push)
            let news = SavedSyncLogic.pushed(push, reply, &devs[d].entries, &devs[d].state)
            devs[d].refusedIds.formUnion(newsTaken.refused + news.refused)
        }
        for id in Set(devs[d].entries.map(\.id)) {
            if let word = devs[d].entries.first(where: { $0.id == id })?.word,
               devs[d].state.sent[id.uuidString] != nil {
                // Sequential single-device edits clear concurrent marker only if both synced.
                _ = word
            }
        }
    }

    private func restart(dev d: Int) {
        stage.say(d, "restarts (encodes and decodes state)")
        let enc = JSONEncoder(), dec = JSONDecoder()
        let savedEntries = SavedEntries(entries: devs[d].entries, unread: devs[d].unread)
        if let entriesData = try? enc.encode(savedEntries),
           let decoded = try? dec.decode(SavedEntries.self, from: entriesData) {
            stage.check("saved.entriesCodable", decoded.entries == devs[d].entries && decoded.unread == devs[d].unread,
                        "Saved words, highlights and unreadable entries survive a restart unchanged",
                        expected: "\(devs[d].entries.count) entries, \(devs[d].unread.count) unread",
                        got: "\(decoded.entries.count) entries, \(decoded.unread.count) unread")
            devs[d].entries = decoded.entries
            devs[d].unread = decoded.unread
        }
        if let stateData = try? enc.encode(devs[d].state),
           let decodedState = try? dec.decode(SavedSyncState.self, from: stateData) {
            stage.check("saved.stateCodable", decodedState == devs[d].state,
                        "Saved sync state survives a restart unchanged",
                        expected: "equal state", got: "changed after decode")
            devs[d].state = decodedState
        }
        devs[d].run = SavedRun()
        devs[d].isPulling = false
        devs[d].pullingSeen = nil
        _ = SavedSyncLogic.mend(&devs[d].entries, &devs[d].state, now: stage.now(for: d))
    }

    private func simulateOldVersion(dev d: Int, mode: Int) {
        guard !devs[d].entries.isEmpty else { return }
        truth.oldVersion = true
        switch mode {
        case 0:
            // Older version drops noteAt and note on one entry -> mend restores note and noteAt!
            devs[d].entries[0].noteAt = nil
            truth.replaced(devs[d].entries[0].note)
            devs[d].entries[0].note = nil
            devs[d].entries[0].href = nil
            stage.say(d, "an older version wrote the file without noteAt")
        case 1:
            // Older version edits note without noteAt -> mend keeps the edit with a later time.
            let word = devs[d].entries[0].word
            devs[d].entries[0].noteAt = nil
            truth.replaced(devs[d].entries[0].note)
            let note = typed("written in old app")
            truth.standing[note] = word
            devs[d].entries[0].note = note
            truth.noteTouchedBy[word, default: []].insert(d)
            if (truth.noteTouchedBy[word]?.count ?? 0) > 1 { truth.concurrentNotes.insert(word) }
            stage.say(d, "an older version edited a note")
        default:
            // Older version left out an entry -> mend resets sent & since so it comes back from server.
            truth.dropped(devs[d].entries.removeLast().word)
            stage.say(d, "an older version left an entry out")
        }
        _ = SavedSyncLogic.mend(&devs[d].entries, &devs[d].state, now: stage.now(for: d))
    }

    private func checkPassages(dev d: Int) {
        let entries = devs[d].entries
        let groups = SavedPassages.groups(entries)
        stage.check("passages.groupUnique", Set(groups.map(\.id)).count == groups.count,
                    "Every group of saved passages has a unique id",
                    expected: "\(groups.count) unique", got: "\(Set(groups.map(\.id)).count)")
        let groupedCount = groups.reduce(0) { $0 + $1.entries.count }
        stage.check("passages.groupAll", groupedCount == entries.count,
                    "Grouping saved passages keeps every entry once",
                    expected: "\(entries.count)", got: "\(groupedCount)")
        let ordered = SavedPassages.inOrder(entries, sections: ["r0", "r1", "r2"])
        stage.check("passages.orderAll", ordered.count == entries.count,
                    "Ordering highlights in a book keeps every entry",
                    expected: "\(entries.count)", got: "\(ordered.count)")
        for e in entries {
            let shared = SavedPassages.shared(e, author: "Author")
            if let note = e.note, !note.isEmpty, !e.word.contains(note), !e.sentence.contains(note) {
                stage.check("passages.sharePrivate", !shared.contains(note),
                            "Sharing a quote never includes the reader's private note",
                            expected: "note omitted", got: shared)
            }
        }
        let all = SavedPassages.search("  ", in: entries)
        stage.check("passages.searchBlank", all.count == entries.count,
                    "A blank search returns all saved entries",
                    expected: "\(entries.count)", got: "\(all.count)")
    }
}
