import SwiftUI
import UIKit

struct ReaderRequest: Identifiable, Equatable {
    let novelId: String
    let novelTitle: String
    let chapterId: String
    /// The cover the reader zooms out of (see ReaderZoom); nil where there is none to mark.
    var zoomSource: String? = nil
    /// Into the chapter's text: opened at a saved passage, which is only looked at.
    var passage: Int? = nil
    var id: String { novelId + "|" + chapterId }
}

/// Where the reader view should go next. A new token forces a re-layout even when
/// the chapter id is unchanged (e.g. re-opening the same chapter from the list).
struct ReaderJump: Equatable {
    var chapterId: String
    var offset: Int
    /// A jump the reader asked for (contents, next chapter) puts the controls away;
    /// a mode switch from the settings sheet leaves them as they are.
    var hidesControls = true
    var token = UUID()
}

@MainActor
@Observable
final class ReaderModel {
    let app: AppModel
    let novelId: String
    let novelTitle: String

    private(set) var currentId: String {
        // Gone on to by the arrows, but never here: the place stays until it is.
        didSet { if details[currentId] != nil { arrived() } }
    }

    private func arrived() {
        movedOn = false
        app.readingChapter = currentId
        if look == nil { noteResume() }
    }
    /// Where a saved passage stands in the chapter opened for it, until it is on show.
    @ObservationIgnored private var passage: Int?
    /// Gone on to a chapter that didn't come: where one reads, once Try Again brings it.
    private var movedOn = false

    private func noteResume() {
        let id = currentId
        app.noteResume(novel: novelId, chapter: chapters.first { $0.id == id }
            ?? details[id].map { ChapterSummary(id: id, novelId: novelId, title: $0.title, number: $0.number) })
    }

    // MARK: Looking at another chapter

    /// Gone to a chapter more than one away: a look, until it is read on from. Nothing is marked and
    /// the place stays where it was, or fifty chapters in between would count as read.
    private(set) var look: ChapterLook?
    /// Pages have been turned since: what says so moves out of the text's way.
    private(set) var lookMoved = false
    private var lookOffset: Int?
    /// The page on show in the chapter of the place, which isn't it: kept only if it is read on from.
    private var lookedAt: OfflineStore.Position?

    private func beginLook(from home: String, to id: String, near: Bool = false) {
        guard look == nil, near || abs(ReadMarks.distance(from: home, to: id, in: chapters) ?? 0) > 1 else { return }
        var number: Double? = chapters.first { $0.id == home }?.number
        if number == nil { number = places.first { $0.resumeChapterId == home }?.resumeChapterNumber }
        lookMoved = false
        withAnimation(.snappy) { look = ChapterLook(home: home, label: number.map { "Ch. \($0.chapterLabel)" } ?? "") }
    }

    /// Where the novel is being read, as its page and the Library have it.
    private var places: [ReadingProgress] {
        [app.novelPages[novelId]?.resume, app.progress[novelId]].compactMap { $0 }
    }

    /// A page of this chapter is gone to by Find: a look too.
    func lookHere() {
        (lookMoved, lookOffset) = (false, nil)
        guard look == nil else { return }
        lookedAt = nil
        keepWayBack(nil)
        let number = chapters.first { $0.id == currentId }?.number ?? details[currentId]?.number
        withAnimation(.snappy) {
            look = ChapterLook(home: currentId, label: number.map { "Ch. \($0.chapterLabel)" } ?? "", inside: true, ended: pendingEnd == currentId)
        }
    }

    private func endLook() {
        guard look != nil else { return }
        withAnimation(.snappy) { look = nil }
    }

    /// The page left for a look that was read on from: gone back to if asked for, and never the place by itself.
    struct WayBack: Equatable {
        var chapter: String
        var label: String
        /// Its page. Turned back to by hand, that chapter's own place is another by now.
        var position: OfflineStore.Position
        /// Reading on marked it: taken back with it.
        var marked: Bool
    }
    private(set) var wayBack: WayBack?
    @ObservationIgnored private var wayBackTimer: Task<Void, Never>?

