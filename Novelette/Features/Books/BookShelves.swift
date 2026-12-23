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
    /// The newest "Get it" request still open (searching, waiting for a pick, or on its way), or just finished.
    private(set) var active: GetRequest?
    /// Pick by Mood state, kept here so closing and reopening the sheet preserves the mood and polling.
    let mood: MoodPickSession
    /// Search Inside Books state across the library.
    let find: BookFindSession
    /// Bumped whenever what the shelves show changes, for the Library header to resize.
    private(set) var revision = 0
    // Observed: the shelves filter on them, so "Not Interested" takes a pick off straight away.
    private var dismissedBooks: Set<String>
    private var dismissedDiscover: Set<Int>
    @ObservationIgnored private var loadedAt: Date?
    @ObservationIgnored private var poller: Task<Void, Never>?
    /// The Get sheet is open: its status is checked often; otherwise now and then.
    @ObservationIgnored var watching = false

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
        self.find = BookFindSession(publicationId: nil, api: api)
        let saved = store.read(Saved.self, key: "shelves")
        next = saved?.next ?? []
        discover = saved?.discover ?? []
        dismissedBooks = Set(saved?.dismissedBooks ?? [])
        dismissedDiscover = Set(saved?.dismissedDiscover ?? [])
    }

    /// What the shelves show now: ranked, without what was turned down or isn't in the library.
    var nextShown: [BookRecommendation] {
        ShelfLogic.next(next, dismissed: dismissedBooks, inLibrary: Set(app?.publications.map(\.id) ?? []))
    }
    var discoverShown: [DiscoverBook] { ShelfLogic.discover(discover, dismissed: dismissedDiscover) }
    var hasBooks: Bool { !(app?.publications.isEmpty ?? true) }
    var isEmpty: Bool { nextShown.isEmpty && discoverShown.isEmpty && active == nil && !hasBooks }
    /// The books being read, the last one read first: the shelf's first row, as Apple Books'
    /// Home opens on Continue. Not the AI's: shown with the AI tools off too.
    var continueShown: [Publication] { ShelfLogic.reading(app?.publications ?? []) }

    func book(_ id: String) -> Publication? { app?.publications.first { $0.id == id } }

    /// Recommendations change overnight: fetched at most every ten minutes unless pulled.
    func load(force: Bool = false) async {
        guard api.credentials.isComplete, app?.ai.enabled != false else { return }
        if !force, let loadedAt, Date().timeIntervalSince(loadedAt) < 600 { await refreshActive(); return }
        let api = self.api
        async let n = try? api.nextBooks()
        async let d = try? api.discoverBooks()
        let (fetchedNext, fetchedDiscover) = await (n, d)
        if let fetchedNext { next = fetchedNext }
        if let fetchedDiscover { discover = fetchedDiscover }
        if fetchedNext != nil || fetchedDiscover != nil { loadedAt = Date() }
        save()
        await refreshActive()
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

    func dismiss(discover id: Int) {
        dismissedDiscover.insert(id)
        save()
        revision += 1
        Task { try? await api.dismissRecommendation(hardcoverId: id) }
    }

    // MARK: Get it

    /// The open request, picked up again after a relaunch or from another device.
    func refreshActive() async {
        guard let list = try? await api.getRequests(activeOnly: true) else { return }
        let open = list.filter(GetLogic.open).sorted { ($0.updatedAt ?? "") > ($1.updatedAt ?? "") }.first
        if let open { set(open) } else if let active, GetLogic.open(active) {
            // It finished meanwhile: one look tells how.
            if let latest = try? await api.getRequest(active.id) { set(latest) }
        }
    }

    enum GetError: Equatable {
        case busy, rateLimited, notConfigured, unreachable, failed(String)
        var message: String {
            switch self {
            case .busy: return "Another book is on its way. Get one at a time."
            case .rateLimited: return "Too many searches this hour. Try again later."
            case .notConfigured: return "Get it isn't set up on your server."
            case .unreachable: return "Can't reach the server."
            case .failed(let m): return m
            }
        }
    }

    /// Searches for copies; nothing is downloaded until the reader picks one.
    func search(_ book: DiscoverBook) async -> GetError? {
        if let active, GetLogic.inFlight(active), active.hardcoverId != book.hardcoverId { return .busy }
        do {
            set(try await api.getSearch(title: book.title, author: book.author, hardcoverId: book.hardcoverId))
            return nil
        } catch { return Self.classify(error) }
    }

    func pick(_ candidate: GetCandidate) async -> GetError? {
        guard let active else { return nil }
        do {
            set(try await api.getPick(active.id, candidate: candidate.id))
            return nil
        } catch APIError.status(409) {
            return .busy
        } catch { return Self.classify(error) }
    }

    func cancel() async {
        guard let active, GetLogic.cancellable(active) else { return }
        try? await api.getCancel(active.id)
        self.active = nil
        revision += 1
        poller?.cancel()
    }

    /// The finished request is acknowledged (opened, or closed after a failure).
    func clearFinished() {
        guard let active, !GetLogic.open(active) else { return }
        self.active = nil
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
        let wasOpen = active.map(GetLogic.open) ?? false
        active = request
        revision += 1
        if GetLogic.phase(request) == .available, wasOpen {
            // The book has arrived: the Books shelf shows it.
            Task { await app?.loadPublications(force: true) }
        }
        if GetLogic.open(request) { startPolling() } else { poller?.cancel() }
    }

    /// No live feed: the status is asked for every few seconds while the sheet is open, every
    /// half minute otherwise, until the request is finished.
    private func startPolling() {
        guard poller == nil || poller?.isCancelled == true else { return }
        poller = Task { [weak self] in
            while !Task.isCancelled {
                let wait: UInt64 = (self?.watching ?? false) ? 3 : 30
                try? await Task.sleep(nanoseconds: wait * 1_000_000_000)
                guard let self, !Task.isCancelled, let current = self.active, GetLogic.open(current) else { break }
                if let latest = try? await self.api.getRequest(current.id), latest != current { self.set(latest) }
            }
            self?.poller = nil
        }
    }

    func reset() {
        next = []; discover = []; active = nil
        dismissedBooks = []; dismissedDiscover = []
        loadedAt = nil
        poller?.cancel()
        mood.reset()
        find.clear()
        revision += 1
    }
}

