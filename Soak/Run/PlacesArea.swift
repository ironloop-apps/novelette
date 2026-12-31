import Foundation
@testable import Novelette

/// Books and web novels read on two devices, offline and online by turns: places kept until sent,
/// server answers late, lost, or twice, clocks a little apart, finish queue, history and reading on.
@MainActor
final class PlacesArea: Area {
    static let title = "Places"

    static let startDays: [(Int, Int, Int)] = [(2027, 1, 11), (2027, 3, 28), (2027, 10, 31), (2027, 2, 28)]
    static let skews: [TimeInterval] = [0, 3, -3, 25, -25]
    static let sectionLengths: [Int] = [20_000, 40_000, 800_000, 30_000, 20_000]
    static let resourceIDs = ["r0", "r1", "r2", "r3", "r4"]

    // zone, day, iPad clock skew, 1 or 2 books, series or standalone
    static let setup = [4, startDays.count, skews.count, 2, 2]

    enum Do: Int, CaseIterable {
        case readBook, jumpVisit, openBook, comeBack, resolveOffer, finishBook,
             markChapter, readOnNovel, fetchNovel, shiftChapters, sync, lateAnswer,
             restart, toggleNet, wait, historyCheck
    }

    static let ops: [Op] = Do.allCases.map { d in
        switch d {
        case .readBook: Op(name: "readBook", weight: 22, a: 2, b: 8, kind: "readBook", choosesFirst: true)
        case .jumpVisit: Op(name: "jumpVisit", weight: 10, a: 2, b: 6, kind: "visit", choosesFirst: true)
        case .openBook: Op(name: "openBook", weight: 10, a: 2, b: 3, kind: "openBook", choosesFirst: true)
        case .comeBack: Op(name: "comeBack", weight: 6, a: 2, b: 4, kind: "comeBack", choosesFirst: true)
        case .resolveOffer: Op(name: "resolveOffer", weight: 8, a: 2, b: 2, kind: "offer", choosesFirst: true)
        case .finishBook: Op(name: "finishBook", weight: 8, a: 2, b: 3, kind: "finish", choosesFirst: true)
        case .markChapter: Op(name: "markChapter", weight: 18, a: 2, b: 6, kind: "mark", choosesFirst: true)
        case .readOnNovel: Op(name: "readOnNovel", weight: 6, a: 2, b: 6, kind: "readOn", choosesFirst: true)
        case .fetchNovel: Op(name: "fetchNovel", weight: 8, a: 2, b: 2, kind: "fetch")
        case .shiftChapters: Op(name: "shiftChapters", weight: 4, a: 2, b: 2, kind: "shift")
        case .sync: Op(name: "sync", weight: 16, a: 4, kind: "sync")
        case .lateAnswer: Op(name: "lateAnswer", weight: 8, a: 2, kind: "late")
        case .restart: Op(name: "restart", weight: 5, kind: "restart")
        case .toggleNet: Op(name: "toggleNet", weight: 6, a: 2, kind: "net")
        case .wait: Op(name: "wait", weight: 12, a: Stage.waits.count)
        case .historyCheck: Op(name: "historyCheck", weight: 3)
        }
    }

    init() {}

    // MARK: Simulated Server

    private struct Server {
        var books: [Publication] = []
        var locators: [String: PublicationLocator] = [:]
        var novels: [String: [ChapterSummary]] = [:]
        var history: [HistoryGroup] = []
        var down = false
        var prologuesAdded = 0
        var chaptersAdded = 0
        var reqCounter = 0

        func book(_ id: String) -> Publication? { books.first { $0.id == id } }

        mutating func setLocator(_ loc: PublicationLocator, for bookId: String, at serverNow: Date) -> PublicationLocator {
            var saved = loc
            saved.updatedAt = PlaceLogic.stamp(serverNow)
            locators[bookId] = saved
            if let i = books.firstIndex(where: { $0.id == bookId }) {
                books[i].totalProgression = saved.totalProgression
                books[i].lastReadAt = saved.updatedAt
            }
            return saved
        }

        mutating func setFinished(_ bookId: String, _ finished: Bool) -> Bool {
            guard let i = books.firstIndex(where: { $0.id == bookId }) else { return false }
            books[i].finished = finished
            return true
        }

        mutating func applyMark(_ mark: ReadMark, novelId: String, at serverNow: Date) -> Bool {
            guard var list = novels[novelId] else { return false }
            var check = mark
            if check.at == nil { check.at = PlaceLogic.stamp(serverNow) }
            let placed = ReadMarks.apply([check], to: &list)
            guard placed else { return false }
            novels[novelId] = list
            if let resume = ReadMarks.resume(in: list) {
                let day = String(PlaceLogic.stamp(serverNow).prefix(10))
                let group = HistoryGroup(day: day, novelId: novelId, novelTitle: novelId == "n1" ? "The Glass Harbour" : "Iron Lantern",
                                         source: "s", chapterCount: list.filter(\.isRead).count,
                                         lastChapterNumber: resume.number, lastChapterId: resume.id,
                                         lastChapterTitle: resume.title, lastReadAt: PlaceLogic.stamp(serverNow))
                history.removeAll { $0.novelId == novelId && $0.day == day }
                history.insert(group, at: 0)
            }
            return true
        }
    }

    // MARK: Simulated Device State

    private struct PendingBookGet {
        var reqId: Int
        var bookId: String
        var response: PublicationLocator?
        var readyAt: Date
        var serverVersion: Int
        var serverOwner: Int?
    }

    private struct PendingBookSave {
        var reqId: Int
        var bookId: String
        var sent: PublicationLocator
        var serverSaved: PublicationLocator?
        var deliverTwice: Bool
        var serverVersion: Int
    }

    private struct PendingNovelFetch {
        var novelId: String
        var ticket: OutboxTicket
        var serverList: [ChapterSummary]
    }

    private struct OutboxTicket {
        var waiting: [ReadMark]
        var from: Int
    }

    private struct BookOpen {
        var openedAt: Date
        var moved = false
        var comingBack = ComingBack()
        var visit: PlaceVisit?
        var offer: PublicationLocator?
        var offerVersion: Int?
    }

    private struct DeviceState {
        var online = true
        var localPlaces: [String: PublicationLocator] = [:]
        var placeNotes: [String: PlaceNote] = [:]
        var unsentPlaces = UnsentPlaces()
        var finishQueue = FinishQueue()
        var shelf: [Publication] = []
        var openBooks: [String: BookOpen] = [:]
        var pendingGets: [PendingBookGet] = []
        var pendingSaves: [PendingBookSave] = []

        var chapters: [String: [ChapterSummary]] = [:]
        var outbox: [ReadMark] = []
        var journal: [ReadMark] = []
        var pendingFetches: [PendingNovelFetch] = []
        var novelPlace: [String: String] = [:]

        mutating func enqueue(_ marks: [ReadMark]) {
            guard !marks.isEmpty else { return }
            let byChap = Dictionary(marks.compactMap { m in m.chapterId.map { ($0, m) } }, uniquingKeysWith: { _, b in b })
            let novels = marks.filter { $0.chapterId == nil }
            outbox.removeAll { old in
                old.chapterId.flatMap { byChap[$0] }?.replaces(old) == true || novels.contains { $0.replaces(old) }
            }
            outbox += marks
            journal += marks
        }

        func ticket() -> OutboxTicket { OutboxTicket(waiting: outbox, from: journal.count) }

