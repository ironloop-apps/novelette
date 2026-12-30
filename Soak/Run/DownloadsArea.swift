import Foundation
@testable import Novelette

/// Chapter downloads: failing, retried, kept next counts, disk persistence, and replaced copies after
/// moving to another source.
@MainActor
final class DownloadsArea: Area {
    static let title = "Downloads"

    // kept setting index, whether chapters have pictures
    static let setup = [4, 2]

    enum Do: Int, CaseIterable {
        case queueNext, stepDownload, migrateCopy, arriveReplacement, followShift,
             deleteChapter, restartStore, diskToggle, checkRules
    }

    static let ops: [Op] = Do.allCases.map { d in
        switch d {
        case .queueNext: Op(name: "queueNext", weight: 16, a: 4, b: 2, kind: "queue")
        case .stepDownload: Op(name: "stepDownload", weight: 30, a: 9, b: 2, kind: "download")
        case .migrateCopy: Op(name: "migrateCopy", weight: 8, a: 3, kind: "migrate")
        case .arriveReplacement: Op(name: "arriveReplacement", weight: 14, a: 3, b: 2, kind: "replace")
        case .followShift: Op(name: "followShift", weight: 6, a: 2, kind: "shift")
        case .deleteChapter: Op(name: "deleteChapter", weight: 8, a: 4, b: 2, kind: "delete")
        case .restartStore: Op(name: "restartStore", weight: 6, kind: "restart")
        case .diskToggle: Op(name: "diskToggle", weight: 4, a: 2, kind: "disk")
        case .checkRules: Op(name: "checkRules", weight: 6)
        }
    }

    init() {}

    // MARK: State

    private struct QueuedItem {
        var chapter: ChapterSummary
        var tries = 0
        var hasPicture: Bool
    }

    private static var runCounter: UInt64 = 0
    private var folder = URL(fileURLWithPath: "/nonexistent")
    private var store: OfflineStore!
    private var novel1: [ChapterSummary] = []
    private var novel2: [ChapterSummary] = []
    private var queue: [QueuedItem] = []
    private var failed: Set<String> = []
    private var count = DownloadCount()
    private var waits = 0
    private var waiting = false
    private var hasPictures = false
    private var diskBroken = false
    private var migrationCounter = 0
    private var expectedDownloaded: Set<String> = []
    private var expectedAwaited: [String: String] = [:]
    private var stage: Stage!

    func snapshot() -> Any { () }
    func restore(_ snap: Any) {}

