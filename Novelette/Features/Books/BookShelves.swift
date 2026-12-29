import SwiftUI

// The Books shelf's two AI shelves, as Apple Books' Home puts "For You" shelves above the library:
// "Next from Your Library" (unread books here) and "You Might Like" (books from Hardcover not in
// the library, which "Get it" can fetch through the server). A shelf with nothing on it is hidden.

@MainActor
@Observable
final class BookShelves {
    private let api: APIClient
    private let store: OfflineStore
    @ObservationIgnored weak var app: AppModel?

    private(set) var next: [BookRecommendation] = []
    private(set) var discover: [DiscoverBook] = []
    /// Every "Get it" request still open (waiting for a pick, or on its way), and those that
    /// finished since they were last looked at.
    private(set) var gets: [GetRequest] = []
    /// The mood in What to Read Next, kept here so closing and reopening the sheet keeps it and goes on waiting.
    let mood: MoodPickSession
    /// What to Read Next, kept the same way.
    let nextRead: BriefSession
    /// New Recommendations: asked for, under way, or how it went.
    let refresher: RecommendationsRefresher
    /// Search Inside Books state across the library.
    let find: BookFindSession
    /// The written answers of Search Inside Books, kept the same way.
    let libraryAsk: LibraryAskSession
    /// Bumped whenever what the shelves show changes, for the Library header to resize.
    private(set) var revision = 0
    // Observed: the shelves filter on them, so "Not Interested" takes a pick off straight away.
    private var dismissedBooks: Set<String>
    private var dismissedDiscover: Set<Int>
    @ObservationIgnored private var loadedAt: Date?
    @ObservationIgnored private var poller: Task<Void, Never>?
    /// The Get sheet is open: its status is checked often; otherwise now and then.
    @ObservationIgnored var watching = false {
        didSet {
            // Not after the rest of a half-minute wait: what is opened shows how things stand now.
            guard watching, !oldValue, gets.contains(where: GetLogic.open) else { return }
            stopPolling()
            startPolling(now: true)
        }
    }

    private struct Saved: Codable {
        var next: [BookRecommendation]
        var discover: [DiscoverBook]
        var dismissedBooks: [String]
        var dismissedDiscover: [Int]
    }

    init(api: APIClient, store: OfflineStore) {
        self.api = api
        self.store = store
        self.mood = MoodPickSession(api: api)
        self.nextRead = BriefSession(kind: .nextRead, key: "brief-next", api: api, store: store)
        self.refresher = RecommendationsRefresher(api: api)
        self.find = BookFindSession(publicationId: nil, api: api)
        self.libraryAsk = LibraryAskSession(api: api, store: store)
        let saved = store.read(Saved.self, key: "shelves")
        next = saved?.next ?? []
        discover = saved?.discover ?? []
        dismissedBooks = Set(saved?.dismissedBooks ?? [])
        dismissedDiscover = Set(saved?.dismissedDiscover ?? [])
        libraryAsk.reach = { [weak self] in self?.reach($0) ?? -1 }
        refresher.arrived = { [weak self] in await self?.load(force: true) }
    }

    /// Whether an AI tool may show on the shelf (its switch in Settings, and the server's).
    func shows(_ feature: AIFeature) -> Bool { app?.ai.on(feature) ?? true }

    /// A tool was switched on or off: the shelves change now, and one turned on is fetched.
    func switchesChanged() {
        revision += 1
        loadedAt = nil
        Task { await load() }
    }

    func compareNext(again: Bool = false) {
        let api = self.api
        nextRead.start { try await api.nextRead(again: again) }
    }

    /// What the shelves show now: ranked, without what was turned down or isn't in the library.
    var nextShown: [BookRecommendation] {
        guard shows(.recommendations) else { return [] }
        return ShelfLogic.next(next, dismissed: dismissedBooks, inLibrary: Set(app?.publications.map(\.id) ?? []))
    }
    var discoverShown: [DiscoverBook] {
        shows(.recommendations) ? ShelfLogic.discover(discover, dismissed: dismissedDiscover) : []
    }
    /// What to Read Next: comparing, or only for a mood.
    var offersNext: Bool { shows(.nextRead) || shows(.mood) }
    var hasBooks: Bool { !(app?.publications.isEmpty ?? true) }
    var isEmpty: Bool { nextShown.isEmpty && discoverShown.isEmpty && gets.isEmpty && !hasBooks }
    /// The books being read, the last one read first: the shelf's first row, as Apple Books'
    /// Home opens on Continue. Not the AI's: shown with the AI tools off too.
    var continueShown: [Publication] { ShelfLogic.reading(app?.publications ?? []) }

    /// How far a book has been read, as far as this device knows: its last section, all of it
    /// once finished (or read only on another device), or none.
    func reach(_ id: String) -> Int {
        guard let book = book(id) else { return -1 }
        if book.finished == true { return .max }
        guard (book.totalProgression ?? 0) > 0 else { return -1 }
        return store.read(Int.self, key: "book-section:\(id)") ?? .max
    }

    func book(_ id: String) -> Publication? { app?.publications.first { $0.id == id } }

