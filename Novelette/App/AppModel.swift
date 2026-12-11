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
    let isUITesting: Bool
    let push: PushManager
    /// Set by a notification tap; the root switches to Library and opens the novel.
    var openNovelFromPush: String?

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
        do {
            let fresh = try await api.publications()
            if fresh != publications { publications = fresh }
            store.write(fresh, key: "books")
            publicationsFetchedAt = Date()
            publicationsError = nil
        } catch is CancellationError {
        } catch {
            publicationsError = error.localizedDescription
        }
        publicationsLoaded = true
    }

    /// Called when the app returns to the foreground.
    func refreshIfStale() async {
        if let fetched = libraryFetchedAt, Date().timeIntervalSince(fetched) >= Self.freshFor { await loadLibrary() }
        if let fetched = publicationsFetchedAt, Date().timeIntervalSince(fetched) >= Self.freshFor { await loadPublications(force: true) }
    }

    /// A book's place changed in the reader: update the shelf without a refetch.
    func notePublicationProgress(_ id: String, total: Double) {
        guard let i = publications.firstIndex(where: { $0.id == id }) else { return }
        publications[i].totalProgression = total
        publications[i].lastReadAt = ISO8601DateFormatter().string(from: Date())
    }
    var progress: [String: ReadingProgress] = [:]
    var libraryLoaded = false
    var libraryError: String?
    var showingCachedLibrary = false

    /// The reader is presented full screen from the root, whichever tab opened it.
    var readerRequest: ReaderRequest?

    func read(novel id: String, title: String, chapter: String) {
        readerRequest = ReaderRequest(novelId: id, novelTitle: title, chapterId: chapter)
    }

    /// Books open full screen from the root too, so the wordbank can jump into one.
    var bookRequest: BookRequest?

    func open(book: Publication, at locator: PublicationLocator? = nil) {
        bookRequest = BookRequest(book: book, jump: locator)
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
            let suite = "uitest.\(UUID().uuidString)"
            defaults = UserDefaults(suiteName: suite) ?? .standard
            store = OfflineStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
            creds = Credentials(baseURL: "https://reader.example.invalid", apiKey: "sample")
            if arguments.contains("-unconfigured") { creds = Credentials(baseURL: "", apiKey: "") }
            transport = SampleTransport()
            settings = ReaderSettings()
            settings.autoHide = 0 // UI tests take their time between steps
            if let i = arguments.firstIndex(of: "-readerMode"), i + 1 < arguments.count,
               let mode = ReaderSettings.Mode(rawValue: arguments[i + 1]) { settings.mode = mode }
            if let i = arguments.firstIndex(of: "-readerTheme"), i + 1 < arguments.count,
               let theme = ReaderSettings.Theme(rawValue: arguments[i + 1]) { settings.theme = theme }
            if arguments.contains("-readerRTL") { settings.rightToLeft = true }
            if let i = arguments.firstIndex(of: "-readerTapZones"), i + 1 < arguments.count,
               let zones = ReaderSettings.TapZonePreset(rawValue: arguments[i + 1]) { settings.tapZones = zones }
        } else {
            defaults = .standard
            store = OfflineStore()
            creds = Credentials(baseURL: Keychain.get("baseURL") ?? "", apiKey: Keychain.get("apiKey") ?? "")
            transport = URLSessionTransport()
            settings = ReaderSettings.load(defaults)
        }
        let api = APIClient(transport: transport, credentials: creds)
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
        push.app = self
        if !testing { wordbank.importLegacyIfPresent() }
    }

    func saveCredentials(_ new: Credentials) {
        let normalised = Credentials(baseURL: Credentials.normalise(new.baseURL), apiKey: new.apiKey.trimmingCharacters(in: .whitespacesAndNewlines))
        let changedServer = normalised.baseURL != credentials.baseURL
        if !isUITesting {
            Keychain.set(normalised.baseURL, for: "baseURL")
            Keychain.set(normalised.apiKey, for: "apiKey")
        }
        credentials = normalised
        if changedServer {
            // Another server's library, positions and downloads must never leak into this one.
            downloads.cancelAll()
            books.removeAll()
            store.wipe()
            library = []; categories = []; progress = [:]; libraryLoaded = false
            publications = []; publicationsLoaded = false; publicationsFetchedAt = nil; libraryFetchedAt = nil
            CoverCache.shared.clear()
        }
    }

    // MARK: Library

    struct LibrarySnapshot: Codable { var library: [LibraryNovel]; var categories: [Category]; var progress: [ReadingProgress] }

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
        if read { updateLibraryNovel(novel) { $0.lastReadAt = ISO8601DateFormatter().string(from: Date()) } }
        Task { await outbox.drain(using: api) }
    }
}