    private func keepWayBack(_ way: WayBack?) {
        guard way != nil || wayBack != nil else { return }
        wayBackTimer?.cancel()
        withAnimation(.snappy) { wayBack = way }
        guard way != nil else { return }
        wayBackTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(ReadingOn.wayBack * 1_000_000_000))
            if !Task.isCancelled { self?.keepWayBack(nil) }
        }
    }

    /// What the way back is called; nil while there is none.
    var backTitle: String? {
        if let look { return ReadingOn.backTitle(chapter: look.label, onShow: look.home == currentId) }
        return wayBack.map { ReadingOn.backTitle(chapter: $0.label, onShow: $0.chapter == currentId) }
    }

    /// Read On From Here.
    func stayHere() {
        keepWayBack(nil)
        guard let look else { return }
        endLook()
        if !look.keeps(currentId), let lookedAt { keep(lookedAt, in: currentId) }
        noteResume()
        recordOpen(currentId)
    }

    func backToPlace() async {
        if look == nil, let wayBack {
            keepWayBack(nil)
            let id = wayBack.chapter
            if wayBack.marked {
                markedRead.remove(id)
                app.markChapter(id, novel: novelId, read: false, title: details[id]?.title)
            }
            keep(wayBack.position, in: id)
            // The server is told where one reads once more, also of a chapter it had heard of.
            recorded.subtract([id, currentId])
            return await open(id, reading: true, back: true)
        }
        guard let home = look?.home else { return }
        // The look ends once the place is there: without a connection this one would count as read.
        await open(home, reading: true, back: true)
    }
    private(set) var details: [String: ChapterDetail] = [:]
    private(set) var images: [String: UIImage] = [:]
    /// Bumped whenever content the renderer depends on changes (images arriving).
    private(set) var renderVersion = 0
    private(set) var jump: ReaderJump?
    private(set) var isLoading = true
    private(set) var loadError: String?
    private(set) var offlineCopy = false

    var chromeVisible = false
    var showSettings = false
    var showChapters = false
    var pageIndex = 0
    var pageCount = 1
    var progress: Double = 0
    var notice: String?
    /// A page turn that waits for the chapter after or before this one: said on the page, or the tap seems dead.
    struct Waiting: Equatable { var from: String; var forward: Bool }
    private(set) var waiting: Waiting?
    /// What the page says while it waits; nil once the reader has gone elsewhere.
    var waitingText: String? {
        if fetchingAgain { return slow ? Self.stillTrying : "Fetching this chapter again…" }
        guard let waiting, waiting.from == currentId else { return nil }
        if slow { return Self.stillTrying }
        return waiting.forward ? "Loading the next chapter…" : "Loading the previous chapter…"
    }
    static let stillTrying = "The source is slow, still trying…"

    /// Somebody has been looking at a spinner for five seconds.
    private(set) var slow = false
    private var waits = 0
    private var slowTimer: Task<Void, Never>?
    private func watched<T>(_ work: () async throws -> T) async rethrows -> T {
        waits += 1
        if waits == 1 {
            slowTimer = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if !Task.isCancelled { self?.slow = true }
            }
        }
        defer {
            waits -= 1
            if waits == 0 { slowTimer?.cancel(); slow = false }
        }
        return try await work()
    }

    /// A chapter gone on to that didn't come, over the one still on show.
    struct Trouble: Equatable {
        var chapter: String
        var title: String
        var reason: String
        /// Reading forward: where Skip leads.
        var forward: Bool
    }
    private(set) var trouble: Trouble?
    func forgetTrouble() { withAnimation(.snappy) { trouble = nil } }

    private func couldNot(_ id: String, forward: Bool) {
        let title = chapters.first { $0.id == id }?.title ?? (forward ? "The next chapter" : "The previous chapter")
        withAnimation(.snappy) { trouble = Trouble(chapter: id, title: title, reason: failures[id] ?? "It couldn't be loaded.", forward: forward) }
        if failures[id] == ChapterTrouble.offline { findHeld(past: id, forward: forward) }
    }

    /// The scrubber is held: the controls stay until it is let go.
    var isScrubbing = false
    /// Moves the page on show to a fraction of the chapter, set by the reader view of the mode on show.
    @ObservationIgnored var scrub: ((Double) -> Void)?
    /// Find in Chapter, set by the reader view of the mode on show.
    @ObservationIgnored var findInChapter: (() -> Void)?
    /// The words held or selected, for their definition.
    var lookup: BookSelection?
    /// The definition has been put away: set by the page, which marks the words meanwhile.
    @ObservationIgnored var lookupClosed: (() -> Void)?

    func lookUp(_ range: NSRange, in text: NSString, chapter: String, at box: CGRect? = nil) {
        let words = WordPick.words(in: text, range)
        guard !words.isEmpty else { lookupClosed?(); return }
        let title = chapters.first { $0.id == chapter }?.title ?? details[chapter]?.title
        lookup = BookSelection(text: words, sentence: WordPick.sentence(in: text, around: range), before: "", after: "", resource: chapter, progression: 0, rect: box,
                               spot: ChapterSpot(novelId: novelId, chapterId: chapter, title: title, offset: range.location))
    }

    /// Closes the reader as its close button does, for the keyboard's Escape.
    @ObservationIgnored var leave: (() -> Void)?

    /// The novel's list as its page has it: read marks and new chapters show in both at once.
    var chapters: [ChapterSummary] { app.novelPages[novelId]?.chapters ?? [] }
    /// Why there is no list, once it was asked for and didn't come.
    private(set) var chaptersError: String?
    private var askedAfter: Set<String> = []
    private var recorded: Set<String> = []
    private var markedRead: Set<String> = []
    private var loading: [String: Task<ChapterDetail?, Never>] = [:]
    private var failures: [String: String] = [:]
    /// Chapters whose title wasn't the list's, with the list's: dealt with once.
    private var lookedAgain: Set<String> = []

    init(app: AppModel, request: ReaderRequest) {
        self.app = app
        shownMode = app.reader.mode
        novelId = request.novelId
        novelTitle = request.novelTitle
        currentId = request.chapterId
        passage = request.passage
        app.readingChapter = request.chapterId
        // iOS can kill a backgrounded app, so pending progress and the read mark are written now.
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushPending() }
        }
    }

    @ObservationIgnored private nonisolated(unsafe) var backgroundObserver: NSObjectProtocol?

    deinit {
        if let backgroundObserver { NotificationCenter.default.removeObserver(backgroundObserver) }
    }

    var current: ChapterDetail? { details[currentId] }

    /// The chapter after this one. A downloaded chapter knows only what came next when it was
    /// downloaded, so where its own link ends the chapter list goes on.
    func next(after id: String) -> String? {
        details[id]?.nextChapter?.id ?? ReadMarks.neighbour(of: id, forward: true, in: chapters)?.id
    }

    func previous(before id: String) -> String? {
        details[id]?.previousChapter?.id ?? ReadMarks.neighbour(of: id, forward: false, in: chapters)?.id
    }

    /// What the button under a scrolled chapter opens; nil at the latest one.
    var nextTitle: String? {
        guard let current, let id = next(after: current.id) else { return nil }
        let listed = chapters.first { $0.id == id }
        let title = listed?.title ?? current.nextChapter?.title ?? ""
        guard title.isEmpty else { return title }
        return (listed?.number ?? current.nextChapter?.number).map { "Chapter \($0.chapterLabel)" } ?? "Next Chapter"
    }

    static let atLatest = "This is the latest chapter."
    var settings: ReaderSettings { app.reader }

    func start() async {
        isLoading = true
        loadError = nil
        openGeneration += 1
        let generation = openGeneration
        // The copy saved here, for a reader opened without the novel's page (from the Library, or
        // offline after a relaunch).
        app.prepareNovel(novelId)
        // Picked in the list, far from where the novel is being read.
        let places: [String] = self.places.compactMap { $0.resumeChapterId }
        let passage = movedOn ? nil : self.passage
        if passage != nil {
            // Opened from the Wordbank there is often no list here yet to find the place in: it is only
            // looked at all the same, with the way back.
            var home = ReadMarks.left(of: places, for: currentId, in: chapters) ?? currentId
            if chapters.isEmpty, let place = places.first { home = place }
            if home == currentId { lookHere() } else { beginLook(from: home, to: currentId, near: true) }
        } else if !movedOn, let home = ReadMarks.home(of: places, opening: currentId, in: chapters) { beginLook(from: home, to: currentId) }
        let found = await watched { await load(currentId, record: look == nil) }
        guard !closed else { return }
        // Gone on to another chapter meanwhile, by the arrows or the list: this one stays away.
        guard generation == openGeneration else { return await loadChapters() }
        guard let detail = found else {
            isLoading = false
            if loadError == nil { loadError = "This chapter could not be loaded." }
            // The way past it goes by the list.
            await loadChapters()
            if loadError == ChapterTrouble.offline { findHeld(past: currentId, forward: true) }
            return
        }
        if movedOn { arrived() }
        let saved = position(of: detail.id)
        jump = ReaderJump(chapterId: detail.id, offset: passage ?? saved?.offset ?? 0)
        self.passage = nil
        isLoading = false
        preloadNeighbours()
        await loadChapters()
    }

    func loadChapters() async {
        chaptersError = nil
        await app.loadNovel(novelId)
        if chapters.isEmpty { chaptersError = app.novelPages[novelId]?.error ?? "This novel has no chapter list yet." }
    }

    /// Fetch a chapter: memory → device download → network. `record` marks a real open,
    /// which feeds the server's history and resume point; preloads never record.
    @discardableResult
    func load(_ id: String, record: Bool, ahead: Bool = true) async -> ChapterDetail? {
        var old: ChapterDetail?
        if let hit = details[id] {
            // Loaded ahead, and the list has another title for it since: looked at again before it
            // is opened, once.
            let listed = record && id != currentId ? chapters.first { $0.id == id }?.title : nil
            guard let listed, listed != hit.title, lookedAgain.insert(id + "|" + listed).inserted else {
                if record { recordOpen(id) }
                return hit
            }
            old = hit
            details[id] = nil
        }
        if let running = loading[id] {
            let result = await running.value
            // Of all who wait for the one answer, this may be the first to go on: a page turn that
            // did found no chapter here yet, and was dropped.
            if let result, details[id] == nil { details[id] = result }
            // A preload that was already in flight didn't record; the real open still has to.
            if record, result != nil { recordOpen(id) }
            return result
        }
        let api = app.api
        let store = app.store
        let listed = chapters.first { $0.id == id }?.title
        let again = old != nil
        let task = Task<ChapterDetail?, Never> {
            if store.hasChapter(id), let local = await app.copy(id, novel: novelId) { return local }
            // Read lately, or fetched ahead: at once, also without a connection. The server is told of
            // the opening as for a download, and says if it has another text by now.
            if !again, let recent = store.recent(id, listed: listed) { self.fromRecent.insert(id); return recent }
            do {
                // Ahead of where one reads the server may fetch further from the source; behind, no.
                return try await api.chapter(id, prefetch: ahead ? nil : 0, record: record, patient: true, explain: true)
            } catch {
                self.failures[id] = ChapterTrouble.reason(error)
                return nil
            }
        }
        loading[id] = task
        let found = await task.value
        loading[id] = nil
        guard let detail = found ?? old else {
            if id == currentId { loadError = failures[id] }
            return nil
        }
        details[id] = detail
        if app.store.hasChapter(id) {
            if id == currentId { offlineCopy = true }
            if record { recordOpen(id) }
        } else {
            // Kept again when it is opened: it is the newest then.
            let kept = fromRecent.remove(id) != nil
            if !kept || record { app.store.keepRecent(detail) }
            if record { if kept { recordOpen(id) } else { recorded.insert(id) } }
        }
        // The list here is older than the chapter.
        if old == nil, !app.store.hasChapter(id), let listed = chapters.first(where: { $0.id == id })?.title, listed != detail.title,
           lookedAgain.insert(id + "|" + listed).inserted {
            Task { await app.loadNovel(novelId, force: true) }
        }
        loadImages(for: detail)
        return detail
    }

    /// Loads the chapter a page turn is waiting for, and says so meanwhile.
    func loadForTurn(_ id: String, forward: Bool) async -> Bool {
        let mine = Waiting(from: currentId, forward: forward)
        waiting = mine
        trouble = nil
        defer { if waiting == mine { waiting = nil } }
        if await watched({ await load(id, record: false) }) != nil { return true }
        if mine.from == currentId, !closed { couldNot(id, forward: forward) }
        return false
    }

    /// The chapter's page at the source, to read it there or see what is wrong with it.
    func original(of id: String) -> URL? {
        (details[id]?.url ?? chapters.first { $0.id == id }?.url).flatMap { $0.hasPrefix("http") ? URL(string: $0) : nil }
    }

    /// The chapter's text again from its source: a garbled or half one the server keeps for good.
    func fetchAgain() async {
        let id = currentId
        guard !fetchingAgain else { return }
        fetchingAgain = true
        defer { fetchingAgain = false }
        do {
            var fresh = try await watched { try await app.api.refreshChapter(id) }
            fresh.nextChapter = fresh.nextChapter ?? details[id]?.nextChapter
            if let kept = app.store.chapter(id) { app.store.take(fresh, over: kept) } else { app.store.keepRecent(fresh) }
            let same = details[id].map(fresh.hasTextOf) ?? false
            details[id] = fresh
            loadImages(for: fresh)
            guard id == currentId, !closed else { return }
            loadError = nil
            jump = ReaderJump(chapterId: id, offset: position(of: id)?.offset ?? 0, hidesControls: false)
            notice = same ? "The source has the same text" : "Fetched again"
        } catch {
            if id == currentId, !closed { notice = ChapterTrouble.reason(error) }
        }
    }
    private(set) var fetchingAgain = false

    /// On past a chapter that won't come.
    func skip(_ id: String, forward: Bool = true) async {
        trouble = nil
        guard let other = ReadMarks.neighbour(of: id, forward: forward, in: chapters)?.id else { notice = forward ? Self.atLatest : nil; return }
        await open(other, startIfFinished: true, reading: true)
    }
    func canSkip(_ id: String, forward: Bool = true) -> Bool { ReadMarks.neighbour(of: id, forward: forward, in: chapters) != nil }

    /// Without a connection: the nearest chapter past one that is missing which opens from this device.
    struct Held: Equatable { var past: String; var chapter: ChapterSummary }
    private(set) var held: Held?

    /// Looked for once, as the trouble is said: it looks into files, for as many chapters as are missing.
    private func findHeld(past id: String, forward: Bool) {
        held = nil
        let store = app.store, list = chapters, here = Set(details.keys)
        Task {
            let found = await Task.detached(priority: .userInitiated) {
                let titles = Dictionary(list.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
                return ReadMarks.nearest(to: id, forward: forward, in: list) { here.contains($0) || store.opensOffline($0, listed: titles[$0]) }
            }.value
            guard !closed, let found, trouble?.chapter == id || (current == nil && currentId == id) else { return }
            withAnimation(.snappy) { held = Held(past: id, chapter: found) }
        }
    }

    /// Goes there. Past chapters that weren't read it is a look: they would count as read, or it would
    /// be the place to go on from.
    func goToHeld(past id: String, forward: Bool = true) async {
        guard let held, held.past == id else { return }
        let other = held.chapter
        trouble = nil
        let near = ReadMarks.neighbour(of: id, forward: forward, in: chapters)?.id == other.id
        if !near, current == nil { beginLook(from: look?.home ?? id, to: other.id) }
        await open(other.id, startIfFinished: true, reading: near)
    }

    private func recordOpen(_ id: String) {
        guard !recorded.contains(id) else { return }
        recorded.insert(id)
        let app = app, held = details[id], novel = novelId
        let title = held?.title
        Task {
            let fresh: ChapterDetail?
            do { fresh = try await app.api.openedChapter(id, etag: held?.etag, title: title) } catch {
                // Told once there is a connection again.
                if (error as? APIError)?.isOffline == true { app.outbox.opened(id, novel: novel, etag: held?.etag, title: title) }
                return
            }
            guard let fresh else { return }
            // Downloaded before its mark was kept, or before a chapter came after it: kept now, so
            // the next opening costs nothing. Its text stays the one downloaded, unless the title
            // says that it is another chapter's by now; the page on show stays either way.
            if let kept = app.store.chapter(id), kept.hasTextOf(fresh) || kept.title != fresh.title {
                app.store.take(fresh, over: kept)
            } else if !app.store.hasChapter(id) {
                app.store.keepRecent(fresh)
            }
        }
    }

    func preloadNeighbours() {
        guard settings.preloadNext, let detail = current else { return }
        let next = self.next(after: detail.id)
        if let next { Task { await load(next, record: false); await keepAhead(after: next) } }
        if let previous = self.previous(before: detail.id) { Task { await load(previous, record: false, ahead: false) } }
        // The last one known here. Asked once whether something came out since, so reading goes on.
        if next == nil, askedAfter.insert(detail.id).inserted {
            Task {
                await app.loadNovel(novelId, force: true)
                if currentId == detail.id, let next = self.next(after: detail.id) { await load(next, record: false) }
            }
        }
    }

    /// Two more after the next one, on disk only: a train goes through more than one tunnel.
    private static let keptAhead = 2
    private func keepAhead(after next: String) async {
        var id = next
        for _ in 0..<Self.keptAhead {
            guard !closed, let after = self.next(after: id) else { return }
            id = after
            guard details[id] == nil, !app.store.hasChapter(id), !app.store.hasRecent(id), !app.downloads.isQueued(id), keptAsked.insert(id).inserted else { continue }
            guard let chapter = try? await app.api.chapter(id, prefetch: 0, record: false, patient: true) else { return }
            app.store.keepRecent(chapter)
        }
    }
    private var keptAsked: Set<String> = []
    /// Being loaded from the copies kept of chapters read lately.
    private var fromRecent: Set<String> = []

    private func loadImages(for detail: ChapterDetail) {
        let sources = ChapterContent.blocks(for: detail).compactMap { block -> String? in
            if case .image(let src, _) = block.kind { return src }
            return nil
        }.filter { images[$0] == nil }
        guard !sources.isEmpty else { return }
        let store = app.store, novel = detail.novelId
        Task {
            for src in sources {
                let kept = await Task.detached(priority: .userInitiated) {
                    store.picture(src, novel: novel).flatMap { CoverCache.thumbnail($0, maxPixels: 2400) }
                }.value
                if let kept { images[src] = kept; continue }
                if let image = await CoverCache.shared.image(for: src, api: app.api) {
                    images[src] = image
                    // Downloaded before pictures were kept, or this one couldn't be had then.
                    if store.hasChapter(detail.id), let data = CoverCache.shared.original(src) {
                        store.savePicture(data, src: src, novel: novel)
                    }
                }
            }
            renderVersion += 1
        }
    }

    // MARK: Called by the reader views

    /// The visible page or scroll position moved into another chapter (by swiping).
    func crossed(into id: String) {
        guard id != currentId else { return }
        left(currentId, for: id)
        trouble = nil
        currentId = id
        offlineCopy = app.store.hasChapter(id)
        if look?.ends(arrivingAt: id) == true { endLook() }
        if look == nil { recordOpen(id) }
        preloadNeighbours()
    }

    /// Latest positions, ahead of the disk: reported on every scroll frame, written at
    /// most every half second (and on close), and read from here first.
    private var positions: [String: OfflineStore.Position] = [:]
    private var unsaved: Set<String> = []

    /// Nil for one that was in another chapter that had this id.
    func position(of id: String) -> OfflineStore.Position? {
        guard let saved = positions[id] ?? app.store.position(chapter: id) else { return nil }
        if saved.title == nil, let listed = chapters.first(where: { $0.id == id })?.title,
           let detail = details[id], listed != detail.title {
            return nil
        }
        return details[id].map(saved.isIn) ?? true ? saved : nil
    }

    func reportPosition(chapter id: String, offset: Int, fraction: Double) {
        // Moving back up away from the end withdraws the pending read mark.
        if fraction < 0.985 {
            if pendingEnd == id { pendingEnd = nil }
            if endSeen == id { endSeen = nil }
        }
        // Observers re-render on every write, so only a visible change is written.
        if abs(progress - fraction) >= 0.001 || (fraction == 0) != (progress == 0) { progress = fraction }
        let p = OfflineStore.Position(offset: offset, fraction: fraction, title: details[id]?.title, etag: details[id]?.etag)
        if look != nil, id == currentId {
            if lookOffset == nil { lookOffset = offset } else if lookOffset != offset, !lookMoved { lookMoved = true }
        }
        if let look, !look.keeps(id) {
            if lookedAt != p, !closed { ScreenAwake.touched(on: app.reader.keepAwake) }
            lookedAt = p
            return
        }
        keep(p, in: id)
    }

    private func keep(_ p: OfflineStore.Position, in id: String) {
        guard positions[id] != p else { return }
        if !closed { ScreenAwake.touched(on: app.reader.keepAwake) }
        positions[id] = p
        if unsaved.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.savePositions() }
        }
        unsaved.insert(id)
    }

    private func savePositions() {
        for id in unsaved { if let p = positions[id] { app.store.setPosition(p, chapter: id) } }
        unsaved = []
    }

    func reachedEnd(of id: String) {
        endSeen = id
        guard settings.mode == .paged ? settings.markReadOnLastPage : settings.markReadAtBottom else { return }
        // In paged mode the last page is "the end"; the read mark lands when the
        // reader actually leaves for the next chapter or closes the book there.
        pendingEnd = id
    }

    private var pendingEnd: String?
    /// Read to its end, whether or not that marks it: going on from there ends a look.
    private var endSeen: String?

    /// Leaving a chapter for another marks it if it was read to its end, or by going on to the next.
    private func left(_ id: String, for other: String, back: Bool = false) {
        // One that never came hasn't been read, whatever is gone on to.
        guard details[id] != nil else { return }
        let marks = pendingEnd == id || (settings.markReadOnNext && next(after: id) == other)
        if let look {
            // Read to its end before something was looked for in it.
            if !back, look.ended, id == look.home { markRead(id) }
            // Gone back to the place isn't reading on, even where the place is the next one.
            guard look.ends(readToEnd: endSeen == id, forNext: next(after: id) == other, back: back) else { pendingEnd = nil; return }
            endLook()
            if look.home != other {
                let place = position(of: look.home) ?? .init(offset: 0, fraction: 0, title: details[look.home]?.title, etag: details[look.home]?.etag)
                let unread = !markedRead.contains(id) && chapters.first { $0.id == id }?.isRead != true
                keepWayBack(WayBack(chapter: look.home, label: look.label, position: place, marked: marks && unread && id == look.home))
            }
        }
        if marks { markRead(id) }
        if pendingEnd == id { pendingEnd = nil }
    }

    func markRead(_ id: String) {
        guard !markedRead.contains(id) else { return }
        markedRead.insert(id)
        app.markChapter(id, novel: novelId, read: true, title: details[id]?.title)
    }

    func close() { closed = true; turns.closed(); flushPending() }

    /// Taken off the screen by something over it: the place is kept, nothing is closed.
    func covered() { flushPending() }

    /// On screen again. A reader that was closed by mistake (covered, not closed) takes up where it was.
    func reappeared() {
        guard closed else { return }
        closed = false
        turns = TurnReports()
    }

    /// A page turn settled. One that was still under way as the reader closed is kept as well, with
    /// the mark of a chapter that it ended.
    func settled() {
        turns.turned()
        guard turns.counts(), closed else { return }
        flushPending()
        app.novelReaderClosed()
    }
    @ObservationIgnored private var turns = TurnReports()

    /// Set once the reader closes: a chapter still loading then doesn't open behind it.
    private var closed = false
    /// Bumped by each open: only the latest choice opens when slow loads finish out of order.
    private var openGeneration = 0

    private func flushPending() {
        savePositions()
        if let id = pendingEnd, id == currentId, look == nil { markRead(id) }
        if let look, look.ended { markRead(look.home) }
        app.store.flush()
    }

    // MARK: Navigation commands

    /// `startIfFinished`: a chapter already read to its end opens at the top (chrome Next/Previous),
    /// not on its last page where the saved position would put it.
    /// `reading`: it is where reading goes on, however far that is. `back`: the place left for a look.
    func open(_ id: String, atEnd: Bool = false, startIfFinished: Bool = false, reading: Bool = false, back: Bool = false) async {
        showChapters = false
        openGeneration += 1
        let generation = openGeneration
        trouble = nil
        if details[id] == nil { isLoading = true; loadError = nil }
        // Told to the server once it is known to be reading.
        let far = !reading && look == nil && current != nil && abs(ReadMarks.distance(from: currentId, to: id, in: chapters) ?? 0) > 1
        let loaded = await watched { await load(id, record: look == nil && !far) }
        guard generation == openGeneration, !closed else { return }
        guard let detail = loaded else {
            isLoading = false
            // With nothing on show the page itself says it; the arrows go on from there.
            if current == nil {
                currentId = id; movedOn = true; loadError = failures[id] ?? "It couldn't be loaded."
                if loadError == ChapterTrouble.offline { findHeld(past: id, forward: true) }
            }
            else { couldNot(id, forward: ReadMarks.neighbour(of: id, forward: true, in: chapters)?.id != currentId) }
            return
        }
        keepWayBack(nil)
        if id != currentId { left(currentId, for: id, back: back) }
        if look?.home == id { endLook() } else if far { beginLook(from: currentId, to: id) }
        lookOffset = nil
        currentId = id
        if look == nil { recordOpen(id) }
        offlineCopy = app.store.hasChapter(id)
        isLoading = false
        loadError = nil
        let saved = position(of: detail.id)
        let finished = (saved?.fraction ?? 0) >= 0.985
        let offset = atEnd ? Int.max : (startIfFinished && finished ? 0 : (saved?.offset ?? 0))
        jump = ReaderJump(chapterId: id, offset: offset)
        preloadNeighbours()
    }

    // `reading`: a downloaded chapter's own next one can be two on, past one that came since.
    func next() async {
        guard let id = next(after: currentId) else { notice = Self.atLatest; return }
        await open(id, startIfFinished: true, reading: true)
    }

    func previous() async {
        guard let id = previous(before: currentId) else { return }
        await open(id, startIfFinished: true, reading: true)
    }

    func retry() async { await start() }

    /// The mode the reader view is built for. It follows the setting only through
    /// `switchMode`, so the new view's first jump is where the old view left off
    /// rather than wherever the chapter was opened.
    private(set) var shownMode: ReaderSettings.Mode

    func switchMode(to mode: ReaderSettings.Mode) {
        guard mode != shownMode else { return }
        let shown = look?.keeps(currentId) == false ? lookedAt : nil
        jump = ReaderJump(chapterId: currentId, offset: (shown ?? position(of: currentId))?.offset ?? 0, hidesControls: false)
        shownMode = mode
    }

    /// The rendered plain text of the current chapter, for "Copy chapter text".
    func plainText() -> String {
        guard let detail = current else { return "" }
        return detail.title + "\n\n" + ChapterContent.plainText(ChapterContent.blocks(for: detail))
    }
}
