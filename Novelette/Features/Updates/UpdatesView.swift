import SwiftUI

struct UpdatesView: View {
    @Environment(AppModel.self) private var app
    /// The copy from last time, until the feed loads.
    @State private var saved: [NovelSummary] = []
    @State private var error: String?
    @State private var loaded = false
    @State private var notice: ShownNotice?

    private var items: [NovelSummary] { app.updatesFeed ?? saved }

    private struct Day: Identifiable { let date: Date?; var items: [NovelSummary]; var id: Date { date ?? .distantPast } }

    /// By the day the latest chapter came out, newest first.
    private var days: [Day] {
        var byDay: [Date?: [NovelSummary]] = [:]
        for novel in items {
            let when = WireDate.parse(novel.latestChapterAt ?? novel.lastUpdated)
            byDay[when.map { Calendar.current.startOfDay(for: $0) }, default: []].append(novel)
        }
        return byDay.map { Day(date: $0.key, items: $0.value) }.sorted { $0.id > $1.id }
    }

    var body: some View {
        RoutedStack {
            List {
                ForEach(days) { day in
                    Section {
                        ForEach(day.items) { row($0) }
                    } header: {
                        Text(day.date.map { WireDate.dayLabel($0) } ?? "Earlier")
                            .font(.headline).foregroundStyle(.primary)
                    }
                    .listSectionSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .overlay {
                if !loaded { ProgressView() }
                else if items.isEmpty {
                    ContentUnavailableView(error == nil ? "No updates" : "Couldn't load updates",
                                           systemImage: "sparkles", description: Text(error ?? "New chapters for your library show up here."))
                }
            }
            .navigationTitle("Updates")
            .themedBackground()
            .navigationDestination(for: Route.self) { routeDestination($0) }
            .task {
                // Fetched at launch: shown at once. Otherwise the copy from last time, then the network.
                if app.updatesFeed != nil { loaded = true }
                else if saved.isEmpty { saved = app.store.read([NovelSummary].self, key: "updates") ?? [] }
                if app.updatesStale { await load() }
            }
            // Something was read: the unread counts have changed.
            .onChange(of: app.readerClosed) { _, _ in Task { await load() } }
            .onChange(of: app.credentials.baseURL) { _, _ in saved = []; loaded = false; Task { await load() } }
            .refreshable { await load() }
            .noticeBar($notice)
        }
    }

    private func row(_ novel: NovelSummary) -> some View {
        // Nothing left to read there: it stays in its place, out of the way of what is new.
        let caughtUp = novel.unreadCount == 0
        return HStack(spacing: 8) {
            RowLink(route: .novel(id: novel.id, title: novel.title)) { label(novel).opacity(caughtUp ? 0.5 : 1) }
                .accessibilityIdentifier("updates.\(novel.id)")
            // Straight into the next chapter, as in History.
            if !caughtUp, let chapter = app.progress[novel.id]?.resumeChapterId {
                Button { read(novel, chapter) } label: {
                    Image(systemName: "play.circle.fill").font(.title2).rowButton()
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Continue \(novel.title)")
                .accessibilityIdentifier("updates.read.\(novel.id)")
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !caughtUp {
                Button { markRead(novel) } label: { Label("Mark Read", systemImage: "checkmark.circle") }.tint(.accentColor)
                Button { download(novel) } label: { Label("Download", systemImage: "arrow.down.circle") }.tint(.indigo)
            }
        }
        // The same for whoever doesn't think of swiping.
        .contextMenu {
            if !caughtUp, let chapter = app.progress[novel.id]?.resumeChapterId {
                Button { read(novel, chapter) } label: { Label("Continue Reading", systemImage: "book") }
            }
            OpenNovelButton(id: novel.id, title: novel.title)
            if !caughtUp {
                Divider()
                Button { markRead(novel) } label: { Label("Mark Read", systemImage: "checkmark.circle") }
                Button { download(novel) } label: { Label("Download Next \(Self.ahead) Chapters", systemImage: "arrow.down.circle") }
            }
        }
    }

    private static let ahead = 10

    private func read(_ novel: NovelSummary, _ chapter: String) {
        app.read(novel: novel.id, title: novel.title, chapter: chapter, from: zoomSource(novel))
    }

    private func zoomSource(_ novel: NovelSummary) -> String { "updates." + novel.id }

    private func markRead(_ novel: NovelSummary) {
        Task {
            // Its list says which chapters that is, so that it can be taken back.
            await app.loadNovel(novel.id)
            let list = app.novelEntry(novel.id).chapters
            guard !list.isEmpty else { app.markNovels([novel.id], read: true); return }
            let undo = app.markWithUndo(list, novel: novel.id, read: true)
            notice = ShownNotice(text: "\(novel.title) marked read", undo: undo.map { mark in { app.undo(mark) } })
        }
    }

    private func download(_ novel: NovelSummary) {
        Task {
            let plan = await app.planDownload([novel.id], ahead: Self.ahead)
            notice = ShownNotice(text: plan.without > 0 ? plan.error ?? "No chapters yet" : DownloadQueue.said(app.start(plan)))
        }
    }

    private func label(_ novel: NovelSummary) -> some View {
        HStack(spacing: 12) {
            Color.clear.frame(width: 48, height: 72)
                .overlay { CoverImage(url: novel.cover, title: novel.title, nsfw: novel.nsfwCover ?? false, mode: novel.nsfwCoverMode) }
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .readerZoomSource(zoomSource(novel))
            VStack(alignment: .leading, spacing: 4) {
                Text(novel.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                if let latest = novel.latestChapter { Text(latest).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                if let when = WireDate.relative(novel.latestChapterAt ?? novel.lastUpdated) {
                    Text(when).font(.caption2).foregroundStyle(.tertiary)
                }
            }
            Spacer()
            // In the label, so it sits before the chevron as Mail's counts do.
            if let unread = novel.unreadCount, unread > 0 {
                Text("\(unread)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    .accessibilityLabel("\(unread) unread")
            }
        }
    }

    private func load() async {
        guard app.credentials.isComplete else { loaded = true; return }
        do {
            _ = try await app.fetchUpdates()
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
        loaded = true
    }
}