    /// Recommendations change overnight: fetched at most every ten minutes unless pulled.
    func load(force: Bool = false) async {
        guard api.credentials.isComplete else { return }
        // Getting a book isn't AI: its requests are followed with the recommendations off too.
        guard shows(.recommendations) else { await refreshGets(); return }
        if !force, let loadedAt, Date().timeIntervalSince(loadedAt) < 600 { await refreshGets(); return }
        let api = self.api
        async let n = try? api.nextBooks()
        async let d = try? api.discoverBooks()
        let (fetchedNext, fetchedDiscover) = await (n, d)
        if let fetchedNext { next = fetchedNext }
        if let fetchedDiscover { discover = fetchedDiscover }
        if fetchedNext != nil || fetchedDiscover != nil { loadedAt = Date() }
        save()
        Task { await refresher.check() }
        await refreshGets()
        revision += 1
    }

    private func save() {
        store.write(Saved(next: next, discover: discover, dismissedBooks: Array(dismissedBooks),
                          dismissedDiscover: Array(dismissedDiscover)), key: "shelves")
    }

    // MARK: Not interested

    func dismiss(book id: String) {
        dismissedBooks.insert(id)
        save()
        revision += 1
        Task { try? await api.dismissRecommendation(publicationId: id) }
    }

    func dismiss(discover book: DiscoverBook) {
        let id = book.hardcoverId
        dismissedDiscover.insert(id)
        save()
        revision += 1
        let before = dismissing
        dismissing = Task { await before?.value; try? await api.dismissRecommendation(hardcoverId: id) }
        offerUndo(book)
    }

    func isDismissed(_ book: DiscoverBook) -> Bool { dismissedDiscover.contains(book.hardcoverId) }

    /// The one just turned down, for a few seconds: See All offers it back.
    private(set) var undoable: DiscoverBook?
    @ObservationIgnored private var undoTimer: Task<Void, Never>?
    /// One after the other: an undo must not overtake what it undoes.
    @ObservationIgnored private var dismissing: Task<Void, Never>?

    private func offerUndo(_ book: DiscoverBook?) {
        undoTimer?.cancel()
        withAnimation(.snappy) { undoable = book }
        guard book != nil else { return }
        undoTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            if !Task.isCancelled { self?.offerUndo(nil) }
        }
    }

    func undoDismiss() {
        guard let id = undoable?.hardcoverId else { return }
        withAnimation { _ = dismissedDiscover.remove(id) }
        save()
        revision += 1
        let before = dismissing
        dismissing = Task { await before?.value; try? await api.undismissRecommendation(hardcoverId: id) }
        offerUndo(nil)
    }

    @ObservationIgnored private var openedDiscover: Set<Int> = []
    /// A suggested book's details were opened: told once, and again only if it didn't get through.
    func opened(discover id: Int) {
        guard openedDiscover.insert(id).inserted else { return }
        Task { do { try await api.openedRecommendation(hardcoverId: id) } catch { openedDiscover.remove(id) } }
    }

    // MARK: Get it

    /// The request for this book, if there is one.
    func request(for book: DiscoverBook) -> GetRequest? {
        gets.first { GetLogic.isFor($0, hardcoverId: book.number, title: book.title) }
    }

    func request(_ id: String) -> GetRequest? { gets.first { $0.id == id } }

    /// The open requests, picked up again after a relaunch or from another device; and how the
    /// ones no longer open ended.
    func refreshGets() async {
        guard let list = try? await api.getRequests(activeOnly: true) else { return }
        let open = GetLogic.current(list)
        for r in open.reversed() { set(r) }
        let ids = Set(open.map(\.id))
        for old in gets where GetLogic.open(old) && !ids.contains(old.id) {
            if let latest = try? await api.getRequest(old.id) { set(latest) }
        }
    }

    enum GetError: Equatable {
        case busy, rateLimited, notConfigured, unreachable, failed(String)
        var message: String {
            switch self {
            case .busy: return "Another book is being sent right now. Try again in a moment."
            case .rateLimited: return "Too many searches this hour. Try again later."
            case .notConfigured: return "Get it isn't set up yet."
            case .unreachable: return "Can't connect right now."
            case .failed(let m): return m
            }
        }
    }

    /// Searches for copies; nothing is downloaded until the reader picks one.
    func search(title: String, author: String?, hardcoverId: Int?) async -> (GetRequest?, GetError?) {
        do {
            let found = try await api.getSearch(title: title, author: author, hardcoverId: hardcoverId)
            set(found)
            return (found, nil)
        } catch { return (nil, Self.classify(error)) }
    }

    func pick(_ candidate: GetCandidate, for id: String) async -> GetError? {
        do {
            set(try await api.getPick(id, candidate: candidate.id))
            return nil
        } catch APIError.status(409) {
            // Already picked (here or on another device): show where it is instead of an error.
            if let latest = try? await api.getRequest(id), GetLogic.phase(latest) != .choose {
                set(latest)
                return nil
            }
            return .busy
        } catch { return Self.classify(error) }
    }

    func cancel(_ id: String) async {
        guard let r = request(id), GetLogic.cancellable(r) else { return }
        try? await api.getCancel(id)
        remove { $0.id == id }
    }

    /// Finished requests are acknowledged (opened, or closed after a failure): one, or all of them.
    func clearFinished(_ id: String? = nil) {
        remove { !GetLogic.open($0) && (id == nil || $0.id == id) }
    }

    private func remove(_ gone: (GetRequest) -> Bool) {
        let left = gets.filter { !gone($0) }
        guard left.count != gets.count else { return }
        gets = left
        revision += 1
    }

    private static func classify(_ error: Error) -> GetError {
        switch error as? APIError {
        case .status(429)?: return .rateLimited
        case .status(501)?: return .notConfigured
        case .status(409)?: return .busy
        case .network?: return .unreachable
        default: return .failed("Couldn't search right now.")
        }
    }

    private func set(_ request: GetRequest) {
        if GetLogic.phase(request) == .cancelled { return remove { $0.id == request.id } }
        let old = self.request(request.id)
        guard old != request else { return startPolling() }
        gets = GetLogic.adding(request, to: gets)
        revision += 1
        if GetLogic.phase(request) == .available, old.map(GetLogic.open) ?? false {
            // The book has arrived: the Books shelf shows it.
            Task { await app?.loadPublications(force: true) }
        }
        startPolling()
    }

    /// No live feed: the open requests are asked for every few seconds while a Get sheet is open,
    /// every half minute otherwise, until all are finished.
    private func startPolling(now: Bool = false) {
        guard poller == nil, gets.contains(where: GetLogic.open) else { return }
        poller = Task { [weak self] in
            var wait = !now
            while !Task.isCancelled {
                if wait {
                    let seconds: UInt64 = (self?.watching ?? false) ? 3 : 30
                    try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
                }
                wait = true
                guard let self, !Task.isCancelled, self.gets.contains(where: GetLogic.open) else { break }
                await self.refreshGets()
            }
            // Cancelled: whoever did it has already put another in its place, or none.
            if !Task.isCancelled { self?.poller = nil }
        }
    }

    private func stopPolling() {
        poller?.cancel()
        poller = nil
    }

    func reset() {
        next = []; discover = []; gets = []
        dismissedBooks = []; dismissedDiscover = []; openedDiscover = []
        offerUndo(nil)
        loadedAt = nil
        stopPolling()
        mood.reset()
        nextRead.reset()
        refresher.reset()
        find.clear()
        libraryAsk.reset()
        revision += 1
    }
}