    func cleanup() {
        restoreDisk()
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Lifecycle

    func play(_ s: Situation, on stage: Stage) async {
        self.stage = stage
        Self.runCounter &+= 1
        folder = Stage.scratchRoot.appendingPathComponent("dl-\(Self.runCounter)-\(s.area)", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        store = OfflineStore(root: folder)
        stage.begin(zone: 0, day: (2027, 1, 11), minute: 600, skew: 0, seed: 43)

        hasPictures = s.setup[1] == 1
        novel1 = (1...6).map { n in
            ChapterSummary(id: "n1-c\(n)", novelId: "n1", title: "Chapter \(n)", number: Double(n), lastReadAt: n == 1 ? "then" : nil, chapterIndex: n - 1)
        }
        novel2 = (1...5).map { n in
            ChapterSummary(id: "n2-c\(n)", novelId: "n2", title: "Part \(n)", number: Double(n), chapterIndex: n - 1)
        }
        queue = []
        failed = []
        count = DownloadCount()
        waits = 0
        waiting = false
        diskBroken = false
        migrationCounter = 0
        expectedDownloaded = []
        expectedAwaited = [:]

        let keptChoices: [Int?] = [nil, 0, 3, 10]
        let kept = DownloadRules.kept(keptChoices[s.setup[0] % keptChoices.count])
        stage.check("dl.keptChoice", DownloadRules.keptChoices.contains(kept),
                    "Kept count falls back to a valid choice", expected: "in \(DownloadRules.keptChoices)", got: "\(kept)")
        stage.say(nil, "2 novels, keep next \(kept)\(hasPictures ? ", with pictures" : "")")

        for (i, step) in s.steps.enumerated() {
            stage.step = i
            stage.pass(10)
            await perform(step)
        }
        stage.step = s.steps.count
    }

    func finish(padFirst: Bool) async {
        restoreDisk()
        store.flush()
    }

    func checkEnd() -> [String: String] {
        restoreDisk()
        store.flush()
        let onDisk = store.downloadedChapterIDs()
        let index = store.downloadIndex()
        stage.check("dl.indexCoversDisk", expectedDownloaded.isSubset(of: onDisk) && Set(index.keys) == onDisk,
                    "Every saved download stays on disk and in the index",
                    expected: "\(expectedDownloaded.sorted())", got: "disk=\(onDisk.sorted()) index=\(index.keys.sorted())")
        stage.check("dl.awaitedMatches", store.awaitedCopies() == expectedAwaited,
                    "Awaited copy replacements match what has not yet been replaced",
                    expected: "\(expectedAwaited)", got: "\(store.awaitedCopies())")
        return [:]
    }

    // MARK: Operations

    private func perform(_ s: Step) async {
        switch Do(rawValue: s.op) {
        case .queueNext:
            queueNext(novelIdx: s.a, unreadMode: s.b == 1)
        case .stepDownload:
            await stepDownload(outcome: s.a, serverThere: s.b == 0)
        case .migrateCopy:
            migrateCopy(mode: s.a)
        case .arriveReplacement:
            await arriveReplacement(mode: s.a, givePicture: s.b == 0)
        case .followShift:
            followShift(novelIdx: s.a)
        case .deleteChapter:
            deleteChapter(idx: s.a, wholeNovel: s.b == 1)
        case .restartStore:
            restartStore()
        case .diskToggle:
            toggleDisk(breakIt: s.a == 0)
        case .checkRules:
            checkRules()
        case .none:
            break
        }
    }

    private func queueNext(novelIdx: Int, unreadMode: Bool) {
        let list = novelIdx % 2 == 0 ? novel1 : novel2
        let held = store.downloadedChapterIDs().union(queue.map(\.chapter.id))
        let wantedCount = unreadMode ? Int.max : DownloadRules.keptChoices[novelIdx % DownloadRules.keptChoices.count]
        let toAdd = ReadMarks.wanted(ahead: wantedCount, in: list) { held.contains($0) }
        guard !toAdd.isEmpty else { return }
        let beforePending = queue.count
        count.added(toAdd.count, pending: beforePending)
        for ch in toAdd {
            queue.append(QueuedItem(chapter: ch, hasPicture: hasPictures && Int(ch.number) % 2 == 0))
        }
        waiting = false
        let place = count.place(pending: queue.count)
        stage.check("dl.placeBounds", place.map { $0.at >= 1 && $0.at <= $0.of && $0.of >= queue.count } ?? false,
                    "Download queue progress stays within bounds",
                    expected: "1 <= at <= of", got: "\(String(describing: place))")
        if let pill = DownloadPill(place: place, waiting: waiting, books: 0) {
            stage.check("dl.pillText", pill.text.contains("of"),
                        "Active download pill shows N of M", expected: "N of M", got: pill.text)
        }
        stage.say(0, "queues \(toAdd.count) chapters of \(list.first?.novelId ?? "")")
    }

    private func stepDownload(outcome: Int, serverThere: Bool) async {
        guard !queue.isEmpty else { return }
        var item = queue.removeFirst()
        let ch = item.chapter

        // Outcome 0..2: succeed; 3..8: various errors.
        if outcome <= 2 {
            let pic = item.hasPicture ? "https://img.example.invalid/\(ch.id).png" : nil
            let detail = makeDetail(ch, text: "Text of \(ch.title)", picture: pic)
            let wasOnDisk = store.hasChapter(ch.id)
            let saved = await store.trySaveChapter(detail)
            if !saved {
                stage.check("dl.saveFailed", diskBroken && (wasOnDisk || !store.hasChapter(ch.id)),
                            "When saving to disk fails, the chapter does not count as downloaded",
                            expected: "not saved", got: "saved")
                queue.insert(item, at: 0)
                return
            }
            if let pic { store.savePicture(Data([1, 2, 3]), src: pic, novel: ch.novelId) }
            store.recordDownload(.init(chapterId: ch.id, novelId: ch.novelId, novelTitle: ch.novelId, chapterTitle: ch.title, number: ch.number))
            expectedDownloaded.insert(ch.id)
            count.removed(1)
            waiting = false
            waits = 0
            stage.say(0, "downloads \(ch.id)")
            return
        }

        let errors: [APIError] = [
            .timedOut,
            .status(502),
            .status(429),
            .status(404),
            .status(403),
            .network("offline"),
        ]
        let err = errors[(outcome - 3) % errors.count]
        item.tries += 1
        let decision = DownloadRetry.after(err, tried: item.tries, serverThere: serverThere)

        if DownloadRetry.isUnclear(err) && !serverThere {
            stage.check("dl.serverDownWaits", decision == .wait,
                        "When the server itself is down, unclear failures wait without costing tries",
                        expected: "wait", got: "\(decision)")
        }
        if err == .status(404) {
            stage.check("dl.404GivesUp", decision == .giveUp,
                        "A 404 refuses the chapter immediately", expected: "giveUp", got: "\(decision)")
        }
        if err == .status(403) {
            stage.check("dl.403ChapterWaits", decision == .wait,
                        "A 403 on a chapter waits for credentials/server", expected: "wait", got: "\(decision)")
            let picDecision = DownloadRetry.picture(err, tried: item.tries, serverThere: serverThere)
            stage.check("dl.403PictureGivesUp", picDecision == .giveUp,
                        "A 403 on a picture gives up on that picture", expected: "giveUp", got: "\(picDecision)")
        }

        switch decision {
        case .wait:
            // Wait costs no try.
            item.tries -= 1
            queue.insert(item, at: 0)
            waiting = true
            waits += 1
            let pause = DownloadRetry.pause(waits: waits)
            stage.check("dl.pauseRange", pause >= 15 && pause <= 300,
                        "Retry pause stays between 15 seconds and 5 minutes",
                        expected: "15...300", got: "\(pause)")
            if let pill = DownloadPill(place: count.place(pending: queue.count), waiting: true, books: 0) {
                stage.check("dl.waitingPill", pill.text.contains("waiting"),
                            "Paused queue pill says waiting", expected: "... waiting", got: pill.text)
            }
            stage.say(0, "download of \(ch.id) waits (\(err))")
        case .later:
            let insertAt = min(queue.count, DownloadRetry.letPass)
            queue.insert(item, at: insertAt)
            waiting = false
            stage.say(0, "download of \(ch.id) failed (\(err)), will retry later (try \(item.tries))")
        case .giveUp:
            failed.insert(ch.id)
            count.removed(1)
            waiting = false
            stage.say(0, "gives up on \(ch.id) (\(err))")
        }
    }

    private func migrateCopy(mode: Int) {
        let oldEntries = store.downloadIndex().values.filter { $0.novelId == "n1" }
        guard !oldEntries.isEmpty else { return }
        migrationCounter += 1
        let tag = "m\(migrationCounter)"
        // New source: mode 0 shifts numbers with a prologue; mode 1 renames Chapter 2; mode 2 adds ambiguous duplicate title/number.
        var newList: [ChapterSummary] = []
        if mode == 0 {
            newList.append(ChapterSummary(id: "\(tag)-p", novelId: "n1-new", title: "Prologue", number: 1, chapterIndex: 0))
            for n in 1...6 {
                newList.append(ChapterSummary(id: "\(tag)-\(n)", novelId: "n1-new", title: "Chapter \(n)", number: Double(n + 1), chapterIndex: n))
            }
        } else if mode == 1 {
            for n in 1...6 {
                let title = n == 2 ? "The Harbour" : "Chapter \(n)"
                newList.append(ChapterSummary(id: "\(tag)-\(n)", novelId: "n1-new", title: title, number: Double(n), chapterIndex: n - 1))
            }
        } else {
            newList = [
                ChapterSummary(id: "\(tag)-amb-a", novelId: "n1-new", title: "Duplicate", number: 2, chapterIndex: 0),
                ChapterSummary(id: "\(tag)-amb-b", novelId: "n1-new", title: "Duplicate", number: 2, chapterIndex: 1),
                ChapterSummary(id: "\(tag)-1", novelId: "n1-new", title: "Chapter 1", number: 1, chapterIndex: 2),
            ]
        }

        let pairs = CopyReplacement.pairs(old: oldEntries, new: newList)
        stage.check("dl.pairsUnique", Set(pairs.values).count == pairs.count,
                    "Copy replacement pairs each old copy at most once",
                    expected: "\(pairs.count) unique old ids", got: "\(Set(pairs.values).count)")
        if mode == 2 {
            // Ambiguous chapters (2 sharing title "Duplicate" and number 2) must not be paired.
            stage.check("dl.pairsNoAmbiguous", pairs["\(tag)-amb-a"] == nil && pairs["\(tag)-amb-b"] == nil,
                        "Ambiguous chapters never replace an old downloaded copy",
                        expected: "neither paired", got: "\(pairs)")
        }

        store.awaitCopies(pairs)
        for (k, v) in pairs { expectedAwaited[k] = v }
        stage.say(0, "migrates n1 to n1-new, awaiting \(pairs.count) replacement(s)")
    }

    private func arriveReplacement(mode: Int, givePicture: Bool) async {
        restoreDisk()
        store.flush()
        let awaited = store.awaitedCopies()
        guard let newId = awaited.keys.sorted().first, let oldId = awaited[newId] else {
            // Also verify ordinary arrival touches nothing.
            let untouched = store.replaceCopy(arrived: "ordinary-unrelated")
            stage.check("dl.ordinaryUntouched", untouched == nil,
                        "An ordinary download never deletes an awaited replacement",
                        expected: "nil", got: "\(String(describing: untouched))")
            return
        }
        let summary = ChapterSummary(id: newId, novelId: "n1-new", title: "Replacement \(newId)", number: 1)
        if mode == 0 {
            // Empty copy must NOT replace old copy!
            _ = await store.trySaveChapter(makeDetail(summary, text: "   ", picture: nil))
            store.recordDownload(.init(chapterId: newId, novelId: "n1-new", novelTitle: "n1-new", chapterTitle: summary.title, number: 1))
            expectedDownloaded.insert(newId)
            let replaced = store.replaceCopy(arrived: newId)
            let oldStillExpected = expectedDownloaded.contains(oldId)
            stage.check("dl.emptyNotReplaced", replaced == nil && (!oldStillExpected || store.chapter(oldId) != nil),
                        "An empty arrival never replaces the old copy",
                        expected: "old copy kept", got: "replaced")
            stage.say(0, "\(newId) arrived empty; old \(oldId) stays")
        } else if mode == 1 {
            let pic = "https://img.example.invalid/\(newId).png"
            _ = await store.trySaveChapter(makeDetail(summary, text: "", picture: pic))
            store.recordDownload(.init(chapterId: newId, novelId: "n1-new", novelTitle: "n1-new", chapterTitle: summary.title, number: 1))
            expectedDownloaded.insert(newId)
            let beforePic = store.replaceCopy(arrived: newId)
            let oldStillExpected = expectedDownloaded.contains(oldId)
            stage.check("dl.missingPicNotReplaced", beforePic == nil && (!oldStillExpected || store.chapter(oldId) != nil),
                        "A copy missing its pictures never replaces the old copy",
                        expected: "old copy kept", got: "replaced before picture")
            if givePicture {
                store.savePicture(Data([9, 8]), src: pic, novel: "n1-new")
                store.flush()
                let wasKept = expectedDownloaded.contains(oldId)
                let afterPic = store.replaceCopy(arrived: newId)
                stage.check("dl.replacedAfterPic", (!wasKept || afterPic?.chapterId == oldId) && store.chapter(oldId) == nil,
                            "Once a copy and its pictures are on disk, the old copy is replaced",
                            expected: wasKept ? "replaced \(oldId)" : "cleared awaited", got: "\(afterPic?.chapterId ?? "nil")")
                expectedDownloaded.remove(oldId)
                expectedAwaited[newId] = nil
                stage.say(0, "\(newId) got its picture and replaced \(oldId)")
            } else {
                stage.say(0, "\(newId) arrived without its picture; old \(oldId) stays")
            }
        } else {
            _ = await store.trySaveChapter(makeDetail(summary, text: "Full text for \(newId)", picture: nil))
            store.recordDownload(.init(chapterId: newId, novelId: "n1-new", novelTitle: "n1-new", chapterTitle: summary.title, number: 1))
            expectedDownloaded.insert(newId)
            let wasKept = expectedDownloaded.contains(oldId)
            let replaced = store.replaceCopy(arrived: newId)
            stage.check("dl.replacedWhole", (!wasKept || replaced?.chapterId == oldId) && store.chapter(oldId) == nil,
                        "When the new copy is whole on disk, the old copy is removed",
                        expected: wasKept ? "replaced \(oldId)" : "cleared awaited", got: "\(replaced?.chapterId ?? "nil")")
            expectedDownloaded.remove(oldId)
            expectedAwaited[newId] = nil
            stage.say(0, "\(newId) replaced \(oldId)")
        }
    }

    private func followShift(novelIdx: Int) {
        restoreDisk()
        store.flush()
        let nid = novelIdx % 2 == 0 ? "n1" : "n2"
        let oldList = nid == "n1" ? novel1 : novel2
        let prefix = nid
        let newCount = oldList.count + 1
        let shifted = (1...newCount).map { n -> ChapterSummary in
            if n == 1 {
                return ChapterSummary(id: "\(prefix)-c1", novelId: nid, title: "Prologue \(newCount)", number: 0, chapterIndex: 0)
            }
            let prev = oldList[n - 2]
            return ChapterSummary(id: "\(prefix)-c\(n)", novelId: nid, title: prev.title, number: prev.number, lastReadAt: prev.lastReadAt, chapterIndex: n - 1)
        }
        let moved = store.followChapters(of: nid, in: shifted, previously: oldList)
        store.flush()
        for id in moved.removed { expectedDownloaded.remove(id) }
        for id in moved.added { expectedDownloaded.insert(id) }
        if nid == "n1" { novel1 = shifted } else { novel2 = shifted }
        stage.say(0, "\(nid) shifted by prologue: moved \(moved.added.count) copy/copies")
    }

    private func deleteChapter(idx: Int, wholeNovel: Bool) {
        restoreDisk()
        store.flush()
        if wholeNovel {
            let nid = idx % 2 == 0 ? "n1" : "n2"
            let ids = store.downloadIndex().values.filter { $0.novelId == nid }.map(\.chapterId)
            guard !ids.isEmpty else { return }
            store.deleteDownloads(novel: nid)
            store.flush()
            for id in ids { expectedDownloaded.remove(id) }
            stage.say(0, "deletes all downloads of \(nid)")
        } else {
            let ids = store.downloadedChapterIDs().sorted()
            guard !ids.isEmpty else { return }
            let id = ids[idx % ids.count]
            let nid = store.downloadIndex()[id]?.novelId
            store.deleteChapter(id)
            if let nid { store.prunePictures(novel: nid) }
            store.flush()
            expectedDownloaded.remove(id)
            stage.say(0, "deletes chapter \(id)")
        }
    }

    private func restartStore() {
        restoreDisk()
        store.flush()
        let beforeIndex = store.downloadIndex()
        let beforeAwaited = store.awaitedCopies()
        store = OfflineStore(root: folder)
        let afterIndex = store.downloadIndex()
        let afterAwaited = store.awaitedCopies()
        stage.check("dl.restartIndex", afterIndex == beforeIndex,
                    "The download index survives an app restart",
                    expected: "\(beforeIndex.count) entries", got: "\(afterIndex.count) entries")
        stage.check("dl.restartAwaited", afterAwaited == beforeAwaited,
                    "Awaited copy replacements survive an app restart",
                    expected: "\(beforeAwaited)", got: "\(afterAwaited)")
        stage.say(0, "restarts offline store")
    }

    private func toggleDisk(breakIt: Bool) {
        let chaptersDir = folder.appendingPathComponent("chapters")
        if breakIt && !diskBroken {
            try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: chaptersDir.path)
            diskBroken = true
            stage.say(0, "chapters folder read-only")
        } else if !breakIt && diskBroken {
            restoreDisk()
            stage.say(0, "chapters folder writable again")
        }
    }

    private func restoreDisk() {
        guard diskBroken else { return }
        let chaptersDir = folder.appendingPathComponent("chapters")
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: chaptersDir.path)
        diskBroken = false
    }