        func marks(since t: OutboxTicket) -> [ReadMark] {
            t.waiting + Array(journal.dropFirst(t.from))
        }
    }

    // MARK: Truth

    private struct Truth {
        var bookTouchedBy: [String: Set<Int>] = [:]
        var bookLastReadBy: [String: PublicationLocator] = [:]
        var serverPlaceVersion: [String: Int] = [:]
        var serverPlaceOwner: [String: Int?] = [:]
        var deviceHeardVersion: [[String: Int]] = [[:], [:]]
        var unsureSpots: [[String: [(resourceId: String, progression: Double)]]] = [[:], [:]]
        var finishTouchedBy: [String: Set<Int>] = [:]
        var expectedFinished: [String: Bool] = [:]
        var deviceFinishedWanted: [[String: Bool]] = [[:], [:]]
        var chapterTouchedBy: [String: [String: Set<Int>]] = [:]
        var novelTouchedBy: [String: Set<Int>] = [:]
        var novelWholeTouchedBy: [String: Set<Int>] = [:]
        var unplacedMarks = false
    }

    private var server = Server()
    private var devs: [DeviceState] = []
    private var truth = Truth()
    private var bookIDs: [String] = []
    private var novelIDs = ["n1", "n2"]
    private var stage: Stage!

    private struct Snapshot {
        let server: Server
        let devs: [DeviceState]
        let truth: Truth
    }

    func snapshot() -> Any { Snapshot(server: server, devs: devs, truth: truth) }
    func restore(_ snap: Any) {
        guard let s = snap as? Snapshot else { return }
        server = s.server
        devs = s.devs
        truth = s.truth
    }

    // MARK: Lifecycle

    func play(_ s: Situation, on stage: Stage) async {
        self.stage = stage
        let v = s.setup
        stage.begin(zone: v[0], day: Self.startDays[v[1]], minute: 600, skew: Self.skews[v[2]], seed: 19)
        let bookCount = 1 + v[3]
        let inSeries = v[4] == 1
        bookIDs = (1...bookCount).map { "b\($0)" }
        server = Server()
        for idx in 0..<bookCount {
            let id = bookIDs[idx]
            let pub = Publication(
                id: id,
                title: idx == 0 ? "Harbour I" : "Harbour II",
                seriesTitle: inSeries ? "Harbour" : nil,
                seriesIndex: inSeries ? Double(idx + 1) : nil,
                activeRevisionId: "rev-1",
                totalProgression: 0.0,
                lastReadAt: PlaceLogic.stamp(stage.serverNow),
                finished: false
            )
            server.books.append(pub)
            let startLoc = PublicationLocator(revisionId: "rev-1", resourceId: "r0", progression: 0.0, totalProgression: 0.0, updatedAt: PlaceLogic.stamp(stage.serverNow))
            server.locators[id] = startLoc
            truth.bookTouchedBy[id] = []
            truth.serverPlaceVersion[id] = 0
            truth.serverPlaceOwner[id] = nil
            truth.finishTouchedBy[id] = []
            truth.expectedFinished[id] = false
        }
        for nid in novelIDs {
            let count = nid == "n1" ? 6 : 4
            server.novels[nid] = (1...count).map { n in
                ChapterSummary(id: "\(nid)-c\(n)", novelId: nid, title: "Chapter \(n)", number: Double(n), chapterIndex: n - 1)
            }
            truth.chapterTouchedBy[nid] = [:]
        }
        devs = [DeviceState(), DeviceState()]
        for i in 0..<2 {
            devs[i].shelf = server.books
            devs[i].localPlaces = server.locators
            for (id, loc) in server.locators {
                devs[i].placeNotes[id] = PlaceNote(known: loc, unsure: [])
                truth.deviceHeardVersion[i][id] = 0
            }
            devs[i].chapters = server.novels
        }
        stage.say(nil, "\(bookCount) book\(bookCount == 1 ? "" : "s")\(inSeries ? " in a series" : ""), 2 novels, iPad clock skew \(Int(stage.skews[1]))s")
        stage.step = -1
        checkSeries()
        for (i, step) in s.steps.enumerated() {
            stage.step = i
            stage.pass(15)
            perform(step)
        }
        stage.step = s.steps.count
    }

    func finish(padFirst: Bool) async {
        let order = padFirst ? [1, 0] : [0, 1]
        // Clear pending network delays and bring both online.
        server.down = false
        for d in 0..<2 { devs[d].online = true }
        // First settle any pending in-flight responses and offers.
        for _ in 0..<3 {
            for d in order {
                deliverLateGets(d)
                deliverLateSaves(d)
                deliverLateFetches(d)
                syncDevice(d, mode: 0)
                openAndAdoptBooks(d)
            }
        }
        // Resolve any genuine two-device book conflicts deterministically by keeping the furthest progression.
        for bookId in bookIDs {
            let targets = devs.compactMap { $0.localPlaces[bookId]?.totalProgression }
            let serverProg = server.locators[bookId]?.totalProgression ?? 0
            let bestProg = (targets + [serverProg]).max() ?? 0
            for d in order {
                if let offer = devs[d].openBooks[bookId]?.offer {
                    if (offer.totalProgression ?? 0) >= (devs[d].localPlaces[bookId]?.totalProgression ?? 0) {
                        adopt(offer, bookId: bookId, dev: d)
                    } else {
                        devs[d].unsentPlaces.add(bookId)
                    }
                    devs[d].openBooks[bookId]?.offer = nil
                }
                if devs[d].unsentPlaces.ids.contains(bookId), let loc = devs[d].localPlaces[bookId] {
                    if (loc.totalProgression ?? 0) >= bestProg - 0.0005 {
                        let newVer = (truth.serverPlaceVersion[bookId] ?? 0) + 1
                        let saved = server.setLocator(loc, for: bookId, at: stage.serverNow)
                        truth.serverPlaceVersion[bookId] = newVer
                        truth.serverPlaceOwner[bookId] = d
                        truth.deviceHeardVersion[d][bookId] = newVer
                        truth.unsureSpots[d][bookId] = []
                        devs[d].localPlaces[bookId] = saved
                        devs[d].placeNotes[bookId] = PlaceNote(known: saved, unsure: [])
                        devs[d].unsentPlaces.drop(bookId)
                    } else if let srv = server.locators[bookId] {
                        adopt(srv, bookId: bookId, dev: d)
                    }
                }
            }
        }
        for _ in 0..<2 {
            for d in order {
                syncDevice(d, mode: 0)
                openAndAdoptBooks(d)
            }
        }
    }