// MARK: Layout

/// Fixed base sizes, scaled with Dynamic Type up to `.xxxLarge` so the Library's header row
/// (UIKit) can make room before SwiftUI lays the shelves out without clipping.
enum ShelfLayout {
    static func coverWidth(pad: Bool) -> CGFloat { pad ? 160 : 96 }
    static let titleRow: CGFloat = 50
    static let textBlock: CGFloat = 62
    static let gap: CGFloat = 22
    static let activeRow: CGFloat = 76
    /// Its buttons are never smaller than this, however small the text.
    static let toolsRow: CGFloat = 44
    static let maxDynamicType: DynamicTypeSize = .xxxLarge

    private static func cappedTraits(_ traits: UITraitCollection) -> UITraitCollection {
        traits.preferredContentSizeCategory.isAccessibilityCategory
            ? UITraitCollection(preferredContentSizeCategory: .extraExtraExtraLarge)
            : traits
    }

    static func scaled(_ value: CGFloat, style: UIFont.TextStyle, traits: UITraitCollection) -> CGFloat {
        UIFontMetrics(forTextStyle: style).scaledValue(for: value, compatibleWith: cappedTraits(traits))
    }

    static func shelfHeight(pad: Bool, traits: UITraitCollection = .current) -> CGFloat {
        scaled(titleRow, style: .title3, traits: traits)
            + coverWidth(pad: pad) * 1.5
            + 8
            + scaled(textBlock, style: .caption2, traits: traits)
    }

    /// The whole block's height: Continue, the Get row, the discovery tools row (when there are
    /// books), and each AI shelf that has books (none while they are switched off), or 0 for none.
    @MainActor
    static func height(_ shelves: BookShelves, pad: Bool, traits: UITraitCollection = .current) -> CGFloat {
        let shelf = shelfHeight(pad: pad, traits: traits)
        let active = scaled(activeRow, style: .subheadline, traits: traits)
        let tools = max(toolsRow, scaled(toolsRow, style: .subheadline, traits: traits))
        var parts: [CGFloat] = []
        if !shelves.continueShown.isEmpty { parts.append(shelf) }
        if !shelves.gets.isEmpty { parts.append(active) }
        if shelves.hasBooks { parts.append(tools) }
        if !shelves.nextShown.isEmpty { parts.append(shelf) }
        if !shelves.discoverShown.isEmpty { parts.append(shelf) }
        guard !parts.isEmpty else { return 0 }
        return parts.reduce(0, +) + gap * CGFloat(parts.count - 1) + 12 + 14
    }
}

// MARK: Views

struct BookShelvesView: View {
    /// With the zoom source of the cover it was opened from, where there is one.
    let openBook: (Publication, String?) -> Void
    /// The book's sheet and the request's status are presented by the Library screen, not from
    /// these shelves: their hosting view moves between header rows whenever the header changes
    /// height, and a sheet presented from it went blank grey (Cancel on Choose a Copy did it).
    let openDiscover: (DiscoverBook) -> Void
    let openActive: () -> Void
    /// You Might Like in full, with its filters (See All).
    let openDiscoverAll: () -> Void

    var body: some View {
        BookShelvesBody(
            openBook: openBook,
            openDiscover: openDiscover,
            openActive: openActive,
            openDiscoverAll: openDiscoverAll
        )
        // The Library header gives the shelves a fixed height and clips: cap above xxxLarge so
        // narrow cover columns and one-line shelf headers never wrap or clip.
        .dynamicTypeSize(...ShelfLayout.maxDynamicType)
    }
}

