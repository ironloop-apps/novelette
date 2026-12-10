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
    @State private var newestFirst = false
    @State private var filter = Filter.all
    @State private var expanded = false
    @State private var busy = false
    @State private var confirmRemove = false

    enum Filter: String, CaseIterable { case all = "All", unread = "Unread", downloaded = "Downloaded" }

    private var libraryEntry: LibraryNovel? { app.inLibrary(novelId) }
    private var title: String { novel?.title ?? libraryEntry?.title ?? initialTitle }

    private var shownChapters: [ChapterSummary] {
        _ = app.downloads.revision
        var list = chapters
        switch filter {
        case .all: break
        case .unread: list = list.filter { !$0.isRead }
        case .downloaded: list = list.filter { app.downloads.isDownloaded($0.id) }
        }
        return newestFirst ? list.reversed() : list
    }

    /// Resume point: the server's, else the first unread chapter, else the first chapter.
    private var continueTarget: ChapterSummary? {
        if let id = resume?.resumeChapterId, let c = chapters.first(where: { $0.id == id }) { return c }
        return chapters.first { !$0.isRead } ?? chapters.first
    }

    var body: some View {
        List {
            Section { header.listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
            if let error, novel == nil {
                Section {
                    Text(error).foregroundStyle(.secondary)
                    Button("Try Again") { Task { await load() } }
                }
            }
            if novel != nil || !chapters.isEmpty {
                Section {
                    ForEach(shownChapters) { chapter in chapterRow(chapter) }
                    if chapters.isEmpty && !loading {
                        Text(novel?.chaptersHydrated == false ? "The server is still fetching the chapter list. Pull to refresh in a moment." : "No chapters.")
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    chapterHeader
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(title)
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
            Menu {
                Picker("Show", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Toggle("Newest first", isOn: $newestFirst)
            } label: {
                Label(filter == .all ? "Filter" : filter.rawValue, systemImage: "line.3.horizontal.decrease.circle")
                    .font(.subheadline)
            }
            .accessibilityIdentifier("novel.filter")
        }
        .textCase(nil)
        .padding(.vertical, 4)
    }

    private func chapterRow(_ chapter: ChapterSummary) -> some View {
        Button {
            app.read(novel: novelId, title: title, chapter: chapter.id)
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(chapter.title)
                        .foregroundStyle(chapter.isRead ? .secondary : .primary)
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        if let date = WireDate.relative(chapter.publishedAt) { Text(date) }
                        if chapter.hasImages == true { Image(systemName: "photo") }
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
        .swipeActions(edge: .leading) {
            Button {
                setRead([chapter], read: !chapter.isRead)
            } label: {
                Label(chapter.isRead ? "Unread" : "Read", systemImage: chapter.isRead ? "eye.slash" : "eye")
            }
            .tint(.accentColor)
        }
        .swipeActions(edge: .trailing) {
            if app.downloads.isDownloaded(chapter.id) {
                Button(role: .destructive) { app.downloads.delete([chapter]) } label: { Label("Delete", systemImage: "trash") }
            } else {
                Button { app.downloads.enqueue([chapter]) } label: { Label("Download", systemImage: "arrow.down.circle") }
                    .tint(.indigo)
            }
        }
        .contextMenu {
            Button { setRead(chaptersUpTo(chapter), read: true) } label: { Label("Mark Read Up to Here", systemImage: "checkmark.circle") }
            Button { setRead(chaptersFrom(chapter), read: false) } label: { Label("Mark Unread From Here", systemImage: "circle") }
            Button { app.downloads.enqueue(chaptersFrom(chapter)) } label: { Label("Download From Here", systemImage: "arrow.down.circle") }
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
                    Button { app.downloads.enqueue(chapters.filter { !$0.isRead }) } label: {
                        Label("Download Unread", systemImage: "arrow.down.circle")
                    }
                    Button { app.downloads.enqueue(chapters) } label: { Label("Download All", systemImage: "arrow.down.circle.dotted") }
                    Button(role: .destructive) { app.downloads.delete(chapters) } label: { Label("Delete Downloads", systemImage: "trash") }
                }
                Section {
                    Button { setRead(chapters, read: true) } label: { Label("Mark All Read", systemImage: "checkmark.circle") }
                    Button {
                        Task { busy = true; try? await app.api.refreshNovel(novelId); await load(force: true); busy = false }
                    } label: { Label("Check for New Chapters", systemImage: "arrow.clockwise") }
                    if let url = novel?.url, let link = URL(string: url) {
                        Link(destination: link) { Label("Open Source Page", systemImage: "safari") }
                    }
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
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
            if resume == nil { resume = app.progress[novelId] }
        }
    }

    private func setRead(_ list: [ChapterSummary], read: Bool) {
        let ids = Set(list.map(\.id))
        let stamp = read ? ISO8601DateFormatter().string(from: Date()) : nil
        for i in chapters.indices where ids.contains(chapters[i].id) { chapters[i].lastReadAt = stamp }
        if read, list.count > 1, let last = list.max(by: { $0.number < $1.number }) {
            // "Read up to here" is one server call; the server marks everything through it.
            let through: String? = list.count == chapters.count ? nil : last.id
            Task { try? await app.api.markNovel(novelId, read: true, through: through) }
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
