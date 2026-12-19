import SwiftUI
import UIKit

enum Route: Hashable {
    case novel(id: String, title: String)
    case source(SourceInfo)
    case genre(String)
    case book(Publication)
    case downloads
    case connection
}

struct NovelCard: View {
    let title: String
    let cover: String?
    var nsfw = false
    var mode: NsfwCoverMode? = nil
    var badge: Int? = nil
    var subtitle: String? = nil
    @AppStorage("app.color.novelTitle") private var titleHex = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay { CoverImage(url: cover, title: title, nsfw: nsfw, mode: mode) }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .coverShadow(radius: 5)
                .overlay(alignment: .topTrailing) {
                    if let badge, badge > 0 {
                        Text(badge > 99 ? "99+" : "\(badge)")
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(Color.accentColor, in: Capsule())
                            .padding(5)
                    }
                }
            Text(title)
                .font(.footnote.weight(.medium))
                .foregroundStyle(titleHex.isEmpty ? Color.primary : Color(hex: titleHex))
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
            if let subtitle {
                Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .contentShape(Rectangle())
    }
}

struct LibraryView: View {
    @Environment(AppModel.self) private var app
    @State private var path = NavigationPath()
    /// True while the bars are tucked away during a scroll down the shelf.
    @State private var headerHidden = false
    /// Where the shelf picker ends on screen while shown: how far it goes up to leave.
    @State private var headerBottom: CGFloat = 200
    /// Whether the search field is active; the bars stay put while the reader is typing.
    @State private var searchPresented = false

    private func scrolled(_ move: CoverGridScroll) {
        let hide = move == .down && !selecting && query.isEmpty && !searchPresented
        // The title bar and the shelf picker slide up together on one curve (NavigationBarSlide).
        if hide != headerHidden { withAnimation(NavigationBarSlide.animation) { headerHidden = hide } }
    }

    private func showHeader() {
        if headerHidden { withAnimation(NavigationBarSlide.animation) { headerHidden = false } }
    }

    /// Brings the bars back with no slide, for the moment before a push, a tab change or an empty screen.
    private func showHeaderNow() {
        guard headerHidden else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { headerHidden = false }
    }

    /// Kept between launches: the Library opens on the shelf it was left on.
    @AppStorage("library.shelf") private var shelf = Shelf.novels
    @State private var category: Int? = nil
    @AppStorage("library.sort.v2") private var sort = Sort.latest
    @AppStorage("library.sort.oldestFirst") private var oldestFirst = false
    @AppStorage("library.filter.updates") private var updateFilter = UpdateFilter.all
    @AppStorage("library.filter.status") private var statusFilter = StatusFilter.any
    @AppStorage("library.filter.source") private var sourceFilter = ""
    @AppStorage("library.filter.sourceExclude") private var sourceExclude = false
    /// Category id (or `uncategorized`) to include (+1) or exclude (-1), as JSON.
    @AppStorage("library.filter.categories") private var categoryFilterJSON = "{}"
    @AppStorage("books.sort") private var bookSort = BooksShelf.Sort.lastRead
    @AppStorage("books.view") private var bookView = BooksShelf.ViewAs.books
    @AppStorage("books.filter.source") private var bookSource = ""
    @State private var bookSources: [String] = []
    @State private var query = ""
    @State private var selecting = false
    @State private var selected: Set<String> = []
    @State private var categoryTarget: CategoryTarget?
    @State private var migrateTarget: LibraryNovel?
    @State private var confirmBulkRemove = false
    /// The novel a long-press "Remove from Library" is waiting on a confirmation for.
    @State private var removeTarget: LibraryNovel?
    @State private var notice: String?
    /// Counts finished bulk actions, to key the success haptic on.
    @State private var bulkDone = 0

    /// `nil` category id means "Uncategorized".
    static let uncategorized = -1

    enum StatusFilter: String, CaseIterable { case any = "Any", completed = "Completed", ongoing = "Not Completed" }
    enum UpdateFilter: String, CaseIterable { case all = "All", updates = "Has Unread", caughtUp = "Caught Up" }

    private var categoryFilters: [Int: Int] {
        get { (try? JSONDecoder().decode([Int: Int].self, from: Data(categoryFilterJSON.utf8))) ?? [:] }
        nonmutating set { categoryFilterJSON = String(decoding: (try? JSONEncoder().encode(newValue)) ?? Data("{}".utf8), as: UTF8.self) }
    }

    private func cycleCategoryFilter(_ id: Int) {
        var f = categoryFilters
        switch f[id] { case nil: f[id] = 1; case 1: f[id] = -1; default: f[id] = nil }
        categoryFilters = f
    }

    private func matchesCategoryFilters(_ novel: LibraryNovel) -> Bool {
        let ids = Set(novel.categoryIds ?? [])
        for (key, state) in categoryFilters {
            let matches = key == Self.uncategorized ? ids.isEmpty : ids.contains(key)
            if (state == 1 && !matches) || (state == -1 && matches) { return false }
        }
        return true
    }
    enum CategoryTarget: Identifiable {
        case novel(LibraryNovel), bulk([String])
        var id: String { switch self { case .novel(let n): return n.id; case .bulk(let ids): return ids.joined(separator: ",") } }
    }