extension BookShelvesView {
    static func look(in cite: LibraryAnswer.Citation, app: AppModel) {
        if let id = cite.publicationId, let locator = cite.locator { look(in: id, at: locator, app: app) }
    }

    static func look(at result: BookFindResult, app: AppModel) {
        if let id = result.publicationId { look(in: id, at: result.locator, app: app) }
    }

    /// Opens a book at a passage as a look-up: its own place stays.
    fileprivate static func look(in id: String, at locator: PublicationLocator?, app: AppModel) {
        if let book = app.publications.first(where: { $0.id == id }) {
            app.open(book: book, at: locator, visit: locator != nil)
            return
        }
        Task {
            guard let book = try? await app.api.publication(id) else { return }
            app.open(book: book, at: locator, visit: locator != nil)
        }
    }
}

private struct BookShelvesBody: View {
    @Environment(AppModel.self) private var app
    @ScaledMetric(relativeTo: .title3) private var titleRowHeight = ShelfLayout.titleRow
    @ScaledMetric(relativeTo: .caption2) private var textBlockHeight = ShelfLayout.textBlock
    @ScaledMetric(relativeTo: .subheadline) private var activeRowHeight = ShelfLayout.activeRow
    @ScaledMetric(relativeTo: .subheadline) private var toolsRowHeight = ShelfLayout.toolsRow
    let openBook: (Publication, String?) -> Void
    let openDiscover: (DiscoverBook) -> Void
    let openActive: () -> Void
    let openDiscoverAll: () -> Void

    private enum Tool: String, Identifiable {
        case next, search, year
        var id: String { rawValue }
    }
    @State private var fallbackTool: Tool?

    private var shelfHeight: CGFloat {
        titleRowHeight + ShelfLayout.coverWidth(pad: app.roomy) * 1.5 + 8 + textBlockHeight
    }

    var body: some View {
        let shelves = app.shelves
        let pad = app.roomy
        VStack(alignment: .leading, spacing: ShelfLayout.gap) {
            if !shelves.continueShown.isEmpty {
                shelf("Continue Reading", byAI: false, model: nil, id: "shelf.continue") {
                    ForEach(shelves.continueShown, id: \.id) { book in
                        ShelfCover(title: book.title, author: book.author, cover: book.cover,
                                   subtitle: ShelfLogic.progressLabel(book), pad: pad)
                            .readerZoomSource(ShelfLogic.continueZoomSource(book.id))
                            .accessibilityElement(children: .combine)
                            // Straight back into the book, as Books' Continue does; its page from the menu.
                            .onTapGesture { app.open(book: book, from: ShelfLogic.continueZoomSource(book.id)) }
                            .contextMenu {
                                Button { app.openToRead(book) } label: { Label(app.readTitle(for: book), systemImage: "book") }
                                Button { openBook(book, ShelfLogic.continueZoomSource(book.id)) } label: { Label("Book Details", systemImage: "info.circle") }
                            }
                            .accessibilityIdentifier("shelf.continue.\(book.id)")
                    }
                }
            }
            if !shelves.gets.isEmpty {
                ActiveGetRow(requests: shelves.gets) { openActive() }
                    .frame(height: activeRowHeight)
                    .padding(.horizontal, ShelfMetrics.margin)
            }
            if shelves.hasBooks {
                toolsRow
            }
            if !shelves.nextShown.isEmpty {
                shelf("Next from Your Library", byAI: true, model: shelves.nextShown.first?.model, id: "shelf.next",
                      seeAll: shelves.offersNext ? { presentTool(.next) } : nil) {
                    ForEach(shelves.nextShown, id: \.publicationId) { rec in
                        let book = shelves.book(rec.publicationId)
                        ShelfCover(title: book?.title ?? rec.title ?? "", author: book?.author ?? rec.author,
                                   cover: book?.cover ?? rec.cover, subtitle: rec.reason?.capitalizedFirst, pad: pad)
                            .readerZoomSource(ShelfLogic.nextZoomSource(rec.publicationId))
                            // The marker behind it would make a box without a name of the cover for VoiceOver.
                            .accessibilityElement(children: .combine)
                            .onTapGesture { if let book { openBook(book, ShelfLogic.nextZoomSource(book.id)) } }
                            .contextMenu {
                                if let book {
                                    Button { app.openToRead(book) } label: { Label(app.readTitle(for: book), systemImage: "book") }
                                }
                                Button { withAnimation { shelves.dismiss(book: rec.publicationId) } } label: {
                                    Label("Not Interested", systemImage: "hand.thumbsdown")
                                }
                            }
                            .accessibilityIdentifier("shelf.next.\(rec.publicationId)")
                    }
                }
            }
            if !shelves.discoverShown.isEmpty {
                shelf("You Might Like", byAI: true, model: shelves.discoverShown.first?.model, id: "shelf.discover", seeAll: openDiscoverAll) {
                    ForEach(shelves.discoverShown.prefix(ShelfLogic.discoverShelfCount), id: \.hardcoverId) { book in
                        ShelfCover(title: book.title, author: book.author, cover: book.cover,
                                   subtitle: ShelfLogic.discoverShelfLine(book), pad: pad)
                            .onTapGesture { openDiscover(book) }
                            .contextMenu {
                                Button { openDiscover(book) } label: { Label("Get", systemImage: "arrow.down.circle") }
                                Button { withAnimation { shelves.dismiss(discover: book) } } label: {
                                    Label("Not Interested", systemImage: "hand.thumbsdown")
                                }
                            }
                            .accessibilityIdentifier("shelf.discover.\(book.hardcoverId)")
                    }
                }
            }
        }
        .padding(.top, 12)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .sheet(item: $fallbackTool) { tool in
            switch tool {
            case .next:
                NextReadSheet { openBook($0, nil) }
            case .search:
                BookFindView(session: app.shelves.find, openPassage: openPassage) { result in
                    openFindResult(result)
                }
            case .year:
                YearInBooksSheet { openBook($0, nil) }
            }
        }
    }