    func checkEnd() -> [String: String] {
        var out: [String: String] = [:]
        // Unsent queues must be empty after everything is sent.
        for d in 0..<2 {
            stage.check("place.unsentEmpty", devs[d].unsentPlaces.isEmpty,
                        "Every saved book place reaches the server once online",
                        expected: "no unsent book places on \(Stage.deviceNames[d])",
                        got: devs[d].unsentPlaces.ids.joined(separator: ", "))
            stage.check("place.finishEmpty", devs[d].finishQueue.isEmpty,
                        "Every finished mark reaches the server once online",
                        expected: "empty finish queue on \(Stage.deviceNames[d])",
                        got: "\(devs[d].finishQueue.wanted.keys.sorted())")
            stage.check("place.outboxEmpty", devs[d].outbox.isEmpty,
                        "Every novel read mark reaches the server once online",
                        expected: "empty outbox on \(Stage.deviceNames[d])",
                        got: "\(devs[d].outbox.count) marks waiting")
        }
        // Both devices agree on every book.
        for id in bookIDs {
            let p0 = devs[0].localPlaces[id], p1 = devs[1].localPlaces[id]
            let sameLoc = p0 != nil && p1 != nil && PlaceLogic.same(p0!, p1!, near: 0.001)
            stage.check("place.bookSame", sameLoc,
                        "Once both devices have synced, both are at the same place in each book",
                        expected: "same place for \(id)",
                        got: "\(p0?.totalProgression ?? -1) vs \(p1?.totalProgression ?? -1)")
            let f0 = server.book(id)?.finished ?? false
            let f1 = devs[0].shelf.first { $0.id == id }?.finished ?? false
            let f2 = devs[1].shelf.first { $0.id == id }?.finished ?? false
            stage.check("place.finishSame", f0 == f1 && f1 == f2,
                        "Once both devices have synced, both agree on whether a book is finished",
                        expected: "same finished state for \(id)",
                        got: "\(f1) vs \(f2) (server \(f0))")
            if (truth.bookTouchedBy[id]?.count ?? 0) <= 1, let p0 {
                out["book.\(id)"] = String(format: "%.3f", p0.totalProgression ?? 0)
            }
            if (truth.finishTouchedBy[id]?.count ?? 0) <= 1 {
                out["finish.\(id)"] = "\(f1)"
            }
            if (truth.bookTouchedBy[id]?.count ?? 0) <= 1, let expected = truth.bookLastReadBy[id] {
                let got0 = devs[0].localPlaces[id]?.totalProgression ?? -1
                let exp = expected.totalProgression ?? -1
                stage.check("place.neverLost", abs(got0 - exp) < 0.001,
                            "A reading place saved on one device is never lost after syncing",
                            expected: "\(id) at \(exp)", got: "\(got0)")
            }
        }
        // Both devices agree on every novel.
        for nid in novelIDs {
            let c0 = devs[0].chapters[nid] ?? [], c1 = devs[1].chapters[nid] ?? []
            let r0 = c0.map(\.isRead), r1 = c1.map(\.isRead)
            stage.check("place.novelSame", r0 == r1,
                        "Once both devices have synced, both show the same chapters read",
                        expected: "same read chapters in \(nid)",
                        got: "\(c0.filter(\.isRead).map(\.id)) vs \(c1.filter(\.isRead).map(\.id))")
            stage.check("place.unreadSame", ReadMarks.unread(in: c0) == ReadMarks.unread(in: c1),
                        "Unread count matches on both devices after syncing",
                        expected: "\(ReadMarks.unread(in: c0))",
                        got: "\(ReadMarks.unread(in: c1))")
            if !truth.unplacedMarks {
                let conflicts = truth.chapterTouchedBy[nid]?.values.contains { $0.count > 1 } ?? false
                let wholeConflicts = !(truth.novelWholeTouchedBy[nid]?.isEmpty ?? true) && (truth.novelTouchedBy[nid]?.count ?? 0) > 1
                if !conflicts && !wholeConflicts {
                    out["novel.\(nid)"] = c0.filter(\.isRead).map(\.id).joined(separator: ",")
                }
            }
        }
        return out
    }

    // MARK: Operations

    private func perform(_ s: Step) {
        let d = s.dev
        switch Do(rawValue: s.op) {
        case .readBook:
            let bookId = bookIDs[s.a % bookIDs.count]
            readBook(dev: d, bookId: bookId, choice: s.b)
        case .jumpVisit:
            let bookId = bookIDs[s.a % bookIDs.count]
            jumpVisit(dev: d, bookId: bookId, choice: s.b)
        case .openBook:
            let bookId = bookIDs[s.a % bookIDs.count]
            openBook(dev: d, bookId: bookId, delayReply: s.b > 0)
        case .comeBack:
            let bookId = bookIDs[s.a % bookIDs.count]
            comeBack(dev: d, bookId: bookId, choice: s.b)
        case .resolveOffer:
            let bookId = bookIDs[s.a % bookIDs.count]
            resolveOffer(dev: d, bookId: bookId, adoptRemote: s.b == 0)
        case .finishBook:
            let bookId = bookIDs[s.a % bookIDs.count]
            finishBook(dev: d, bookId: bookId, choice: s.b)
        case .markChapter:
            let nid = novelIDs[s.a % novelIDs.count]
            markChapter(dev: d, novelId: nid, choice: s.b)
        case .readOnNovel:
            let nid = novelIDs[s.a % novelIDs.count]
            readOnNovel(dev: d, novelId: nid, choice: s.b)
        case .fetchNovel:
            let nid = novelIDs[s.a % novelIDs.count]
            fetchNovel(dev: d, novelId: nid, late: s.b == 1)
        case .shiftChapters:
            shiftChapters(choice: s.a, append: s.b == 1)
        case .sync:
            syncDevice(d, mode: s.a)
        case .lateAnswer:
            if s.a == 0 {
                deliverLateGets(d)
                deliverLateSaves(d)
            } else {
                deliverLateFetches(d)
            }
        case .restart:
            restartDevice(d)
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
            deliverLateGets(0); deliverLateGets(1)
        case .historyCheck:
            checkHistory()
        case .none:
            break
        }
        checkSeries()
    }

    private func makeLocator(total: Double, at: Date, atEnd: Bool = false) -> PublicationLocator {
        let sentTotal = UnsentPlaces.sentTotal(total)
        let sec = PlaceLogic.section(at: total, lengths: Self.sectionLengths) ?? (0, 0)
        return PublicationLocator(
            revisionId: "rev-1",
            resourceId: Self.resourceIDs[sec.index],
            href: "\(Self.resourceIDs[sec.index]).xhtml",
            progression: sec.progression,
            totalProgression: atEnd ? PlaceLogic.sent(total, atEnd: true) : sentTotal,
            updatedAt: PlaceLogic.stamp(at)
        )
    }

    private func readBook(dev d: Int, bookId: String, choice: Int) {
        let cur = devs[d].localPlaces[bookId]?.totalProgression ?? 0
        // Progress choices: small forward steps, a near-end non-finish (0.995 -> 0.989), true end (1.0), or explicit turn back.
        let targets: [Double] = [
            min(0.98, cur + 0.05),
            min(0.98, cur + 0.12),
            min(0.98, cur + 0.008),
            min(0.98, cur + 0.25),
            0.995,
            1.0,
            max(0.02, cur - 0.08),
            min(0.98, cur + 0.02),
        ]
        let raw = targets[choice % targets.count]
        let atEnd = choice == 5
        let sentTotal = PlaceLogic.sent(raw, atEnd: atEnd)
        if !atEnd {
            stage.check("place.notFinishedEarly", sentTotal < 0.99,
                        "Only the very end of a book reads as finished",
                        expected: "under 0.99", got: "\(sentTotal)")
        } else {
            stage.check("place.endIsOne", sentTotal == 1.0,
                        "The end of a book is sent as 1", expected: "1.0", got: "\(sentTotal)")
        }

        // If a visit is active, exercise PlaceVisit rules before deciding whether home moves.
        if var open = devs[d].openBooks[bookId], var visit = open.visit {
            visit.turned()
            open.moved = true
            let homeProg = visit.home?.totalProgression ?? cur
            let secIdx = PlaceLogic.section(at: raw, lengths: Self.sectionLengths)?.index ?? 0
            let crossed = visit.crossed(into: secIdx, total: raw)
            let reached = visit.reached(raw, samePage: false, screen: 0.01)
            open.visit = visit
            devs[d].openBooks[bookId] = open
            if !(reached || visit.readOn || crossed) {
                stage.say(d, "turns a page while looking elsewhere in \(bookId)")
                return
            }
            devs[d].openBooks[bookId]?.visit = nil
            stage.say(d, "finishes visit in \(bookId) and continues from \(String(format: "%.3f", raw))")
            _ = homeProg
        } else {
            if devs[d].openBooks[bookId] == nil {
                devs[d].openBooks[bookId] = BookOpen(openedAt: stage.now(for: d), moved: true)
            } else {
                devs[d].openBooks[bookId]?.moved = true
                devs[d].openBooks[bookId]?.comingBack.touched(stage.now(for: d))
            }
            stage.say(d, "reads \(bookId) to \(String(format: "%.3f", sentTotal))")
        }

        saveBookPlace(dev: d, bookId: bookId, total: raw, atEnd: atEnd)
    }

