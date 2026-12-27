import SwiftUI

/// A novel's page. Migrating to another source swaps this page for the new copy in place, so
/// Back doesn't lead to the old, disabled one and the reader stays in the tab they were in.
struct NovelDetailView: View {
    let novelId: String
    let initialTitle: String
    @State private var migratedTo: String?

    var body: some View {
        let id = migratedTo ?? novelId
        NovelDetailPage(novelId: id, initialTitle: migratedTo == nil ? initialTitle : "",
                        migrated: { migratedTo = $0 })
            .id(id)
    }
}

struct NovelDetailPage: View {
    @Environment(AppModel.self) private var app
    @Room private var room: PageRoom
    /// Opens genres and related novels in whichever stack this page is in (the Library's is UIKit).
    @Environment(\.router) private var router
    /// This page's cover as the reader's zoom source: Read and Continue open out of it.
    @State private var zoomSource = UUID().uuidString
    let novelId: String
    let initialTitle: String
    /// Called with the new copy's id after a source migration.
    var migrated: (String) -> Void

    init(novelId: String, initialTitle: String, migrated: @escaping (String) -> Void = { _ in }) {
        self.novelId = novelId
        self.initialTitle = initialTitle
        self.migrated = migrated
        _readFilter = AppStorage(wrappedValue: .any, "novel.filter.read." + novelId)
        _downloadFilter = AppStorage(wrappedValue: .any, "novel.filter.download." + novelId)
        _cacheFilter = AppStorage(wrappedValue: .any, "novel.filter.cache." + novelId)
    }

