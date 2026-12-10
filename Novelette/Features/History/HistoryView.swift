import SwiftUI

struct HistoryView: View {
    @Environment(AppModel.self) private var app
    @State private var groups: [HistoryGroup] = []
    @State private var page = 1
    @State private var hasMore = false
    @State private var error: String?
    @State private var loaded = false

    private var days: [(String, [HistoryGroup])] {
        var order: [String] = []
        var map: [String: [HistoryGroup]] = [:]
        for g in groups {
            if map[g.day] == nil { order.append(g.day) }
            map[g.day, default: []].append(g)
        }
        return order.map { ($0, map[$0] ?? []) }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(days, id: \.0) { day, items in
                    Section(dayLabel(day)) {
                        ForEach(items) { g in row(g) }
                    }
                }
                if hasMore {
                    ProgressView().frame(maxWidth: .infinity)
                        .task { await load(page: page + 1) }
                }
            }
            .listStyle(.insetGrouped)
            .overlay {
                if !loaded { ProgressView() }
                else if groups.isEmpty {
                    ContentUnavailableView(error == nil ? "No history yet" : "Couldn't load history",
                                           systemImage: "clock", description: Text(error ?? "Chapters you read appear here."))
                }
            }
            .navigationTitle("History")
            .navigationDestination(for: Route.self) { routeDestination($0) }
            .task { if !loaded { await load(page: 1) } }
            .refreshable { await load(page: 1) }
            .onChange(of: app.readerRequest) { _, now in if now == nil { Task { await load(page: 1) } } }
        }
    }

    private func row(_ g: HistoryGroup) -> some View {
        HStack(spacing: 12) {
            NavigationLink(value: Route.novel(id: g.novelId, title: g.novelTitle)) {
                HStack(spacing: 12) {
                    Color.clear.frame(width: 40, height: 60)
                        .overlay { CoverImage(url: g.novelCover, title: g.novelTitle, nsfw: g.nsfwCover ?? false, mode: g.nsfwCoverMode) }
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(g.novelTitle).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(summary(g)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        if let date = WireDate.parse(g.lastReadAt) {
                            Text(date, style: .time).font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                }
            }
            if let chapter = g.lastChapterId {
                Button {
                    app.read(novel: g.novelId, title: g.novelTitle, chapter: chapter)
                } label: {
                    Image(systemName: "play.circle.fill").font(.title2)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Resume \(g.novelTitle)")
                .accessibilityIdentifier("history.resume.\(g.novelId)")
            }
        }
        .swipeActions {
            Button(role: .destructive) {
                groups.removeAll { $0.id == g.id }
                Task { try? await app.api.deleteHistoryDay(novel: g.novelId, day: g.day) }
            } label: { Label("Delete", systemImage: "trash") }
        }
    }

    private func summary(_ g: HistoryGroup) -> String {
        let latest = g.lastChapterNumber.map { "latest Ch \($0.chapterLabel)" } ?? (g.lastChapterTitle ?? "")
        return g.chapterCount == 1 ? (g.lastChapterTitle ?? latest) : "\(g.chapterCount) chapters · \(latest)"
    }

    private func dayLabel(_ day: String) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        guard let date = f.date(from: day) else { return day }
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.weekday(.wide).day().month(.abbreviated))
    }

    private func load(page: Int) async {
        guard app.credentials.isComplete else { loaded = true; return }
        do {
            let r = try await app.api.history(page: page)
            let items = r.items ?? []
            groups = page == 1 ? items : groups + items.filter { n in !groups.contains { $0.id == n.id } }
            self.page = page
            hasMore = r.hasMore ?? false
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
            hasMore = false
        }
        loaded = true
    }
}
