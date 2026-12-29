import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class AppModel {
    let api: APIClient
    let store: OfflineStore
    let outbox: ReadOutbox
    let downloads: DownloadQueue
    let books: BookPackages
    let dictionaries: DictionaryStore
    let wordbank: Wordbank
    /// The server's AI book tools (recaps, Previously On, People) and their switches.
    let ai: BookAIService
    /// Saved words go to the server for AI explanations, which are kept here.
    let wordbankSync: WordbankSync
    let savedSync: SavedSync
    /// Practising those words, offline too.
    let practice: WordPractice
    /// The Books shelf's recommendation shelves and "Get it" requests.
    let shelves: BookShelves
    let isUITesting: Bool
    let push: PushManager
    /// Set by a notification tap; the root switches to Library and opens the novel.
    var openNovelFromPush: String?
    /// Brought here by a tapped notification: what that opens may be under way already, so the last book stays shut.
    @ObservationIgnored var openedByNotification = false
    /// The same for an answer that was written: its sheet, or its book, opens.
    var openAnswerFromPush: LiveEvent?
    /// Its book is opening, or open: the page or the reader shows the answer there.
    var answerToShow: LiveEvent?

    var credentials: Credentials {
        didSet { api.credentials = credentials }
    }

    var reader: ReaderSettings { didSet { reader.save(defaults) } }

    // Library state, shared by Library, Updates and Detail so a change in one shows everywhere.
    var library: [LibraryNovel] = []
    var categories: [Category] = []
    /// The Books shelf, kept here so switching shelves shows it at once and refreshes behind.
    var publications: [Publication] = []
    var publicationsLoaded = false
    var publicationsError: String?
    private var publicationsFetchedAt: Date?
    private var libraryFetchedAt: Date?
    /// How old cached lists may be before a visit or a return to the app refreshes them.
    static let freshFor: TimeInterval = 300

    /// Books: the cached list shows at once; the server is asked only when the list is
    /// stale or the user pulls to refresh, never just because the shelf appeared.
    func loadPublications(force: Bool = false) async {
        guard credentials.isComplete else { publicationsLoaded = true; return }
        if publications.isEmpty, let cached = store.read([Publication].self, key: "books") { publications = cached }
        if !force, let fetched = publicationsFetchedAt, Date().timeIntervalSince(fetched) < Self.freshFor {
            publicationsLoaded = true
            return
        }
        // Beside the fetch, not before it: on a bad connection the shelf would wait for both.
        // What was waiting as it began counts still, as the list may be from just before.
        let waiting = finishQueue
        if !waiting.isEmpty { Task { await sendFinished() } }
        // As the Library's: an answer for another server, or overtaken by a newer one, is dropped, and so
        // is one from before a mark that was sent while it was on its way.
        publicationRequests += 1
        let request = publicationRequests
        let server = credentials.baseURL
        let marks = finishedMarks
        do {
            let fetched = try await api.publications()
            guard server == credentials.baseURL, request > publicationsApplied else { return }
            guard marks == finishedMarks else { publicationsLoaded = true; return }
            publicationsApplied = request
            let existing = Dictionary(publications.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let carried = fetched.map { item -> Publication in
                guard item.tags == nil, let old = existing[item.id], old.activeRevisionId == item.activeRevisionId else { return item }
                var copy = item
                copy.tags = old.tags
                copy.contentNotes = old.contentNotes
                copy.tagsModel = old.tagsModel
                return copy
            }
            let fresh = unsentPlaces.applied(to: finishQueue.applied(to: waiting.applied(to: carried)), places: placesWaiting())
            if fresh != publications { publications = fresh }
            store.write(fresh, key: "books")
            publicationsFetchedAt = Date()
            publicationsError = nil
        } catch is CancellationError {
        } catch {
            guard server == credentials.baseURL, request > publicationsApplied else { return }
            publicationsError = error.localizedDescription
        }
        publicationsLoaded = true
    }

    @ObservationIgnored private var publicationRequests = 0
    @ObservationIgnored private var publicationsApplied = 0
    /// Counts the finished marks made here, at their start and end: a list fetched across one may not know of it.
    /// (Those waiting when a fetch began are laid over its answer, so sending them doesn't count.)
    @ObservationIgnored private var finishedMarks = 0

    /// Marks a book finished, or not, on the server and then the shelf.
    func setFinished(_ id: String, _ finished: Bool) async throws {
        finishedMarks += 1
        defer { finishedMarks += 1 }
        do {
            try await api.setPublicationFinished(id, finished)
            changeFinishQueue { $0.drop(id) }
        } catch {
            guard FinishQueue.shouldWait(error) else { throw error }
            changeFinishQueue { $0.want(id, finished) }
        }
        if let i = publications.firstIndex(where: { $0.id == id }) {
            publications[i].finished = finished
            store.write(publications, key: "books")
        }
    }

    /// Kept in memory, which is the truth: the file is only its copy, and a write that fails
    /// (a full disk) must not bring back what was sent.
    @ObservationIgnored private var finishKept: FinishQueue?
    private var finishQueue: FinishQueue {
        if let finishKept { return finishKept }
        let stored = store.load(FinishQueue.self, key: "finish-queue")
        let loaded = stored.value ?? FinishQueue()
        // Not kept when the file couldn't be read: asked for again once it can be.
        if !stored.isLocked { finishKept = loaded }
        return loaded
    }
    private func changeFinishQueue(_ change: (inout FinishQueue) -> Void) {
        // Its file can't be opened yet (before the first unlock): nothing is built on an empty copy.
        if finishKept == nil, store.load(FinishQueue.self, key: "finish-queue").isLocked { return }
        var queue = finishQueue
        let before = queue
        change(&queue)
        if queue != before {
            finishKept = queue
            store.write(queue, key: "finish-queue")
        }
    }

    // MARK: Places read while the server was out of reach

    private var unsentPlaces: UnsentPlaces { store.read(UnsentPlaces.self, key: "unsent-places") ?? UnsentPlaces() }
    private func changeUnsentPlaces(_ change: (inout UnsentPlaces) -> Void) {
        var list = unsentPlaces
        let before = list
        change(&list)
        if list != before { store.write(list, key: "unsent-places") }
    }
    /// A book's place was saved here and not sent.
    func placeWaits(_ id: String) { changeUnsentPlaces { $0.add(id) } }
    /// Sent, refused, or taken over by the open book, which asks the server itself.
    func placeSettled(_ id: String) { changeUnsentPlaces { $0.drop(id) } }
    private func placesWaiting() -> [String: PublicationLocator] {
        let ids = unsentPlaces.ids
        return Dictionary(uniqueKeysWithValues: ids.compactMap { id in
            store.read(PublicationLocator.self, key: "book-position:\(id)").map { (id, $0) }
        })
    }

    @ObservationIgnored private var sendingPlaces = false
    /// The places kept here that the server hasn't got, sent when it can be reached, without the book
    /// being opened. Only where the server still holds the place this device last knew; any other is
    /// left for the offer when the book opens. Not for the book that is open: it asks for itself.
    private func sendPlaces() async {
        guard !sendingPlaces, !unsentPlaces.isEmpty else { return }
        sendingPlaces = true
        defer { sendingPlaces = false }
        for id in unsentPlaces.ids where bookRequest?.book.id != id {
            guard let ours = store.read(PublicationLocator.self, key: "book-position:\(id)") else { placeSettled(id); continue }
            // Gone from the server: it can never be opened to settle, and nobody could read the place.
            if publicationsFetchedAt != nil, publicationsError == nil, !publications.contains(where: { $0.id == id }) { placeSettled(id); continue }
            // A new version of the book: its place is moved onto it when the book opens.
            if let book = publications.first(where: { $0.id == id }), book.activeRevisionId != ours.revisionId { continue }
            let note = store.read(PlaceNote.self, key: "book-place-note:\(id)")
            let remote: PublicationLocator?
            do { remote = try await api.publicationProgress(id) } catch {
                if PlaceLogic.meansNoPlace(error) { remote = nil } else {
                    if FinishQueue.isRefused(error) { placeSettled(id) }
                    continue
                }
            }
            // Opened, or read on, while the answer was on its way: that place is the one to send, by itself.
            guard bookRequest?.book.id != id, store.read(PublicationLocator.self, key: "book-position:\(id)") == ours else { continue }
            switch UnsentPlaces.replay(remote: remote, ours: ours, note: note) {
            case .leave: continue
            case .drop: placeSettled(id)
            case .send:
                var sent = ours
                sent.updatedAt = nil
                sent.totalProgression = sent.totalProgression.map(UnsentPlaces.sentTotal)
                do {
                    let saved = try await api.savePublicationProgress(id, sent)
                    // Opened, or read on, during the send: that place is the book's own to send and settle.
                    guard bookRequest?.book.id != id, store.read(PublicationLocator.self, key: "book-position:\(id)") == ours else { continue }
                    var known = ours
                    known.updatedAt = saved?.updatedAt ?? ISO8601DateFormatter().string(from: Date())
                    store.write(PlaceNote(known: known, unsure: []), key: "book-place-note:\(id)")
                    placeSettled(id)
                } catch {
                    if FinishQueue.isRefused(error) { placeSettled(id) }
                }
            }
        }
    }

    /// Whether the server still counts a book as finished that no longer is here: what it tells
    /// about the book may give the ending away.
    func unfinishWaits(_ id: String) -> Bool { finishQueue.wanted[id] == false }

    /// A book as the server has it now, with a mark still to be sent; the shelf hears of it too.
    func heard(_ fresh: Publication) -> Publication {
        let book = finishQueue.applied(to: fresh)
        if let i = publications.firstIndex(where: { $0.id == book.id }) {
            var updated = publications[i]
            updated.finished = book.finished
            if let tags = book.tags { updated.tags = tags }
            if let notes = book.contentNotes { updated.contentNotes = notes }
            if let model = book.tagsModel { updated.tagsModel = model }
            if updated != publications[i] {
                publications[i] = updated
                store.write(publications, key: "books")
            }
        }
        return book
    }

    @ObservationIgnored private var sendingFinished: Task<Void, Never>?
    /// Whatever was marked while the server was out of reach. A second caller waits for the same
    /// run: what it asks next depends on the server knowing.
    func sendFinished() async {
        if let sendingFinished { return await sendingFinished.value }
        let task = Task { await sendFinishedNow() }
        sendingFinished = task
        await task.value
    }

    private func sendFinishedNow() async {
        defer { sendingFinished = nil }
        // One at a time, looking again: a book marked meanwhile goes in the same run.
        while let (id, finished) = finishQueue.wanted.first {
            do { try await api.setPublicationFinished(id, finished) } catch {
                guard FinishQueue.isRefused(error) else { return }
            }
            changeFinishQueue { $0.sent(id, finished) }
            // Still there as it was: asking again would be the same request, for ever.
            if finishQueue.wanted[id] == finished { return }
        }
    }

    /// Clears the saved place. The server's first: cleared only here, the book would reopen at
    /// the server's, and cleared only there, this device would send its own back.
    func startOver(_ id: String) async throws {
        try await api.deletePublicationProgress(id)
        let series = publications.first { $0.id == id }?.seriesKey
        store.forgetPlace(of: id, later: series == nil ? [] : publications.filter { $0.seriesKey == series && $0.id != id }.map(\.id))
        if let i = publications.firstIndex(where: { $0.id == id }) {
            publications[i].totalProgression = nil
            // Kept too: opened again offline, the old progress would count as read on another device,
            // and every answer about the book would show.
            store.write(publications, key: "books")
        }
    }

    // MARK: Novel pages

    /// A novel's page as last fetched. The page renders from this; the network only refreshes it.
    struct NovelEntry: Equatable {
        var detail: NovelDetail?
        var chapters: [ChapterSummary] = []
        var resume: ReadingProgress?
        var fetchedAt: Date?
        var error: String?
        /// The request its contents came from (see `requests`).
        var request = 0
    }

    /// Counts requests for the Library and for novels, so an answer overtaken by a newer one is dropped.
    @ObservationIgnored private var requests = 0
    @ObservationIgnored private var libraryRequest = 0

    var novelPages: [String: NovelEntry] = [:]
    /// Novels whose source is being asked for new chapters, or was lately.
    var sourceChecks: [String: SourceCheck] = [:]

    /// Loads a novel's saved page into memory before navigating, so the first frame has it.
    func prepareNovel(_ id: String) {
        guard novelPages[id] == nil else { return }
        let entry = novelEntry(id)
        if entry.detail != nil { novelPages[id] = entry }
    }

    func novelEntry(_ id: String) -> NovelEntry {
        if let entry = novelPages[id] { return entry }
        var entry = NovelEntry()
        entry.detail = store.read(NovelDetail.self, key: "novel:\(id)")
        entry.chapters = store.read([ChapterSummary].self, key: "chapters:\(id)") ?? []
        entry.resume = progress[id]
        return entry
    }

    /// Refreshes a novel's page when it is stale (or when forced by pull-to-refresh).
    func loadNovel(_ id: String, force: Bool = false) async {
        if !force, let fetched = novelEntry(id).fetchedAt, Date().timeIntervalSince(fetched) < Self.freshFor { return }
        requests += 1
        let request = requests
        let ticket = outbox.ticket()
        let server = credentials.baseURL
        var entry = NovelEntry()
        do {
            async let detail = api.novel(id)
            async let list = api.chapters(id)
            async let resume = api.readingProgress(novel: id)
            let (d, l) = try await (detail, list)
            let place = try? await resume
            guard server == credentials.baseURL else { return }
            // As it is now, not as it was before the wait; and a slower, older answer changes nothing.
            entry = novelEntry(id)
            guard request > entry.request else { return }
            let previous = entry.chapters
            entry.request = request
            entry.detail = d
            entry.chapters = l.sorted { $0.number < $1.number }
            entry.resume = place ?? entry.resume
            // What was marked here and the server may not have counted yet stays marked.
            let marks = outbox.marks(since: ticket).filter { $0.novelId == id || $0.novelId == nil }
            if !marks.isEmpty {
                ReadMarks.apply(marks, to: &entry.chapters)
                entry.resume = Self.resume(entry.resume, novel: id, in: entry.chapters)
            }
            entry.fetchedAt = Date()
            entry.error = nil
            store.write(d, key: "novel:\(id)")
            store.write(entry.chapters, key: "chapters:\(id)")
            let moved = store.followChapters(of: id, in: l, previously: previous)
            downloads.chaptersMoved(removed: moved.removed, added: moved.added)
            settleCopies(of: id, in: l)
        } catch is CancellationError {
            return
        } catch {
            guard server == credentials.baseURL else { return }
            entry = novelEntry(id)
            entry.error = error.localizedDescription
            if entry.resume == nil { entry.resume = progress[id] }
        }
        novelPages[id] = entry
    }

    @ObservationIgnored private var settling: Set<String> = []
    /// Downloads that the list now has another title for (see ChapterCopies). One after the other,
    /// behind everything else; what gets no answer is asked again with the next list.
    private func settleCopies(of novel: String, in list: [ChapterSummary]) {
        let due = list.filter(store.isOutdated)
        guard !due.isEmpty, settling.insert(novel).inserted else { return }
        let store = store, api = api, server = credentials.baseURL
        Task(priority: .utility) {
            defer { settling.remove(novel) }
            for chapter in due where store.isOutdated(chapter) {
                guard server == credentials.baseURL else { return }
                do { try await store.settleCopy(chapter, using: api) } catch {
                    if error is CancellationError || (error as? APIError)?.isOffline == true { return }
                }
            }
        }
    }

    /// The copy to read: settled first if the list has another title for it. Not for long: without
    /// an answer it is read as it is, under its own title.
    func copy(_ id: String, novel: String) async -> ChapterDetail? {
        guard let held = store.chapter(id) else { return nil }
        guard let listed = novelEntry(novel).chapters.first(where: { $0.id == id }), store.isOutdated(listed) else { return held }
        let store = store, api = api
        await withTaskGroup(of: Void.self) { group in
            group.addTask { try? await store.settleCopy(listed, using: api) }
            group.addTask { try? await Task.sleep(nanoseconds: 4_000_000_000) }
            _ = await group.next()
            group.cancelAll()
        }
        return store.chapter(id) ?? held
    }

    /// Local edits to a cached chapter list (read marks, server-cache flags).
    func updateChapters(_ novel: String, _ change: (inout [ChapterSummary]) -> Void) {
        var entry = novelEntry(novel)
        change(&entry.chapters)
        novelPages[novel] = entry
        store.write(entry.chapters, key: "chapters:\(novel)")
    }

    /// The reader moved on: record the resume point without refetching anything. The Library's
    /// Continue Reading goes by `progress`, the novel's page by its own.
    func noteResume(novel: String, chapter: ChapterSummary?) {
        guard let chapter else { return }
        progress[novel] = Self.resume(progress[novel], novel: novel, at: chapter)
        guard var entry = novelPages[novel] else { return }
        entry.resume = Self.resume(entry.resume, novel: novel, at: chapter)
        novelPages[novel] = entry
    }

    private static func resume(_ old: ReadingProgress?, novel: String, at chapter: ChapterSummary) -> ReadingProgress {
        var place = old ?? ReadingProgress(novelId: novel)
        place.resumeChapterId = chapter.id
        place.resumeChapter = chapter.title
        place.resumeChapterNumber = chapter.number
        return place
    }

    private static func resume(_ old: ReadingProgress?, novel: String, in list: [ChapterSummary]) -> ReadingProgress? {
        // Nothing read any more: from the start, whatever place was kept.
        guard let next = ReadMarks.resume(in: list) else { return nil }
        return resume(old, novel: novel, at: next)
    }

    /// What was marked while the server was out of reach, chapters read and books finished: sent at
    /// launch, on every return to the app and when the connection comes back.
    func sendWaiting() async {
        reloadProtected()
        await outbox.drain(using: api)
        await sendFinished()
        await sendPlaces()
        await push.finishRemoval()
    }

    @ObservationIgnored private var connection: ConnectionWatch?
    /// The connection coming back while the app is open counts as a return to it. In the
    /// background nothing is asked for: the return itself will.
    func watchConnection() {
        watchProtectedData()
        guard !isUITesting, connection == nil else { return }
        connection = ConnectionWatch { [weak self] in
            guard let self, self.scenePhase == .active else { return }
            Task { await self.returned() }
        }
    }

    /// Back in the app, or back online in it. The lists don't wait for the marks: whatever is still
    /// on its way is counted on top of them.
    func returned() async {
        Task { await sendWaiting() }
        await refreshIfStale()
    }

    private func refreshIfStale() async {
        downloads.resume()
        // Back in the app: words saved elsewhere go up, explanations written meanwhile come down.
        Task { await wordbankSync.sync() }
        if ai.on(.wordPractice) { Task { await practice.sync() } }
        // A tool switched off on another device goes here too.
        Task { await ai.syncSwitches() }
        // Asked for and never come (the app was opened offline) is as stale as old. Not asked for
        // yet is neither: at launch the first load is on its way.
        func stale(_ fetched: Date?, _ asked: Bool) -> Bool { fetched.map { Date().timeIntervalSince($0) >= Self.freshFor } ?? asked }
        // The last try failed: again, however fresh what shows.
        if libraryError != nil || stale(libraryFetchedAt, libraryLoaded) { await loadLibrary() }
        if publicationsError != nil || stale(publicationsFetchedAt, publicationsLoaded) { await loadPublications(force: true) }
        await refreshFeedsIfStale()
    }

    /// A book's place changed in the reader: update the shelf without a refetch.
    /// `atEnd`: on its last page, or past the story's end.
    func notePublicationProgress(_ id: String, total: Double, atEnd: Bool) {
        guard let i = publications.firstIndex(where: { $0.id == id }) else { return }
        publications[i].totalProgression = total
        if atEnd { publications[i].finished = true }
        publications[i].lastReadAt = ISO8601DateFormatter().string(from: Date())
    }
    var progress: [String: ReadingProgress] = [:]
    var libraryLoaded = false
    var libraryError: String?
    var showingCachedLibrary = false

    /// The scene's phase, set by the scene delegate. Screens hosted by the UIKit shell read it here
    /// rather than from the environment, which a hosting controller may not keep current.
    var scenePhase: ScenePhase = .inactive

    /// The reader is presented full screen from the root, whichever tab opened it.
    var readerRequest: ReaderRequest? {
        didSet { if readerRequest == nil, oldValue != nil { readingChapter = nil; store.remove(folder: "cache", key: Self.openChapterKey) } }
    }
    /// The chapter on show in the reader, which may be further on than the one it was opened with.
    @ObservationIgnored var readingChapter: String?
    private struct OpenChapter: Codable { var novelId: String; var novelTitle: String; var chapterId: String }
    private static let openChapterKey = "chapter-open"

    /// `source`: the zoom source id of the cover the reader opens from, if the opener marked one.
    /// `passage`: a place in the chapter's text to look at.
    func read(novel id: String, title: String, chapter: String, from source: String? = nil, passage: Int? = nil) {
        readerRequest = ReaderRequest(novelId: id, novelTitle: title, chapterId: chapter, zoomSource: source, passage: passage)
    }

    /// Bumped once a reader has closed and saved its place, however it closed (button or the
    /// system's swipe down). Screens showing progress reload on this, not on the request clearing,
    /// which a swipe down does before the reader has saved.
    var readerClosed = 0
    /// Bumped when the History tab is tapped while its list is already at the top (see RootTabBarController).
    var historyReselected = 0

    /// Books open full screen from the root too, so the wordbank can jump into one.
    var bookRequest: BookRequest? {
        // Closed by the reader: nothing to come back to.
        didSet { if bookRequest == nil, oldValue != nil { store.remove(folder: "cache", key: Self.openBookKey) } }
    }

    private static let openBookKey = "book-open"

    /// The app is leaving the screen, and iOS may close it there: what is being read is remembered.
    func rememberOpenBook() {
        if let open = readerRequest {
            store.write(OpenChapter(novelId: open.novelId, novelTitle: open.novelTitle, chapterId: readingChapter ?? open.chapterId), key: Self.openChapterKey)
        }
        if let book = bookRequest?.book { store.write(book, key: Self.openBookKey) }
    }

    /// Opens the book or chapter that was open when iOS closed the app, at its saved place. Once: were
    /// it to fail, the next launch starts in the Library.
    func reopenBook() {
        // Nor over what a tapped notification is about to show.
        guard !openedByNotification, bookRequest == nil, readerRequest == nil, openNovelFromPush == nil, openAnswerFromPush == nil, credentials.isComplete else { return }
        if let open = store.read(OpenChapter.self, key: Self.openChapterKey) {
            store.remove(folder: "cache", key: Self.openChapterKey)
            read(novel: open.novelId, title: open.novelTitle, chapter: open.chapterId)
            return
        }
        guard let book = store.read(Publication.self, key: Self.openBookKey) else { return }
        store.remove(folder: "cache", key: Self.openBookKey)
        open(book: book)
    }

    /// `visit`: the place is looked up (a search result, a saved word) rather than read on from.
    func open(book: Publication, at locator: PublicationLocator? = nil, visit: Bool = false, from source: String? = nil, castMap: CastMapReturn? = nil) {
        bookRequest = BookRequest(book: book, jump: locator, visit: visit, zoomSource: source, castMap: castMap)
    }

    /// The Cast Map of a book's page, left for a page of the book that was only looked at.
    @ObservationIgnored var leftCastMap: (book: String, map: CastMapReturn)?

    /// Begun anew from its page or a cover's menu before (see PlaceLogic.readsAgain).
    func begunAgain(_ book: Publication) -> Bool { book.finished == true && store.read(Bool.self, key: "book-again:\(book.id)") ?? false }

    private func readsAgain(_ book: Publication) -> Bool {
        PlaceLogic.readsAgain(finished: book.finished == true, progress: book.totalProgression, again: begunAgain(book))
    }

    /// What a cover's menu calls reading it: as the book's own page does.
    func readTitle(for book: Publication) -> String { BookAction.read.title(started: book.totalProgression != nil, again: readsAgain(book)) }

    /// And what that does: on from its place, or a finished book from its first page.
    func openToRead(_ book: Publication) {
        guard readsAgain(book) else { return open(book: book) }
        Task {
            var first = await books.open(book.id)?.content.items?.first?.resource
            if first == nil { first = (try? await api.publicationManifest(book.id))?.readingOrder?.first?.resource }
            if let first { startOver(book, at: first) } else { open(book: book) }
        }
    }

    /// From the first page, as if it were picked in Go To: the book stays finished.
    func startOver(_ book: Publication, at first: PublicationResource, from source: String? = nil) {
        store.write(true, key: "book-again:\(book.id)")
        open(book: book, at: PublicationLocator(revisionId: book.activeRevisionId, resourceId: first.id, href: first.href, progression: 0), from: source)
    }

    var lockEnabled: Bool { didSet { defaults.set(lockEnabled, forKey: "lock.enabled") } }
    /// Seconds in the background before the lock engages.
    var lockGrace: Int { didSet { defaults.set(lockGrace, forKey: "lock.grace") } }
    var blurNsfwCovers: Bool { didSet { defaults.set(blurNsfwCovers, forKey: "covers.blurNsfw") } }
    /// The book being read is fetched to this device once it is begun.
    var keepBooksOffline: Bool { didSet { defaults.set(keepBooksOffline, forKey: "books.keepOffline") } }
    /// The page Settings opens at when it is next shown: one that has no place of its own in this window.
    var settingsPage: String?
    var gridColumns: Int { didSet { defaults.set(gridColumns, forKey: "library.columns") } }

    /// Grid density, as in the old app: Standard and Compact pick columns per device class,
    /// Custom keeps a separate count for iPhone and iPad.
    enum GridDensity: String, CaseIterable, Identifiable {
        case standard = "Standard", compact = "Compact", custom = "Custom"
        var id: String { rawValue }
    }
    var gridDensity: GridDensity { didSet { defaults.set(gridDensity.rawValue, forKey: "grid.density") } }
    var customColumnsPhone: Int { didSet { defaults.set(customColumnsPhone, forKey: "grid.custom.phone") } }
    var customColumnsPad: Int { didSet { defaults.set(customColumnsPad, forKey: "grid.custom.pad") } }

    /// The device. For what fits, ask `roomy` or `Room`: the window may be a part of its screen.
    var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// How wide the window is, and on an iPad whether that is more than a phone's width.
    private(set) var windowWidth: CGFloat = WindowSize.now.width
    private(set) var roomy: Bool = UIDevice.current.userInterfaceIdiom == .pad

    func windowChanged(to size: CGSize) {
        if windowWidth != size.width { windowWidth = size.width }
        let roomy = isPad && PageRoom.roomy(Double(size.width))
        if self.roomy != roomy { self.roomy = roomy }
    }

    /// The columns of the novel grids in SwiftUI (Browse, search, listings, related novels). On iPad as
    /// many as the window has room for, near enough the Library's own number (CoverLayout.columns).
    /// In a window no wider than a phone, the number chosen for the whole screen would leave covers too
    /// small to look at.
    var gridItems: [GridItem] {
        func fixed(_ count: Int) -> [GridItem] {
            Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: count)
        }
        func fitting(_ least: CGFloat) -> [GridItem] { [GridItem(.adaptive(minimum: least), spacing: 14, alignment: .top)] }
        switch gridDensity {
        case .standard: return isPad ? fitting(160) : fixed(2)
        case .compact: return isPad ? fitting(132) : fixed(3)
        case .custom: return isPad ? fixed(roomy ? customColumnsPad : min(customColumnsPad, 4)) : fixed(customColumnsPhone)
        }
    }

    let defaults: UserDefaults

    /// `answers`: another sample server, for the unit tests.
    init(arguments: [String] = ProcessInfo.processInfo.arguments, answers: Transport = SampleTransport()) {
        // Build everything in locals first: @Observable turns stored properties into
        // computed ones, so `self` must not be read until every property is set.
        let testing = arguments.contains("-uiTesting")
        let defaults: UserDefaults
        let store: OfflineStore
        var creds: Credentials
        let transport: Transport
        var settings: ReaderSettings
        if testing {
            // Each tour starts on the Novels shelf, whichever shelf the last one ended on.
            if !arguments.contains("-keepShelf") { ["library.shelf", "settings.page"].forEach { UserDefaults.standard.removeObject(forKey: $0) } }
            // A test that relaunches the app passes the same -storeSuite each time to keep its data.
            let suite: String
            if let i = arguments.firstIndex(of: "-storeSuite"), i + 1 < arguments.count { suite = "uitest." + arguments[i + 1] }
            else { suite = "uitest.\(UUID().uuidString)" }
            defaults = UserDefaults(suiteName: suite) ?? .standard
            store = OfflineStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
            creds = Credentials(baseURL: "https://reader.example.invalid", apiKey: "sample")
            if arguments.contains("-unconfigured") { creds = Credentials(baseURL: "", apiKey: "") }
            transport = answers
            settings = ReaderSettings()
            settings.autoHide = 0 // UI tests take their time between steps
            // Tours run the app dark and the readers in sepia, the way it is used; a test can ask otherwise.
            settings.theme = .sepia
            UserDefaults.standard.set(arguments.contains("-lightApp") ? "system" : "dark", forKey: "app.appearance")
            if let i = arguments.firstIndex(of: "-readerMode"), i + 1 < arguments.count,
               let mode = ReaderSettings.Mode(rawValue: arguments[i + 1]) { settings.mode = mode }
            if let i = arguments.firstIndex(of: "-readerTheme"), i + 1 < arguments.count,
               let theme = ReaderSettings.Theme(rawValue: arguments[i + 1]) { settings.theme = theme }
            if let i = arguments.firstIndex(of: "-readerFontSize"), i + 1 < arguments.count, let size = Double(arguments[i + 1]) { settings.fontSize = size }
            if let i = arguments.firstIndex(of: "-readerAutoHide"), i + 1 < arguments.count, let wait = Double(arguments[i + 1]) { settings.autoHide = wait }
            if arguments.contains("-readerRTL") { settings.rightToLeft = true }
            if arguments.contains("-readerWholeBook") { settings.wholeBook = true }
            if let i = arguments.firstIndex(of: "-readerTurn"), i + 1 < arguments.count,
               let turn = ReaderSettings.Turn(rawValue: arguments[i + 1]) { settings.turn = turn }
            if let i = arguments.firstIndex(of: "-readerTapZones"), i + 1 < arguments.count,
               let zones = ReaderSettings.TapZonePreset(rawValue: arguments[i + 1]) { settings.tapZones = zones }
        } else {
            defaults = .standard
            store = .main
            creds = Self.savedSignIn(defaults)
            _ = Self.savedSettings(defaults)
            transport = URLSessionTransport()
            settings = ReaderSettings.load(defaults)
        }
        let api = APIClient(transport: transport, credentials: creds)
        // The tours' sample server has no live connection.
        if !testing { api.goLive() }
        let downloads = DownloadQueue.shared(for: store)
        downloads.api = api
        let books = BookPackages(store: store)
        books.api = api
        let dictionaries = DictionaryStore(root: testing ? store.root.appendingPathComponent("dictionaries") : nil)

        self.isUITesting = testing
        self.defaults = defaults
        self.store = store
        let keptFile = store.load([String].self, key: "kept-novels")
        self.keptNovels = Set(keptFile.value ?? [])
        self.keptUnread = keptFile.isLocked
        self.api = api
        self.credentials = creds
        self.reader = settings
        self.lockEnabled = testing ? false : defaults.bool(forKey: "lock.enabled")
        self.lockGrace = defaults.object(forKey: "lock.grace") as? Int ?? 60
        self.blurNsfwCovers = defaults.object(forKey: "covers.blurNsfw") as? Bool ?? true
        // The tours download when they mean to.
        self.keepBooksOffline = defaults.object(forKey: "books.keepOffline") as? Bool ?? (!testing || arguments.contains("-keepOffline"))
        self.keptCount = DownloadRules.kept(defaults.object(forKey: "downloads.keptCount") as? Int)
        self.gridColumns = defaults.object(forKey: "library.columns") as? Int ?? 3
        self.gridDensity = GridDensity(rawValue: defaults.string(forKey: "grid.density") ?? "") ?? .compact
        self.customColumnsPhone = defaults.object(forKey: "grid.custom.phone") as? Int ?? 3
        self.customColumnsPad = defaults.object(forKey: "grid.custom.pad") as? Int ?? 5
        self.push = PushManager(defaults: defaults)
        self.outbox = ReadOutbox.shared(for: store)
        self.downloads = downloads
        self.books = books
        self.dictionaries = dictionaries
        self.wordbank = Wordbank(store: store)
        self.ai = BookAIService(api: api, store: store, defaults: defaults)
        self.wordbankSync = WordbankSync(api: api, store: store)
        self.savedSync = SavedSync(api: api, store: store)
        self.practice = WordPractice(api: api, store: store)
        self.shelves = BookShelves(api: api, store: store)
        push.app = self
        books.wants = { [ai] in ai.on($0) }
        // Asked for in an open book, it is seen there.
        books.onAsked = { [weak self] book in
            guard let self, self.bookRequest == nil else { return }
            self.say(DownloadRules.saidBook(book.title))
        }
        outbox.onRefused = { [weak self] count in
            self?.say((count == 1 ? "A read mark wasn't saved." : "\(count) read marks weren't saved.")
                + " The server didn't take \(count == 1 ? "it" : "them").")
        }
        outbox.onUnplaced = { [weak self] novels in
            guard let self else { return }
            let count = novels.count
            self.say((count == 1 ? "A read mark couldn't be placed." : "Read marks on \(count) novels couldn't be placed.")
                + " The chapter list changed on the server.")
            Task {
                for id in novels { await self.loadNovel(id, force: true) }
                await self.loadLibrary()
            }
        }
        outbox.onSent = { [weak self] in
            // Read offline, perhaps: Updates and History have something new when next looked at.
            self?.updatesStamp = nil
            self?.historyStamp = nil
        }
        wordbankSync.wordbank = wordbank
        wordbankSync.saved = savedSync
        savedSync.wordbank = wordbank
        savedSync.onNews = { [weak self, weak wordbank, weak wordbankSync, weak practice] news in
            wordbank?.heard(news)
            wordbankSync?.heard(news)
            practice?.heard(news)
            if let text = SavedSyncLogic.notice(ofRefused: news.refused, in: wordbank?.entries ?? []) { self?.say(text) }
        }
        wordbank.onAdd = { [weak savedSync] id in savedSync?.made(id) }
        wordbank.onEdit = { [weak savedSync, weak wordbankSync, weak practice] deleted in
            savedSync?.deleted(deleted)
            wordbankSync?.edited(deleted: deleted)
            practice?.forget(deleted)
        }
        practice.deleted = { [weak wordbankSync] in Set(wordbankSync?.state.pendingDeletes ?? []) }
        shelves.app = self
        ai.changed = { [weak shelves] in shelves?.switchesChanged() }
        if !testing {
            wordbank.importLegacyIfPresent()
        } else if wordbank.entries.isEmpty {
            for saved in SampleExtras.passages.reversed() { wordbank.add(saved) }
        }
    }

    /// The sign-in kept on this device, or the one taken over from the old app.
    private static func savedSignIn(_ defaults: UserDefaults) -> Credentials {
        var saved = Credentials(baseURL: Keychain.get("baseURL") ?? "", apiKey: Keychain.get("apiKey") ?? "")
        // Installed over the old app: stay signed in, and keep its alerts on. Once only, or
        // clearing the sign-in here would bring the old one back at the next launch. It counts
        // as done when the copy reads back, so a locked keychain is tried again.
        if saved.isComplete {
            defaults.set(true, forKey: LegacyApp.signInDone)
        } else if !defaults.bool(forKey: LegacyApp.signInDone), let old = LegacyApp.signIn() {
            saved = old
            Keychain.set(old.baseURL, for: "baseURL")
            Keychain.set(old.apiKey, for: "apiKey")
            defaults.set(true, forKey: "push.carryOver")
            defaults.set(LegacySettings.Step.first.rawValue, forKey: LegacySettings.stepKey)
            if Keychain.get("baseURL") == old.baseURL, Keychain.get("apiKey") == old.apiKey {
                defaults.set(true, forKey: LegacyApp.signInDone)
            }
        }
        return saved
    }

    /// Takes over the old app's lock and reader settings, once, into the defaults. Before the lock
    /// is first looked at, so an update in place opens locked.
    private static func savedSettings(_ defaults: UserDefaults, treatUnreadableAsMissing: Bool = false) -> LegacySettings.Plan? {
        let step = defaults.string(forKey: LegacySettings.stepKey).flatMap(LegacySettings.Step.init)
        guard step != .done, step != .ask else { return nil }
        let files = FileManager.default
        var store = LegacySettings.store(applicationSupport: files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
                                         documents: files.urls(for: .documentDirectory, in: .userDomainMask).first)
        if treatUnreadableAsMissing, store == .unreadable { store = .missing }
        let plan = LegacySettings.plan(store, step: step, lockChosen: defaults.object(forKey: "lock.enabled") != nil,
                                       readerChosen: defaults.object(forKey: ReaderSettings.storageKey) != nil)
        if let grace = plan.lock {
            defaults.set(true, forKey: "lock.enabled")
            defaults.set(grace, forKey: "lock.grace")
        }
        plan.reader?.save(defaults)
        defaults.set(plan.next.rawValue, forKey: LegacySettings.stepKey)
        return plan
    }

    /// The same when the app comes on screen, for a start with the device still locked. True when
    /// that turned the lock on.
    func retrySettings() -> Bool {
        guard !isUITesting, let plan = Self.savedSettings(defaults, treatUnreadableAsMissing: UIApplication.shared.isProtectedDataAvailable) else { return false }
        if let old = plan.reader { reader = old }
        guard let grace = plan.lock else { return false }
        lockGrace = grace
        lockEnabled = true
        return true
    }

    /// Whether to ask, once, if the lock should be on: the old app's may have been, and this one's isn't.
    var asksAboutLock: Bool {
        get { !isUITesting && !lockEnabled && defaults.string(forKey: LegacySettings.stepKey) == LegacySettings.Step.ask.rawValue }
        set { if !newValue { defaults.set(LegacySettings.Step.done.rawValue, forKey: LegacySettings.stepKey) } }
    }

    /// Launched before the device was first unlocked, the files here gave nothing, and nothing was written
    /// over them. Once they can be read what was kept comes in, before anything is sent or saved from
    /// what was taken for empty. Called when the files become available, and as the app comes on screen.
    func reloadProtected() {
        guard !isUITesting else { return }
        outbox.reload()
        savedSync.reload()
        wordbankSync.reload()
        practice.reload()
        wordbank.reload()
        if keptUnread, let list = store.load([String].self, key: "kept-novels").value {
            keptUnread = false
            keptNovels.formUnion(list)
        }
    }

    @ObservationIgnored private var unlockWatch: NSObjectProtocol?
    /// The files that were protected at launch can be read from this moment on.
    func watchProtectedData() {
        guard !isUITesting, unlockWatch == nil else { return }
        unlockWatch = NotificationCenter.default.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification,
                                                             object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadProtected() }
        }
    }

    /// Launched in the background with the device locked, the keychain gives nothing: asked again
    /// each time the app comes on screen, or it would say "Connect to your server" until killed.
    func retrySignIn() {
        reloadProtected()
        guard !isUITesting, !credentials.isComplete else { return }
        let saved = Self.savedSignIn(defaults)
        guard saved.isComplete else { return }
        credentials = saved
        // As at a launch: what is saved shows first.
        libraryLoaded = false
        publicationsLoaded = false
        Task { await loadLibrary() }
        Task { await loadPublications() }
        Task { await preloadFeeds() }
    }

    func saveCredentials(_ new: Credentials) {
        let normalised = Credentials(baseURL: Credentials.normalise(new.baseURL), apiKey: new.apiKey.trimmingCharacters(in: .whitespacesAndNewlines))
        let changedServer = normalised.baseURL != credentials.baseURL
        if !isUITesting {
            Keychain.set(normalised.baseURL, for: "baseURL")
            Keychain.set(normalised.apiKey, for: "apiKey")
            defaults.set(true, forKey: LegacyApp.signInDone)
            if !normalised.isComplete {
                // Cleared on purpose: the old app's copy goes too, as the keychain outlives the app
                // and a reinstall would sign in with it.
                LegacyApp.forgetSignIn()
                defaults.removeObject(forKey: "push.carryOver")
            }
        }
        if changedServer, !isUITesting { push.leaveServer(credentials, transport: URLSessionTransport()) }
        credentials = normalised
        if changedServer {
            // Another server's library, positions and downloads must never leak into this one.
            downloads.cancelAll()
            books.reset()
            store.wipe()
            outbox.reset()
            downloads.reset()
            library = []; categories = []; progress = [:]; libraryLoaded = false
            publications = []; publicationsLoaded = false; publicationsFetchedAt = nil; libraryFetchedAt = nil
            novelPages = [:]
            keptNovels = []; keptSeen = [:]; keptUnread = false
            finishKept = nil
            sourceChecks = [:]
            ai.reset()
            savedSync.reset()
            wordbankSync.reset()
            practice.reset()
            shelves.reset()
            Task { [live = api.live] in await live.reset() }
            updatesFeed = nil; historyFeed = nil; updatesStamp = nil; historyStamp = nil; sourceNames = [:]
            CoverCache.shared.clear()
        }
    }

    // MARK: Library

    struct LibrarySnapshot: Codable { var library: [LibraryNovel]; var categories: [Category]; var progress: [ReadingProgress] }

    // MARK: Feeds loaded at launch

    /// Updates and History are fetched in the background at launch, so their tabs open
    /// with data instead of a spinner; pulling down still refreshes them.
    private(set) var updatesFeed: [NovelSummary]?
    private(set) var historyFeed: HistoryResponse?

    func preloadFeeds() async {
        guard credentials.isComplete else { return }
        Task { await wordbankSync.sync() }
        if ai.on(.wordPractice) { Task { await practice.sync() } }
        Task { await ai.refreshStatus() }
        Task { await push.carryOver() }
        Task { if let sources = try? await api.sources() { noteSources(sources) } }
        let reads = readerClosed
        async let updates = try? fetchUpdates()
        async let history = try? api.history(page: 1)
        _ = await updates
        if let h = await history { noteHistory(h, reads: reads) }
    }

    /// When a feed was last fetched, and how many readers had closed by then.
    private struct FeedStamp { var at: Date; var reads: Int }
    @ObservationIgnored private var updatesStamp: FeedStamp?
    @ObservationIgnored private var historyStamp: FeedStamp?

    /// A feed needs fetching again once it is old, or once something was read after it was fetched.
    private func isStale(_ stamp: FeedStamp?) -> Bool {
        guard let stamp else { return true }
        return stamp.reads != readerClosed || Date().timeIntervalSince(stamp.at) >= Self.freshFor
    }
    var updatesStale: Bool { isStale(updatesStamp) }
    var historyStale: Bool { isStale(historyStamp) }
    /// The first page as it was last time, for a start without a connection.
    var savedHistory: HistoryResponse? { store.read(HistoryResponse.self, key: "history") }
    /// Bumped when returning to the app fetched History again, so its tab folds the new page in.
    private(set) var historyRefreshed = 0

    /// Source names by key, once the source list has loaded: novels carry only the key.
    var sourceNames: [String: String] = [:]
    func noteSources(_ sources: [SourceInfo]) {
        sourceNames = Dictionary(sources.map { ($0.key, $0.name) }, uniquingKeysWith: { a, _ in a })
    }
    func sourceName(_ key: String) -> String { sourceNames[key] ?? key }

    /// Back in the app after a while: Updates and History too, not only the Library.
    private func refreshFeedsIfStale() async {
        guard credentials.isComplete else { return }
        if updatesStale { _ = try? await fetchUpdates() }
        let reads = readerClosed
        if historyStale, let first = try? await api.history(page: 1) {
            noteHistory(first, reads: reads)
            historyRefreshed += 1
        }
    }

    /// The updated novels, with unread counts joined from reading progress (`/home`
    /// carries none). Also kept on disk for offline launches.
    func fetchUpdates() async throws -> [NovelSummary] {
        let reads = readerClosed
        let ticket = outbox.ticket()
        let server = credentials.baseURL
        var updates = try await api.home().updates ?? []
        let progress = Dictionary(((try? await api.readingProgress()) ?? []).map { ($0.novelId, $0) }, uniquingKeysWith: { a, _ in a })
        for i in updates.indices where updates[i].unreadCount == nil {
            updates[i].unreadCount = progress[updates[i].id]?.unreadCount
        }
        // The server was changed meanwhile: these belong to the old one.
        guard server == credentials.baseURL else { throw CancellationError() }
        for (id, count) in ownCounts(since: ticket) {
            if let i = updates.firstIndex(where: { $0.id == id }) { updates[i].unreadCount = count }
        }
        store.write(updates, key: "updates")
        updatesFeed = updates
        updatesStamp = FeedStamp(at: Date(), reads: reads)
        return updates
    }

    /// `reads`: `readerClosed` as it was when the request went out.
    func noteHistory(_ first: HistoryResponse, reads: Int) {
        historyFeed = first
        store.write(first, key: "history")
        historyStamp = FeedStamp(at: Date(), reads: reads)
    }

    func loadLibrary() async {
        guard credentials.isComplete else { libraryLoaded = true; return }
        if !libraryLoaded, let cached = store.read(LibrarySnapshot.self, key: "library") {
            // Saved before the marks still waiting were made, perhaps.
            apply(cached, ticket: outbox.ticket())
            showingCachedLibrary = true
        }
        requests += 1
        let request = requests
        let ticket = outbox.ticket()
        let server = credentials.baseURL
        do {
            async let lib = api.library()
            async let cats = api.categories()
            async let prog = api.readingProgress()
            let snapshot = LibrarySnapshot(library: try await lib, categories: (try? await cats) ?? categories,
                                           progress: (try? await prog) ?? Array(progress.values))
            guard server == credentials.baseURL, request > libraryRequest else { return }
            libraryRequest = request
            apply(snapshot, ticket: ticket)
            saveLibrary()
            libraryFetchedAt = Date()
            showingCachedLibrary = false
            libraryError = nil
            keepAhead()
            // Counted here so far; once the server has them, it counts with what came out since.
            Task { if await outbox.drain(using: api) { await loadLibrary() } }
        } catch is CancellationError {
        } catch {
            guard server == credentials.baseURL else { return }
            libraryError = error.localizedDescription
        }
        libraryLoaded = true
    }

    private func apply(_ s: LibrarySnapshot, ticket: ReadOutbox.Ticket) {
        var novels = s.library
        var places = Dictionary(s.progress.map { ($0.novelId, $0) }, uniquingKeysWith: { a, _ in a })
        // What was read here and the server may not have counted yet.
        let counts = ownCounts(since: ticket)
        for i in novels.indices { if let count = counts[novels[i].id] { novels[i].unreadCount = count } }
        for id in counts.keys {
            let list = novelEntry(id).chapters
            if !list.isEmpty { places[id] = Self.resume(places[id], novel: id, in: list) }
        }
        library = novels
        categories = s.categories.sorted { ($0.position ?? 0) < ($1.position ?? 0) }
        progress = places
    }

    private func saveLibrary() {
        store.write(LibrarySnapshot(library: library, categories: categories, progress: Array(progress.values)), key: "library")
    }

    /// Unread counts by this device's own marks, for novels with marks the server may not have
    /// counted when it was asked. The saved chapter lists have those marks in them already.
    private func ownCounts(since ticket: ReadOutbox.Ticket) -> [String: Int] {
        var counts: [String: Int] = [:]
        for (id, marks) in Dictionary(grouping: outbox.marks(since: ticket), by: { $0.novelId ?? "" }) where !id.isEmpty {
            let list = novelEntry(id).chapters
            if !list.isEmpty { counts[id] = ReadMarks.unread(in: list) }
            else if let last = marks.last, last.chapterId == nil, last.throughId == nil, last.read { counts[id] = 0 }
        }
        return counts
    }

    func inLibrary(_ id: String) -> LibraryNovel? { library.first { $0.id == id } }

    func updateLibraryNovel(_ id: String, _ change: (inout LibraryNovel) -> Void) {
        guard let i = library.firstIndex(where: { $0.id == id }) else { return }
        change(&library[i])
    }

    // MARK: Downloads to this device, by novel

    struct DownloadPlan {
        var novels: [(title: String, chapters: [ChapterSummary])] = []
        /// How many novels have no chapter list, and why the last of them hasn't.
        var without = 0
        var error: String?
        var count: Int { novels.reduce(0) { $0 + $1.chapters.count } }
    }

    /// The chapters to fetch of each: the next `ahead` unread that aren't here or on their way, or,
    /// with nil, every chapter. The lists are fetched if they are old, as the Library has none.
    func planDownload(_ ids: [String], ahead: Int?) async -> DownloadPlan {
        var plan = DownloadPlan()
        for id in ids {
            await loadNovel(id)
            let entry = novelEntry(id)
            guard !entry.chapters.isEmpty else { plan.without += 1; plan.error = entry.error; continue }
            let held = Set(entry.chapters.map(\.id).filter { downloads.isDownloaded($0) || downloads.isQueued($0) })
            let wanted = ahead.map { ReadMarks.wanted(ahead: $0, in: entry.chapters, held: held.contains) } ?? entry.chapters
            plan.novels.append((inLibrary(id)?.title ?? entry.detail?.title ?? "", wanted.filter { !held.contains($0.id) }))
        }
        return plan
    }

    /// How many chapters were added to the queue.
    @discardableResult
    func start(_ plan: DownloadPlan) -> Int {
        plan.novels.reduce(0) { $0 + downloads.enqueue($1.chapters, novelTitle: $1.title) }
    }

    /// After a move to another source: the chapters downloaded from the old one are fetched from the
    /// new one, and each old copy goes once its new one is here. How many were queued.
    func moveDownloads(from old: String, to new: String) async -> Bool {
        await loadNovel(new, force: true)
        let entry = novelEntry(new)
        let pairs = CopyReplacement.pairs(old: store.downloadIndex().values.filter { $0.novelId == old }, new: entry.chapters)
        guard !pairs.isEmpty else { return false }
        _ = downloads.replace(pairs, with: entry.chapters, novelTitle: entry.detail?.title ?? "")
        return true
    }
    func downloadCount(novel id: String) -> Int { store.downloadIndex().values.reduce(0) { $0 + ($1.novelId == id ? 1 : 0) } }

    // MARK: Kept on this device

    /// How many of each: chosen in Downloads, for this device.
    var keptCount: Int {
        didSet {
            guard keptCount != oldValue else { return }
            defaults.set(keptCount, forKey: "downloads.keptCount")
            keptSeen = [:]
            keepAhead()
        }
    }
    /// Novels whose next unread chapters are downloaded to this device by themselves. The server's
    /// own auto-download only fills the server's cache.
    private(set) var keptNovels: Set<String>
    /// The list couldn't be read (the device wasn't unlocked yet); nothing is written over it until it can.
    @ObservationIgnored private var keptUnread = false
    /// How each stood when last looked at: one that hasn't changed needs no second look.
    @ObservationIgnored private var keptSeen: [String: String] = [:]
    @ObservationIgnored private var keeping: Task<Void, Never>?

    func isKept(_ id: String) -> Bool { keptNovels.contains(id) }

    /// How many chapters keeping the next `count` of these comes to at most (see DownloadRules.askAbove).
    func keptChapters(_ count: Int, before: Int = 0, for ids: [String]) -> Int {
        let wanted = Set(ids)
        let unread: [Int?] = library.filter { wanted.contains($0.id) }.map { $0.unreadCount }
        return DownloadRules.kept(next: count, before: before, unread: unread)
    }

    func setKept(_ ids: [String], _ on: Bool, quietly: Bool = false) {
        if on { keptNovels.formUnion(ids) } else { keptNovels.subtract(ids) }
        store.write(keptNovels.sorted(), key: "kept-novels")
        for id in ids { keptSeen[id] = nil }
        if on {
            if !quietly { say("The next \(keptCount) unread chapters are downloaded here by themselves, on Wi-Fi.") }
            keepAhead()
        }
    }

    /// Queues what is missing of them. After the Library has loaded, which is also after reading.
    func keepAhead() {
        guard !keptNovels.isEmpty, BackgroundRefresh.onWiFi || isUITesting else { return }
        let before = keeping
        keeping = Task {
            await before?.value
            for novel in library where keptNovels.contains(novel.id) {
                let place = progress[novel.id]?.resumeChapterId
                let state = "\(novel.unreadCount ?? -1)|\(novel.latestChapter ?? "")|\(place ?? "")"
                guard keptSeen[novel.id] != state else { continue }
                var list = novelEntry(novel.id).chapters
                if ReadMarks.isBehind(list, unread: novel.unreadCount, place: place) {
                    await loadNovel(novel.id, force: true)
                    // By the old list the wrong ones would be fetched: looked at again next time.
                    guard novelEntry(novel.id).error == nil else { continue }
                    list = novelEntry(novel.id).chapters
                }
                guard !list.isEmpty, keptNovels.contains(novel.id) else { continue }
                keptSeen[novel.id] = state
                // One that failed is missing too, and asked for again now.
                downloads.enqueue(ReadMarks.missing(ofNext: keptCount, in: list) {
                    downloads.isDownloaded($0) || downloads.isQueued($0)
                }, novelTitle: novel.title)
            }
        }
    }

    // MARK: Library switches

    /// What was done, or why it couldn't be, for a bar at the foot of the screen (see NoticePresenter).
    /// From wherever it is said, also a menu or a sheet that has closed. Questions are alerts.
    var toSay: [ShownNotice] = []
    func say(_ text: String, undo: (() -> Void)? = nil) { toSay.append(ShownNotice(text: text, undo: undo)) }

    /// Runs a change made in such a place, and says why if the server didn't take it.
    func attempt(_ work: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await work() } catch is CancellationError {
            } catch { say("That couldn't be changed. \(error.localizedDescription)") }
        }
    }

    /// Changes a Library novel here at once and on the server after it; refused there or offline,
    /// it goes back to what it was, and the caller says why.
    private func change<V: Equatable>(_ id: String, _ field: WritableKeyPath<LibraryNovel, V>, to value: V,
                                      _ send: () async throws -> Void) async throws {
        guard let old = inLibrary(id)?[keyPath: field] else { return }
        updateLibraryNovel(id) { $0[keyPath: field] = value }
        do { try await send() } catch {
            // Changed again meanwhile, that change stands.
            if inLibrary(id)?[keyPath: field] == value { updateLibraryNovel(id) { $0[keyPath: field] = old } }
            throw error
        }
    }

    func setNotify(_ id: String, _ on: Bool) async throws {
        try await change(id, \.notifyNewChapters, to: on) { try await api.setNotify(id, on) }
    }

    func setAutoDownload(_ id: String, _ on: Bool) async throws {
        try await change(id, \.autoDownloadNewChapters, to: on) { try await api.setAutoDownload(id, on) }
    }

    func setCategories(_ id: String, _ categories: Set<Int>) async throws {
        let ids = categories.sorted()
        try await change(id, \.categoryIds, to: ids) { try await api.setCategories(id, ids) }
    }

    func removeFromLibrary(_ id: String, deletingDownloads: Bool = false) async throws {
        guard let i = library.firstIndex(where: { $0.id == id }) else { return }
        let novel = library.remove(at: i)
        do { try await api.removeFromLibrary(id) } catch {
            if inLibrary(id) == nil { library.insert(novel, at: min(i, library.count)) }
            throw error
        }
        dropped([id], deletingDownloads: deletingDownloads)
    }

    /// Novels no longer in the Library: nothing more of them is downloaded. What is here stays,
    /// unless it was to go too.
    func dropped(_ ids: [String], deletingDownloads: Bool = false) {
        for id in ids {
            if deletingDownloads { downloads.deleteNovel(id) } else { downloads.cancel(novel: id) }
        }
        if ids.contains(where: isKept) { setKept(ids, false) }
    }

    // MARK: Read marks

    /// Marks a chapter here at once and on the server when it can be reached.
    /// `title`: the one it was read under.
    func markChapter(_ chapter: String, novel: String, read: Bool, title: String?) {
        mark([.chapter(chapter, novel: novel, read: read, title: title)], novel: novel)
        if read { updateLibraryNovel(novel) { $0.lastReadAt = ReadMark.stamp() } }
    }

    /// Any number of a novel's chapters together, from its page.
    func markChapters(_ chosen: [ChapterSummary], novel: String, read: Bool) {
        guard !chosen.isEmpty else { return }
        mark(ReadMarks.marks(for: chosen, of: novelEntry(novel).chapters, novel: novel, read: read), novel: novel)
        saveLibrary()
    }

    /// What a mark changed, to take it back.
    struct MarkUndo {
        var novel: String
        var chapters: [ChapterSummary]
        var read: Bool
    }

    /// The same, and what it takes to undo it: only the chapters it really changed. Nil when that
    /// would be more marks than are worth sending one by one, or nothing changed.
    func markWithUndo(_ chosen: [ChapterSummary], novel: String, read: Bool) -> MarkUndo? {
        let ids = Set(chosen.map(\.id))
        let changed = novelEntry(novel).chapters.filter { ids.contains($0.id) && $0.isRead != read }
        markChapters(chosen, novel: novel, read: read)
        let back = ReadMarks.marks(for: changed, of: novelEntry(novel).chapters, novel: novel, read: !read)
        return changed.isEmpty || back.count > 300 ? nil : MarkUndo(novel: novel, chapters: changed, read: read)
    }

    func undo(_ mark: MarkUndo) { markChapters(mark.chapters, novel: mark.novel, read: !mark.read) }

    /// Whole novels, from the Library: all of their chapters, those not seen here yet too.
    func markNovels(_ ids: [String], read: Bool) {
        for id in ids { mark([.novel(id, through: nil, read: read)], novel: id) }
        saveLibrary()
        // How many there are to read again, only the server knows of a novel never opened here.
        Task { if await outbox.drain(using: api) { await loadLibrary() } }
    }

    /// The one way a read mark is made: kept until the server has it, and shown everywhere now.
    private func mark(_ marks: [ReadMark], novel: String) {
        outbox.enqueue(marks)
        prepareNovel(novel)
        let before = novelPages[novel]?.chapters ?? []
        var after = before
        let placed = ReadMarks.apply(marks, to: &after)
        if !placed {
            // A mark made from an unsettled downloaded copy carries the copy's old title; keep it
            // visible on that chapter locally while offline until the server settles it.
            let index = store.downloadIndex()
            for mark in marks {
                guard let id = mark.chapterId, let title = mark.title,
                      index[id]?.chapterTitle == title,
                      !after.contains(where: { $0.title == title }),
                      let i = after.firstIndex(where: { $0.id == id }) else { continue }
                after[i].lastReadAt = mark.read ? after[i].lastReadAt ?? mark.at ?? ReadMark.stamp() : nil
            }
        }
        if !after.isEmpty {
            updateChapters(novel) { $0 = after }
            progress[novel] = Self.resume(progress[novel], novel: novel, in: after)
            if var entry = novelPages[novel] {
                entry.resume = Self.resume(entry.resume, novel: novel, in: after)
                novelPages[novel] = entry
            }
        }
        let wholeRead = marks.last.map { $0.chapterId == nil && $0.throughId == nil && $0.read } ?? false
        // By the difference: the server may know of newer chapters than the list saved here.
        let fewer = ReadMarks.unread(in: before) - ReadMarks.unread(in: after)
        func count(_ old: Int?) -> Int? { wholeRead ? 0 : old.map { max(0, $0 - fewer) } }
        updateLibraryNovel(novel) { $0.unreadCount = count($0.unreadCount) }
        if var feed = updatesFeed, let i = feed.firstIndex(where: { $0.id == novel }) {
            feed[i].unreadCount = count(feed[i].unreadCount)
            updatesFeed = feed
        }
        Task {
            await outbox.drain(using: api)
            // The server knows which chapter that was; the list here is out of date.
            if !placed { await loadNovel(novel, force: true) }
        }
    }

    /// The novel reader closed. The marks go first, so what the screens showing progress then ask
    /// for has them counted; until it comes, they show what was marked here.
    func novelReaderClosed() {
        saveLibrary()
        Task {
            await outbox.drain(using: api)
            readerClosed += 1
            await loadLibrary()
        }
    }
}
