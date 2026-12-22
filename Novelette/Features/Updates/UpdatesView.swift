import SwiftUI

struct UpdatesView: View {
    @Environment(AppModel.self) private var app
    /// The copy from last time, until the feed loads.
    @State private var saved: [NovelSummary] = []
    @State private var error: String?
    @State private var loaded = false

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
        }
    }

    private func row(_ novel: NovelSummary) -> some View {
        NavigationLink(value: Route.novel(id: novel.id, title: novel.title)) {
            HStack(spacing: 12) {
                Color.clear.frame(width: 48, height: 72)
                    .overlay { CoverImage(url: novel.cover, title: novel.title, nsfw: novel.nsfwCover ?? false, mode: novel.nsfwCoverMode) }
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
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
        .accessibilityIdentifier("updates.\(novel.id)")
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