    private func saveBookPlace(dev d: Int, bookId: String, total: Double, atEnd: Bool) {
        let loc = makeLocator(total: total, at: stage.now(for: d), atEnd: atEnd)
        devs[d].localPlaces[bookId] = loc
        devs[d].unsentPlaces.add(bookId)
        stage.check("place.unsentAdded", devs[d].unsentPlaces.ids.contains(bookId),
                    "Saving a reading place keeps it in unsent places until sent",
                    expected: "\(bookId) in unsentPlaces", got: "missing")
        // Only rivals when neither had heard of the other's place: a book read on both in turn has one last place.
        let unheard = devs[1 - d].unsentPlaces.ids.contains(bookId)
            || (truth.deviceHeardVersion[d][bookId] ?? 0) < (truth.serverPlaceVersion[bookId] ?? 0)
        truth.bookTouchedBy[bookId] = unheard ? (truth.bookTouchedBy[bookId] ?? []).union([d]) : [d]
        truth.bookLastReadBy[bookId] = loc

        // Check shelf immediately reflects local unsent place when server is older.
        let applied = devs[d].unsentPlaces.applied(to: devs[d].shelf, places: devs[d].localPlaces)
        if let onShelf = applied.first(where: { $0.id == bookId }),
           let srvAt = PlaceLogic.date(onShelf.lastReadAt),
           let mineAt = PlaceLogic.date(loc.updatedAt),
           mineAt >= srvAt {
            stage.check("place.shelfShowsLocal", abs((onShelf.totalProgression ?? -1) - (loc.totalProgression ?? -2)) < 0.0001,
                        "The shelf shows this device's saved place until the server has it",
                        expected: "\(loc.totalProgression ?? 0)", got: "\(onShelf.totalProgression ?? -1)")
        }

        // Try sending immediately if online and no pending offer is awaiting the reader's answer.
        guard devs[d].online, !server.down, devs[d].openBooks[bookId]?.offer == nil else { return }
        server.reqCounter += 1
        let reqId = server.reqCounter
        let newVersion = (truth.serverPlaceVersion[bookId] ?? 0) + 1
        // Outcomes: 0/1 normal reply, 2 lost reply (server gets it, client keeps unsure), 3 late reply, 4 duplicate reply
        let outcome = stage.ids.roll(5)
        if outcome == 2 {
            // Answer lost: server received it, client didn't.
            _ = server.setLocator(loc, for: bookId, at: stage.serverNow)
            truth.serverPlaceVersion[bookId] = newVersion
            truth.serverPlaceOwner[bookId] = d
            truth.unsureSpots[d][bookId, default: []].append((loc.resourceId, loc.progression ?? 0))
            var note = devs[d].placeNotes[bookId] ?? PlaceNote()
            note.unsure.append(loc)
            devs[d].placeNotes[bookId] = note
            stage.say(d, "saves \(bookId), answer lost")
        } else if outcome == 3 || outcome == 4 {
            let saved = server.setLocator(loc, for: bookId, at: stage.serverNow)
            truth.serverPlaceVersion[bookId] = newVersion
            truth.serverPlaceOwner[bookId] = d
            truth.unsureSpots[d][bookId, default: []].append((loc.resourceId, loc.progression ?? 0))
            var note = devs[d].placeNotes[bookId] ?? PlaceNote()
            note.unsure.append(loc)
            devs[d].placeNotes[bookId] = note
            devs[d].pendingSaves.append(PendingBookSave(reqId: reqId, bookId: bookId, sent: loc, serverSaved: saved, deliverTwice: outcome == 4, serverVersion: newVersion))
            stage.say(d, "saves \(bookId), answer delayed")
        } else {
            let saved = server.setLocator(loc, for: bookId, at: stage.serverNow)
            truth.serverPlaceVersion[bookId] = newVersion
            truth.serverPlaceOwner[bookId] = d
            truth.deviceHeardVersion[d][bookId] = newVersion
            truth.unsureSpots[d][bookId] = []
            devs[d].localPlaces[bookId] = saved
            devs[d].placeNotes[bookId] = PlaceNote(known: saved, unsure: [])
            devs[d].unsentPlaces.drop(bookId)
            devs[d].openBooks[bookId]?.offer = nil
            devs[d].openBooks[bookId]?.offerVersion = nil
        }
    }

    private func jumpVisit(dev d: Int, bookId: String, choice: Int) {
        let home = devs[d].localPlaces[bookId]
        var visit = devs[d].openBooks[bookId]?.visit ?? PlaceVisit(home: home)
        if devs[d].openBooks[bookId] == nil {
            devs[d].openBooks[bookId] = BookOpen(openedAt: stage.now(for: d))
        }
        let before = devs[d].localPlaces[bookId]
        if choice % 2 == 0 {
            visit.jumped()
            let jumpTo = min(0.95, max(0.05, (home?.totalProgression ?? 0.3) + 0.35))
            let endedByJump = visit.reached(jumpTo)
            stage.check("place.jumpNoSave", !endedByJump && !visit.readOn,
                        "Jumping to look something up never saves over the reading place by itself",
                        expected: "visit stays open", got: "visit ended on jump")
        } else {
            visit.followedLink()
            _ = visit.reached(0.95)
            visit.turned()
            _ = visit.reached(0.96)
            stage.check("place.noteNotReadOn", !visit.readOn && !visit.isPast(0.96),
                        "Reading endnotes beyond the page left does not overwrite the reading place",
                        expected: "not readOn", got: "readOn")
        }
        devs[d].openBooks[bookId]?.visit = visit
        stage.check("place.visitKeepsHome", devs[d].localPlaces[bookId] == before,
                    "Looking something up keeps the reading place unchanged",
                    expected: "\(before?.totalProgression ?? -1)", got: "\(devs[d].localPlaces[bookId]?.totalProgression ?? -1)")
    }

    private func openBook(dev d: Int, bookId: String, delayReply: Bool) {
        let now = stage.now(for: d)
        devs[d].openBooks[bookId] = BookOpen(openedAt: now, moved: false)
        stage.say(d, "opens \(bookId)")
        guard devs[d].online, !server.down, let remote = server.locators[bookId] else { return }
        let ver = truth.serverPlaceVersion[bookId] ?? 0
        let owner = truth.serverPlaceOwner[bookId] ?? nil
        if delayReply {
            server.reqCounter += 1
            devs[d].pendingGets.append(PendingBookGet(reqId: server.reqCounter, bookId: bookId, response: remote, readyAt: now.addingTimeInterval(2), serverVersion: ver, serverOwner: owner))
            return
        }
        applyRemoteOnOpen(remote, bookId: bookId, dev: d, shownFor: 0, remoteVersion: ver, remoteOwner: owner)
    }

