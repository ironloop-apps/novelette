import SwiftUI

enum Route: Hashable {
    case novel(id: String, title: String)
    case source(SourceInfo)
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
    @State private var query = ""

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
        if let category { list = list.filter { $0.categoryIds?.contains(category) == true } }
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

    private func chip(_ text: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(selected ? Color.accentColor.opacity(0.18) : Color(.secondarySystemFill), in: Capsule())
                .foregroundStyle(selected ? Color.accentColor : .primary)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("library.category.\(text)")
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
                        NavigationLink(value: Route.novel(id: novel.id, title: novel.title)) {
                            NovelCard(title: novel.title, cover: novel.cover, nsfw: novel.nsfwCover ?? false,
                                      mode: novel.nsfwCoverMode, badge: novel.unreadCount)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("library.novel.\(novel.id)")
                        .contextMenu { contextMenu(for: novel) }
                    }
                }
                .padding(.horizontal)
                .padding(.top, 10)
                .padding(.bottom, 24)
            }
        }
    }

    @ViewBuilder private func contextMenu(for novel: LibraryNovel) -> some View {
        if let resume = app.progress[novel.id]?.resumeChapterId {
            Button {
                app.read(novel: novel.id, title: novel.title, chapter: resume)
            } label: { Label("Continue Reading", systemImage: "book") }
        }
        Button {
            let on = !novel.notifyNewChapters
            app.updateLibraryNovel(novel.id) { $0.notifyNewChapters = on }
            Task { try? await app.api.setNotify(novel.id, on) }
        } label: {
            Label(novel.notifyNewChapters ? "Stop Notifications" : "Notify New Chapters",
                  systemImage: novel.notifyNewChapters ? "bell.slash" : "bell")
        }
        Button {
            Task { try? await app.api.refreshNovel(novel.id) }
        } label: { Label("Check for Updates", systemImage: "arrow.clockwise") }
        Button(role: .destructive) {
            app.library.removeAll { $0.id == novel.id }
            Task { try? await app.api.removeFromLibrary(novel.id) }
        } label: { Label("Remove from Library", systemImage: "trash") }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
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
    case .connection: ConnectionSettingsView()
    }
}