    enum Shelf: String, CaseIterable { case novels = "Novels", books = "Books" }
    enum Sort: String, CaseIterable, Identifiable {
        case latest = "Latest Chapter", lastRead = "Last Read", added = "Date Added", updated = "Updated",
             unread = "Unread Count", title = "Title", source = "Source"
        var id: String { rawValue }
    }


    /// The visible novels, rebuilt only when an input changes. Recomputing (and re-parsing
    /// dates) on every redraw made switching shelves and scrolling stutter on big libraries.
    @State private var novels: [LibraryNovel] = []
    /// The grid's contents, rebuilt only when something it shows changes, never on a shelf switch.
    @State private var gridSections: [CoverGridSection] = []
    private struct GridKey: Equatable {
        var novels: [LibraryNovel]; var selecting: Bool; var selected: Set<String>; var downloads: Int; var blur: Bool
    }
    private var gridKey: GridKey {
        GridKey(novels: novels, selecting: selecting, selected: selected, downloads: app.downloads.revision, blur: app.blurNsfwCovers)
    }

    private struct ListKey: Equatable {
        var library: [LibraryNovel]; var category: Int?; var update: UpdateFilter; var status: StatusFilter
        var source: String; var sourceExclude: Bool; var categoryFilters: String; var query: String
        var sort: Sort; var oldestFirst: Bool
    }

    private var listKey: ListKey {
        ListKey(library: app.library, category: category, update: updateFilter, status: statusFilter, source: sourceFilter,
                sourceExclude: sourceExclude, categoryFilters: categoryFilterJSON, query: query, sort: sort, oldestFirst: oldestFirst)
    }