    /// The page renders from the app's cache; loading only refreshes it.
    private var entry: AppModel.NovelEntry { app.novelPages[novelId] ?? AppModel.NovelEntry() }
    private var novel: NovelDetail? { entry.detail }
    private var chapters: [ChapterSummary] {
        get { entry.chapters }
        nonmutating set { app.updateChapters(novelId) { $0 = newValue } }
    }
    private var resume: ReadingProgress? { entry.resume ?? app.progress[novelId] }
    /// Only once the server was asked and didn't answer: every page opens from its saved copy.
    private var fromCache: Bool { entry.detail != nil && entry.error != nil }
    private var error: String? { entry.error }
    private var hasPage: Bool { novel != nil || !chapters.isEmpty }
    @State private var loading = true
    @AppStorage("novel.newestFirst") private var newestFirst = true
    // Kept for each novel: one shown as Unread only must not hide the chapters of the next.
    @AppStorage private var readFilter: ReadFilter
    @AppStorage private var downloadFilter: DownloadFilter
    @AppStorage private var cacheFilter: CacheFilter
    @State private var expanded = false
    @State private var busy = false
    /// Counts mark read / unread actions from the selection bar, to key the haptic on.
    @State private var markDone = 0
    @State private var selecting = false
    @State private var selected: Set<String> = []
    @State private var migrating = false
    @State private var showCover = false
    @Namespace private var coverZoom
    @State private var shelved = NovelShelves()
    /// Where their row goes. Until that is known, for a moment, the chapters wait.
    @State private var shelfPlace: NovelShelves.Place?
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
        var count: Int; var fetchedAt: Date?; var readCount: Int; var cachedCount: Int; var downloads: Int
        var read: ReadFilter; var download: DownloadFilter; var cache: CacheFilter; var sort: SortMode; var newestFirst: Bool
        var term: String
    }

    private var listKey: ListKey {
        ListKey(count: chapters.count, fetchedAt: entry.fetchedAt, readCount: chapters.reduce(0) { $0 + ($1.isRead ? 1 : 0) },
                cachedCount: chapters.reduce(0) { $0 + ($1.cached == true ? 1 : 0) },
                downloads: downloadFilter == .any ? 0 : app.downloads.revision,
                read: readFilter, download: downloadFilter, cache: cacheFilter, sort: sortMode, newestFirst: newestFirst, term: term)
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
        return ChapterSearch.find(term, in: newestFirst ? list.reversed() : list)
    }

    // MARK: Finding a chapter

    @State private var searching = false
    @State private var term = ""
    @State private var jump: ChapterJump?
    private var noMatch: Bool { shownChapters.isEmpty && !chapters.isEmpty && (!term.isEmpty || activeFilterCount > 0) }
    /// The chapter reading goes on at, if the list as filtered has it.
    private var currentShown: String? {
        guard let id = continueTarget?.id, resume?.resumeChapterId != nil || chapters.contains(where: \.isRead) else { return nil }
        return !term.isEmpty || shownChapters.contains { $0.id == id } ? id : nil
    }

    private func goToCurrent() {
        guard let id = currentShown else { return }
        guard !term.isEmpty else { endSearch(); jump = ChapterJump(id: id); return }
        endSearch()
        // Once the whole list is back.
        DispatchQueue.main.async { jump = ChapterJump(id: id) }
    }

    private func endSearch() { searching = false; term = "" }

    /// Resume point: the server's, else the first unread chapter, else the first chapter.
    private var continueTarget: ChapterSummary? {
        if let id = resume?.resumeChapterId, let c = chapters.first(where: { $0.id == id }) { return c }
        return chapters.first { !$0.isRead } ?? chapters.first
    }

    var body: some View {
        // What passes of this page cost and why, for MenuStallTours.
        let _ = PerfProbe.shared.pass("page") {
            ["selecting": selecting, "said": said as Any, "check": checkShown as Any, "current": currentShown as Any,
             "entry": libraryEntry as Any, "list": listKey, "downloads": app.downloads.revision, "busy": busy,
             "loading": loading, "notice": notice as Any, "wide": wide, "categories": app.categories.count]
        }
        ChapterListView(
            chapters: shownChapters,
            showChapters: hasPage && shelfPlace != nil,
            resumeId: resume?.resumeChapterId,
            selecting: selecting,
            selected: selected,
            searching: searching,
            numberTitles: titleMode == .number,
            download: { id in
                let downloads = app.downloads
                if downloads.isDownloaded(id) { return .done }
                if downloads.active?.id == id { return .active }
                if downloads.isQueued(id) { return .queued }
                return downloads.failedIDs.contains(id) ? .failed : .none
            },
            headerKey: HeaderKey(novel: novel, inLibrary: libraryEntry != nil, libraryCover: libraryEntry?.cover, title: title,
                                 chapterCount: chapters.count, fromCache: fromCache, readLabel: readLabel,
                                 continueId: continueTarget?.id, busy: busy, expanded: expanded, error: error,
                                 shelved: shelved, shelfPlace: shelfPlace, wide: wide, downloads: hasDownloads),
            barKey: [AnyHashable(shownChapters.count), AnyHashable(chapters.count), AnyHashable(activeFilterCount), AnyHashable(selecting),
                     AnyHashable(searching), AnyHashable(term), AnyHashable(currentShown)],
            footerKey: FooterKey(hasNovel: novel != nil, noChapters: chapters.isEmpty, loading: loading,
                                 hydrated: novel?.chaptersHydrated, awaiting: awaitingList, noMatch: noMatch, term: noMatch ? term : "",
                                 shelved: shelved, shelfPlace: shelfPlace),
            orderKey: [AnyHashable(readFilter), AnyHashable(downloadFilter), AnyHashable(cacheFilter),
                       AnyHashable(sortMode), AnyHashable(newestFirst), AnyHashable(term)],
            jump: jump,
            header: { pageHeader.modifier(HostedAppStyle(app: app)) },
            chapterHeader: { chapterHeader.modifier(HostedAppStyle(app: app)) },
            footer: { pageFooter.modifier(HostedAppStyle(app: app)) },
            onTap: { id in
                if selecting {
                    if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
                } else {
                    app.read(novel: novelId, title: title, chapter: id, from: ReaderZoomSources.chapter(id))
                }
            },
            onSelect: { selected = $0 },
            menu: { id in chapters.first { $0.id == id }.map(chapterMenu(for:)) },
            onRefresh: {
                // What the server has first, which ends the pull; then the source is asked behind it.
                await load(force: true)
                if error == nil { checkSource(asked: false) }
            },
            leadingSwipe: { id in
                guard let chapter = chapters.first(where: { $0.id == id }) else { return nil }
                let action = UIContextualAction(style: .normal, title: chapter.isRead ? "Unread" : "Read") { _, _, done in
                    setRead([chapter], read: !chapter.isRead); done(true)
                }
                action.image = UIImage(systemName: chapter.isRead ? "circle" : "checkmark.circle")
                action.backgroundColor = .systemBlue
                return UISwipeActionsConfiguration(actions: [action])
            },
            trailingSwipe: { id in
                guard let chapter = chapters.first(where: { $0.id == id }) else { return nil }
                let action: UIContextualAction
                if app.downloads.isDownloaded(chapter.id) {
                    action = UIContextualAction(style: .destructive, title: "Delete") { _, _, done in
                        app.downloads.delete([chapter]); done(true)
                    }
                    action.image = UIImage(systemName: "trash")
                } else {
                    action = UIContextualAction(style: .normal, title: "Download") { _, _, done in
                        app.downloads.enqueue([chapter], novelTitle: title); done(true)
                    }
                    action.image = UIImage(systemName: "arrow.down.circle")
                    action.backgroundColor = .systemIndigo
                }
                return UISwipeActionsConfiguration(actions: [action])
            })
        .onChange(of: listKey, initial: true) { _, _ in
            PerfProbe.shared.begin("chapters.update")
            shownChapters = PerfProbe.shared.measure("chapters.compute") { computeShown() }
            // Ends once the main thread is free again: the cost of SwiftUI applying the change.
            DispatchQueue.main.async { PerfProbe.shared.end("chapters.update") }
        }
        .noticeBar($marked)
        .searchedByKey("Find Chapter", open: Binding(get: { searching }, set: { if $0 { searching = true } else { endSearch() } }),
                       on: chapters.count > 20 && !selecting)
        // Selecting swaps the tab bar for a toolbar of actions, as in Photos and Files.
        .hidesTabBar(selecting)
        .toolbar {
            if selecting {
                ToolbarItemGroup(placement: .bottomBar) { selectionBar }
            }
        }
        .sheet(isPresented: $migrating) {
            MigrateSheet(novelId: novelId, title: title) { target in
                migrating = false
                Task { await app.loadLibrary() }
                migrated(target)
            }
        }
        .coverPreview(isPresented: $showCover, url: novel?.cover ?? libraryEntry?.cover, title: title, zoom: coverZoom)
        .alert("Download \(asking.count) chapters?", isPresented: Binding(get: { !asking.isEmpty }, set: { if !$0 { asking = [] } })) {
            Button("Download") { [asking] in queue(asking) }
            Button("Cancel", role: .cancel) {}
        } message: { Text(DownloadQueue.takesTime) }
        .alert(notice ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) { Button("OK") {} }
        .navigationTitle(title)
        .themedBackground()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .sensoryFeedback(.success, trigger: markDone)
        .overlay { if loading && novel == nil && chapters.isEmpty { ProgressView() } }
        .task {
            await load()
            await awaitList()
        }
        // The first time a novel is looked at its related ones are asked for with it, and the chapters
        // wait this long for them at most.
        .task(id: hasPage) {
            guard hasPage, shelfPlace == nil else { return }
            try? await Task.sleep(nanoseconds: 400_000_000)
            if !Task.isCancelled, shelfPlace == nil { shelfPlace = NovelShelves.place(known: shelved) }
        }
    }

    /// Adding is one tap. Removing asks first, in a menu that opens at the button itself
    /// (a dialog on the page would float at the bottom of the screen on iPad).
    @ViewBuilder private var libraryButton: some View {
        let label = Image(systemName: libraryEntry != nil ? "bookmark.fill" : "bookmark")
            .padding(.vertical, 4)
            .frame(minWidth: 32, minHeight: Self.buttonHeight)
        Group {
            if libraryEntry != nil {
                Menu {
                    Button("Remove from Library", systemImage: "bookmark.slash", role: .destructive) { Task { await toggleLibrary() } }
                    if hasDownloads {
                        Button("Remove and Delete Downloads", systemImage: "trash", role: .destructive) { Task { await toggleLibrary(deletingDownloads: true) } }
                    }
                } label: { label }
            } else {
                Button { Task { await toggleLibrary() } } label: { label }
            }
        }
        .glassButton()
        .sensoryFeedback(.success, trigger: libraryEntry != nil) { old, new in !old && new }
        .sensoryFeedback(.impact(weight: .light), trigger: libraryEntry != nil) { old, new in old && !new }
        .disabled(busy || novel == nil)
        .accessibilityLabel(libraryEntry != nil ? "Remove from Library" : "Add to Library")
        .accessibilityIdentifier("novel.library")
    }

    // MARK: Header

    /// Everything the hosted header shows that comes from this page (see ChapterListView).
    private struct HeaderKey: Hashable {
        var novel: NovelDetail?; var inLibrary: Bool; var libraryCover: String?; var title: String
        var chapterCount: Int; var fromCache: Bool; var readLabel: String; var continueId: String?
        var busy: Bool; var expanded: Bool; var error: String?
        var shelved: NovelShelves; var shelfPlace: NovelShelves.Place?; var wide: Bool; var downloads: Bool
    }
    private struct FooterKey: Hashable {
        var hasNovel: Bool; var noChapters: Bool; var loading: Bool; var hydrated: Bool?; var awaiting: Bool; var noMatch: Bool; var term: String
        var shelved: NovelShelves; var shelfPlace: NovelShelves.Place?
    }

    private var pageHeader: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if let error, novel == nil {
                VStack(alignment: .leading, spacing: 8) {
                    Text(error).foregroundStyle(.secondary)
                    Button("Try Again") { Task { await load() } }.glassButton()
                }
                .padding(.horizontal, 20).padding(.vertical, 8)
            }
            if shelfPlace == .top { shelves }
        }
    }

    /// Other copies and related novels: one row above the chapters that opens a page of
    /// them. Below a long chapter list they were hundreds of rows away; as shelves above
    /// it they pushed the chapters off screen.
    @ViewBuilder private var shelves: some View {
        let covers = (shelved.linked.map(\.cover) + shelved.related.map(\.cover) + shelved.similar.map(\.cover)).compactMap { $0 }.prefix(3)
        if !shelved.isEmpty {
            Button(action: showShelves) {
                HStack(spacing: 12) {
                    ZStack(alignment: .leading) {
                        ForEach(Array(covers.enumerated()), id: \.offset) { i, cover in
                            Color.clear.frame(width: 26, height: 39)
                                .overlay { CoverImage(url: cover) }
                                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).stroke(Color(.systemBackground), lineWidth: 1.5))
                                .offset(x: CGFloat(i) * 16)
                        }
                    }
                    .frame(width: 26 + CGFloat(max(covers.count - 1, 0)) * 16, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(shelvesTitle).font(.subheadline.weight(.semibold))
                        Text(relatedSummary).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20).padding(.vertical, 6)
            .accessibilityIdentifier("novel.related")
        }
    }

    private var shelvesTitle: String { shelved.linked.isEmpty ? "Related Novels" : "Other Sources & Related" }
    private func showShelves() {
        router?.push(.related(RelatedNovels(title: title, linked: shelved.linked, related: shelved.related, similar: shelved.similar)))
    }

    private var relatedSummary: String {
        var parts: [String] = []
        let copies = shelved.linked.count
        if copies > 0 { parts.append("\(copies) on other \(copies == 1 ? "source" : "sources")") }
        let more = shelved.related.count + shelved.similar.count
        if more > 0 { parts.append("\(more) related") }
        return parts.joined(separator: " · ")
    }

    private var pageFooter: some View {
        VStack(alignment: .leading, spacing: 0) {
            footerNote
            if shelfPlace == .foot { shelves.padding(.bottom, 24) }
        }
    }

    private var footerNote: some View {
        VStack(alignment: .leading, spacing: 16) {
            if noMatch {
                Text(term.isEmpty ? "No chapters match the filters." : "No chapters found for “\(term)”.").foregroundStyle(.secondary)
            }
            if novel != nil && chapters.isEmpty {
                if awaitingList {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("The server is fetching the chapter list…").foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("novel.awaitingList")
                } else if !loading {
                    Text(novel?.chaptersHydrated == false ? "The source hasn't given its chapter list yet. Pull down to ask again." : "No chapters.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// iPad: a larger cover with the title and the buttons beside it, as in Books,
    /// instead of a phone-width button stretched across the screen.
    private var wide: Bool { room.wide }

    @ViewBuilder private var header: some View {
        if wide {
            DetailColumns(hasText: !(novel?.description ?? "").isEmpty) { cover } info: { info } text: { description } lines: {} tools: {} tags: { genres }
                .padding(.top, 16).padding(.bottom, 12)
        } else {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: DetailPage.gap(wide: false)) {
                    cover
                    info.frame(maxHeight: .infinity, alignment: .top)
                }
                .fixedSize(horizontal: false, vertical: true)
                actions
                description
                genres
            }
            .padding()
        }
    }

    private var cover: some View {
        let size = DetailPage.cover(wide: wide)
        return Color.clear
            .frame(width: size.width, height: size.height)
            .overlay { CoverImage(url: novel?.cover ?? libraryEntry?.cover, title: title, nsfw: novel?.nsfwCover ?? false, mode: novel?.nsfwCoverMode) }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .readerZoomSource(zoomSource)
            .coverZoomSource(coverZoom)
            .onTapGesture { showCover = true }
            // One element, the picture itself: else VoiceOver is given the empty view behind it.
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("novel.cover")
            .accessibilityLabel("View cover image")
            .accessibilityAddTraits(.isButton)
    }

    /// The title and what is known of the novel; on a wide page the buttons with them.
    private var info: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(wide ? .title.weight(.bold) : .title3.weight(.bold)).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("novel.title")
            if let author = novel?.author, !author.isEmpty {
                Text(author).font(wide ? .title3 : .subheadline).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                if let status = novel?.status, !status.isEmpty {
                    Text(status.capitalized)
                }
                if let source = novel?.source { Text("· \(app.sourceName(source))") }
            }
            .font(.caption).foregroundStyle(.secondary)
            // Not "0 chapters" while the list is on its way.
            if !chapters.isEmpty {
                Text(chapters.count == 1 ? "1 chapter" : "\(chapters.count) chapters").font(.caption).foregroundStyle(.secondary)
            }
            if fromCache {
                Label("Saved copy", systemImage: "icloud.slash").font(.caption2).foregroundStyle(.secondary)
            }
            if wide {
                Spacer(minLength: 12)
                actions
            }
        }
    }

    @ViewBuilder private var description: some View {
        if let description = novel?.description, !description.isEmpty {
            // More opens the text in place at once, as the App Store and Books do. Animated,
            // the header inside the list's cell and the cell itself moved out of step.
            NovelDescription(text: DescriptionText.attributed(description), expanded: expanded, wide: wide, lines: room.besides(hasText: true) || !wide ? nil : 5) {
                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant) { expanded.toggle() }
            }
        }
    }

    @ViewBuilder private var genres: some View {
        if let tags = novel?.tags, !tags.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(tags, id: \.self) { tag in
                        // A genre opens that genre in this novel's source, as the old app did.
                        Button { router?.push(.genre(tag, source: novel?.source ?? "")) } label: {
                            Text(tag).font(.caption)
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(Color(.secondarySystemFill), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("novel.genre.\(tag)")
                    }
                }
            }
        }
    }

    /// What is in them: with the button's own edge that makes 44 points, for both the same.
    private static let buttonHeight: CGFloat = 32

    private var actions: some View {
        HStack(spacing: 10) {
            Button {
                if let target = continueTarget { app.read(novel: novelId, title: title, chapter: target.id, from: zoomSource) }
            } label: {
                ReadButtonLabel(title: readLabel, wide: wide).frame(minHeight: Self.buttonHeight)
            }
            .glassProminentButton()
            .disabled(continueTarget == nil)
            .accessibilityIdentifier("novel.read")

            libraryButton
        }
    }

    private var readLabel: String {
        guard let target = continueTarget else { return "Read" }
        if chapters.allSatisfy({ !$0.isRead }) && resume?.resumeChapterId == nil { return "Start Reading" }
        return "Continue · Ch. \(target.number.chapterLabel)"
    }

    private var chapterHeader: some View {
        HStack(alignment: .center, spacing: 8) {
            if searching {
                ChapterSearchField(term: $term, cancel: endSearch)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Chapters").font(.title3.weight(.semibold)).foregroundStyle(.primary)
                    if activeFilterCount > 0 {
                        Text("\(shownChapters.count) of \(chapters.count)").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                // Only where there is something to look for: a short list is all in view.
                if chapters.count > 20 {
                    if currentShown != nil, !selecting {
                        Button(action: goToCurrent) {
                            Image(systemName: "bookmark")
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Go to Current Chapter")
                        .accessibilityIdentifier("novel.goToCurrent")
                    }
                    Button { searching = true } label: {
                        Image(systemName: "magnifyingglass")
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Find Chapter")
                    .accessibilityIdentifier("novel.findChapter")
                }
                if !selecting, !chapters.isEmpty {
                    Button {
                        withAnimation { selecting = true; selected = [] }
                    } label: {
                        Text("Select")
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("novel.select")
                }
            }
        }
        .font(.subheadline)
        .padding(.top, 12).padding(.bottom, 6)
        .padding(.horizontal, 20)
    }

    /// Filters live in the navigation bar, as in Mail, so they stay in reach on a long list.
    private var filterMenu: some View {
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

    private func displayTitle(_ chapter: ChapterSummary) -> String {
        titleMode == .number ? "Chapter \(chapter.number.chapterLabel)" : chapter.title
    }

    /// A chapter's long-press menu, as a native context menu.
    private func chapterMenu(for chapter: ChapterSummary) -> UIMenu {
        let read = UIMenu(options: .displayInline, children: [
            UIAction(title: chapter.isRead ? "Mark Unread" : "Mark Read", image: UIImage(systemName: chapter.isRead ? "circle" : "checkmark.circle")) { _ in
                setRead([chapter], read: !chapter.isRead)
            },
            UIAction(title: "Mark Previous as Read", image: UIImage(systemName: "checkmark.circle.badge.questionmark")) { _ in
                setRead(chaptersUpTo(chapter).filter { $0.id != chapter.id }, read: true)
            },
            UIAction(title: "Mark Read Up to Here", image: UIImage(systemName: "checkmark.circle")) { _ in setRead(chaptersUpTo(chapter), read: true) },
            UIAction(title: "Mark Unread From Here", image: UIImage(systemName: "circle")) { _ in setRead(chaptersFrom(chapter), read: false) },
        ])
        var offline: [UIMenuElement] = []
        if app.downloads.isDownloaded(chapter.id) {
            offline.append(UIAction(title: "Delete Download", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in app.downloads.delete([chapter]) })
        } else {
            offline.append(UIAction(title: "Download", image: UIImage(systemName: "arrow.down.circle")) { _ in app.downloads.enqueue([chapter], novelTitle: title) })
        }
        offline.append(UIAction(title: "Download From Here", image: UIImage(systemName: "arrow.down.circle")) { _ in
            download(chaptersFrom(chapter))
        })
        offline.append(UIAction(title: "Cache on Server", image: UIImage(systemName: "externaldrive.badge.plus")) { _ in serverCache([chapter]) })
        offline.append(UIAction(title: "Refetch Content", image: UIImage(systemName: "arrow.clockwise")) { _ in
            Task {
                do {
                    try await app.api.refreshChapter(chapter.id)
                    if app.downloads.isDownloaded(chapter.id) { app.downloads.delete([chapter]); app.downloads.enqueue([chapter], novelTitle: title) }
                    notice = "The chapter will be fetched again from the source."
                } catch { notice = error.localizedDescription }
            }
        })
        if chapter.cached == true {
            offline.append(UIAction(title: "Clear Server Cache", image: UIImage(systemName: "externaldrive.badge.minus"), attributes: .destructive) { _ in
                clearServerCache([chapter])
            })
        }
        return UIMenu(children: [read, UIMenu(options: .displayInline, children: offline)])
    }

    private var selectionBar: some View {
        let picked = chapters.filter { selected.contains($0.id) }
        // Items for the bottom toolbar, which takes the tab bar's place while selecting.
        return Group {
            Button(selected.count == shownChapters.count ? "None" : "All") {
                selected = selected.count == shownChapters.count ? [] : Set(shownChapters.map(\.id))
            }
            Spacer()
            Text("\(selected.count) selected").font(.subheadline).foregroundStyle(.secondary)
            Spacer()
            // Action sheets rather than menus: in the UIKit toolbar a SwiftUI menu's opening
            // animation stalled half way and never finished (seen on the simulator).
            Button { markChoice = true } label: { Image(systemName: "checkmark.circle") }
                .disabled(selected.isEmpty)
                .accessibilityLabel("Mark Chapters")
                .accessibilityIdentifier("novel.selection.mark")
                .confirmationDialog("\(picked.count) \(picked.count == 1 ? "chapter" : "chapters")", isPresented: $markChoice) {
                    Button("Mark Read") { setRead(picked, read: true); markDone += 1; endSelection() }
                    Button("Mark Unread") { setRead(picked, read: false); markDone += 1; endSelection() }
                }
            Button { downloadChoice = true } label: { Image(systemName: "arrow.down.circle") }
                .disabled(selected.isEmpty)
                .accessibilityLabel("Download Chapters")
                .accessibilityIdentifier("novel.selection.download")
                .confirmationDialog("\(picked.count) \(picked.count == 1 ? "chapter" : "chapters")", isPresented: $downloadChoice) {
                    Button("Download") { download(picked); endSelection() }
                    Button("Delete Downloads", role: .destructive) { app.downloads.delete(picked); endSelection() }
                    Button("Cache on Server") { serverCache(picked); endSelection() }
                    Button("Clear Server Cache", role: .destructive) { clearServerCache(picked); endSelection() }
                }
        }
    }

    @State private var markChoice = false
    @State private var downloadChoice = false

    private func endSelection() { withAnimation { selecting = false; selected = [] } }

    private func serverCache(_ list: [ChapterSummary]) {
        guard !list.isEmpty else { return }
        Task {
            do {
                try await app.api.cacheChaptersOnServer(novel: novelId, chapters: list.map(\.id))
                notice = "Caching \(list.count) \(list.count == 1 ? "chapter" : "chapters") on the server."
            } catch { notice = error.localizedDescription }
        }
    }

    private func clearServerCache(_ list: [ChapterSummary]) {
        guard !list.isEmpty else { return }
        Task {
            do {
                try await app.api.deleteServerCache(chapters: list.map(\.id))
                let ids = Set(list.map(\.id))
                app.updateChapters(novelId) { list in for i in list.indices where ids.contains(list[i].id) { list[i].cached = false } }
            } catch { notice = error.localizedDescription }
        }
    }

    private func chaptersUpTo(_ c: ChapterSummary) -> [ChapterSummary] { ReadMarks.upTo(c.id, in: chapters) }
    private func chaptersFrom(_ c: ChapterSummary) -> [ChapterSummary] { ReadMarks.from(c.id, in: chapters) }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        // The title is in the header right under the bar: the bar keeps it only for the back
        // button's history menu and shows none, as Aidoku's manga page does.
        ToolbarItem(placement: .principal) {
            // Asking the source for new chapters says so there, as Mail does checking for messages:
            // it shows however far down the list is scrolled.
            if let said {
                Text(said).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    .accessibilityIdentifier("novel.said")
            } else if let check = checkShown {
                HStack(spacing: 6) {
                    if check == .checking { ProgressView().controlSize(.small) }
                    Text(check.text).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("novel.check")
            } else {
                Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            if selecting {
                Button("Done") { withAnimation { selecting = false; selected = [] } }
                    .accessibilityIdentifier("novel.selectDone")
            } else {
                filterMenu
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            // Grouped as Apple's menus are: the everyday actions first, related ones folded
            // into submenus, so the whole menu fits on screen (flat, it ran to 17 rows).
            Menu {
                Section {
                    if currentShown != nil {
                        Button(action: goToCurrent) { Label("Go to Current Chapter", systemImage: "bookmark") }
                    }
                    Button { withAnimation { selecting = true } } label: { Label("Select Chapters", systemImage: "checklist") }
                    Button { checkSource(asked: true) } label: { Label("Check for New Chapters", systemImage: "arrow.clockwise") }
                    if let url = novel?.url, let link = URL(string: url) {
                        ShareLink(item: link, subject: Text(title)) { Label("Share", systemImage: "square.and.arrow.up") }
                    }
                    if shelfPlace == .foot, !shelved.isEmpty {
                        Button(action: showShelves) { Label(shelvesTitle, systemImage: "books.vertical") }
                    }
                }
                if let entry = libraryEntry {
                    Section {
                        Toggle(isOn: Binding(get: { entry.notifyNewChapters }, set: { on in
                            app.attempt { try await app.setNotify(novelId, on) }
                        })) { Label("Notify New Chapters", systemImage: "bell") }
                        Toggle(isOn: Binding(get: { app.isKept(novelId) }, set: { on in app.setKept([novelId], on) })) {
                            Label("Keep Next \(AppModel.keptCount) on This Device", systemImage: "arrow.down.circle")
                        }
                        Toggle(isOn: Binding(get: { entry.autoDownloadNewChapters }, set: { on in
                            app.attempt { try await app.setAutoDownload(novelId, on) }
                        })) { Label("Server Auto-Download", systemImage: "square.and.arrow.down.on.square") }
                        if !app.categories.isEmpty {
                            Menu {
                                ForEach(app.categories) { c in
                                    let has = entry.categoryIds?.contains(c.id) == true
                                    Button {
                                        var ids = Set(entry.categoryIds ?? [])
                                        if has { ids.remove(c.id) } else { ids.insert(c.id) }
                                        app.attempt { [ids] in try await app.setCategories(novelId, ids) }
                                    } label: { Label(c.name, systemImage: has ? "checkmark" : "") }
                                }
                            } label: { Label("Categories", systemImage: "folder") }
                        }
                    }
                }
                Section {
                    Menu {
                        Button { downloadAhead(10) } label: { Label("Next 10 Chapters", systemImage: "arrow.down.circle") }
                        Button { downloadAhead(25) } label: { Label("Next 25 Chapters", systemImage: "arrow.down.circle") }
                        Button { downloadAhead(.max) } label: { Label("Unread Chapters", systemImage: "circle") }
                        Button { download(chapters) } label: { Label("All Chapters", systemImage: "arrow.down.circle.dotted") }
                        // A submenu asks first, as the library button's Remove does.
                        Menu {
                            Button(role: .destructive) { app.downloads.deleteNovel(novelId) } label: { Label("Delete All Downloads", systemImage: "trash") }
                        } label: { Label("Delete All Downloads…", systemImage: "trash") }
                    } label: { Label("Download", systemImage: "arrow.down.circle") }
                    Menu {
                        Button { serverCache(chapters.filter { $0.cached != true }) } label: { Label("Cache All on Server", systemImage: "externaldrive.badge.plus") }
                        Button(role: .destructive) { clearServerCache(chapters.filter { $0.cached == true }) } label: { Label("Clear Server Cache", systemImage: "externaldrive.badge.minus") }
                    } label: { Label("Server Cache", systemImage: "externaldrive") }
                    Menu {
                        Button { setRead(chapters, read: true) } label: { Label("Read", systemImage: "checkmark.circle") }
                        Button { setRead(chapters, read: false) } label: { Label("Unread", systemImage: "circle") }
                    } label: { Label("Mark All", systemImage: "checkmark.circle") }
                }
                Section {
                    Button { migrating = true } label: { Label("Migrate Source", systemImage: "arrow.left.arrow.right") }
                        .accessibilityIdentifier("novel.migrate")
                    Button {
                        app.attempt {
                            try await app.api.scanLinked(novelId)
                            try await app.api.scanYouMayLike(novelId)
                            notice = "Looking for this novel on other sources. Check back in a minute."
                        }
                    } label: { Label("Find on Other Sources", systemImage: "magnifyingglass") }
                    if let url = novel?.url, let link = URL(string: url) {
                        Link(destination: link) { Label("Open in Browser", systemImage: "safari") }
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityLabel("More")
            .accessibilityIdentifier("novel.more")
        }
    }

    // MARK: Data

    private func load(force: Bool = false) async {
        if shelfPlace == nil, let kept = app.store.read(NovelShelves.self, key: shelvesKey) {
            shelved = kept
            shelfPlace = NovelShelves.place(known: kept)
        }
        app.prepareNovel(novelId)
        let asked: Task<Void, Never>? = shelfPlace == nil ? Task { await loadShelves() } : nil
        loading = true
        defer { loading = false }
        PerfProbe.shared.begin("novel.load")
        await app.loadNovel(novelId, force: force)
        PerfProbe.shared.end("novel.load")
        // Again, where the server knew nothing of the novel before this.
        guard entry.fetchedAt != nil else { return }
        Task {
            await asked?.value
            if asked == nil || shelved.isEmpty { await loadShelves() }
        }
    }

    /// A novel new to the server: its chapter list is fetched from the source only now that someone
    /// looks at it. Asked again for a minute, so the list comes by itself; ever less often, as each ask
    /// makes the server try a source that refused once more.
    @State private var awaitingList = false
    private func awaitList() async {
        guard !awaitingList else { return }
        defer { awaitingList = false }
        for pause in [3, 3, 3, 3, 4, 5, 6, 8, 11, 14] as [UInt64] where chapters.isEmpty && novel?.chaptersHydrated == false {
            awaitingList = true
            try? await Task.sleep(nanoseconds: pause * 1_000_000_000)
            guard !Task.isCancelled else { return }
            await app.loadNovel(novelId, force: true)
        }
    }

    /// The result shows for a few seconds.
    @State private var checkEnded = true
    private var checkShown: SourceCheck? {
        guard let check = app.sourceChecks[novelId] else { return nil }
        return check == .checking || !checkEnded ? check : nil
    }

    private func checkSource(asked: Bool) {
        guard app.sourceChecks[novelId] != .checking else { return }
        let before = app.sourceChecks[novelId]
        Task {
            do {
                try await app.checkSource(novelId, asked: asked)
                guard app.sourceChecks[novelId] != before else { return }
                checkEnded = false
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                checkEnded = true
            } catch is CancellationError {
            } catch { notice = error.localizedDescription }
        }
    }

    // MARK: Downloads

    /// A large download waiting for a yes.
    @State private var asking: [ChapterSummary] = []
    /// What a download did, in the bar for a moment.
    @State private var said: String?

    private func downloadAhead(_ count: Int) {
        download(ReadMarks.wanted(ahead: count, in: chapters) { app.downloads.isDownloaded($0) || app.downloads.isQueued($0) })
    }

    private func download(_ list: [ChapterSummary]) {
        let new = list.filter { !app.downloads.isDownloaded($0.id) && !app.downloads.isQueued($0.id) }
        if new.count > DownloadQueue.askAbove { asking = new } else { queue(new) }
    }

    private func queue(_ list: [ChapterSummary]) {
        let text = DownloadQueue.said(app.downloads.enqueue(list, novelTitle: title))
        said = text
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if said == text { said = nil }
        }
    }

    private func loadShelves() async {
        async let l = try? app.api.linked(novelId)
        async let r = try? app.api.related(novelId)
        async let y = try? app.api.youMayLike(novelId)
        let (linkedItems, relatedItems, similarItems) = await (l, r, y)
        guard linkedItems != nil || relatedItems != nil || similarItems != nil else { return }
        let fresh = shelved.heard(linked: linkedItems.map { $0.items ?? [] }, related: relatedItems, similar: similarItems, of: novelId)
        app.store.write(fresh, key: shelvesKey)
        if shelfPlace == nil, !fresh.isEmpty { shelfPlace = .top }
        shelved = shelved.shown(after: fresh, at: shelfPlace)
    }
    private var shelvesKey: String { "shelves:\(novelId)" }

    private func setRead(_ list: [ChapterSummary], read: Bool) {
        let changed = list.filter { $0.isRead != read }.count
        let undo = app.markWithUndo(list, novel: novelId, read: read)
        // One is seen in its row.
        guard list.count > 1, changed > 0 else { return }
        marked = ShownNotice(text: "\(changed) \(changed == 1 ? "chapter" : "chapters") marked \(read ? "read" : "unread")",
                             undo: undo.map { mark in { app.undo(mark) } })
    }
    @State private var marked: ShownNotice?

    private var hasDownloads: Bool { chapters.contains { app.downloads.isDownloaded($0.id) } }

    private func toggleLibrary(deletingDownloads: Bool = false) async {
        busy = true
        defer { busy = false }
        do {
            if libraryEntry != nil {
                try await app.removeFromLibrary(novelId, deletingDownloads: deletingDownloads)
            } else {
                try await app.api.addToLibrary(novelId)
                await app.loadLibrary()
            }
        } catch {
            // The page is already showing, so the error goes in an alert, not the empty-page message.
            notice = error.localizedDescription
        }
    }
}

/// The field that takes the place of the Chapters row's title and buttons while searching.
private struct ChapterSearchField: View {
    @Binding var term: String
    let cancel: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Number or title", text: $term)
                    .focused($focused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityIdentifier("novel.search")
                if !term.isEmpty {
                    Button { term = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, -12)
                    .padding(.trailing, -12)
                    .accessibilityLabel("Clear")
                }
            }
            .font(.body)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color(.secondarySystemFill), in: Capsule())
            Button { cancel() } label: {
                Text("Cancel")
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("novel.search.cancel")
        }
        .onAppear { focused = true }
    }
}

/// Novel descriptions arrive as plain text, light Markdown, or a small HTML subset.
@MainActor
enum DescriptionText {
    /// Parsed once per description: the header re-renders often (downloads, progress),
    /// and the regexes plus the Markdown parse showed up in profiles.
    private static var cache: [String: AttributedString] = [:]

    static func attributed(_ raw: String) -> AttributedString {
        if let hit = cache[raw] { return hit }
        let parsed = parse(raw)
        if cache.count > 32 { cache.removeAll() }
        cache[raw] = parsed
        return parsed
    }

    private static func parse(_ raw: String) -> AttributedString {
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

extension View {
    /// The cover on its own, full screen and zoomed out of the page's cover (marked with
    /// `coverZoomSource` in the same namespace), as Aidoku shows it: Close or a swipe down closes it.
    /// Before iOS 18, which has no zoom, a standard sheet.
    func coverPreview(isPresented: Binding<Bool>, url: String?, title: String, zoom: Namespace.ID) -> some View {
        modifier(CoverPreview(isPresented: isPresented, url: url, title: title, zoom: zoom))
    }

    /// The cover the preview zooms out of.
    func coverZoomSource(_ zoom: Namespace.ID) -> some View { modifier(CoverZoomSource(zoom: zoom)) }
}

private struct CoverZoomSource: ViewModifier {
    let zoom: Namespace.ID

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.matchedTransitionSource(id: "cover", in: zoom)
        } else {
            content
        }
    }
}

private struct CoverPreview: ViewModifier {
    @Binding var isPresented: Bool
    let url: String?
    let title: String
    let zoom: Namespace.ID

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.fullScreenCover(isPresented: $isPresented) {
                page.navigationTransition(.zoom(sourceID: "cover", in: zoom))
            }
        } else {
            content.sheet(isPresented: $isPresented) { page }
        }
    }

    private var page: some View {
        NavigationStack {
            CoverImage(url: url, title: title)
                .aspectRatio(2 / 3, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("cover.image")
                .background(Color(uiColor: .systemBackground))
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        ReaderCloseButton { isPresented = false }
                            .accessibilityIdentifier("cover.close")
                    }
                }
        }
        .closesByEscape()
    }
}

/// Every other copy and related novel of one book, as a page: the novel's own page keeps
/// just one row for these so the chapter list starts near the top.
struct RelatedNovelsPage: View {
    @Environment(AppModel.self) private var app
    let title: String
    let linked: [LinkedNovel]
    let related: [NovelSummary]
    let similar: [NovelSummary]

    private struct Item: Identifiable { let id: String; let title: String; let cover: String?; let subtitle: String? }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                section("On Other Sources", linked.map { Item(id: $0.id, title: $0.title, cover: $0.cover, subtitle: "\(app.sourceName($0.source)) · \($0.chapterCount ?? 0) ch.") })
                section("Related", related.map { Item(id: $0.id, title: $0.title, cover: $0.cover, subtitle: app.sourceName($0.source)) })
                section("You May Also Like", similar.map { Item(id: $0.id, title: $0.title, cover: $0.cover, subtitle: app.sourceName($0.source)) })
            }
            .padding(20)
        }
        .navigationTitle("Related")
        .navigationBarTitleDisplayMode(.inline)
        .themedBackground()
    }

    /// On iPad the grid's own covers, as in Browse; on iPhone small ones, three or four to a row.
    private var columns: [GridItem] {
        app.roomy ? app.gridItems : [GridItem(.adaptive(minimum: 96, maximum: 140), spacing: 14, alignment: .top)]
    }

    @ViewBuilder private func section(_ heading: String, _ items: [Item]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(heading).font(.title3.weight(.semibold))
                LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                    ForEach(items) { item in
                        RouteLink(.novel(id: item.id, title: item.title), zoom: true) {
                            NovelCard(title: item.title, cover: item.cover, subtitle: item.subtitle)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

/// A novel's description: five lines, and More only when the text runs past them, as the
/// App Store and Books show it. A wide page has room for more of it, in the size of a text to read:
/// eight lines in a column of its own, or as many as fit beside the cover.
struct NovelDescription: View {
    let text: AttributedString
    let expanded: Bool
    var wide = false
    var lines: Int? = nil
    /// Its identifier, and with ".more" the button's.
    var id = "novel.description"
    let toggle: () -> Void
    @State private var fullHeight: CGFloat = 0
    @State private var shortHeight: CGFloat = 0

    private var cut: Bool { fullHeight > shortHeight + 1 }
    private var shown: Int { lines ?? (wide ? 8 : 5) }
    private var font: Font { wide ? .body : .subheadline }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text)
                .font(font)
                .lineLimit(expanded ? nil : shown)
                .fixedSize(horizontal: false, vertical: true)
                .background {
                    // The text's full and short heights, measured out of sight.
                    ZStack {
                        Text(text).font(font).fixedSize(horizontal: false, vertical: true)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                        Text(text).font(font).lineLimit(shown).fixedSize(horizontal: false, vertical: true)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shortHeight = $0 }
                    }
                    .hidden()
                }
                .accessibilityIdentifier(id)
            if cut || expanded {
                Button(action: toggle) {
                    Text(expanded ? "Less" : "More")
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier(id + ".more")
            }
        }
    }
}