    private func spotsDiffer(_ a: PublicationLocator, _ b: PublicationLocator) -> Bool {
        a.resourceId != b.resourceId || abs((a.progression ?? 0) - (b.progression ?? 0)) >= 0.02
    }

    private func applyRemoteOnOpen(_ remote: PublicationLocator, bookId: String, dev d: Int, shownFor: TimeInterval?, remoteVersion: Int? = nil, remoteOwner: Int? = nil) {
        let ver = remoteVersion ?? (truth.serverPlaceVersion[bookId] ?? 0)
        let owner = remoteOwner ?? (truth.serverPlaceOwner[bookId] ?? nil)
        guard let local = devs[d].localPlaces[bookId] else {
            devs[d].localPlaces[bookId] = remote
            devs[d].placeNotes[bookId] = PlaceNote(known: remote, unsure: [])
            truth.deviceHeardVersion[d][bookId] = ver
            return
        }
        let open = devs[d].openBooks[bookId]
        let note = devs[d].placeNotes[bookId]
        let textLen = Self.sectionLengths[PlaceLogic.section(at: local.totalProgression ?? 0, lengths: Self.sectionLengths)?.index ?? 0]
        let near = PlaceLogic.near(textLength: textLen)
        let decision = PlaceLogic.remote(
            remote,
            local: local,
            known: note?.known,
            unsure: note?.unsure ?? [],
            moved: open?.moved ?? false,
            shownFor: shownFor,
            near: near
        )
        let unheardOther = (owner == 1 - d) && ((truth.deviceHeardVersion[d][bookId] ?? 0) < ver)
        let matchesUnsure = (truth.unsureSpots[d][bookId] ?? []).contains {
            $0.resourceId == remote.resourceId && abs($0.progression - (remote.progression ?? 0)) < 0.0005
        }
        let diffFromKnown = note?.known.map { spotsDiffer(remote, $0) } ?? true
        if unheardOther && !matchesUnsure && spotsDiffer(remote, local) && diffFromKnown {
            stage.check("place.remoteOffered", decision != .ignore,
                        "A newer place from another device is offered or adopted, never ignored",
                        expected: "offer or adopt", got: "ignore")
        }
        // Rule: if user moved or has unsent local read, never adopt unasked.
        if devs[d].unsentPlaces.ids.contains(bookId), !PlaceLogic.same(local, note?.known ?? local, near: near) {
            stage.check("place.unsentProtected", decision != .adopt,
                        "What was read offline here is never overwritten unasked by the server's place",
                        expected: "ignore or offer", got: "adopt")
        }
        if open?.moved == true {
            stage.check("place.movedNoJump", decision != .adopt,
                        "Once the reader has turned a page, another device's place never moves the page unasked",
                        expected: "ignore or offer", got: "adopt")
        }
        switch decision {
        case .ignore:
            break
        case .adopt:
            if PlaceLogic.mayAdopt(remote: remote.totalProgression, local: local.totalProgression) {
                adopt(remote, bookId: bookId, dev: d, version: ver)
            } else {
                // Earlier place is asked about, never jumped back to unasked.
                devs[d].openBooks[bookId]?.offer = remote
                devs[d].openBooks[bookId]?.offerVersion = ver
            }
        case .offer:
            devs[d].openBooks[bookId]?.offer = remote
            devs[d].openBooks[bookId]?.offerVersion = ver
        }
    }

    private func adopt(_ remote: PublicationLocator, bookId: String, dev d: Int, version: Int? = nil) {
        devs[d].localPlaces[bookId] = remote
        devs[d].placeNotes[bookId] = PlaceNote(known: remote, unsure: [])
        devs[d].unsentPlaces.drop(bookId)
        devs[d].openBooks[bookId]?.visit?.home = remote
        let ver = version ?? (truth.serverPlaceVersion[bookId] ?? 0)
        truth.deviceHeardVersion[d][bookId] = ver
        truth.unsureSpots[d][bookId] = []
    }

    private func comeBack(dev d: Int, bookId: String, choice: Int) {
        guard var open = devs[d].openBooks[bookId] else { return }
        let t = stage.now(for: d)
        open.comingBack.cameBack(t)
        stage.check("place.asFound", open.comingBack.asFound,
                    "Returning to an open book sees the page as found until touched",
                    expected: "asFound true", got: "false")
        if choice % 2 == 0 {
            if devs[d].online, !server.down, let remote = server.locators[bookId] {
                applyRemoteOnOpen(remote, bookId: bookId, dev: d, shownFor: nil)
            }
            open.comingBack.checked()
        } else {
            open.comingBack.touched(t.addingTimeInterval(1))
            open.moved = true
            stage.check("place.touchedNotAsFound", !open.comingBack.asFound,
                        "After turning a page back in the book, it is no longer as found",
                        expected: "asFound false", got: "true")
        }
        devs[d].openBooks[bookId] = open
    }

    private func resolveOffer(dev d: Int, bookId: String, adoptRemote: Bool) {
        guard let offer = devs[d].openBooks[bookId]?.offer else { return }
        let ver = devs[d].openBooks[bookId]?.offerVersion ?? (truth.serverPlaceVersion[bookId] ?? 0)
        devs[d].openBooks[bookId]?.offer = nil
        devs[d].openBooks[bookId]?.offerVersion = nil
        if adoptRemote {
            stage.say(d, "accepts other device's place in \(bookId)")
            adopt(offer, bookId: bookId, dev: d, version: ver)
        } else {
            stage.say(d, "stays on this device's place in \(bookId)")
            devs[d].placeNotes[bookId]?.known = offer
            truth.deviceHeardVersion[d][bookId] = ver
            if let cur = devs[d].localPlaces[bookId] {
                saveBookPlace(dev: d, bookId: bookId, total: cur.totalProgression ?? 0, atEnd: (cur.totalProgression ?? 0) >= 0.999)
            }
        }
    }

    private func transientError(choice: Int) -> Error {
        let errs: [Error] = [
            APIError.status(503),
            APIError.status(502),
            APIError.status(504),
            APIError.status(522),
            APIError.status(429),
            APIError.status(408),
            APIError.status(401),
            APIError.status(403),
            APIError.network("offline"),
            URLError(.timedOut),
        ]
        return errs[choice % errs.count]
    }

    /// Marks of both devices that all arrived, and that this one shows, are no rivals of the next ones.
    private func forgetSettledRivals(_ novelId: String, dev d: Int) {
        guard !devs.contains(where: { $0.outbox.contains { $0.novelId == novelId } }),
              devs[d].chapters[novelId]?.map(\.isRead) == server.novels[novelId]?.map(\.isRead) else { return }
        truth.novelTouchedBy[novelId] = []
        truth.novelWholeTouchedBy[novelId] = []
        truth.chapterTouchedBy[novelId] = [:]
    }

