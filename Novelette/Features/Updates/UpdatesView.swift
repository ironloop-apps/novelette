import SwiftUI

struct UpdatesView: View {
    @Environment(AppModel.self) private var app
    @State private var items: [NovelSummary] = []
    @State private var error: String?
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            List {
                ForEach(items) { novel in
                    NavigationLink(value: Route.novel(id: novel.id, title: novel.title)) {
                        HStack(spacing: 12) {
                            Color.clear.frame(width: 48, height: 72)
                                .overlay { CoverImage(url: novel.cover, title: novel.title, nsfw: novel.nsfwCover ?? false, mode: novel.nsfwCoverMode) }
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .coverShadow(radius: 3)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(novel.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                                if let latest = novel.latestChapter { Text(latest).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                                if let when = WireDate.relative(novel.latestChapterAt ?? novel.lastUpdated) {
                                    Text(when).font(.caption2).foregroundStyle(.tertiary)
                                }
                            }
                            Spacer()
                            if let unread = novel.unreadCount, unread > 0 {
                                Text("\(unread) new")
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .padding(.horizontal, 8).padding(.vertical, 4)
                                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                    .accessibilityIdentifier("updates.\(novel.id)")
                    .listRowSeparator(.hidden, edges: .top)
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
                guard !loaded else { return }
                // Fetched at launch: show it now. Otherwise the copy from last time, then the network.
                if let feed = app.updatesFeed { items = feed; loaded = true; return }
                if items.isEmpty { items = app.store.read([NovelSummary].self, key: "updates") ?? [] }
                await load()
            }
            .refreshable { await load() }
        }
    }

    private func load() async {
        guard app.credentials.isComplete else { loaded = true; return }
        do {
            items = try await app.fetchUpdates()
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
            if items.isEmpty { items = app.store.read([NovelSummary].self, key: "updates") ?? [] }
        }
        loaded = true
    }
}