// MARK: Layout

/// Fixed sizes, so the Library's header row (UIKit) can make room before SwiftUI lays the shelves out.
enum ShelfLayout {
    static func coverWidth(pad: Bool) -> CGFloat { pad ? 120 : 96 }
    static let titleRow: CGFloat = 46
    static let textBlock: CGFloat = 62
    static let gap: CGFloat = 22
    static let activeRow: CGFloat = 76
    static let toolsRow: CGFloat = 40

    static func shelfHeight(pad: Bool) -> CGFloat { titleRow + coverWidth(pad: pad) * 1.5 + 8 + textBlock }

    /// The whole block's height: Continue, then (with the AI tools on) the Get row, the discovery
    /// tools row (when there are books), and each AI shelf that has books, or 0 for none.
    @MainActor
    static func height(_ shelves: BookShelves, ai: Bool, pad: Bool) -> CGFloat {
        var parts: [CGFloat] = []
        if !shelves.continueShown.isEmpty { parts.append(shelfHeight(pad: pad)) }
        if ai, shelves.active != nil { parts.append(activeRow) }
        if ai, shelves.hasBooks { parts.append(toolsRow) }
        if ai, !shelves.nextShown.isEmpty { parts.append(shelfHeight(pad: pad)) }
        if ai, !shelves.discoverShown.isEmpty { parts.append(shelfHeight(pad: pad)) }
        guard !parts.isEmpty else { return 0 }
        return parts.reduce(0, +) + gap * CGFloat(parts.count - 1) + 12 + 14
    }
}

// MARK: Views

struct BookShelvesView: View {
    @Environment(AppModel.self) private var app
    let openBook: (Publication) -> Void
    /// The book's sheet and the request's status are presented by the Library screen, not from
    /// these shelves: their hosting view moves between header rows whenever the header changes
    /// height, and a sheet presented from it went blank grey (Cancel on Choose a Copy did it).
    let openDiscover: (DiscoverBook) -> Void
    let openActive: () -> Void
    /// You Might Like in full, with its filters (See All).
    let openDiscoverAll: () -> Void

    private enum Tool: String, Identifiable {
        case mood, search, year
        var id: String { rawValue }
    }
    @State private var fallbackTool: Tool?