    private func finishBook(dev d: Int, bookId: String, choice: Int) {
        let want = choice != 1
        stage.say(d, "marks \(bookId) \(want ? "finished" : "unfinished")")
        let unheard = devs[1 - d].finishQueue.wanted[bookId] != nil
            || devs[d].shelf.first { $0.id == bookId }?.finished != server.book(bookId)?.finished
        truth.finishTouchedBy[bookId] = unheard ? (truth.finishTouchedBy[bookId] ?? []).union([d]) : [d]
        truth.expectedFinished[bookId] = want
        truth.deviceFinishedWanted[d][bookId] = want

        if !devs[d].online || server.down {
            let err: Error = devs[d].online ? APIError.status(503) : APIError.network("offline")
            if FinishQueue.shouldWait(err) { devs[d].finishQueue.want(bookId, want) }
            stage.check("finish.queuedOffline", devs[d].finishQueue.wanted[bookId] == want,
                        "Marking a book finished or unfinished while offline queues it to be sent later",
                        expected: "\(want)", got: "\(devs[d].finishQueue.wanted[bookId].map(String.init) ?? "nil")")
        } else if choice == 2 {
            // Simulate transient failure on initial send: must wait and remain queued.
            let waitErrs: [Error] = [APIError.status(503), APIError.status(502), APIError.status(504), APIError.status(522), APIError.network("lost"), URLError(.timedOut)]
            let err = waitErrs[stage.ids.roll(waitErrs.count)]
            if FinishQueue.shouldWait(err) { devs[d].finishQueue.want(bookId, want) }
            stage.check("finish.waitsOnError", devs[d].finishQueue.wanted[bookId] == want,
                        "A failed finished request keeps the change queued for later",
                        expected: "\(want)", got: "\(devs[d].finishQueue.wanted[bookId].map(String.init) ?? "nil")")
        } else if server.setFinished(bookId, want) {
            devs[d].finishQueue.drop(bookId)
            truth.deviceFinishedWanted[d][bookId] = nil
            devs[d].shelf = devs[d].finishQueue.applied(to: server.books)
        }

        let shown = devs[d].finishQueue.applied(to: devs[d].shelf)
        stage.check("finish.immediate", shown.first { $0.id == bookId }?.finished == want,
                    "Marking a book finished or unfinished shows on the shelf at once",
                    expected: "\(want)", got: "\(shown.first { $0.id == bookId }?.finished.map(String.init) ?? "nil")")
    }

    private func markChapter(dev d: Int, novelId: String, choice: Int) {
        guard var list = devs[d].chapters[novelId], !list.isEmpty else { return }
        let idx = choice % list.count
        let read = choice < 3
        let marks: [ReadMark]
        if choice == 5 {
            // Mark all unread
            marks = ReadMarks.marks(for: list, of: list, novel: novelId, read: false)
                .map { m in
                    var m = m; m.at = PlaceLogic.stamp(stage.now(for: d)); m.id = stage.nextUUID().uuidString; return m
                }
            stage.say(d, "marks all of \(novelId) unread")
        } else if choice == 2 && idx > 0 {
            // Mark through chapter idx read
            let subset = Array(list.prefix(idx + 1))
            marks = ReadMarks.marks(for: subset, of: list, novel: novelId, read: true)
                .map { m in
                    var m = m; m.at = PlaceLogic.stamp(stage.now(for: d)); m.id = stage.nextUUID().uuidString; return m
                }
            stage.say(d, "marks \(novelId) read through \(list[idx].title)")
        } else {
            let ch = list[idx]
            marks = [ReadMark(chapterId: ch.id, read: read, novelId: novelId, at: PlaceLogic.stamp(stage.now(for: d)), id: stage.nextUUID().uuidString, title: ch.title)]
            stage.say(d, "marks \(ch.title) of \(novelId) \(read ? "read" : "unread")")
        }
        forgetSettledRivals(novelId, dev: d)
        truth.novelTouchedBy[novelId, default: []].insert(d)
        if marks.contains(where: { $0.chapterId == nil }) {
            truth.novelWholeTouchedBy[novelId, default: []].insert(d)
        }
        for ch in list where marks.contains(where: { $0.chapterId == ch.id || $0.throughId != nil || ($0.chapterId == nil && $0.throughId == nil) }) {
            truth.chapterTouchedBy[novelId, default: [:]][ch.title, default: []].insert(d)
        }
        let beforeOrdered = list.sorted { ($0.chapterIndex ?? Int($0.number)) < ($1.chapterIndex ?? Int($1.number)) }
        let beforeFurthest = beforeOrdered.lastIndex(where: \.isRead)
        devs[d].enqueue(marks)
        ReadMarks.apply(marks, to: &list)
        devs[d].chapters[novelId] = list
        if let resume = ReadMarks.resume(in: list) { devs[d].novelPlace[novelId] = resume.id }
        checkNovelMarks(list, novelId: novelId, addedReadIdx: (read && choice != 5) ? idx : nil, beforeFurthest: beforeFurthest)
    }

    private func checkNovelMarks(_ list: [ChapterSummary], novelId: String, addedReadIdx: Int? = nil, beforeFurthest: Int? = nil) {
        let ordered = list.sorted { ($0.chapterIndex ?? Int($0.number)) < ($1.chapterIndex ?? Int($1.number)) }
        let furthest = ordered.lastIndex(where: \.isRead)
        if let beforeFurthest, addedReadIdx != nil {
            stage.check("novel.furthestNotBackwards", (furthest ?? -1) >= beforeFurthest,
                        "Marking a chapter read never moves the furthest read chapter backwards",
                        expected: ">= \(beforeFurthest)", got: "\(furthest ?? -1)")
        }
        let expectedUnread = furthest.map { ordered.count - 1 - $0 } ?? ordered.count
        let unreadCount = ReadMarks.unread(in: list)
        stage.check("novel.unreadCount", unreadCount == expectedUnread,
                    "Unread count equals chapters after the furthest read chapter",
                    expected: "\(expectedUnread)", got: "\(unreadCount)")
        let expectedResume = furthest.map { ordered[min($0 + 1, ordered.count - 1)].id }
        let actualResume = ReadMarks.resume(in: list)?.id
        stage.check("novel.resumeAfterFurthest", actualResume == expectedResume,
                    "Reading continues at the chapter after the furthest read chapter",
                    expected: expectedResume ?? "nil", got: actualResume ?? "nil")
        stage.check("novel.isBehindMatches", !ReadMarks.isBehind(list, unread: expectedUnread, place: expectedResume),
                    "A chapter list up to date with the furthest read chapter is not marked behind",
                    expected: "false", got: "true")
        if ordered.count >= 4 {
            let earlier = ordered[0].id, later = ordered[2].id
            let pickedLeft = ReadMarks.left(of: [earlier, later], for: ordered[1].id, in: list)
            stage.check("novel.leftPicksFurthest", pickedLeft == later,
                        "Remembering where a passage left off keeps the furthest place",
                        expected: later, got: pickedLeft ?? "nil")
            if ordered.count >= 5 {
                let pickedHome = ReadMarks.home(of: [earlier, later], opening: ordered[ordered.count - 1].id, in: list)
                stage.check("novel.homePicksFurthest", pickedHome == later,
                            "Opening a distant chapter compares against the furthest reading place",
                            expected: later, got: pickedHome ?? "nil")
            }
        }
    }

