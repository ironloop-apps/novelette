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
    /// The server's AI book tools (recaps, Previously On, Who's Who) and their switches.
    let ai: BookAIService
    /// Saved words go to the server for AI explanations, which are kept here.
    let wordbankSync: WordbankSync
    /// Practising those words, offline too.
    let practice: WordPractice
    /// The Books shelf's recommendation shelves and "Get it" requests.
    let shelves: BookShelves
    let isUITesting: Bool
    let push: PushManager
    /// Set by a notification tap; the root switches to Library and opens the novel.
    var openNovelFromPush: String?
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
        do {
            let fetched = try await api.publications()
            let fresh = finishQueue.applied(to: waiting.applied(to: fetched))
            if fresh != publications { publications = fresh }
            store.write(fresh, key: "books")
            publicationsFetchedAt = Date()
            publicationsError = nil
            clearOldDownloads()
        } catch is CancellationError {
        } catch {
            publicationsError = error.localizedDescription
        }
        publicationsLoaded = true
    }

    /// The old app's downloads take up space nothing opens. They go once this app has loaded a
    /// library with the sign-in it took over, so a takeover that fails loses nothing.
    private func clearOldDownloads() {
        guard !isUITesting, !defaults.bool(forKey: "legacy.downloadsCleared") else { return }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        Task.detached(priority: .background) {
            LegacySignIn.removeLeftovers(in: documents)
            UserDefaults.standard.set(true, forKey: "legacy.downloadsCleared")
        }
    }

    /// Marks a book finished, or not, on the server and then the shelf.
    func setFinished(_ id: String, _ finished: Bool) async throws {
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

    private var finishQueue: FinishQueue { store.read(FinishQueue.self, key: "finish-queue") ?? FinishQueue() }
    private func changeFinishQueue(_ change: (inout FinishQueue) -> Void) {
        var queue = finishQueue
        let before = queue
        change(&queue)
        if queue != before { store.write(queue, key: "finish-queue") }
    }

    /// Whether the server still counts a book as finished that no longer is here: what it tells
    /// about the book may give the ending away.
    func unfinishWaits(_ id: String) -> Bool { finishQueue.wanted[id] == false }

    /// A book as the server has it now, with a mark still to be sent; the shelf hears of it too.
    func heard(_ fresh: Publication) -> Publication {
        let book = finishQueue.applied(to: fresh)
        if let i = publications.firstIndex(where: { $0.id == book.id }), publications[i].finished != book.finished {
            publications[i].finished = book.finished
            store.write(publications, key: "books")
        }
        return book
    }

    private var sendingFinished = false
    /// Whatever was marked while the server was out of reach.
    func sendFinished() async {
        guard !sendingFinished else { return }
        sendingFinished = true
        defer { sendingFinished = false }
        for (id, finished) in finishQueue.wanted {
            do {
                try await api.setPublicationFinished(id, finished)
                changeFinishQueue { $0.sent(id, finished) }
            } catch {
                guard FinishQueue.isRefused(error) else { return }
                changeFinishQueue { $0.sent(id, finished) }
            }
        }
    }

    /// Clears the saved place. The server's first: cleared only here, the book would reopen at
    /// the server's, and cleared only there, this device would send its own back.
    func startOver(_ id: String) async throws {
        try await api.deletePublicationProgress(id)
        store.remove(folder: "cache", key: "book-position:\(id)")
        store.remove(folder: "cache", key: "book-section:\(id)")
        store.remove(folder: "cache", key: "book-place-note:\(id)")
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
    }

    var novelPages: [String: NovelEntry] = [:]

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
        var entry = novelEntry(id)
        if !force, let fetched = entry.fetchedAt, Date().timeIntervalSince(fetched) < Self.freshFor { return }
        do {
            async let detail = api.novel(id)
            async let list = api.chapters(id)
            async let resume = api.readingProgress(novel: id)
            let (d, l) = try await (detail, list)
            entry.detail = d
            entry.chapters = l.sorted { $0.number < $1.number }
            entry.resume = (try? await resume) ?? entry.resume
            entry.fetchedAt = Date()
            entry.error = nil
            store.write(d, key: "novel:\(id)")
            store.write(entry.chapters, key: "chapters:\(id)")
        } catch is CancellationError {
            return
        } catch {
            entry.error = error.localizedDescription
            if entry.resume == nil { entry.resume = progress[id] }
        }
        novelPages[id] = entry
    }

    /// Local edits to a cached chapter list (read marks, server-cache flags).
    func updateChapters(_ novel: String, _ change: (inout [ChapterSummary]) -> Void) {
        var entry = novelEntry(novel)
        change(&entry.chapters)
        novelPages[novel] = entry
        store.write(entry.chapters, key: "chapters:\(novel)")
    }

    /// The reader moved on: record the resume point without refetching the page.
    func noteResume(novel: String, chapter: ChapterSummary?) {
        guard let chapter, var entry = novelPages[novel] else { return }
        var resume = entry.resume ?? ReadingProgress(novelId: novel)
        resume.resumeChapterId = chapter.id
        resume.resumeChapter = chapter.title
        resume.resumeChapterNumber = chapter.number
        entry.resume = resume
        novelPages[novel] = entry
    }

    /// Called when the app returns to the foreground.
    func refreshIfStale() async {
        // Back in the app: words saved elsewhere go up, explanations written meanwhile come down.
        Task { await wordbankSync.sync() }
        if ai.on(.wordPractice) { Task { await practice.sync() } }
        // A tool switched off on another device goes here too.
        Task { await ai.syncSwitches() }
        if let fetched = libraryFetchedAt, Date().timeIntervalSince(fetched) >= Self.freshFor { await loadLibrary() }
        if let fetched = publicationsFetchedAt, Date().timeIntervalSince(fetched) >= Self.freshFor { await loadPublications(force: true) }
        await refreshFeedsIfStale()
    }

    /// A book's place changed in the reader: update the shelf without a refetch.
    func notePublicationProgress(_ id: String, total: Double) {
        guard let i = publications.firstIndex(where: { $0.id == id }) else { return }
        publications[i].totalProgression = total
        // As the server counts it.
        if total >= 0.99 { publications[i].finished = true }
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
    var readerRequest: ReaderRequest?

    /// `source`: the zoom source id of the cover the reader opens from, if the opener marked one.
    func read(novel id: String, title: String, chapter: String, from source: String? = nil) {
        readerRequest = ReaderRequest(novelId: id, novelTitle: title, chapterId: chapter, zoomSource: source)
    }

    /// Bumped once a reader has closed and saved its place, however it closed (button or the
    /// system's swipe down). Screens showing progress reload on this, not on the request clearing,
    /// which a swipe down does before the reader has saved.
    var readerClosed = 0
    /// Bumped when the History tab is tapped while its list is already at the top (see RootTabBarController).
    var historyReselected = 0

    /// Books open full screen from the root too, so the wordbank can jump into one.
    var bookRequest: BookRequest?

    /// `visit`: the place is looked up (a search result, a saved word) rather than read on from.
    func open(book: Publication, at locator: PublicationLocator? = nil, visit: Bool = false, from source: String? = nil) {
        bookRequest = BookRequest(book: book, jump: locator, visit: visit, zoomSource: source)
    }

    var lockEnabled: Bool { didSet { defaults.set(lockEnabled, forKey: "lock.enabled") } }
    /// Seconds in the background before the lock engages.
    var lockGrace: Int { didSet { defaults.set(lockGrace, forKey: "lock.grace") } }
    var blurNsfwCovers: Bool { didSet { defaults.set(blurNsfwCovers, forKey: "covers.blurNsfw") } }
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

    var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    var gridColumnCount: Int {
        switch gridDensity {
        case .standard: return isPad ? 4 : 2
        case .compact: return isPad ? 5 : 3
        case .custom: return isPad ? customColumnsPad : customColumnsPhone
        }
    }

    /// Fixed columns for every novel and book grid (Library, Books, Browse, search, listings).
    var gridItems: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: gridColumnCount)
    }

    let defaults: UserDefaults

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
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
            if !arguments.contains("-keepShelf") { UserDefaults.standard.removeObject(forKey: "library.shelf") }
            // A test that relaunches the app passes the same -storeSuite each time to keep its data.
            let suite: String
            if let i = arguments.firstIndex(of: "-storeSuite"), i + 1 < arguments.count { suite = "uitest." + arguments[i + 1] }
            else { suite = "uitest.\(UUID().uuidString)" }
            defaults = UserDefaults(suiteName: suite) ?? .standard
            store = OfflineStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
            creds = Credentials(baseURL: "https://reader.example.invalid", apiKey: "sample")
            if arguments.contains("-unconfigured") { creds = Credentials(baseURL: "", apiKey: "") }
            transport = SampleTransport()
            settings = ReaderSettings()
            settings.autoHide = 0 // UI tests take their time between steps
            // Tours run the app dark and the readers in sepia, the way it is used; a test can ask otherwise.
            settings.theme = .sepia
            UserDefaults.standard.set(arguments.contains("-lightApp") ? "system" : "dark", forKey: "app.appearance")
            if let i = arguments.firstIndex(of: "-readerMode"), i + 1 < arguments.count,
               let mode = ReaderSettings.Mode(rawValue: arguments[i + 1]) { settings.mode = mode }
            if let i = arguments.firstIndex(of: "-readerTheme"), i + 1 < arguments.count,
               let theme = ReaderSettings.Theme(rawValue: arguments[i + 1]) { settings.theme = theme }
            if let i = arguments.firstIndex(of: "-readerAutoHide"), i + 1 < arguments.count, let wait = Double(arguments[i + 1]) { settings.autoHide = wait }
            if arguments.contains("-readerRTL") { settings.rightToLeft = true }
            if let i = arguments.firstIndex(of: "-readerTurn"), i + 1 < arguments.count,
               let turn = ReaderSettings.Turn(rawValue: arguments[i + 1]) { settings.turn = turn }
            if let i = arguments.firstIndex(of: "-readerTapZones"), i + 1 < arguments.count,
               let zones = ReaderSettings.TapZonePreset(rawValue: arguments[i + 1]) { settings.tapZones = zones }
        } else {
            defaults = .standard
            store = OfflineStore()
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
                if Keychain.get("baseURL") == old.baseURL, Keychain.get("apiKey") == old.apiKey {
                    defaults.set(true, forKey: LegacyApp.signInDone)
                }
            }
            creds = saved
            transport = URLSessionTransport()
            settings = ReaderSettings.load(defaults)
        }
        let api = APIClient(transport: transport, credentials: creds)
        // The tours' sample server has no live connection.
        if !testing { api.goLive() }
        let downloads = DownloadQueue(store: store)
        downloads.api = api
        let books = BookPackages(store: store)
        books.api = api
        let dictionaries = DictionaryStore(root: testing ? store.root.appendingPathComponent("dictionaries") : nil)

        self.isUITesting = testing
        self.defaults = defaults
        self.store = store
        self.api = api
        self.credentials = creds
        self.reader = settings
        self.lockEnabled = testing ? false : defaults.bool(forKey: "lock.enabled")
        self.lockGrace = defaults.object(forKey: "lock.grace") as? Int ?? 60
        self.blurNsfwCovers = defaults.object(forKey: "covers.blurNsfw") as? Bool ?? true
        self.gridColumns = defaults.object(forKey: "library.columns") as? Int ?? 3
        self.gridDensity = GridDensity(rawValue: defaults.string(forKey: "grid.density") ?? "") ?? .compact
        self.customColumnsPhone = defaults.object(forKey: "grid.custom.phone") as? Int ?? 3
        self.customColumnsPad = defaults.object(forKey: "grid.custom.pad") as? Int ?? 5
        self.push = PushManager(defaults: defaults)
        self.outbox = ReadOutbox(store: store)
        self.downloads = downloads
        self.books = books
        self.dictionaries = dictionaries
        self.wordbank = Wordbank(store: store)
        self.ai = BookAIService(api: api, store: store, defaults: defaults)
        self.wordbankSync = WordbankSync(api: api, store: store)
        self.practice = WordPractice(api: api, store: store)
        self.shelves = BookShelves(api: api, store: store)
        push.app = self
        wordbankSync.wordbank = wordbank
        wordbank.onEdit = { [weak wordbankSync, weak practice] deleted in
            wordbankSync?.edited(deleted: deleted)
            practice?.forget(deleted)
        }
        practice.deleted = { [weak wordbankSync] in Set(wordbankSync?.state.pendingDeletes ?? []) }
        shelves.app = self
        ai.changed = { [weak shelves] in shelves?.switchesChanged() }
        if !testing {
            wordbank.importLegacyIfPresent()
        }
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
        credentials = normalised
        if changedServer {
            // Another server's library, positions and downloads must never leak into this one.
            downloads.cancelAll()
            books.removeAll()
            store.wipe()
            downloads.reset()
            library = []; categories = []; progress = [:]; libraryLoaded = false
            publications = []; publicationsLoaded = false; publicationsFetchedAt = nil; libraryFetchedAt = nil
            novelPages = [:]
            ai.reset()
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
        let server = credentials.baseURL
        var updates = try await api.home().updates ?? []
        let progress = Dictionary(((try? await api.readingProgress()) ?? []).map { ($0.novelId, $0) }, uniquingKeysWith: { a, _ in a })
        for i in updates.indices where updates[i].unreadCount == nil {
            updates[i].unreadCount = progress[updates[i].id]?.unreadCount
        }
        // The server was changed meanwhile: these belong to the old one.
        guard server == credentials.baseURL else { throw CancellationError() }
        store.write(updates, key: "updates")
        updatesFeed = updates
        updatesStamp = FeedStamp(at: Date(), reads: reads)
        return updates
    }

    /// `reads`: `readerClosed` as it was when the request went out.
    func noteHistory(_ first: HistoryResponse, reads: Int) {
        historyFeed = first
        historyStamp = FeedStamp(at: Date(), reads: reads)
    }

    func loadLibrary() async {
        guard credentials.isComplete else { libraryLoaded = true; return }
        if !libraryLoaded, let cached = store.read(LibrarySnapshot.self, key: "library") {
            apply(cached)
            showingCachedLibrary = true
        }
        do {
            async let lib = api.library()
            async let cats = api.categories()
            async let prog = api.readingProgress()
            let snapshot = LibrarySnapshot(library: try await lib, categories: (try? await cats) ?? categories,
                                           progress: (try? await prog) ?? Array(progress.values))
            apply(snapshot)
            store.write(snapshot, key: "library")
            libraryFetchedAt = Date()
            showingCachedLibrary = false
            libraryError = nil
            clearOldDownloads()
            Task { await outbox.drain(using: api) }
        } catch is CancellationError {
        } catch {
            libraryError = error.localizedDescription
        }
        libraryLoaded = true
    }

    private func apply(_ s: LibrarySnapshot) {
        library = s.library
        categories = s.categories.sorted { ($0.position ?? 0) < ($1.position ?? 0) }
        progress = Dictionary(s.progress.map { ($0.novelId, $0) }, uniquingKeysWith: { a, _ in a })
    }

    func inLibrary(_ id: String) -> LibraryNovel? { library.first { $0.id == id } }

    func updateLibraryNovel(_ id: String, _ change: (inout LibraryNovel) -> Void) {
        guard let i = library.firstIndex(where: { $0.id == id }) else { return }
        change(&library[i])
    }

    /// Optimistic local read-mark plus a durable queued request.
    func markChapter(_ chapter: String, novel: String, read: Bool) {
        outbox.enqueue(chapterId: chapter, read: read)
        let stamp = read ? ISO8601DateFormatter().string(from: Date()) : nil
        if novelPages[novel] != nil {
            updateChapters(novel) { list in
                if let i = list.firstIndex(where: { $0.id == chapter }) { list[i].lastReadAt = stamp }
            }
        }
        if read { updateLibraryNovel(novel) { $0.lastReadAt = ISO8601DateFormatter().string(from: Date()) } }
        Task { await outbox.drain(using: api) }
    }
}