    private func checkRules() {
        let k = DownloadRules.kept(next: 5, before: 20, unread: [40, nil])
        stage.check("dl.keptShrinkZero", k == 0,
                    "Reducing kept chapters fetches nothing", expected: "0", got: "\(k)")
        let add = DownloadRules.kept(next: 10, before: 3, unread: [40, 5, 0, nil])
        stage.check("dl.keptUnread", add == 16,
                    "Increasing kept chapters counts only unread chapters needed", expected: "16", got: "\(add)")
        stage.check("dl.saidEmpty", DownloadRules.said(0) == "Nothing new to download",
                    "Zero queued chapters says nothing new to download",
                    expected: "Nothing new to download", got: DownloadRules.said(0))
        var c = DownloadCount()
        c.added(4, pending: 0)
        c.removed(4)
        stage.check("dl.countDone", c.place(pending: 0) == nil,
                    "Completed download queue has no active place", expected: "nil", got: "not nil")
    }

    private func makeDetail(_ ch: ChapterSummary, text: String, picture: String?) -> ChapterDetail {
        ChapterDetail(
            id: ch.id,
            novelId: ch.novelId,
            title: ch.title,
            number: ch.number,
            contentParagraphs: [text],
            contentBlocks: picture.map { [ChapterBlock(tag: "p", text: "", html: "<img src=\"\($0)\">")] }
        )
    }
}