    private func readOnNovel(dev d: Int, novelId: String, choice: Int) {
        guard var list = devs[d].chapters[novelId], list.count >= 3 else { return }
        let current = devs[d].novelPlace[novelId] ?? list[0].id
        let lookedId = list[choice % list.count].id
        let left = ReadMarks.left(of: [current], for: lookedId, in: list)
        stage.check("novel.passageOnlyLooks", left == current || left == nil,
                    "Opening a saved passage remembers the reader's place to return to",
                    expected: current, got: left ?? "nil")
        if ReadingOn.counts(atEnd: true, intoNext: true, back: false),
           let next = ReadMarks.neighbour(of: lookedId, forward: true, in: list) {
            // Reading on into next marks `lookedId` read and moves place to `next`.
            let lookedTitle = list.first { $0.id == lookedId }?.title ?? lookedId
            let mark = ReadMark(chapterId: lookedId, read: true, novelId: novelId, at: PlaceLogic.stamp(stage.now(for: d)), id: stage.nextUUID().uuidString, title: lookedTitle)
            forgetSettledRivals(novelId, dev: d)
        truth.novelTouchedBy[novelId, default: []].insert(d)
            truth.chapterTouchedBy[novelId, default: [:]][lookedTitle, default: []].insert(d)
            let beforeFurthest = list.sorted { ($0.chapterIndex ?? Int($0.number)) < ($1.chapterIndex ?? Int($1.number)) }.lastIndex(where: \.isRead)
            devs[d].enqueue([mark])
            ReadMarks.apply([mark], to: &list)
            devs[d].chapters[novelId] = list
            devs[d].novelPlace[novelId] = next.id
            checkNovelMarks(list, novelId: novelId, addedReadIdx: list.firstIndex { $0.id == lookedId }, beforeFurthest: beforeFurthest)
            stage.say(d, "reads on into \(next.title) of \(novelId)")
        }
    }

    private func fetchNovel(dev d: Int, novelId: String, late: Bool) {
        guard devs[d].online, !server.down, let srvList = server.novels[novelId] else { return }
        let ticket = devs[d].ticket()
        if late {
            devs[d].pendingFetches.append(PendingNovelFetch(novelId: novelId, ticket: ticket, serverList: srvList))
            stage.say(d, "asks server for \(novelId) chapters (slow response)")
            return
        }
        var merged = srvList
        ReadMarks.apply(devs[d].marks(since: ticket), to: &merged)
        devs[d].chapters[novelId] = merged
        checkNovelMarks(merged, novelId: novelId)
        stage.say(d, "refreshes \(novelId) chapters")
    }

    private func shiftChapters(choice: Int, append: Bool) {
        let nid = novelIDs[choice % novelIDs.count]
        guard var list = server.novels[nid] else { return }
        if append {
            server.chaptersAdded += 1
            let n = list.count + 1
            list.append(ChapterSummary(id: "\(nid)-c\(n + server.prologuesAdded)", novelId: nid, title: "Extra \(server.chaptersAdded)", number: Double(n), chapterIndex: list.count))
            server.novels[nid] = list
            stage.say(nil, "\(nid) gets a new chapter at the end")
        } else {
            // Insert a prologue at the front, shifting IDs like `ReadMarksTests.testAPrologueInFrontMovesNoMark`.
            server.prologuesAdded += 1
            let titles = ["Prologue \(server.prologuesAdded)"] + list.map(\.title)
            let reads = [nil] + list.map(\.lastReadAt)
            var shifted: [ChapterSummary] = []
            for i in titles.indices {
                shifted.append(ChapterSummary(id: "\(nid)-c\(i + 1)", novelId: nid, title: titles[i], number: Double(i + 1), lastReadAt: reads[i], chapterIndex: i))
            }
            server.novels[nid] = shifted
            stage.say(nil, "\(nid) inserts a prologue at the front, shifting chapter ids")
        }
    }

    private func syncDevice(_ d: Int, mode: Int) {
        guard devs[d].online, !server.down else { return }
        stage.say(d, "syncs with server")

        // 1. Replay unsent book places.
        for bookId in devs[d].unsentPlaces.ids {
            guard let ours = devs[d].localPlaces[bookId] else {
                devs[d].unsentPlaces.drop(bookId)
                continue
            }
            let remote = server.locators[bookId]
            let note = devs[d].placeNotes[bookId]
            let ver = truth.serverPlaceVersion[bookId] ?? 0
            let owner = truth.serverPlaceOwner[bookId] ?? nil
            let unheardOther = (owner == 1 - d) && ((truth.deviceHeardVersion[d][bookId] ?? 0) < ver)
            let matchesUnsure = (truth.unsureSpots[d][bookId] ?? []).contains {
                $0.resourceId == remote?.resourceId && abs($0.progression - (remote?.progression ?? 0)) < 0.0005
            }
            let diffFromOurs = remote.map { spotsDiffer($0, ours) } ?? true
            let diffFromKnown = remote.flatMap { r in note?.known.map { spotsDiffer(r, $0) } } ?? true

            let action = UnsentPlaces.replay(remote: remote, ours: ours, note: note)
            let noConflict = ((truth.deviceHeardVersion[d][bookId] ?? 0) >= ver) || (owner == d && matchesUnsure)
            if unheardOther && !matchesUnsure && diffFromOurs && diffFromKnown {
                stage.check("place.replayLeavesConflict", action == .leave,
                            "An unsent place never goes over another device's newer place unasked",
                            expected: "leave", got: "\(action)")
            } else if noConflict {
                stage.check("place.replaySendsWithoutConflict", action != .leave,
                            "An unsent place is sent or dropped when no other device read meanwhile",
                            expected: "send or drop", got: "leave")
            }
            switch action {
            case .drop:
                devs[d].unsentPlaces.drop(bookId)
                if let remote { devs[d].placeNotes[bookId] = PlaceNote(known: remote, unsure: []) }
                truth.deviceHeardVersion[d][bookId] = max(truth.deviceHeardVersion[d][bookId] ?? 0, ver)
                truth.unsureSpots[d][bookId] = []
            case .send:
                let newVer = (truth.serverPlaceVersion[bookId] ?? 0) + 1
                if mode == 2 {
                    // Simulate lost answer on replay!
                    _ = server.setLocator(ours, for: bookId, at: stage.serverNow)
                    truth.serverPlaceVersion[bookId] = newVer
                    truth.serverPlaceOwner[bookId] = d
                    truth.unsureSpots[d][bookId, default: []].append((ours.resourceId, ours.progression ?? 0))
                    var updatedNote = note ?? PlaceNote()
                    updatedNote.unsure.append(ours)
                    devs[d].placeNotes[bookId] = updatedNote
                } else {
                    let saved = server.setLocator(ours, for: bookId, at: stage.serverNow)
                    truth.serverPlaceVersion[bookId] = newVer
                    truth.serverPlaceOwner[bookId] = d
                    truth.deviceHeardVersion[d][bookId] = newVer
                    truth.unsureSpots[d][bookId] = []
                    devs[d].localPlaces[bookId] = saved
                    devs[d].placeNotes[bookId] = PlaceNote(known: saved, unsure: [])
                    devs[d].unsentPlaces.drop(bookId)
                }
            case .leave:
                // Must stay in unsentPlaces until book opens and reader chooses!
                stage.check("place.leaveNotDropped", devs[d].unsentPlaces.ids.contains(bookId),
                            "An unsent place that conflicts with another device is kept until resolved",
                            expected: "\(bookId) kept in unsent", got: "dropped")
            }
        }

        // 2. Drain FinishQueue.
        for (bookId, want) in devs[d].finishQueue.wanted.sorted(by: { $0.key < $1.key }) {
            if mode == 1 {
                // Simulate transient failure while draining the finish queue.
                let err = transientError(choice: stage.ids.roll(10))
                if FinishQueue.isRefused(err) {
                    devs[d].finishQueue.sent(bookId, want)
                }
                stage.check("finish.keptOnSendError", devs[d].finishQueue.wanted[bookId] == want,
                            "A finished mark waiting to be sent is kept when sending fails",
                            expected: "\(want)", got: "\(devs[d].finishQueue.wanted[bookId].map(String.init) ?? "nil")")
                break
            }
            if server.setFinished(bookId, want) {
                devs[d].finishQueue.sent(bookId, want)
                truth.deviceFinishedWanted[d][bookId] = nil
                stage.check("finish.clearedOnSend", devs[d].finishQueue.wanted[bookId] == nil,
                            "A finished mark is removed from the queue once sent",
                            expected: "nil", got: "\(devs[d].finishQueue.wanted[bookId].map(String.init) ?? "nil")")
            }
        }
        devs[d].shelf = devs[d].finishQueue.applied(to: server.books)

        // 3. Drain novel outbox.
        let kept: [ReadMark] = []
        for var mark in devs[d].outbox {
            guard let nid = mark.novelId else { continue }
            _ = ReadOutbox.lateTime(mark, now: stage.now(for: d))
            if server.applyMark(mark, novelId: nid, at: stage.serverNow) {
                continue
            }
            // Server couldn't place it (`applied: false`): refresh chapters and retarget once.
            if let srvList = server.novels[nid] {
                if var retargeted = ReadMarks.retarget(mark, in: srvList) {
                    retargeted.delayed = mark.delayed
                    if server.applyMark(retargeted, novelId: nid, at: stage.serverNow) { continue }
                    mark = retargeted
                }
            }
            truth.unplacedMarks = true
            _ = kept
        }
        devs[d].outbox = kept
        if mode != 3 {
            for nid in novelIDs {
                if let srvList = server.novels[nid] {
                    var list = srvList
                    ReadMarks.apply(devs[d].outbox.filter { $0.novelId == nid }, to: &list)
                    devs[d].chapters[nid] = list
                    checkNovelMarks(list, novelId: nid)
                }
            }
        }
    }

