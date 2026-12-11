import SwiftUI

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
                .shadow(color: .black.opacity(0.12), radius: 3, y: 2)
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
    @State private var shelf = Shelf.novels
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
    @State private var notice: String?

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

    private var columns: [GridItem] {
        app.gridItems
    }

    /// The visible novels, rebuilt only when an input changes. Recomputing (and re-parsing
    /// dates) on every redraw made switching shelves and scrolling stutter on big libraries.
    @State private var novels: [LibraryNovel] = []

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
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("library.connect")
                    }
                } else if shelf == .books {
                    BooksShelf(query: query, sort: bookSort, view: bookView, reversed: oldestFirst, source: bookSource) { bookSources = $0 }
                } else {
                    novelGrid
                }
            }
            .onChange(of: listKey, initial: true) { _, _ in
                PerfProbe.shared.begin("library.update")
                novels = PerfProbe.shared.measure("library.compute") { computeNovels() }
                DispatchQueue.main.async { PerfProbe.shared.end("library.update") }
            }
            .onChange(of: shelf) { _, new in PerfProbe.shared.begin("shelf.\(new == .novels ? "novels" : "books")") }
            .navigationTitle("Library")
            .themedBackground()
            // Inline: the large title collapsed into a blank band under the shelf header.
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: shelf == .novels ? "Filter library" : "Filter books")
            .toolbar { toolbar }
            .safeAreaInset(edge: .top, spacing: 0) {
                if app.credentials.isComplete { header }
            }
            .navigationDestination(for: Route.self) { route in destination(route) }
            .refreshable { await app.loadLibrary() }
            .safeAreaInset(edge: .bottom) { if selecting { bulkBar } }
            .sheet(item: $categoryTarget) { target in CategoryPicker(target: target) }
            .sheet(item: $migrateTarget) { novel in
                MigrateSheet(novelId: novel.id, title: novel.title) { target in
                    migrateTarget = nil
                    Task { await app.loadLibrary() }
                    path.append(Route.novel(id: target, title: ""))
                }
            }
            .confirmationDialog("Remove \(selected.count) \(selected.count == 1 ? "novel" : "novels") from your Library?", isPresented: $confirmBulkRemove, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { bulk(.init(action: "remove", novelIds: Array(selected))) }
            } message: { Text("Reading history and device downloads are kept.") }
            .alert(notice ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) { Button("OK") {} }
        }
        .onChange(of: app.openNovelFromPush) { _, id in
            guard let id else { return }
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
            if shelf == .novels, !app.categories.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        chip("All", selected: category == nil) { category = nil }
                        ForEach(app.categories) { c in
                            chip(c.name, selected: category == c.id) { category = c.id }
                        }
                        let loose = app.library.filter { ($0.categoryIds ?? []).isEmpty }.count
                        if loose > 0 {
                            chip("Uncategorized · \(loose)", selected: category == Self.uncategorized, id: "Uncategorized") { category = Self.uncategorized }
                        }
                    }
                }
            }
            if app.showingCachedLibrary {
                Label("Offline — showing your saved library", systemImage: "icloud.slash")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 8)
        .background(.bar)
    }

    private func chip(_ text: String, selected: Bool, id: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(selected ? Color.accentColor.opacity(0.18) : Color(.secondarySystemFill), in: Capsule())
                .foregroundStyle(selected ? Color.accentColor : .primary)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("library.category.\(id ?? text)")
    }

    @ViewBuilder private var novelGrid: some View {
        if !app.libraryLoaded && app.library.isEmpty {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if app.library.isEmpty {
            ContentUnavailableView {
                Label(app.libraryError == nil ? "Your library is empty" : "Couldn't load your library", systemImage: "books.vertical")
            } description: {
                Text(app.libraryError ?? "Find something in Browse and add it to your library.")
            } actions: {
                if app.libraryError != nil { Button("Try Again") { Task { await app.loadLibrary() } } }
            }
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(novels) { novel in
                        Group {
                            if selecting {
                                Button { toggle(novel.id) } label: { card(novel) }
                                    .overlay(alignment: .topLeading) {
                                        Image(systemName: selected.contains(novel.id) ? "checkmark.circle.fill" : "circle")
                                            .font(.title2).symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, selected.contains(novel.id) ? Color.accentColor : .black.opacity(0.35))
                                            .padding(6)
                                    }
                            } else {
                                NavigationLink(value: Route.novel(id: novel.id, title: novel.title)) { card(novel) }
                                    .contextMenu { contextMenu(for: novel) }
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("library.novel.\(novel.id)")
                        .onAppear {
                            guard novel.id == novels.first?.id else { return }
                            // Settled: the first cell is up and the main thread has finished the pass.
                            DispatchQueue.main.async { PerfProbe.shared.end("shelf.novels") }
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.top, 10)
                .padding(.bottom, 24)
            }
        }
    }

    private func card(_ novel: LibraryNovel) -> some View {
        NovelCard(title: novel.title, cover: novel.cover, nsfw: novel.nsfwCover ?? false,
                  mode: novel.nsfwCoverMode, badge: novel.unreadCount)
            .opacity(selecting && !selected.contains(novel.id) ? 0.75 : 1)
    }

    private func toggle(_ id: String) {
        if selected.contains(id) { selected.remove(id) }
        else if selected.count < 500 { selected.insert(id) }
        else { notice = "The server accepts up to 500 novels in one bulk action." }
    }

    @ViewBuilder private func contextMenu(for novel: LibraryNovel) -> some View {
        if let resume = app.progress[novel.id]?.resumeChapterId {
            Button {
                app.read(novel: novel.id, title: novel.title, chapter: resume)
            } label: { Label("Continue Reading", systemImage: "book") }
        }
        Menu {
            Button { bulk(.init(action: "mark-read", novelIds: [novel.id])) } label: { Label("Read", systemImage: "checkmark.circle") }
            Button { bulk(.init(action: "mark-unread", novelIds: [novel.id])) } label: { Label("Unread", systemImage: "circle") }
        } label: { Label("Mark All", systemImage: "checkmark.circle") }
        Section {
            Button { categoryTarget = .novel(novel) } label: {
                Label((novel.categoryIds ?? []).isEmpty ? "Categories" : "Categories · \(novel.categoryIds!.count)", systemImage: "folder")
            }
            Button {
                let on = !novel.notifyNewChapters
                app.updateLibraryNovel(novel.id) { $0.notifyNewChapters = on }
                Task { try? await app.api.setNotify(novel.id, on) }
            } label: {
                Label(novel.notifyNewChapters ? "Stop Notifying on New Chapters" : "Notify on New Chapters",
                      systemImage: novel.notifyNewChapters ? "bell.slash" : "bell")
            }
            Button {
                let on = !novel.autoDownloadNewChapters
                app.updateLibraryNovel(novel.id) { $0.autoDownloadNewChapters = on }
                Task { try? await app.api.setAutoDownload(novel.id, on) }
            } label: {
                Label(novel.autoDownloadNewChapters ? "Stop Downloading New Chapters" : "Auto-Download New Chapters",
                      systemImage: novel.autoDownloadNewChapters ? "arrow.down.circle.fill" : "arrow.down.circle")
            }
        }
        Section {
            Button { Task { try? await app.api.refreshNovel(novel.id); notice = "Refresh queued for \(novel.title)." } } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            Button { migrateTarget = novel } label: { Label("Migrate Source", systemImage: "arrow.left.arrow.right") }
        }
        Menu {
            Button { download(novel, unreadOnly: false) } label: { Label("All Chapters", systemImage: "arrow.down.circle") }
            Button { download(novel, unreadOnly: true) } label: { Label("Unread Chapters", systemImage: "circle") }
        } label: { Label("Download", systemImage: "arrow.down.circle") }
        if app.store.downloadIndex().values.contains(where: { $0.novelId == novel.id }) {
            Button(role: .destructive) { app.downloads.deleteNovel(novel.id) } label: { Label("Delete All Downloads", systemImage: "trash") }
        }
        Button(role: .destructive) {
            app.library.removeAll { $0.id == novel.id }
            Task { try? await app.api.removeFromLibrary(novel.id) }
        } label: { Label("Remove from Library", systemImage: "trash") }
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
        return HStack(spacing: 20) {
            Button(selected.count == novels.count ? "None" : "All") {
                selected = selected.count == novels.count ? [] : Set(novels.prefix(500).map(\.id))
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
                    Button { bulk(.init(action: "notify", novelIds: ids, enabled: true)) } label: {
                        Label("Notifications On · \(picked.filter { !$0.notifyNewChapters }.count)", systemImage: "bell")
                    }
                    Button { bulk(.init(action: "notify", novelIds: ids, enabled: false)) } label: {
                        Label("Notifications Off · \(picked.filter(\.notifyNewChapters).count)", systemImage: "bell.slash")
                    }
                    Button { bulk(.init(action: "autodownload", novelIds: ids, enabled: true)) } label: {
                        Label("Auto-Download On · \(picked.filter { !$0.autoDownloadNewChapters }.count)", systemImage: "arrow.down.circle")
                    }
                    Button { bulk(.init(action: "autodownload", novelIds: ids, enabled: false)) } label: {
                        Label("Auto-Download Off · \(picked.filter(\.autoDownloadNewChapters).count)", systemImage: "arrow.down.circle.dotted")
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
                Image(systemName: "ellipsis.circle").font(.title2)
            }
            .disabled(selected.isEmpty)
            .accessibilityIdentifier("library.bulk.actions")
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.bar)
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
                            updateFilter = .all; statusFilter = .any; sourceFilter = ""; sourceExclude = false; categoryFilterJSON = "{}"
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
                        Button("Add") {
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