    var body: some View {
        let shelves = app.shelves
        let pad = app.isPad
        let ai = app.ai.enabled
        VStack(alignment: .leading, spacing: ShelfLayout.gap) {
            if !shelves.continueShown.isEmpty {
                shelf("Continue Reading", byAI: false, model: nil, id: "shelf.continue") {
                    ForEach(shelves.continueShown, id: \.id) { book in
                        ShelfCover(title: book.title, author: book.author, cover: book.cover,
                                   subtitle: ShelfLogic.progressLabel(book), pad: pad)
                            .readerZoomSource(ShelfLogic.continueZoomSource(book.id))
                            // Straight back into the book, as Books' Continue does; its page from the menu.
                            .onTapGesture { app.open(book: book, from: ShelfLogic.continueZoomSource(book.id)) }
                            .contextMenu {
                                Button { app.open(book: book) } label: { Label("Continue Reading", systemImage: "book") }
                                Button { openBook(book) } label: { Label("Book Details", systemImage: "info.circle") }
                            }
                            .accessibilityIdentifier("shelf.continue.\(book.id)")
                    }
                }
            }
            if ai, let active = shelves.active {
                ActiveGetRow(request: active) { openActive() }
                    .frame(height: ShelfLayout.activeRow)
                    .padding(.horizontal, ShelfMetrics.margin)
            }
            if ai, shelves.hasBooks {
                toolsRow
            }
            if ai, !shelves.nextShown.isEmpty {
                shelf("Next from Your Library", byAI: true, model: shelves.nextShown.first?.model, id: "shelf.next") {
                    ForEach(shelves.nextShown, id: \.publicationId) { rec in
                        let book = shelves.book(rec.publicationId)
                        ShelfCover(title: book?.title ?? rec.title ?? "", author: book?.author ?? rec.author,
                                   cover: book?.cover ?? rec.cover, subtitle: rec.reason?.capitalizedFirst, pad: pad)
                            .onTapGesture { if let book { openBook(book) } }
                            .contextMenu {
                                if let book {
                                    Button { app.open(book: book) } label: { Label("Read", systemImage: "book") }
                                }
                                Button { withAnimation { shelves.dismiss(book: rec.publicationId) } } label: {
                                    Label("Not Interested", systemImage: "hand.thumbsdown")
                                }
                            }
                            .accessibilityIdentifier("shelf.next.\(rec.publicationId)")
                    }
                }
            }
            if ai, !shelves.discoverShown.isEmpty {
                shelf("You Might Like", byAI: true, model: shelves.discoverShown.first?.model, id: "shelf.discover", seeAll: openDiscoverAll) {
                    ForEach(shelves.discoverShown, id: \.hardcoverId) { book in
                        ShelfCover(title: book.title, author: book.author, cover: book.cover,
                                   subtitle: ShelfLogic.discoverSubtitle(book), pad: pad)
                            .onTapGesture { openDiscover(book) }
                            .contextMenu {
                                Button { openDiscover(book) } label: { Label("Get", systemImage: "arrow.down.circle") }
                                Button { withAnimation { shelves.dismiss(discover: book.hardcoverId) } } label: {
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
            case .mood:
                MoodPickSheet(openBook: openBook)
            case .search:
                BookFindView(session: app.shelves.find) { result in
                    openFindResult(result)
                }
            case .year:
                YearInBooksSheet(openBook: openBook)
            }
        }
    }

    private var toolsRow: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                toolButton("Pick by Mood", icon: "wand.and.stars", id: "shelf.tools.mood") {
                    presentTool(.mood)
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
        // The Library header gives the shelves a fixed height and clips: text may not outgrow it.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .frame(height: ShelfLayout.toolsRow)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shelf.tools")
    }

    private func toolButton(_ title: String, icon: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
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
            case .mood:
                nav.presentSheet(MoodPickSheet(openBook: openBook), detents: [.large()])
            case .search:
                nav.presentSheet(BookFindView(session: app.shelves.find) { result in
                    openFindResult(result)
                }, detents: [.large()])
            case .year:
                nav.presentSheet(YearInBooksSheet(openBook: openBook), detents: [.large()])
            }
        } else {
            fallbackTool = tool
        }
    }

    private func openFindResult(_ result: BookFindResult) {
        guard let id = result.publicationId else { return }
        if let book = app.publications.first(where: { $0.id == id }) {
            app.open(book: book, at: result.locator)
            return
        }
        Task {
            guard let book = try? await app.api.publication(id) else { return }
            app.open(book: book, at: result.locator)
        }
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
                            Text(title).font(.title3.weight(.bold))
                            Image(systemName: "chevron.forward").font(.subheadline.weight(.bold)).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(title), See All")
                    .accessibilityIdentifier("\(id).all")
                } else {
                    Text(title).font(.title3.weight(.bold))
                }
                if byAI {
                    Text(RecapLogic.modelName(model).map { "Picked by AI · \($0)" } ?? "Picked by AI")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(height: ShelfLayout.titleRow - 8, alignment: .bottomLeading)
            .padding(.horizontal, ShelfMetrics.margin)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) { content() }
                    .padding(.horizontal, ShelfMetrics.margin)
            }
            .scrollIndicators(.hidden)
        }
        .frame(height: ShelfLayout.shelfHeight(pad: app.isPad), alignment: .top)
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

/// The book on its way, above the shelves: what it is and where it has got to.
struct ActiveGetRow: View {
    let request: GetRequest
    let open: () -> Void

