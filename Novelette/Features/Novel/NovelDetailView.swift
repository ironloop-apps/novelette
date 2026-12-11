import SwiftUI

struct NovelDetailView: View {
    @Environment(AppModel.self) private var app
    let novelId: String
    let initialTitle: String

    @State private var novel: NovelDetail?
    @State private var chapters: [ChapterSummary] = []
    @State private var resume: ReadingProgress?
    @State private var error: String?
    @State private var loading = true
    @State private var fromCache = false
    @AppStorage("novel.newestFirst") private var newestFirst = true
    @AppStorage("novel.filter.read") private var readFilter = ReadFilter.any
    @AppStorage("novel.filter.download") private var downloadFilter = DownloadFilter.any
    @AppStorage("novel.filter.cache") private var cacheFilter = CacheFilter.any
    @State private var expanded = false
    @State private var busy = false
    @State private var confirmRemove = false
    @State private var selecting = false
    @State private var selected: Set<String> = []
    @State private var migrating = false
    @State private var showCover = false
    @State private var linked: [LinkedNovel] = []
    @State private var related: [NovelSummary] = []
    @State private var similar: [NovelSummary] = []
    @State private var notice: String?
    @AppStorage("novel.sort") private var sortMode = SortMode.number
    @AppStorage("novel.titles") private var titleMode = TitleMode.source

    // Three independent filters that combine, as in the old app.
    enum ReadFilter: String, CaseIterable { case any = "Any Read State", unread = "Unread", read = "Read" }
    enum DownloadFilter: String, CaseIterable { case any = "Any Download State", downloaded = "Downloaded", notDownloaded = "Not Downloaded" }
    enum CacheFilter: String, CaseIterable { case any = "Any Server Cache", cached = "Cached on Server", notCached = "Not Cached" }

    private var activeFilterCount: Int {
        (readFilter == .any ? 0 : 1) + (downloadFilter == .any ? 0 : 1) + (cacheFilter == .any ? 0 : 1)
    }
    enum SortMode: String, CaseIterable { case number = "Chapter Number", source = "Source Order", added = "Date Added" }
    enum TitleMode: String, CaseIterable { case source = "Source Title", number = "Chapter Number" }

    private var libraryEntry: LibraryNovel? { app.inLibrary(novelId) }
    private var title: String { novel?.title ?? libraryEntry?.title ?? initialTitle }

    /// The filtered, sorted list, rebuilt only when an input changes rather than on every redraw.
    @State private var shownChapters: [ChapterSummary] = []

    private struct ListKey: Equatable {
        var count: Int; var readCount: Int; var cachedCount: Int; var downloads: Int
        var read: ReadFilter; var download: DownloadFilter; var cache: CacheFilter; var sort: SortMode; var newestFirst: Bool
    }

    private var listKey: ListKey {
        ListKey(count: chapters.count, readCount: chapters.reduce(0) { $0 + ($1.isRead ? 1 : 0) },
                cachedCount: chapters.reduce(0) { $0 + ($1.cached == true ? 1 : 0) },
                downloads: downloadFilter == .any ? 0 : app.downloads.revision,
                read: readFilter, download: downloadFilter, cache: cacheFilter, sort: sortMode, newestFirst: newestFirst)
    }

    private func computeShown() -> [ChapterSummary] {
        var list = chapters
        switch readFilter {
        case .any: break
        case .unread: list = list.filter { !$0.isRead }
        case .read: list = list.filter(\.isRead)
        }
        switch downloadFilter {
        case .any: break
        case .downloaded: list = list.filter { app.downloads.isDownloaded($0.id) }
        case .notDownloaded: list = list.filter { !app.downloads.isDownloaded($0.id) }
        }
        switch cacheFilter {
        case .any: break
        case .cached: list = list.filter { $0.cached == true }
        case .notCached: list = list.filter { $0.cached != true }
        }
        switch sortMode {
        case .number: break
        case .source: list.sort { ($0.chapterIndex ?? Int($0.number)) < ($1.chapterIndex ?? Int($1.number)) }
        case .added: list.sort { ($0.discoveredAt ?? "", $0.number) < ($1.discoveredAt ?? "", $1.number) }
        }
        return newestFirst ? list.reversed() : list
    }

    /// Resume point: the server's, else the first unread chapter, else the first chapter.
    private var continueTarget: ChapterSummary? {
        if let id = resume?.resumeChapterId, let c = chapters.first(where: { $0.id == id }) { return c }
        return chapters.first { !$0.isRead } ?? chapters.first
    }