    private func openAndAdoptBooks(_ d: Int) {
        let ver = truth.serverPlaceVersion
        for bookId in bookIDs {
            guard !devs[d].unsentPlaces.ids.contains(bookId), let remote = server.locators[bookId] else { continue }
            let local = devs[d].localPlaces[bookId]
            if let local, PlaceLogic.same(local, remote, near: 0.001) {
                devs[d].placeNotes[bookId] = PlaceNote(known: remote, unsure: [])
                truth.deviceHeardVersion[d][bookId] = max(truth.deviceHeardVersion[d][bookId] ?? 0, ver[bookId] ?? 0)
                truth.unsureSpots[d][bookId] = []
                continue
            }
            devs[d].localPlaces[bookId] = remote
            devs[d].placeNotes[bookId] = PlaceNote(known: remote, unsure: [])
            truth.deviceHeardVersion[d][bookId] = max(truth.deviceHeardVersion[d][bookId] ?? 0, ver[bookId] ?? 0)
            truth.unsureSpots[d][bookId] = []
        }
    }

    private func deliverLateGets(_ d: Int) {
        guard !devs[d].pendingGets.isEmpty else { return }
        let items = devs[d].pendingGets
        devs[d].pendingGets = []
        for g in items {
            guard let remote = g.response else { continue }
            applyRemoteOnOpen(remote, bookId: g.bookId, dev: d, shownFor: 5, remoteVersion: g.serverVersion, remoteOwner: g.serverOwner)
        }
    }

    private func deliverLateSaves(_ d: Int) {
        guard !devs[d].pendingSaves.isEmpty else { return }
        let items = devs[d].pendingSaves
        devs[d].pendingSaves = []
        for s in items {
            guard let saved = s.serverSaved else { continue }
            let deliveries = s.deliverTwice ? 2 : 1
            for _ in 0..<deliveries {
                if devs[d].localPlaces[s.bookId] == s.sent {
                    devs[d].localPlaces[s.bookId] = saved
                    devs[d].placeNotes[s.bookId] = PlaceNote(known: saved, unsure: [])
                    devs[d].unsentPlaces.drop(s.bookId)
                    truth.deviceHeardVersion[d][s.bookId] = s.serverVersion
                    truth.unsureSpots[d][s.bookId] = []
                }
            }
        }
    }

    private func deliverLateFetches(_ d: Int) {
        guard !devs[d].pendingFetches.isEmpty else { return }
        let items = devs[d].pendingFetches
        devs[d].pendingFetches = []
        for f in items {
            var merged = f.serverList
            let pendingAfter = devs[d].marks(since: f.ticket)
            ReadMarks.apply(pendingAfter, to: &merged)
            devs[d].chapters[f.novelId] = merged
            checkNovelMarks(merged, novelId: f.novelId)
        }
    }

    private func restartDevice(_ d: Int) {
        stage.say(d, "app restarts")
        let enc = JSONEncoder(), dec = JSONDecoder()
        if let d1 = try? enc.encode(devs[d].unsentPlaces), let u = try? dec.decode(UnsentPlaces.self, from: d1) {
            stage.check("place.unsentCodable", u == devs[d].unsentPlaces,
                        "Unsent places survive a restart unchanged", expected: "\(devs[d].unsentPlaces.ids)", got: "\(u.ids)")
            devs[d].unsentPlaces = u
        }
        if let d2 = try? enc.encode(devs[d].placeNotes), let n = try? dec.decode([String: PlaceNote].self, from: d2) {
            devs[d].placeNotes = n
        }
        if let d3 = try? enc.encode(devs[d].finishQueue), let f = try? dec.decode(FinishQueue.self, from: d3) {
            stage.check("place.finishCodable", f == devs[d].finishQueue,
                        "Finish queue survives a restart unchanged", expected: "\(devs[d].finishQueue.wanted)", got: "\(f.wanted)")
            devs[d].finishQueue = f
        }
        if let d4 = try? enc.encode(devs[d].outbox), let o = try? dec.decode([ReadMark].self, from: d4) {
            devs[d].outbox = o
        }
        devs[d].openBooks = [:]
        devs[d].pendingGets = []
        devs[d].pendingFetches = []
    }

    private func checkHistory() {
        let rows = server.history
        guard let first = rows.first else { return }
        let place = devs[0].novelPlace[first.novelId]
        let resumed = HistoryLogic.resume(first, in: rows, place: place)
        stage.check("history.resumeNewest", resumed == (place ?? first.lastChapterId),
                    "History resumes the newest day from the novel's current place",
                    expected: place ?? first.lastChapterId ?? "nil", got: resumed ?? "nil")
        let all = HistoryLogic.matching(rows, "   ")
        stage.check("history.emptyQuery", all.count == rows.count,
                    "An empty history search leaves every row", expected: "\(rows.count)", got: "\(all.count)")
    }

    private func checkSeries() {
        guard bookIDs.count == 2 else { return }
        let next = SeriesLogic.nextVolume(after: server.books[0], in: server.books)
        if server.books[0].seriesTitle != nil {
            stage.check("series.nextVolume", next?.book.id == "b2" && next?.missing == nil,
                        "Contiguous series volumes find the next volume without missing gaps",
                        expected: "b2", got: next?.book.id ?? "nil")
        } else {
            stage.check("series.noSeries", next == nil,
                        "Standalone books have no next volume", expected: "nil", got: next?.book.id ?? "nil")
        }
    }
}