    private var toolsRow: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                if app.shelves.offersNext {
                    toolButton("What to Read Next", icon: "books.vertical", id: "shelf.tools.next") {
                        presentTool(.next)
                    }
                }
                toolButton("Search Inside Books", icon: "text.magnifyingglass", id: "shelf.tools.search") {
                    presentTool(.search)
                }
                toolButton("Year in Books", icon: "calendar", id: "shelf.tools.year") {
                    presentTool(.year)
                }
            }
            .padding(.horizontal, ShelfMetrics.margin)
        }
        .scrollIndicators(.hidden)
        .frame(height: max(ShelfLayout.toolsRow, toolsRowHeight))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shelf.tools")
    }

    private func toolButton(_ title: String, icon: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        // Not interactive glass: on iPhone a cover's menu opens over this row, and taps on the menu
        // there did nothing (the tours' "Not Interested"; on iPad the menu opens clear of it and works).
        .glassSurface(in: Capsule())
        .accessibilityIdentifier(id)
    }

    private func presentTool(_ tool: Tool) {
        if let nav = RootTabBarController.current?.library {
            switch tool {
            case .next:
                nav.presentSheet(NextReadSheet { openBook($0, nil) })
            case .search:
                nav.presentSheet(BookFindView(session: app.shelves.find, openPassage: openPassage) { result in
                    openFindResult(result)
                })
            case .year:
                nav.presentSheet(YearInBooksSheet { openBook($0, nil) })
            }
        } else {
            fallbackTool = tool
        }
    }

    private func openFindResult(_ result: BookFindResult) {
        BookShelvesView.look(at: result, app: app)
    }

    private func openPassage(_ cite: LibraryAnswer.Citation) {
        BookShelvesView.look(in: cite, app: app)
    }

    /// An AI shelf's own menu: a new set of picks, and how old these are.
    private func refreshMenu(id: String) -> some View {
        let refresher = app.shelves.refresher
        return Menu {
            Section(refresher.message ?? refresher.updatedLine ?? "") {
                Button { refresher.start() } label: { Label("New Picks", systemImage: "arrow.clockwise") }
                    .disabled(refresher.working)
            }
        } label: {
            if refresher.working {
                ProgressView().controlSize(.small).frame(minWidth: 44, minHeight: 44)
            } else {
                Image(systemName: refresher.message == nil ? "ellipsis" : "exclamationmark.circle")
                    .font(.body.weight(.semibold)).foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
        }
        .accessibilityLabel("More")
        .accessibilityIdentifier("\(id).menu")
    }

    /// A titled shelf scrolling sideways, as Books' Home shelves do, labelled as the AI's picks.
    private func shelf<Content: View>(_ title: String, byAI: Bool, model: String?, id: String, seeAll: (() -> Void)? = nil,
                                      @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                // As Books' Home shelves: the title itself, with a chevron, opens the whole list.
                if let seeAll {
                    Button(action: seeAll) {
                        HStack(spacing: 4) {
                            Text(title).font(.title3.weight(.bold)).lineLimit(1)
                            Image(systemName: "chevron.forward").font(.subheadline.weight(.bold)).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(title), See All")
                    .accessibilityIdentifier("\(id).all")
                } else {
                    Text(title).font(.title3.weight(.bold)).lineLimit(1)
                }
                if byAI {
                    Text(app.shelves.refresher.working ? "Choosing new books…"
                         : RecapLogic.modelName(model).map { "Picked by AI · \($0)" } ?? "Picked by AI")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        .accessibilityIdentifier("\(id).by")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottomTrailing) { if byAI { refreshMenu(id: id).padding(.vertical, -7).padding(.horizontal, -4) } }
            .frame(height: titleRowHeight - 8, alignment: .bottomLeading)
            .padding(.horizontal, ShelfMetrics.margin)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) { content() }
                    .padding(.horizontal, ShelfMetrics.margin)
            }
            .scrollIndicators(.hidden)
        }
        .frame(height: shelfHeight, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id)
    }
}

/// One book on a shelf: the cover with its shadow, title, author, and why it's suggested.
struct ShelfCover: View {
    let title: String
    let author: String?
    let cover: String?
    let subtitle: String?
    let pad: Bool