    var body: some View {
        // A lazy stack, not a List: List paid about 0.3 ms per row on every change, so a
        // 3,000-chapter novel froze for most of a second each time a filter was touched.
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                header
                if let error, novel == nil {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(error).foregroundStyle(.secondary)
                        Button("Try Again") { Task { await load() } }
                    }
                    .padding(.horizontal, 20).padding(.vertical, 8)
                }
                if novel != nil || !chapters.isEmpty {
                    Section {
                        ForEach(shownChapters) { chapter in
                            chapterRow(chapter)
                                .padding(.horizontal, 20).padding(.vertical, 10)
                            Divider().padding(.leading, 20)
                        }
                        if chapters.isEmpty && !loading {
                            Text(novel?.chaptersHydrated == false ? "The server is still fetching the chapter list. Pull to refresh in a moment." : "No chapters.")
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 20).padding(.vertical, 12)
                        }
                    } header: {
                        chapterHeader
                    }
                }
                if !linked.isEmpty || !related.isEmpty || !similar.isEmpty {
                    VStack(alignment: .leading, spacing: 16) {
                        if !linked.isEmpty {
                            shelf("On Other Sources", linked.map { ShelfItem(id: $0.id, title: $0.title, cover: $0.cover, subtitle: "\($0.source) · \($0.chapterCount ?? 0) ch.") })
                        }
                        if !related.isEmpty { shelf("Related", related.map { ShelfItem(id: $0.id, title: $0.title, cover: $0.cover, subtitle: $0.source) }) }
                        if !similar.isEmpty { shelf("You May Also Like", similar.map { ShelfItem(id: $0.id, title: $0.title, cover: $0.cover, subtitle: $0.source) }) }
                    }
                    .padding(.horizontal, 20).padding(.vertical, 16)
                }
            }
        }
        .onChange(of: listKey, initial: true) { _, _ in
            PerfProbe.shared.begin("chapters.update")
            shownChapters = PerfProbe.shared.measure("chapters.compute") { computeShown() }
            // Ends once the main thread is free again: the cost of SwiftUI applying the change.
            DispatchQueue.main.async { PerfProbe.shared.end("chapters.update") }
        }
        .safeAreaInset(edge: .bottom) { if selecting { selectionBar } }
        .sheet(isPresented: $migrating) {
            MigrateSheet(novelId: novelId, title: title) { target in
                migrating = false
                Task { await app.loadLibrary() }
                app.openNovelFromPush = target
            }
        }
        .fullScreenCover(isPresented: $showCover) { CoverPreview(url: novel?.cover ?? libraryEntry?.cover, title: title) }
        .alert(notice ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) { Button("OK") {} }
        .navigationTitle(title)
        .themedBackground()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .overlay { if loading && novel == nil && chapters.isEmpty { ProgressView() } }
        .task { await load() }
        .onChange(of: app.readerRequest) { _, now in
            // Coming back from the reader: pick up read marks and the new resume point.
            if now == nil { Task { await load() } }
        }
        .refreshable { await load(force: true) }
        .confirmationDialog("Remove \(title) from your library?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { Task { await toggleLibrary() } }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                Color.clear
                    .frame(width: 112, height: 168)
                    .overlay { CoverImage(url: novel?.cover ?? libraryEntry?.cover, title: title, nsfw: novel?.nsfwCover ?? false, mode: novel?.nsfwCoverMode) }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
                    .onTapGesture { showCover = true }
                    .accessibilityLabel("View cover image")
                    .accessibilityAddTraits(.isButton)
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.title3.weight(.bold)).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("novel.title")
                    if let author = novel?.author, !author.isEmpty {
                        Text(author).font(.subheadline).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 6) {
                        if let status = novel?.status, !status.isEmpty {
                            Text(status.capitalized)
                        }
                        if let source = novel?.source { Text("· \(source)") }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    Text("\(chapters.count) chapters").font(.caption).foregroundStyle(.secondary)
                    if fromCache {
                        Label("Saved copy", systemImage: "icloud.slash").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            HStack(spacing: 10) {
                Button {
                    if let target = continueTarget { app.read(novel: novelId, title: title, chapter: target.id) }
                } label: {
                    Label(readLabel, systemImage: "book.fill")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .disabled(continueTarget == nil)
                .accessibilityIdentifier("novel.read")

                Button {
                    if libraryEntry != nil { confirmRemove = true } else { Task { await toggleLibrary() } }
                } label: {
                    Image(systemName: libraryEntry != nil ? "bookmark.fill" : "bookmark")
                        .padding(.vertical, 4)
                        .frame(width: 32)
                }
                .buttonStyle(.bordered)
                .disabled(busy || novel == nil)
                .accessibilityLabel(libraryEntry != nil ? "Remove from Library" : "Add to Library")
                .accessibilityIdentifier("novel.library")
            }
            if let description = novel?.description, !description.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(DescriptionText.attributed(description))
                        .font(.subheadline)
                        .lineLimit(expanded ? nil : 5)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(expanded ? "Less" : "More") { withAnimation { expanded.toggle() } }
                        .font(.subheadline.weight(.semibold))
                }
            }
            if let tags = novel?.tags, !tags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(tags, id: \.self) { tag in
                            Text(tag).font(.caption)
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(Color(.secondarySystemFill), in: Capsule())
                        }
                    }
                }
            }
        }
        .padding()
    }

    private var readLabel: String {
        guard let target = continueTarget else { return "Read" }
        if chapters.allSatisfy({ !$0.isRead }) && resume?.resumeChapterId == nil { return "Start Reading" }
        return "Continue · Ch. \(target.number.chapterLabel)"
    }

    private var chapterHeader: some View {
        HStack {
            Text("Chapters").font(.headline)
            Spacer()
            Button(selecting ? "Done" : "Select") {
                withAnimation { selecting.toggle(); selected = [] }
            }
            .font(.subheadline)
            .accessibilityIdentifier("novel.select")
            Menu {
                Picker("Read", selection: $readFilter) {
                    ForEach(ReadFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
                Picker("Downloads", selection: $downloadFilter) {
                    ForEach(DownloadFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
                Picker("Server Cache", selection: $cacheFilter) {
                    ForEach(CacheFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
                if activeFilterCount > 0 {
                    Button("Clear Filters", role: .destructive) { readFilter = .any; downloadFilter = .any; cacheFilter = .any }
                }
                Picker("Sort By", selection: $sortMode) {
                    ForEach(SortMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
                Toggle("Newest first", isOn: $newestFirst)
                Picker("Titles", selection: $titleMode) {
                    ForEach(TitleMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Label(activeFilterCount == 0 ? "Filter" : "Filters · \(activeFilterCount)",
                      systemImage: activeFilterCount == 0 ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    .font(.subheadline)
            }
            .accessibilityIdentifier("novel.filter")
        }
        .textCase(nil)
        .font(.body)
        .padding(.vertical, 8)
        .padding(.horizontal, 20)
        // The header sticks while scrolling; without a background the rows show through it.
        .background(Color(.systemBackground))
        .listRowInsets(EdgeInsets())
    }

    private func displayTitle(_ chapter: ChapterSummary) -> String {
        titleMode == .number ? "Chapter \(chapter.number.chapterLabel)" : chapter.title
    }

    private func chapterRow(_ chapter: ChapterSummary) -> some View {
        Button {
            if selecting {
                if selected.contains(chapter.id) { selected.remove(chapter.id) } else { selected.insert(chapter.id) }
            } else {
                app.read(novel: novelId, title: title, chapter: chapter.id)
            }
        } label: {
            HStack(spacing: 10) {
                if selecting {
                    Image(systemName: selected.contains(chapter.id) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected.contains(chapter.id) ? Color.accentColor : .secondary)
                        .font(.title3)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(displayTitle(chapter))
                        .foregroundStyle(chapter.isRead ? .secondary : .primary)
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        if let date = WireDate.relative(chapter.publishedAt) { Text(date) }
                        if chapter.hasImages == true { Image(systemName: "photo") }
                        if chapter.cached == true { Image(systemName: "externaldrive").accessibilityLabel("Cached on server") }
                    }
                    .font(.caption).foregroundStyle(.tertiary)
                }
                Spacer(minLength: 8)
                if chapter.id == resume?.resumeChapterId {
                    Image(systemName: "bookmark.fill").font(.caption).foregroundStyle(Color.accentColor)
                }
                downloadIcon(chapter)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("chapter.\(chapter.id)")
        .contextMenu {
            Button { setRead([chapter], read: !chapter.isRead) } label: {
                Label(chapter.isRead ? "Mark Unread" : "Mark Read", systemImage: chapter.isRead ? "circle" : "checkmark.circle")
            }
            Button { setRead(chapters.filter { $0.number < chapter.number }, read: true) } label: { Label("Mark Previous as Read", systemImage: "checkmark.circle.badge.questionmark") }
            Button { setRead(chaptersUpTo(chapter), read: true) } label: { Label("Mark Read Up to Here", systemImage: "checkmark.circle") }
            Button { setRead(chaptersFrom(chapter), read: false) } label: { Label("Mark Unread From Here", systemImage: "circle") }
            Divider()
            if app.downloads.isDownloaded(chapter.id) {
                Button(role: .destructive) { app.downloads.delete([chapter]) } label: { Label("Delete Download", systemImage: "trash") }
            } else {
                Button { app.downloads.enqueue([chapter], novelTitle: title) } label: { Label("Download", systemImage: "arrow.down.circle") }
            }
            Button { app.downloads.enqueue(chaptersFrom(chapter), novelTitle: title) } label: { Label("Download From Here", systemImage: "arrow.down.circle") }
            Button { serverCache([chapter]) } label: { Label("Cache on Server", systemImage: "externaldrive.badge.plus") }
            Button {
                Task {
                    do {
                        try await app.api.refreshChapter(chapter.id)
                        if app.downloads.isDownloaded(chapter.id) { app.downloads.delete([chapter]); app.downloads.enqueue([chapter], novelTitle: title) }
                        notice = "The chapter will be fetched again from the source."
                    } catch { notice = error.localizedDescription }
                }
            } label: { Label("Refetch Content", systemImage: "arrow.clockwise") }
            if chapter.cached == true {
                Button(role: .destructive) { clearServerCache([chapter]) } label: { Label("Clear Server Cache", systemImage: "externaldrive.badge.minus") }
            }
        }
    }

    @ViewBuilder private func downloadIcon(_ chapter: ChapterSummary) -> some View {
        if app.downloads.isDownloaded(chapter.id) {
            Image(systemName: "arrow.down.circle.fill").foregroundStyle(.secondary).font(.footnote)
                .accessibilityLabel("Downloaded")
        } else if app.downloads.isQueued(chapter.id) {
            ProgressView().controlSize(.mini)
        }
    }

    private var selectionBar: some View {
        let picked = chapters.filter { selected.contains($0.id) }
        return HStack(spacing: 18) {
            Button(selected.count == shownChapters.count ? "None" : "All") {
                selected = selected.count == shownChapters.count ? [] : Set(shownChapters.map(\.id))
            }
            Spacer()
            Text("\(selected.count) selected").font(.subheadline).foregroundStyle(.secondary)
            Spacer()
            Menu {
                Button { setRead(picked, read: true); endSelection() } label: { Label("Mark Read", systemImage: "checkmark.circle") }
                Button { setRead(picked, read: false); endSelection() } label: { Label("Mark Unread", systemImage: "circle") }
            } label: { Image(systemName: "checkmark.circle") }
            .disabled(selected.isEmpty)
            .accessibilityIdentifier("novel.selection.mark")
            Menu {
                Button { app.downloads.enqueue(picked, novelTitle: title); endSelection() } label: { Label("Download", systemImage: "arrow.down.circle") }
                Button(role: .destructive) { app.downloads.delete(picked); endSelection() } label: { Label("Delete Downloads", systemImage: "trash") }
                Button { serverCache(picked); endSelection() } label: { Label("Cache on Server", systemImage: "externaldrive.badge.plus") }
                Button(role: .destructive) { clearServerCache(picked); endSelection() } label: { Label("Clear Server Cache", systemImage: "externaldrive.badge.minus") }
            } label: { Image(systemName: "arrow.down.circle") }
            .disabled(selected.isEmpty)
            .accessibilityIdentifier("novel.selection.download")
        }
        .font(.title3)
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.bar)
    }

    private func endSelection() { withAnimation { selecting = false; selected = [] } }

    private func serverCache(_ list: [ChapterSummary]) {
        guard !list.isEmpty else { return }
        Task {
            do {
                try await app.api.cacheChaptersOnServer(novel: novelId, chapters: list.map(\.id))
                notice = "The server is caching \(list.count) \(list.count == 1 ? "chapter" : "chapters")."
            } catch { notice = error.localizedDescription }
        }
    }

    private func clearServerCache(_ list: [ChapterSummary]) {
        guard !list.isEmpty else { return }
        Task {
            do {
                try await app.api.deleteServerCache(chapters: list.map(\.id))
                let ids = Set(list.map(\.id))
                for i in chapters.indices where ids.contains(chapters[i].id) { chapters[i].cached = false }
            } catch { notice = error.localizedDescription }
        }
    }

    struct ShelfItem: Identifiable { let id: String; let title: String; let cover: String?; let subtitle: String }

    private func shelf(_ heading: String, _ items: [ShelfItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(heading).font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(items) { item in
                        NavigationLink(value: Route.novel(id: item.id, title: item.title)) {
                            NovelCard(title: item.title, cover: item.cover, subtitle: item.subtitle).frame(width: 96)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .listRowSeparator(.hidden)
        .padding(.vertical, 4)
    }

    private func chaptersUpTo(_ c: ChapterSummary) -> [ChapterSummary] { chapters.filter { $0.number <= c.number } }
    private func chaptersFrom(_ c: ChapterSummary) -> [ChapterSummary] { chapters.filter { $0.number >= c.number } }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                if let entry = libraryEntry {
                    Toggle(isOn: Binding(get: { entry.notifyNewChapters }, set: { on in
                        app.updateLibraryNovel(novelId) { $0.notifyNewChapters = on }
                        Task { try? await app.api.setNotify(novelId, on) }
                    })) { Label("Notify New Chapters", systemImage: "bell") }
                    Toggle(isOn: Binding(get: { entry.autoDownloadNewChapters }, set: { on in
                        app.updateLibraryNovel(novelId) { $0.autoDownloadNewChapters = on }
                        Task { try? await app.api.setAutoDownload(novelId, on) }
                    })) { Label("Server Auto-Download", systemImage: "square.and.arrow.down.on.square") }
                    if !app.categories.isEmpty {
                        Menu {
                            ForEach(app.categories) { c in
                                let has = entry.categoryIds?.contains(c.id) == true
                                Button {
                                    var ids = Set(entry.categoryIds ?? [])
                                    if has { ids.remove(c.id) } else { ids.insert(c.id) }
                                    app.updateLibraryNovel(novelId) { $0.categoryIds = Array(ids) }
                                    Task { try? await app.api.setCategories(novelId, Array(ids).sorted()) }
                                } label: { Label(c.name, systemImage: has ? "checkmark" : "") }
                            }
                        } label: { Label("Categories", systemImage: "folder") }
                    }
                }
                Section {
                    Button { app.downloads.enqueue(chapters.filter { !$0.isRead }, novelTitle: title) } label: {
                        Label("Download Unread", systemImage: "arrow.down.circle")
                    }
                    Button { app.downloads.enqueue(chapters, novelTitle: title) } label: { Label("Download All", systemImage: "arrow.down.circle.dotted") }
                    Button(role: .destructive) { app.downloads.deleteNovel(novelId) } label: { Label("Delete All Downloads", systemImage: "trash") }
                    Button { serverCache(chapters.filter { $0.cached != true }) } label: { Label("Cache All on Server", systemImage: "externaldrive.badge.plus") }
                    Button(role: .destructive) { clearServerCache(chapters.filter { $0.cached == true }) } label: { Label("Clear Server Cache", systemImage: "externaldrive.badge.minus") }
                }
                Section {
                    Button { setRead(chapters, read: true) } label: { Label("Mark All Read", systemImage: "checkmark.circle") }
                    Button { setRead(chapters, read: false) } label: { Label("Mark All Unread", systemImage: "circle") }
                    Button { withAnimation { selecting = true } } label: { Label("Select Chapters", systemImage: "checklist") }
                    Button {
                        Task { busy = true; try? await app.api.refreshNovel(novelId); await load(force: true); busy = false }
                    } label: { Label("Check for New Chapters", systemImage: "arrow.clockwise") }
                    if let url = novel?.url, let link = URL(string: url) {
                        Link(destination: link) { Label("Open in Browser", systemImage: "safari") }
                        ShareLink(item: link, subject: Text(title)) { Label("Share", systemImage: "square.and.arrow.up") }
                    }
                    Button { migrating = true } label: { Label("Migrate Source", systemImage: "arrow.left.arrow.right") }
                        .accessibilityIdentifier("novel.migrate")
                    Button {
                        Task {
                            try? await app.api.scanLinked(novelId)
                            try? await app.api.scanYouMayLike(novelId)
                            notice = "Looking for this novel on other sources. Check back in a minute."
                        }
                    } label: { Label("Find on Other Sources", systemImage: "magnifyingglass") }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityIdentifier("novel.more")
        }
    }

    // MARK: Data

    private func load(force: Bool = false) async {
        if novel == nil, let cached = app.store.read(NovelDetail.self, key: "novel:\(novelId)") {
            novel = cached
            chapters = app.store.read([ChapterSummary].self, key: "chapters:\(novelId)") ?? []
            fromCache = true
        }
        loading = true
        defer { loading = false }
        do {
            PerfProbe.shared.begin("novel.load")
            defer { PerfProbe.shared.end("novel.load") }
            async let detail = app.api.novel(novelId)
            async let list = app.api.chapters(novelId)
            async let progress = app.api.readingProgress(novel: novelId)
            let (d, l) = try await (detail, list)
            novel = d
            chapters = l.sorted { $0.number < $1.number }
            resume = try? await progress
            fromCache = false
            error = nil
            app.store.write(d, key: "novel:\(novelId)")
            app.store.write(chapters, key: "chapters:\(novelId)")
            Task { await loadShelves() }
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
            if resume == nil { resume = app.progress[novelId] }
        }
    }

    private func loadShelves() async {
        async let l = try? app.api.linked(novelId)
        async let r = try? app.api.related(novelId)
        async let y = try? app.api.youMayLike(novelId)
        let (linkedItems, relatedItems, similarItems) = await (l, r, y)
        linked = (linkedItems?.items ?? []).filter { $0.id != novelId && $0.disabled != true }
        related = (relatedItems ?? []).filter { $0.id != novelId }
        similar = (similarItems ?? []).filter { $0.id != novelId }
    }

    private func setRead(_ list: [ChapterSummary], read: Bool) {
        let ids = Set(list.map(\.id))
        let stamp = read ? ISO8601DateFormatter().string(from: Date()) : nil
        for i in chapters.indices where ids.contains(chapters[i].id) { chapters[i].lastReadAt = stamp }
        let sortedIds = chapters.map(\.id)
        let isPrefix = read && Array(sortedIds.prefix(list.count)) == list.sorted { $0.number < $1.number }.map(\.id)
        if list.count > 1, list.count == chapters.count || isPrefix, let last = list.max(by: { $0.number < $1.number }) {
            // "Read up to here" and "all" are one server call each.
            let through: String? = list.count == chapters.count ? nil : last.id
            Task { try? await app.api.markNovel(novelId, read: read, through: through) }
        } else {
            for c in list { app.markChapter(c.id, novel: novelId, read: read) }
        }
        app.store.write(chapters, key: "chapters:\(novelId)")
    }

    private func toggleLibrary() async {
        busy = true
        defer { busy = false }
        do {
            if libraryEntry != nil {
                try await app.api.removeFromLibrary(novelId)
                app.library.removeAll { $0.id == novelId }
            } else {
                try await app.api.addToLibrary(novelId)
                await app.loadLibrary()
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Novel descriptions arrive as plain text, light Markdown, or a small HTML subset.
enum DescriptionText {
    static func attributed(_ raw: String) -> AttributedString {
        var text = raw
        if text.contains("<") {
            text = text.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: .regularExpression)
                .replacingOccurrences(of: "</p>\\s*<p[^>]*>", with: "\n\n", options: .regularExpression)
                .replacingOccurrences(of: "</?(em|i)>", with: "*", options: .regularExpression)
                .replacingOccurrences(of: "</?(strong|b)>", with: "**", options: .regularExpression)
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            text = InlineHTML.decodeEntities(text)
        }
        text = text.replacingOccurrences(of: "\n[ \t]+", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

/// Full-screen cover, pinch to zoom.
struct CoverPreview: View {
    @Environment(\.dismiss) private var dismiss
    let url: String?
    let title: String
    @State private var scale: CGFloat = 1

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CoverImage(url: url, title: title)
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .scaleEffect(scale)
                .gesture(MagnifyGesture().onChanged { scale = max(1, min(4, $0.magnification)) }.onEnded { _ in withAnimation { scale = 1 } })
                .padding()
        }
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: {
                Image(systemName: "xmark.circle.fill").font(.title).symbolRenderingMode(.hierarchical).foregroundStyle(.white)
            }
            .padding()
            .accessibilityLabel("Close")
            .accessibilityIdentifier("cover.close")
        }
        .onTapGesture { dismiss() }
    }
}