    private func computeNovels() -> [LibraryNovel] {
        var list = app.library
        if let category {
            list = list.filter { category == Self.uncategorized ? ($0.categoryIds ?? []).isEmpty : $0.categoryIds?.contains(category) == true }
        }
        switch updateFilter {
        case .all: break
        case .updates: list = list.filter { ($0.unreadCount ?? 0) > 0 }
        case .caughtUp: list = list.filter { ($0.unreadCount ?? 0) == 0 }
        }
        let filters = categoryFilters
        if !filters.isEmpty {
            list = list.filter { novel in
                let ids = Set(novel.categoryIds ?? [])
                for (key, state) in filters {
                    let matches = key == Self.uncategorized ? ids.isEmpty : ids.contains(key)
                    if (state == 1 && !matches) || (state == -1 && matches) { return false }
                }
                return true
            }
        }
        switch statusFilter {
        case .any: break
        case .completed: list = list.filter { $0.status?.lowercased() == "completed" }
        case .ongoing: list = list.filter { $0.status?.lowercased() != "completed" }
        }
        if !sourceFilter.isEmpty { list = list.filter { ($0.source == sourceFilter) != sourceExclude } }
        if !query.isEmpty { list = list.filter { $0.title.localizedCaseInsensitiveContains(query) } }
        // Each novel's sort key is computed once, not inside every comparison.
        func stamp(_ s: String?) -> Double { WireDate.parse(s)?.timeIntervalSince1970 ?? -.infinity }
        let keyed: [(novel: LibraryNovel, key: Double)]
        switch sort {
        case .latest: keyed = list.map { ($0, stamp($0.latestChapterAt ?? $0.lastUpdated)) }
        case .lastRead: keyed = list.map { ($0, stamp($0.lastReadAt)) }
        case .added: keyed = list.map { ($0, stamp($0.addedAt)) }
        case .updated: keyed = list.map { ($0, stamp($0.lastUpdated)) }
        case .unread: keyed = list.map { ($0, Double($0.unreadCount ?? 0)) }
        case .title, .source: keyed = list.map { ($0, 0) }
        }
        switch sort {
        case .title:
            list = keyed.map(\.novel).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .source:
            list = keyed.map(\.novel).sorted { ($0.source, $0.title) < ($1.source, $1.title) }
        default:
            // Every sort reads "newest first" by default; the direction flips it.
            list = keyed.sorted { $0.key != $1.key ? $0.key > $1.key : $0.novel.title < $1.novel.title }.map(\.novel)
        }
        return oldestFirst ? list.reversed() : list
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if !app.credentials.isComplete {
                    ContentUnavailableView {
                        Label("Connect to your server", systemImage: "server.rack")
                    } description: {
                        Text("Add the server address and API key to see your library.")
                    } actions: {
                        NavigationLink("Open Connection Settings", value: Route.connection)
                            .glassProminentButton()
                            .accessibilityIdentifier("library.connect")
                    }
                } else {
                    // Both shelves stay alive, as in Apple's apps: switching only changes which
                    // one is visible, so nothing is rebuilt, re-fetched or re-decoded.
                    ZStack {
                        novelGrid
                            .opacity(shelf == .novels ? 1 : 0)
                            .allowsHitTesting(shelf == .novels)
                            .accessibilityHidden(shelf != .novels)
                        BooksShelf(query: query, sort: bookSort, view: bookView, reversed: oldestFirst, source: bookSource,
                                   reportSources: { bookSources = $0 }, open: { path.append(Route.book($0)) },
                                   onScroll: scrolled)
                            .opacity(shelf == .books ? 1 : 0)
                            .allowsHitTesting(shelf == .books)
                            .accessibilityHidden(shelf != .books)
                    }
                    // A sideways swipe moves between the shelves, in the order the picker shows them.
                    // Always attached (adding and removing it would rebuild both shelves); ignored while selecting.
                    .shelfSwipes { forward in
                        guard !selecting else { return }
                        let next: Shelf = forward ? .books : .novels
                        if shelf != next { withAnimation(.easeInOut(duration: 0.2)) { shelf = next } }
                    }
                }
            }
            .onChange(of: listKey, initial: true) { _, _ in
                PerfProbe.shared.begin("library.update")
                novels = PerfProbe.shared.measure("library.compute") { computeNovels() }
                // With nothing to scroll (empty, no match, error) the bars could never come back.
                if novels.isEmpty { showHeader() }
                // Selected novels that a search, filter or category hid are no longer selected.
                if !selected.isEmpty {
                    let kept = selected.intersection(Set(novels.map(\.id)))
                    if kept.count != selected.count { selected = kept }
                }
                DispatchQueue.main.async { PerfProbe.shared.end("library.update") }
            }
            .onChange(of: gridKey, initial: true) { _, _ in
                gridSections = [CoverGridSection(title: "", items: buildGridItems())]
            }
            .onChange(of: shelf) { _, new in
                // Selecting belongs to the novels shelf; leaving it ends the selection.
                if new != .novels && selecting { selecting = false; selected = [] }
                let key = "shelf.\(new == .novels ? "novels" : "books")"
                PerfProbe.shared.begin(key)
                DispatchQueue.main.async { PerfProbe.shared.end(key) }
            }
            .navigationTitle(libraryTitle)
            .toolbarTitleMenu { categoryMenu }
            .themedBackground()
            // Inline: the large title collapsed into a blank band under the shelf header.
            .navigationBarTitleDisplayMode(.inline)
            // Pinned: a collapsible search drawer above the shelf bar made pull-to-refresh
            // collapse and re-expand the whole header while the spinner ran.
            .searchable(text: $query, isPresented: $searchPresented, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search")
            .toolbar { toolbar }
            .topBar {
                if app.credentials.isComplete {
                    // Moved, never removed: taking it out changes the safe area, and the shelf
                    // under it jumped by the header's height in one frame.
                    header
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { bottom in
                            if !headerHidden { headerBottom = bottom }
                        }
                        .offset(y: headerHidden ? -headerBottom : 0)
                        .opacity(headerHidden ? 0 : 1)
                        .allowsHitTesting(!headerHidden)
                        .accessibilityHidden(headerHidden)
                }
            }
            // Scrolling down the shelf tucks the bars away (title, search, shelf picker, chips),
            // as Safari does; scrolling back up or reaching the top brings them back. They move
            // by transform only, with the layout left as it is, so the shelf stays still under the
            // reader's finger while the header slides off it.
            .background { NavigationBarSlide(hidden: headerHidden) }
            .onChange(of: shelf) { _, _ in showHeader() }
            .onChange(of: selecting) { _, _ in showHeader() }
            .sensoryFeedback(.success, trigger: bulkDone)
            .onChange(of: query) { _, _ in showHeader() }
            .onChange(of: searchPresented) { _, _ in showHeader() }
            .onAppear { showHeaderNow() }
            // Leaving the tab puts the bar back, so coming back finds it in place instead of sliding in.
            .onDisappear { showHeaderNow() }
            // Opening something shows the bar first, so the pushed screen has its own.
            .onChange(of: path.count) { old, new in if new > old { showHeaderNow() } }
            .navigationDestination(for: Route.self) { route in destination(route) }
            // Selecting swaps the tab bar for a toolbar of actions, as in Photos and Files.
            .toolbar(selecting ? .hidden : .automatic, for: .tabBar)
            .toolbar {
                if selecting {
                    ToolbarItemGroup(placement: .bottomBar) { bulkBar }
                }
            }
            .sheet(item: $categoryTarget) { target in CategoryPicker(target: target) }
            .sheet(item: $migrateTarget) { novel in
                MigrateSheet(novelId: novel.id, title: novel.title) { target in
                    migrateTarget = nil
                    Task { await app.loadLibrary() }
                    showHeaderNow()
                    path.append(Route.novel(id: target, title: ""))
                }
            }
            .confirmationDialog("Remove this novel from your Library?",
                                isPresented: Binding(get: { removeTarget != nil }, set: { if !$0 { removeTarget = nil } }),
                                titleVisibility: .visible, presenting: removeTarget) { novel in
                Button("Remove", role: .destructive) {
                    app.library.removeAll { $0.id == novel.id }
                    Task { try? await app.api.removeFromLibrary(novel.id) }
                }
            } message: { novel in Text("\(novel.title) will be removed. Reading history and device downloads are kept.") }
            .alert(notice ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) { Button("OK") {} }
        }
        .onChange(of: app.openNovelFromPush) { _, id in
            guard let id else { return }
            showHeaderNow()
            path.append(Route.novel(id: id, title: app.inLibrary(id)?.title ?? ""))
            app.openNovelFromPush = nil
        }
    }

    private var header: some View {
        VStack(spacing: 8) {
            Picker("Shelf", selection: $shelf) {
                ForEach(Shelf.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("library.shelf")
            if app.showingCachedLibrary {
                Label("Offline — showing your saved library", systemImage: "icloud.slash")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, ShelfMetrics.margin)
        .padding(.bottom, 8)
    }

    /// Categories as a menu on the title, as Files, Photos and Reminders switch what a
    /// screen shows: one control in the navigation bar rather than a row of chips under it.
    @ViewBuilder private var categoryMenu: some View {
        if shelf == .novels && !app.categories.isEmpty {
            Picker("Category", selection: $category) {
                Label("All Novels", systemImage: "books.vertical").tag(Int?.none)
                ForEach(app.categories) { c in
                    Label(c.name, systemImage: "folder").tag(Int?.some(c.id))
                }
                let loose = app.library.filter { ($0.categoryIds ?? []).isEmpty }.count
                if loose > 0 {
                    Label("Uncategorized · \(loose)", systemImage: "tray").tag(Int?.some(Self.uncategorized))
                }
            }
        }
    }

    /// The title names the category on show, so the menu's choice is visible without opening it.
    private var libraryTitle: String {
        guard shelf == .novels, let category else { return "Library" }
        if category == Self.uncategorized { return "Uncategorized" }
        return app.categories.first { $0.id == category }?.name ?? "Library"
    }

    @ViewBuilder private var novelGrid: some View {
        if !app.libraryLoaded && app.library.isEmpty {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if app.library.isEmpty {
            refreshableState { ContentUnavailableView {
                Label(app.libraryError == nil ? "Your library is empty" : "Couldn't load your library", systemImage: "books.vertical")
            } description: {
                Text(app.libraryError ?? "Find something in Browse and add it to your library.")
            } actions: {
                if app.libraryError != nil { Button("Try Again") { Task { await app.loadLibrary() } } }
            } }
        } else if novels.isEmpty, !query.isEmpty || activeFilters > 0 || category != nil {
            // Library has novels, but the search, filters or category hide them all. (Asking for one
            // of those also keeps this from flashing before the first list is worked out.)
            if query.isEmpty {
                refreshableState { ContentUnavailableView {
                    Label("No Matches", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text(category != nil && activeFilters == 0 ? "No novels in this category." : "No novels match the current filters.")
                } actions: {
                    if activeFilters > 0 { Button("Clear Filters") { clearFilters() } }
                    if category != nil { Button("Show All Novels") { category = nil } }
                } }
            } else {
                refreshableState { ContentUnavailableView.search(text: query) }
            }
        } else {
            CoverGrid(sections: gridSections, columns: app.gridColumnCount, api: app.api,
                      onTap: { id in
                          if selecting { toggle(id) }
                          else if let novel = app.inLibrary(id) {
                              app.prepareNovel(id)
                              showHeaderNow()
                              path.append(Route.novel(id: id, title: novel.title))
                          }
                      },
                      menu: { id in app.inLibrary(id).map(menu(for:)) },
                      onRefresh: { await app.loadLibrary() },
                      titleColor: titleHex.isEmpty ? nil : UIColor(Color(hex: titleHex)),
                      onScroll: scrolled,
                      onSetSelected: selecting ? { id, on in
                          if !on { selected.remove(id) } else if selected.count < 500 { selected.insert(id) }
                      } : nil,
                      headerHidden: headerHidden)
        }
    }

    @AppStorage("app.color.novelTitle") private var titleHex = ""

    /// An empty-state screen that still pulls to refresh, as a list would.
    private func refreshableState<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView { content().containerRelativeFrame(.vertical) }
            .scrollBounceBehavior(.always)
            .refreshable { await app.loadLibrary() }
    }

    private func buildGridItems() -> [CoverGridItem] {
        let downloaded = Set(app.store.downloadIndex().values.map(\.novelId))
        return novels.map { novel in
            let blurred: Bool = {
                switch novel.nsfwCoverMode {
                case .blur: return true
                case .show: return false
                default: return (novel.nsfwCover ?? false) && app.blurNsfwCovers
                }
            }()
            return CoverGridItem(id: novel.id, title: novel.title, status: nil, cover: novel.cover, blurred: blurred,
                                 badge: novel.unreadCount, offline: downloaded.contains(novel.id),
                                 selecting: selecting, selected: selected.contains(novel.id),
                                 accessibilityId: "library.novel.\(novel.id)")
        }
    }

    /// The novel's long-press menu, as a native context menu.
    private func menu(for novel: LibraryNovel) -> UIMenu {
        var top: [UIMenuElement] = []
        if let resume = app.progress[novel.id]?.resumeChapterId {
            top.append(UIAction(title: "Continue Reading", image: UIImage(systemName: "book")) { _ in
                app.read(novel: novel.id, title: novel.title, chapter: resume)
            })
        }
        top.append(UIMenu(title: "Mark All", image: UIImage(systemName: "checkmark.circle"), children: [
            UIAction(title: "Read", image: UIImage(systemName: "checkmark.circle")) { _ in bulk(.init(action: "mark-read", novelIds: [novel.id])) },
            UIAction(title: "Unread", image: UIImage(systemName: "circle")) { _ in bulk(.init(action: "mark-unread", novelIds: [novel.id])) },
        ]))
        let count = (novel.categoryIds ?? []).count
        let settings: [UIMenuElement] = [
            UIAction(title: count == 0 ? "Categories" : "Categories · \(count)", image: UIImage(systemName: "folder")) { _ in categoryTarget = .novel(novel) },
            UIAction(title: novel.notifyNewChapters ? "Stop Notifying on New Chapters" : "Notify on New Chapters",
                     image: UIImage(systemName: novel.notifyNewChapters ? "bell.slash" : "bell")) { _ in
                let on = !novel.notifyNewChapters
                app.updateLibraryNovel(novel.id) { $0.notifyNewChapters = on }
                Task { try? await app.api.setNotify(novel.id, on) }
            },
            UIAction(title: novel.autoDownloadNewChapters ? "Stop Downloading New Chapters" : "Auto-Download New Chapters",
                     image: UIImage(systemName: novel.autoDownloadNewChapters ? "arrow.down.circle.fill" : "arrow.down.circle")) { _ in
                let on = !novel.autoDownloadNewChapters
                app.updateLibraryNovel(novel.id) { $0.autoDownloadNewChapters = on }
                Task { try? await app.api.setAutoDownload(novel.id, on) }
            },
        ]
        let actions: [UIMenuElement] = [
            UIAction(title: "Refresh", image: UIImage(systemName: "arrow.clockwise")) { _ in
                Task {
                    do {
                        try await app.api.refreshNovel(novel.id)
                        notice = "Refresh queued for \(novel.title)."
                    } catch { notice = error.localizedDescription }
                }
            },
            UIAction(title: "Migrate Source", image: UIImage(systemName: "arrow.left.arrow.right")) { _ in migrateTarget = novel },
        ]
        var downloads: [UIMenuElement] = [UIMenu(title: "Download", image: UIImage(systemName: "arrow.down.circle"), children: [
            UIAction(title: "All Chapters", image: UIImage(systemName: "arrow.down.circle")) { _ in download(novel, unreadOnly: false) },
            UIAction(title: "Unread Chapters", image: UIImage(systemName: "circle")) { _ in download(novel, unreadOnly: true) },
        ])]
        if app.store.downloadIndex().values.contains(where: { $0.novelId == novel.id }) {
            downloads.append(UIAction(title: "Delete All Downloads", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in app.downloads.deleteNovel(novel.id) })
        }
        let remove = UIAction(title: "Remove from Library", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
            removeTarget = novel
        }
        return UIMenu(children: [
            UIMenu(options: .displayInline, children: top),
            UIMenu(options: .displayInline, children: settings),
            UIMenu(options: .displayInline, children: actions),
            UIMenu(options: .displayInline, children: downloads),
            UIMenu(options: .displayInline, children: [remove]),
        ])
    }


    private func toggle(_ id: String) {
        if selected.contains(id) { selected.remove(id) }
        else if selected.count < 500 { selected.insert(id) }
        else { notice = "The server accepts up to 500 novels in one bulk action." }
    }

    /// Device downloads need the chapter list, which the Library feed does not carry.
    private func download(_ novel: LibraryNovel, unreadOnly: Bool) {
        Task {
            do {
                let chapters = try await app.api.chapters(novel.id).sorted { $0.number < $1.number }
                app.downloads.enqueue(unreadOnly ? chapters.filter { !$0.isRead } : chapters, novelTitle: novel.title)
            } catch { notice = error.localizedDescription }
        }
    }

    private func bulk(_ request: LibraryBulkRequest) {
        Task {
            do {
                let result = try await app.api.bulk(request)
                await app.loadLibrary()
                let failed = result.failed ?? []
                if failed.isEmpty {
                    bulkDone += 1
                    if selecting { withAnimation { selecting = false; selected = [] } }
                    if request.action == "download" || request.action == "refresh" {
                        notice = "Queued on the server for \(result.applied ?? request.novelIds.count) \(request.novelIds.count == 1 ? "novel" : "novels")."
                    }
                } else {
                    selected = Set(failed.map(\.novelId))
                    notice = "\(failed.count) could not be updated: \(failed.first?.error ?? "")"
                }
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    private var bulkBar: some View {
        let ids = Array(selected)
        let picked = app.library.filter { selected.contains($0.id) }
        // Items for the bottom toolbar, which takes the tab bar's place while selecting.
        return Group {
            // Compared against what is visible; the server takes at most 500 at once.
            let allPicked = !novels.isEmpty && novels.prefix(500).allSatisfy { selected.contains($0.id) }
            Button(allPicked ? "None" : "All") {
                selected = allPicked ? [] : Set(novels.prefix(500).map(\.id))
            }
            .accessibilityIdentifier("library.bulk.all")
            Spacer()
            Text("\(selected.count) selected").font(.subheadline).foregroundStyle(.secondary)
                .accessibilityIdentifier("library.bulk.count")
            Spacer()
            Menu {
                Section {
                    Button { bulk(.init(action: "mark-read", novelIds: ids)) } label: { Label("Mark Read", systemImage: "checkmark.circle") }
                    Button { bulk(.init(action: "mark-unread", novelIds: ids)) } label: { Label("Mark Unread", systemImage: "circle") }
                }
                Section {
                    Button { categoryTarget = .bulk(ids) } label: { Label("Edit Categories", systemImage: "folder") }
                    // Each switch is offered only where it would change something. Labels
                    // stay short: this menu is narrow and longer ones wrap mid-word.
                    let notifyOff = picked.filter { !$0.notifyNewChapters }.count
                    let notifyOn = picked.count - notifyOff
                    let autoOff = picked.filter { !$0.autoDownloadNewChapters }.count
                    let autoOn = picked.count - autoOff
                    if notifyOff > 0 {
                        Button { bulk(.init(action: "notify", novelIds: ids, enabled: true)) } label: {
                            Label("Notifications On", systemImage: "bell")
                        }
                    }
                    if notifyOn > 0 {
                        Button { bulk(.init(action: "notify", novelIds: ids, enabled: false)) } label: {
                            Label("Notifications Off", systemImage: "bell.slash")
                        }
                    }
                    if autoOff > 0 {
                        Button { bulk(.init(action: "autodownload", novelIds: ids, enabled: true)) } label: {
                            Label("Auto-Download On", systemImage: "arrow.down.circle")
                        }
                    }
                    if autoOn > 0 {
                        Button { bulk(.init(action: "autodownload", novelIds: ids, enabled: false)) } label: {
                            Label("Auto-Download Off", systemImage: "arrow.down.circle.dotted")
                        }
                    }
                }
                Menu {
                    Button("Next 10 Chapters") { bulk(.init(action: "download", novelIds: ids, mode: "next_N", count: 10)) }
                    Button("Next 25 Chapters") { bulk(.init(action: "download", novelIds: ids, mode: "next_N", count: 25)) }
                    Button("All Unread Chapters") { bulk(.init(action: "download", novelIds: ids, mode: "all_unread")) }
                    Button("All Chapters") { bulk(.init(action: "download", novelIds: ids, mode: "all")) }
                } label: { Label("Cache on Server", systemImage: "externaldrive") }
                Button { bulk(.init(action: "refresh", novelIds: ids)) } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                Button(role: .destructive) { confirmBulkRemove = true } label: { Label("Remove from Library", systemImage: "trash") }
            } label: {
                Label("Actions", systemImage: "ellipsis.circle")
            }
            .disabled(selected.isEmpty)
            .accessibilityIdentifier("library.bulk.actions")
            // Anchored to the actions button, so on iPad it points at it instead of floating mid-screen.
            .confirmationDialog("Remove \(selected.count) \(selected.count == 1 ? "novel" : "novels") from your Library?", isPresented: $confirmBulkRemove, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { bulk(.init(action: "remove", novelIds: Array(selected))) }
            } message: { Text("Reading history and device downloads are kept.") }
        }
    }

    private func clearFilters() {
        updateFilter = .all; statusFilter = .any; sourceFilter = ""; sourceExclude = false; categoryFilterJSON = "{}"
    }

    private var activeFilters: Int {
        (updateFilter == .all ? 0 : 1) + (statusFilter == .any ? 0 : 1) + (sourceFilter.isEmpty ? 0 : 1) + categoryFilters.count
    }

    private func filterLabel(_ name: String, _ state: Int?) -> some View {
        Label(name, systemImage: state == 1 ? "checkmark" : state == -1 ? "xmark" : "circle.dotted")
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if shelf == .novels, app.credentials.isComplete {
            ToolbarItem(placement: .topBarLeading) {
                Button(selecting ? "Done" : "Select") {
                    withAnimation { selecting.toggle(); selected = [] }
                }
                .accessibilityIdentifier("library.select")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Chapters", selection: $updateFilter) {
                        ForEach(UpdateFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                    Picker("Status", selection: $statusFilter) {
                        ForEach(StatusFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                    Menu {
                        Picker("Source", selection: $sourceFilter) {
                            Text("Any Source").tag("")
                            ForEach(Array(Set(app.library.map(\.source))).sorted(), id: \.self) { Text($0).tag($0) }
                        }
                        .pickerStyle(.inline)
                        Toggle("Exclude This Source", isOn: $sourceExclude).disabled(sourceFilter.isEmpty)
                    } label: { Label(sourceFilter.isEmpty ? "Source" : (sourceExclude ? "Not \(sourceFilter)" : sourceFilter), systemImage: "globe") }
                    Menu {
                        Button { cycleCategoryFilter(Self.uncategorized) } label: { filterLabel("Uncategorized", categoryFilters[Self.uncategorized]) }
                        ForEach(app.categories) { c in
                            Button { cycleCategoryFilter(c.id) } label: { filterLabel(c.name, categoryFilters[c.id]) }
                        }
                    } label: { Label("Categories", systemImage: "folder") }
                    if activeFilters > 0 {
                        Button("Clear Filters", role: .destructive) {
                            clearFilters()
                        }
                    }
                } label: {
                    Image(systemName: activeFilters > 0 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .accessibilityIdentifier("library.filter")
            }
        }
        if app.credentials.isComplete {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                if shelf == .novels {
                    Picker("Sort", selection: $sort) {
                        ForEach(Sort.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                } else {
                    Picker("Sort", selection: $bookSort) {
                        ForEach(BooksShelf.Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                    Picker("View As", selection: $bookView) {
                        ForEach(BooksShelf.ViewAs.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                    Picker("Source", selection: $bookSource) {
                        Text("Any Source").tag("")
                        ForEach(bookSources, id: \.self) { Text($0).tag($0) }
                    }
                    .pickerStyle(.inline)
                }
                Picker("Direction", selection: $oldestFirst) {
                    Text("Newest First").tag(false)
                    Text("Oldest First").tag(true)
                }
                .pickerStyle(.inline)
                Picker("Grid", selection: Binding(get: { app.gridDensity }, set: { app.gridDensity = $0 })) {
                    ForEach(AppModel.GridDensity.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Image(systemName: "arrow.up.arrow.down.circle")
            }
            .accessibilityIdentifier("library.sort")
        }
        }
    }

    @ViewBuilder private func destination(_ route: Route) -> some View {
        routeDestination(route)
    }
}

@ViewBuilder
func routeDestination(_ route: Route) -> some View {
    switch route {
    case .novel(let id, let title): NovelDetailView(novelId: id, initialTitle: title)
    case .source(let source): SourceListingView(source: source)
    case .genre(let genre): GenreView(genre: genre)
    case .book(let book): BookDetailView(book: book)
    case .downloads: DownloadsView()
    case .connection: ConnectionSettingsView()
    }
}

/// Category membership for one novel (replace) or many (add/remove without replacing).
struct CategoryPicker: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let target: LibraryView.CategoryTarget
    @State private var chosen: Set<Int> = []
    @State private var removing: Set<Int> = []
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(app.categories) { c in
                        Button { cycle(c.id) } label: {
                            HStack {
                                Text(c.name).foregroundStyle(Color.primary)
                                Spacer()
                                if chosen.contains(c.id) { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                                else if removing.contains(c.id) { Image(systemName: "minus").foregroundStyle(.red) }
                            }
                            // The whole row is the target, not just the name.
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(chosen.contains(c.id) ? .isSelected : [])
                        .accessibilityIdentifier("categories.pick.\(c.name)")
                    }
                } footer: {
                    if case .bulk = target { Text("Checked categories are added, minus marks are removed, and the rest are left as they are.") }
                }
                Section {
                    HStack {
                        TextField("New category", text: $newName)
                            .onSubmit { addCategory() }
                        // Borderless, or the whole List row becomes one tap target.
                        Button("Add") { addCategory() }
                            .buttonStyle(.borderless)
                    }
                }
            }
            .navigationTitle("Categories")
            .themedBackground()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.accessibilityIdentifier("categories.save")
                }
            }
            .onAppear {
                if case .novel(let novel) = target { chosen = Set(novel.categoryIds ?? []) }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func addCategory() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        newName = ""
        Task {
            if let made = try? await app.api.createCategory(String(name.prefix(60))) {
                app.categories.append(made)
                chosen.insert(made.id)
            }
        }
    }

    private func cycle(_ id: Int) {
        switch target {
        case .novel:
            if chosen.contains(id) { chosen.remove(id) } else { chosen.insert(id) }
        case .bulk:
            if chosen.contains(id) { chosen.remove(id); removing.insert(id) }
            else if removing.contains(id) { removing.remove(id) }
            else { chosen.insert(id) }
        }
    }

    private func save() {
        switch target {
        case .novel(let novel):
            let ids = Array(chosen).sorted()
            app.updateLibraryNovel(novel.id) { $0.categoryIds = ids }
            Task { try? await app.api.setCategories(novel.id, ids); await app.loadLibrary() }
        case .bulk(let ids):
            let request = LibraryBulkRequest(action: "categories", novelIds: ids,
                                             addCategoryIds: Array(chosen), removeCategoryIds: Array(removing))
            Task { _ = try? await app.api.bulk(request); await app.loadLibrary() }
        }
        dismiss()
    }
}

/// One margin for everything on the shelf, matching the navigation bar's search field and buttons.
enum ShelfMetrics { static let margin: CGFloat = 20 }



/// Left and right swipes over a shelf. UIKit swipe recognisers, so they run alongside the
/// grid's own scrolling instead of competing with it (a SwiftUI drag over the grid would).
@available(iOS 18, *)
private struct ShelfSwipe: UIGestureRecognizerRepresentable {
    let direction: UISwipeGestureRecognizer.Direction
    let action: () -> Void

    func makeUIGestureRecognizer(context: Context) -> UISwipeGestureRecognizer {
        let swipe = UISwipeGestureRecognizer()
        swipe.direction = direction
        swipe.delegate = context.coordinator
        return swipe
    }

    func handleUIGestureRecognizerAction(_ recognizer: UISwipeGestureRecognizer, context: Context) {
        if recognizer.state == .ended { action() }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

private extension View {
    /// `change(true)` on a leftward swipe (on to the next shelf), `change(false)` on a rightward one.
    @ViewBuilder func shelfSwipes(change: @escaping (Bool) -> Void) -> some View {
        if #available(iOS 18, *) {
            gesture(ShelfSwipe(direction: .left) { change(true) })
                .gesture(ShelfSwipe(direction: .right) { change(false) })
        } else {
            self
        }
    }
}

/// Slides the navigation bar (title, search) up off the screen and back, for the screen it sits
/// in only. It moves by transform: hiding the bar for real changes the safe area, which moved
/// everything under it in a single frame. A screen pushed on top gets the bar back in place.
struct NavigationBarSlide: UIViewRepresentable {
    let hidden: Bool

    static let duration = 0.3
    /// The same curve and time for SwiftUI content that moves with the bar.
    static let animation = Animation.easeInOut(duration: duration)

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.wantsHidden = hidden
        // A change made without animation (before a push, on leaving the tab) moves the bar the same way.
        probe.sync(animated: !context.transaction.disablesAnimations)
    }

    final class Probe: UIView {
        var wantsHidden = false
        private weak var movedBar: UINavigationBar?
        private var lastWidth: CGFloat = 0

        /// A new width (rotation, an iPad split resize) can change the bar's height, so the
        /// shift is worked out again once the new layout is in. Only the width: the height
        /// changes as the bar itself moves, and putting the bar back on that held it in place.
        override func layoutSubviews() {
            super.layoutSubviews()
            defer { lastWidth = bounds.width }
            guard bounds.width != lastWidth, lastWidth > 0, movedBar != nil else { return }
            DispatchQueue.main.async { [weak self] in self?.sync(animated: false) }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { restore() } else { sync(animated: false) }
        }

        /// The view controller this screen is, as the navigation controller holds it.
        private func page() -> UIViewController? {
            var responder: UIResponder? = self
            while let next = responder?.next {
                if let vc = next as? UIViewController {
                    var page = vc
                    while let parent = page.parent, !(parent is UINavigationController) { page = parent }
                    return page.parent is UINavigationController ? page : nil
                }
                responder = next
            }
            return nil
        }

        private func restore() {
            guard let bar = movedBar else { return }
            movedBar = nil
            bar.layer.removeAllAnimations()
            bar.transform = .identity
            bar.alpha = 1
        }

        func sync(animated: Bool) {
            guard let page = page(), let nav = page.navigationController else { return }
            let bar = nav.navigationBar
            // Another screen on top keeps its bar where it belongs.
            guard nav.topViewController === page, wantsHidden else {
                if movedBar != nil {
                    if animated && nav.topViewController === page {
                        UIView.animate(withDuration: NavigationBarSlide.duration, delay: 0,
                                       options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction]) {
                            bar.transform = .identity
                            bar.alpha = 1
                        }
                        movedBar = nil
                    } else { restore() }
                }
                return
            }
            // From center and bounds: the frame already includes the transform once it is applied.
            let shift = -(bar.center.y + bar.bounds.height / 2)
            guard movedBar == nil || bar.transform.ty != shift else { return }
            movedBar = bar
            let move = {
                bar.transform = CGAffineTransform(translationX: 0, y: shift)
                bar.alpha = 0
            }
            if animated {
                UIView.animate(withDuration: NavigationBarSlide.duration, delay: 0,
                               options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction], animations: move)
            } else { move() }
        }
    }
}