    var body: some View {
        let width = ShelfLayout.coverWidth(pad: pad)
        VStack(alignment: .leading, spacing: 3) {
            Color.clear.frame(width: width, height: width * 1.5)
                .overlay { CoverImage(url: cover, title: title) }
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .coverHover(cornerRadius: 6)
                .shadow(color: .black.opacity(0.22), radius: 5, y: 3)
                .padding(.bottom, 5)
            Text(title).font(.footnote.weight(.semibold)).lineLimit(1)
            if let author { Text(author).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            if let subtitle { Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(2) }
        }
        .frame(width: width, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// The books on their way, above the shelves: one says what it is and where it has got to,
/// several are counted. One row either way, as the header's height is fixed.
struct ActiveGetRow: View {
    let requests: [GetRequest]
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                if requests.count == 1, let request = requests.first {
                    GetRowLabel(request: request)
                } else {
                    let summary = GetLogic.summary(requests)
                    GetRowLabel(request: GetLogic.ordered(requests)[0], title: summary.title, detail: summary.detail)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .frame(maxHeight: .infinity)
            .glassSurface(in: RoundedRectangle(cornerRadius: 18, style: .continuous), interactive: true)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("get.active")
    }
}

/// A request in one row: its state as a symbol (or a spinner while it moves), its title, and the state in words.
struct GetRowLabel: View {
    let request: GetRequest
    var title: String?
    var detail: String?

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if GetLogic.indeterminate(request) {
                    ProgressView()
                } else {
                    Image(systemName: icon).font(.title3).foregroundStyle(tint)
                }
            }
            .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title ?? request.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(detail ?? GetLogic.headline(request)).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private var icon: String {
        switch GetLogic.phase(request) {
        case .available: return "checkmark.circle.fill"
        case .choose: return "list.bullet.circle"
        case .failed, .timeout, .notFound: return "exclamationmark.circle"
        default: return "arrow.down.circle"
        }
    }

    private var tint: Color {
        switch GetLogic.phase(request) {
        case .available: return .green
        case .failed, .timeout, .notFound: return .orange
        default: return .accentColor
        }
    }
}

// MARK: Get it

/// A "You Might Like" book's page, as a store book's page opens over Books: the book, why it's
/// suggested, and Get, which searches for copies, lists them and fetches the one picked.
struct DiscoverBookSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let book: DiscoverBook
    /// Reads one that has arrived; without it the app opens it.
    var open: ((Publication) -> Void)? = nil
    /// For a volume opened without asking: to the other books it could be.
    var others: (() -> Void)? = nil
    /// From all books: still being looked up; why it can't be fetched; what the reader has of it already.
    var looking = false
    var cannotGet: String? = nil
    var standing: String? = nil
    var isHere = false
    var turnedDown = false
    /// The library's own copy of one that is here.
    var copy: (() async -> Publication?)? = nil
    @State private var fetching = false
    @State private var noCopy = false
    @State private var searching = false
    @State private var error: BookShelves.GetError?
    @State private var confirm: GetCandidate?
    @State private var picking = false
    @State private var synopsisOpen = false

    /// The request for this book, once Get has been tapped.
    /// One from all books only by its number: by the title alone it could be another book's.
    private var request: GetRequest? { found && book.number == nil ? nil : app.shelves.request(for: book) }
    private var suggested: Bool { book.source != WantedVolume.source && book.number != nil && !isHere && !turnedDown }
    /// Found by the reader, not picked for them.
    private var found: Bool { book.source == PoolLogic.searchSource || book.source == PoolLogic.likeSource }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            List {
                Group {
                Section { header.listRowBackground(Color.clear) }
                if let request {
                    GetProgressSection(request: request, chosen: $confirm, download: { c in Task { await pick(c) } },
                                       retry: { Task { await search() } }, open: openArrived, picking: picking)
                }
                if let synopsis = book.description?.trimmingCharacters(in: .whitespacesAndNewlines), !synopsis.isEmpty {
                    // The book's own blurb, five lines with More, as the App Store shows a description.
                    Section("About This Book") {
                        NovelDescription(text: AttributedString(synopsis), expanded: synopsisOpen) {
                            withAnimation { synopsisOpen.toggle() }
                        }
                        .accessibilityIdentifier("getsheet.synopsis")
                    }
                }
                if let reason = book.reason, !reason.isEmpty {
                    Section {
                        Text(reason.capitalizedFirst).font(.body).accessibilityIdentifier("getsheet.reason")
                    } header: {
                        Text(book.source == PoolLogic.likeSource ? "Why It's Like This Book" : "Why You Might Like It")
                    } footer: {
                        Text(found ? "Written by AI" : RecapLogic.modelName(book.model).map { "Picked by AI · \($0) from your Hardcover reading" } ?? "Picked by AI")
                    }
                }
                if let tags = book.tags, !tags.isEmpty {
                    Section("Tags") { Text(tags.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary) }
                }
                if let url = book.url.flatMap(URL.init(string:)) {
                    Section { Link(destination: url) { Label("View on Hardcover", systemImage: "safari") } }
                }
                }
                .readerCards()
            }
            // The copies arrive below the book: brought into view, as the App Store scrolls to what a tap started.
            .onChange(of: request.map { GetLogic.phase($0) == .choose } ?? false) { _, choosing in
                guard choosing, let anchor = request.flatMap(GetProgressSection.firstCopyAnchor) else { return }
                withAnimation { proxy.scrollTo(anchor, anchor: .center) }
            }
            }
            .navigationTitle(book.title)
            .navigationBarTitleDisplayMode(.inline)
            .themedBackground()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("getsheet.done") }
                // A volume was asked for, not suggested.
                if let others {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Other Books", action: others).accessibilityIdentifier("getsheet.others")
                    }
                }
                if suggested {
                    ToolbarItem(placement: .topBarLeading) {
                        Menu {
                            Button(role: .destructive) {
                                app.shelves.dismiss(discover: book)
                                dismiss()
                            } label: { Label("Not Interested", systemImage: "hand.thumbsdown") }
                        } label: { Image(systemName: "ellipsis") }
                        .accessibilityLabel("More")
                        .accessibilityIdentifier("getsheet.more")
                    }
                }
            }
        }
        .toolSheet(half: false)
        .onAppear {
            app.shelves.watching = true
            if suggested, !found { app.shelves.opened(discover: book.hardcoverId) }
        }
        .onDisappear { app.shelves.watching = false }
        .accessibilityIdentifier("getsheet")
    }

    private var header: some View {
        VStack(spacing: 10) {
            Color.clear.frame(width: 140, height: 210)
                .overlay { CoverImage(url: book.cover, title: book.title) }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
            Text(book.title).font(.title2.weight(.bold)).multilineTextAlignment(.center)
            if let author = book.author { Text(author).font(.headline).foregroundStyle(.secondary) }
            Text(meta).font(.subheadline).foregroundStyle(.secondary)
            if let standing {
                Label(standing, systemImage: "checkmark.circle.fill").font(.subheadline.weight(.medium)).foregroundStyle(Color.accentColor)
                    .accessibilityIdentifier("getsheet.standing")
            }
            if isHere, copy != nil {
                Button { Task { await read() } } label: {
                    Group { if fetching { ProgressView() } else { Text("Read Now") } }.frame(minWidth: 140).padding(.vertical, 4)
                }
                .glassProminentButton()
                .disabled(fetching)
                .padding(.top, 4)
                .accessibilityIdentifier("getsheet.read")
                if noCopy {
                    Text("Couldn't open it right now. Try again in a moment.").font(.footnote).foregroundStyle(.orange).multilineTextAlignment(.center)
                        .accessibilityIdentifier("getsheet.nocopy")
                }
            } else if let cannotGet {
                Text(cannotGet).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .accessibilityIdentifier("getsheet.cannot")
            } else if !isHere {
                getButton.padding(.top, 4)
            }
            if let error {
                Text(error.message).font(.footnote).foregroundStyle(.orange).multilineTextAlignment(.center)
                    .accessibilityIdentifier("getsheet.error")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }

    private var meta: String {
        [book.year.map(String.init), ShelfLogic.rating(book.rating).map { "★ \($0)" },
         book.source == "want-to-read" ? "Want to Read" : nil].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder private var getButton: some View {
        if request == nil {
            Button { Task { await search() } } label: {
                Group {
                    if searching || looking { ProgressView() } else { Text("Get") }
                }
                .frame(minWidth: 140).padding(.vertical, 4)
            }
            .glassProminentButton()
            .disabled(searching || looking)
            .accessibilityIdentifier("getsheet.get")
        }
    }

    private func read() async {
        fetching = true
        noCopy = false
        let mine = await copy?()
        fetching = false
        guard let mine else { noCopy = true; return }
        dismiss()
        app.open(book: mine)
    }

    private func search() async {
        searching = true
        error = await app.shelves.search(title: book.title, author: book.author, hardcoverId: book.number).1
        searching = false
    }

    private func pick(_ candidate: GetCandidate) async {
        guard let id = request?.id else { return }
        picking = true
        error = await app.shelves.pick(candidate, for: id)
        picking = false
    }

    private func openArrived() {
        guard let request, let id = request.publicationId else { return }
        Task {
            guard let found = (try? await app.api.publication(id)) ?? app.publications.first(where: { $0.id == id }) else { return }
            app.shelves.clearFinished(request.id)
            dismiss()
            if let open { open(found) } else { app.open(book: found) }
        }
    }
}

/// Where a request has got to, and the copies to choose from while it waits for a pick.
struct GetProgressSection: View {
    @Environment(AppModel.self) private var app
    let request: GetRequest
    /// The copy tapped and waiting for Download; nil before a tap and after Cancel.
    @Binding var chosen: GetCandidate?
    let download: (GetCandidate) -> Void
    let retry: () -> Void
    let open: () -> Void
    var picking = false
    /// The row to scroll to when the copies arrive: the first one listed.
    static func firstCopyAnchor(_ request: GetRequest) -> String? {
        GetLogic.sorted(request.candidates ?? []).first.map { "copy.\($0.id)" }
    }

    var body: some View {
        let phase = GetLogic.phase(request)
        Section {
            HStack(spacing: 12) {
                if GetLogic.indeterminate(request) || picking { ProgressView() }
                VStack(alignment: .leading, spacing: 2) {
                    Text(GetLogic.headline(request)).font(.headline).accessibilityIdentifier("get.status")
                    if let line = GetLogic.explanation(request) {
                        Text(line).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 2)
            if phase == .available, request.publicationId != nil {
                Button(action: open) { Label("Read Now", systemImage: "book") }
                    .accessibilityIdentifier("get.open")
            }
            if [.notFound, .failed, .timeout].contains(phase) {
                Button(action: retry) { Label("Search Again", systemImage: "arrow.clockwise") }
                    .accessibilityIdentifier("get.retry")
            }
            if GetLogic.cancellable(request), phase != .searching {
                Button(role: .destructive) { Task { await app.shelves.cancel(request.id) } } label: { Text("Cancel") }
                    .accessibilityIdentifier("get.cancel")
            }
        }
        if phase == .choose {
            Section {
                ForEach(GetLogic.sorted(request.candidates ?? [])) { candidate in
                    Button { withAnimation { chosen = chosen?.id == candidate.id ? nil : candidate } } label: {
                        CandidateRow(candidate: candidate, selected: chosen?.id == candidate.id)
                    }
                    .buttonStyle(.plain)
                    .disabled(picking)
                    .accessibilityIdentifier("get.candidate.\(candidate.id)")
                    .id("copy.\(candidate.id)")
                    // Fetching is the one thing that downloads: a second, explicit tap, as the App Store's
                    // Get asks again before installing. Inline, not an alert: this sheet hangs off the
                    // Library header's hosting view, from which a further presentation did not appear.
                    if chosen?.id == candidate.id {
                        confirmRow(candidate)
                    }
                }
            } footer: { // no header: the status above already says to choose a copy
                Text("EPUBs first. Nothing downloads until you tap Download.")
            }
        }
    }
}

extension GetProgressSection {
    fileprivate func confirmRow(_ candidate: GetCandidate) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Downloads to your library.").font(.footnote).foregroundStyle(.secondary)
            if let warning = GetLogic.formatWarning(candidate) {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(.orange)
                    .accessibilityIdentifier("get.format.warning")
            }
            HStack {
                Button("Cancel", role: .cancel) { withAnimation { chosen = nil } }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("get.confirm.cancel")
                Spacer()
                Button {
                    download(candidate)
                } label: {
                    Text("Download").frame(minWidth: 110)
                }
                .glassProminentButton()
                .disabled(picking)
                .accessibilityIdentifier("get.download")
            }
        }
        .padding(.vertical, 4)
    }
}

struct CandidateRow: View {
    let candidate: GetCandidate
    var selected = false

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(candidate.title).font(.subheadline).lineLimit(3)
                HStack(spacing: 6) {
                    Text(GetLogic.facts(candidate)).font(.caption).foregroundStyle(.secondary)
                    if let seeders = candidate.seeders {
                        Text("\(seeders) seeders").font(.caption).foregroundStyle(seeders > 0 ? Color.secondary : Color.orange)
                    }
                    if candidate.freeleech == true { badge("Freeleech", .green) }
                    if candidate.vip == true { badge("VIP", .yellow) }
                }
            }
            Spacer(minLength: 0)
            if selected {
                Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(.tint)
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.22), in: Capsule())
    }
}