    var body: some View {
        Button(action: open) {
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
                    Text(request.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(GetLogic.headline(request)).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .frame(maxHeight: .infinity)
            // Not interactive, for the menus that open over it (see toolButton).
            .glassSurface(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("get.active")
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
    @State private var searching = false
    @State private var error: BookShelves.GetError?
    @State private var confirm: GetCandidate?
    @State private var picking = false
    @State private var synopsisOpen = false

    /// The request for this book, once Get has been tapped.
    private var request: GetRequest? {
        guard let active = app.shelves.active else { return nil }
        if let id = active.hardcoverId { return id == book.hardcoverId ? active : nil }
        return active.title.caseInsensitiveCompare(book.title) == .orderedSame ? active : nil
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            List {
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
                        Text(reason.capitalizedFirst).font(.body)
                    } header: {
                        Text("Why You Might Like It")
                    } footer: {
                        Text(RecapLogic.modelName(book.model).map { "Picked by AI · \($0) from your Hardcover reading" } ?? "Picked by AI")
                    }
                }
                if let tags = book.tags, !tags.isEmpty {
                    Section("Tags") { Text(tags.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary) }
                }
                if let url = book.url.flatMap(URL.init(string:)) {
                    Section { Link(destination: url) { Label("View on Hardcover", systemImage: "safari") } }
                }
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
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button(role: .destructive) {
                            app.shelves.dismiss(discover: book.hardcoverId)
                            dismiss()
                        } label: { Label("Not Interested", systemImage: "hand.thumbsdown") }
                    } label: { Image(systemName: "ellipsis") }
                    .accessibilityIdentifier("getsheet.more")
                }
            }
        }
        .presentationDetents([.large])
        .onAppear { app.shelves.watching = true }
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
            getButton.padding(.top, 4)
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
        let busy = app.shelves.active.map { GetLogic.inFlight($0) && request == nil } ?? false
        if request == nil || request.map({ [.cancelled].contains(GetLogic.phase($0)) }) == true {
            Button { Task { await search() } } label: {
                Group {
                    if searching { ProgressView() } else { Text("Get") }
                }
                .frame(minWidth: 140).padding(.vertical, 4)
            }
            .glassProminentButton()
            .disabled(searching || busy)
            .accessibilityIdentifier("getsheet.get")
            if busy {
                Text(BookShelves.GetError.busy.message).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func search() async {
        searching = true
        error = await app.shelves.search(book)
        searching = false
    }

    private func pick(_ candidate: GetCandidate) async {
        picking = true
        error = await app.shelves.pick(candidate)
        picking = false
    }

    private func openArrived() {
        guard let id = request?.publicationId else { return }
        Task {
            guard let found = (try? await app.api.publication(id)) ?? app.publications.first(where: { $0.id == id }) else { return }
            app.shelves.clearFinished()
            dismiss()
            app.open(book: found)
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
                Button(role: .destructive) { Task { await app.shelves.cancel() } } label: { Text("Cancel") }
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
            Text("Goes to your seedbox, then into Books.").font(.footnote).foregroundStyle(.secondary)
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

/// The request on its own, from the row above the shelves.
/// The open request's status, following it as it changes (presented by UIKit, which does not
/// rebuild its content as a SwiftUI sheet would); closes itself once nothing is open.
struct ActiveGetSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let active = app.shelves.active {
            GetStatusSheet(request: active)
        } else {
            Color.clear.onAppear { dismiss() }
        }
    }
}

struct GetStatusSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let request: GetRequest
    @State private var confirm: GetCandidate?
    @State private var error: BookShelves.GetError?
    @State private var picking = false

    var body: some View {
        let current = app.shelves.active ?? request
        NavigationStack {
            List {
                GetProgressSection(request: current, chosen: $confirm,
                                   download: { c in Task { picking = true; error = await app.shelves.pick(c); picking = false } },
                                   retry: {}, open: { open(current) }, picking: picking)
                if let error { Section { Text(error.message).foregroundStyle(.orange) } }
            }
            .navigationTitle(current.title)
            .navigationBarTitleDisplayMode(.inline)
            .themedBackground()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if !GetLogic.open(current) { app.shelves.clearFinished() }
                        dismiss()
                    }
                    .accessibilityIdentifier("getstatus.done")
                }
            }
        }
        .onAppear { app.shelves.watching = true }
        .onDisappear { app.shelves.watching = false }
        .accessibilityIdentifier("getstatus")
    }

    private func open(_ r: GetRequest) {
        guard let id = r.publicationId else { return }
        Task {
            guard let found = (try? await app.api.publication(id)) ?? app.publications.first(where: { $0.id == id }) else { return }
            app.shelves.clearFinished()
            dismiss()
            app.open(book: found)
        }
    }
}
