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
    @AppStorage("library.sort") private var sort = Sort.recent
    @AppStorage("library.filter.unread") private var unreadOnly = false
    @AppStorage("library.filter.status") private var statusFilter = StatusFilter.any
    @AppStorage("library.filter.source") private var sourceFilter = ""
    @State private var query = ""
    @State private var selecting = false
    @State private var selected: Set<String> = []
    @State private var categoryTarget: CategoryTarget?
    @State private var migrateTarget: LibraryNovel?
    @State private var confirmBulkRemove = false
    @State private var notice: String?

    /// `nil` category id means "Uncategorized".
    static let uncategorized = -1

    enum StatusFilter: String, CaseIterable { case any = "Any", completed = "Completed", ongoing = "Ongoing" }
    enum CategoryTarget: Identifiable {
        case novel(LibraryNovel), bulk([String])
        var id: String { switch self { case .novel(let n): return n.id; case .bulk(let ids): return ids.joined(separator: ",") } }
    }

    enum Shelf: String, CaseIterable { case novels = "Novels", books = "Books" }
    enum Sort: String, CaseIterable, Identifiable {
        case recent = "Recently read", updated = "Latest chapter", unread = "Unread", title = "Title", added = "Date added"
        var id: String { rawValue }
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: app.gridColumns >= 4 ? 84 : (app.gridColumns == 3 ? 100 : 150), maximum: 190), spacing: 14, alignment: .top)]
    }

    private var novels: [LibraryNovel] {
        var list = app.library
        if let category {
            list = list.filter { category == Self.uncategorized ? ($0.categoryIds ?? []).isEmpty : $0.categoryIds?.contains(category) == true }
        }
        if unreadOnly { list = list.filter { ($0.unreadCount ?? 0) > 0 } }
        switch statusFilter {
        case .any: break
        case .completed: list = list.filter { $0.status?.lowercased() == "completed" }
        case .ongoing: list = list.filter { $0.status?.lowercased() != "completed" }
        }
        if !sourceFilter.isEmpty { list = list.filter { $0.source == sourceFilter } }
        if !query.isEmpty { list = list.filter { $0.title.localizedCaseInsensitiveContains(query) } }
        switch sort {
        case .recent: list.sort { ($0.lastReadAt ?? "") > ($1.lastReadAt ?? "") }
        case .updated: list.sort { ($0.latestChapterAt ?? $0.lastUpdated ?? "") > ($1.latestChapterAt ?? $1.lastUpdated ?? "") }
        case .unread: list.sort { ($0.unreadCount ?? 0) > ($1.unreadCount ?? 0) }
        case .title: list.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .added: list.sort { ($0.addedAt ?? "") > ($1.addedAt ?? "") }
        }
        return list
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
                    BooksShelf(query: query)
                } else {
                    novelGrid
                }
            }
            .navigationTitle("Library")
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
        (unreadOnly ? 1 : 0) + (statusFilter == .any ? 0 : 1) + (sourceFilter.isEmpty ? 0 : 1)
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
                    Toggle("Unread Only", isOn: $unreadOnly)
                    Picker("Status", selection: $statusFilter) {
                        ForEach(StatusFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Source", selection: $sourceFilter) {
                        Text("Any Source").tag("")
                        ForEach(Array(Set(app.library.map(\.source))).sorted(), id: \.self) { Text($0).tag($0) }
                    }
                    if activeFilters > 0 {
                        Button("Clear Filters", role: .destructive) { unreadOnly = false; statusFilter = .any; sourceFilter = "" }
                    }
                } label: {
                    Image(systemName: activeFilters > 0 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .accessibilityIdentifier("library.filter")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Picker("Sort", selection: $sort) {
                    ForEach(Sort.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Grid", selection: Binding(get: { app.gridColumns }, set: { app.gridColumns = $0 })) {
                    Text("Large covers").tag(2)
                    Text("Medium covers").tag(3)
                    Text("Small covers").tag(4)
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down.circle")
            }
            .accessibilityIdentifier("library.sort")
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
                                Text(c.name).foregroundStyle(.primary)
                                Spacer()
                                if chosen.contains(c.id) { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                                else if removing.contains(c.id) { Image(systemName: "minus").foregroundStyle(.red) }
                            }
                        }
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