/// What was asked for, from the row above the shelves (presented by UIKit, which does not rebuild
/// its content as a SwiftUI sheet would): a single request opens on its own page, several as a
/// list, each opening its page. Closes itself once nothing is left.
struct ActiveGetSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    /// The one request there was when it opened, or nil for the list.
    let only: String?

    var body: some View {
        NavigationStack {
            Group {
                if let only {
                    GetStatusPage(id: only, close: { dismiss() })
                } else {
                    list
                }
            }
            .navigationDestination(for: String.self) { GetStatusPage(id: $0, close: { dismiss() }) }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        app.shelves.clearFinished()
                        dismiss()
                    }
                    .accessibilityIdentifier("getstatus.done")
                }
            }
        }
        .onAppear { app.shelves.watching = true }
        .onDisappear { app.shelves.watching = false }
        .onChange(of: app.shelves.gets.isEmpty) { _, empty in if empty { dismiss() } }
        .closesByEscape()
        .accessibilityIdentifier("getstatus")
    }

    private var list: some View {
        List {
            ForEach(GetLogic.ordered(app.shelves.gets)) { request in
                NavigationLink(value: request.id) {
                    GetRowLabel(request: request).padding(.vertical, 4)
                }
                .swipeActions {
                    if GetLogic.cancellable(request), GetLogic.open(request) {
                        Button("Cancel", role: .destructive) { Task { await app.shelves.cancel(request.id) } }
                    } else if !GetLogic.open(request) {
                        Button("Remove", role: .destructive) { app.shelves.clearFinished(request.id) }
                    }
                }
                .accessibilityIdentifier("get.list.\(request.title)")
            }
        }
        .navigationTitle("Getting Books")
        .navigationBarTitleDisplayMode(.inline)
        .themedBackground()
    }
}

/// One request's page: where it has got to, following it as it changes.
struct GetStatusPage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    /// Changes when the book is searched for again: that is a new request.
    @State var id: String
    let close: () -> Void
    @State private var confirm: GetCandidate?
    @State private var error: BookShelves.GetError?
    @State private var picking = false
    @State private var searching = false

    var body: some View {
        if let request = app.shelves.request(id) {
            List {
                GetProgressSection(request: request, chosen: $confirm,
                                   download: { c in Task { picking = true; error = await app.shelves.pick(c, for: id); picking = false } },
                                   retry: { Task { await searchAgain(request) } }, open: { open(request) },
                                   picking: picking || searching)
                if let error { Section { Text(error.message).foregroundStyle(.orange) } }
            }
            .navigationTitle(request.title)
            .navigationBarTitleDisplayMode(.inline)
            .themedBackground()
        } else {
            Color.clear.onAppear { dismiss() } // cancelled: back to the list, or closed
        }
    }

    private func searchAgain(_ r: GetRequest) async {
        guard !searching else { return }
        searching = true
        let (found, problem) = await app.shelves.search(title: r.title, author: r.author, hardcoverId: r.hardcoverId)
        if let found { id = found.id }
        error = problem
        searching = false
    }

    private func open(_ r: GetRequest) {
        guard let book = r.publicationId else { return }
        Task {
            guard let found = (try? await app.api.publication(book)) ?? app.publications.first(where: { $0.id == book }) else { return }
            app.shelves.clearFinished(r.id)
            close()
            app.open(book: found)
        }
    }
}
