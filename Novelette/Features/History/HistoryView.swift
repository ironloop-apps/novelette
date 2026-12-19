import SwiftUI

struct HistoryView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.readerZoom) private var readerZoom
    @State private var groups: [HistoryGroup] = []
    @State private var page = 1
    @State private var hasMore = false
    @State private var error: String?
    @State private var loaded = false
    @State private var expanded: Set<String> = []
    @State private var entries: [String: [HistoryEntry]] = [:]
    @State private var confirmClear: String?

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
                        ForEach(items) { g in
                            row(g)
                            if expanded.contains(g.id) {
                                if let list = entries[g.id] {
                                    ForEach(list) { entry in entryRow(entry, group: g) }
                                } else {
                                    ProgressView().frame(maxWidth: .infinity)
                                }
                            }
                        }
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
            .themedBackground()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Clear History (Keep Library)", role: .destructive) { confirmClear = "library" }
                        Button("Clear All History", role: .destructive) { confirmClear = "none" }
                    } label: { Image(systemName: "trash") }
                    .accessibilityLabel("Clear history options")
                    .accessibilityIdentifier("history.clear")
                    // Anchored here so on iPad it points at the button, not the middle of the list.
                    .confirmationDialog(confirmClear == "library" ? "Clear history for novels not in your Library?" : "Clear all reading history?",
                                        isPresented: Binding(get: { confirmClear != nil }, set: { if !$0 { confirmClear = nil } }),
                                        titleVisibility: .visible) {
                        Button("Clear", role: .destructive) {
                            let keep = confirmClear ?? "library"
                            Task {
                                do { try await app.api.clearHistory(keep: keep); await load(page: 1) }
                                catch { self.error = error.localizedDescription }
                            }
                        }
                    } message: { Text("Read marks are not affected; only the history list is cleared.") }
                }
            }
            .navigationDestination(for: Route.self) { routeDestination($0) }
            .task {
                guard !loaded else { return }
                // Fetched at launch: show it now, without a spinner.
                if let first = app.historyFeed { apply(first, page: 1); loaded = true; return }
                await load(page: 1)
            }
            .refreshable { await load(page: 1) }
            .onChange(of: app.readerRequest) { _, now in if now == nil { Task { await load(page: 1, merge: true) } } }
        }
    }

    private func row(_ g: HistoryGroup) -> some View {
        HStack(spacing: 12) {
            NavigationLink(value: Route.novel(id: g.novelId, title: g.novelTitle)) {
                HStack(spacing: 12) {
                    Color.clear.frame(width: 40, height: 60)
                        .overlay { CoverImage(url: g.novelCover, title: g.novelTitle, nsfw: g.nsfwCover ?? false, mode: g.nsfwCoverMode) }
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        // Resuming, or a chapter of this day, opens the reader out of this cover.
                        .readerZoomSource(zoomSource(g), in: readerZoom)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(g.novelTitle).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(summary(g)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        if let date = WireDate.parse(g.lastReadAt) {
                            Text(date, style: .time).font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                }
            }
            if g.chapterCount > 1 {
                Button {
                    withAnimation {
                        if expanded.contains(g.id) { expanded.remove(g.id) } else { expanded.insert(g.id); Task { await loadDay(g) } }
                    }
                } label: {
                    Image(systemName: expanded.contains(g.id) ? "chevron.up.circle" : "chevron.down.circle").font(.title3)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(expanded.contains(g.id) ? "Hide chapters" : "Show chapters")
                .accessibilityIdentifier("history.expand.\(g.novelId)")
            }
            if let chapter = g.lastChapterId {
                Button {
                    app.read(novel: g.novelId, title: g.novelTitle, chapter: chapter, from: zoomSource(g))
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

    private func entryRow(_ entry: HistoryEntry, group: HistoryGroup) -> some View {
        Button {
            app.read(novel: entry.novelId, title: entry.novelTitle, chapter: entry.chapterId, from: zoomSource(group))
        } label: {
            HStack {
                Text(entry.chapterTitle).font(.subheadline).foregroundStyle(.primary).lineLimit(1)
                Spacer()
                if let date = WireDate.parse(entry.readAt) { Text(date, style: .time).font(.caption2).foregroundStyle(.secondary) }
            }
            .padding(.leading, 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions {
            Button(role: .destructive) {
                entries[group.id]?.removeAll { $0.id == entry.id }
                Task {
                    try? await app.api.deleteHistoryEntry(chapter: entry.chapterId)
                    if entries[group.id]?.isEmpty == true { groups.removeAll { $0.id == group.id } }
                }
            } label: { Label("Remove", systemImage: "trash") }
        }
    }

    private func zoomSource(_ g: HistoryGroup) -> String { "history." + g.id }

    private func loadDay(_ g: HistoryGroup) async {
        do { entries[g.id] = try await app.api.historyDay(novel: g.novelId, day: g.day) }
        catch { entries[g.id] = []; expanded.remove(g.id); self.error = error.localizedDescription }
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

    /// `merge` folds a fresh first page into what is already shown (closing the reader), so
    /// loaded pages, the scroll position and expanded days stay; otherwise page 1 replaces everything.
    private func apply(_ r: HistoryResponse, page: Int, merge: Bool = false) {
        let items = r.items ?? []
        if page > 1 {
            groups += items.filter { n in !groups.contains { $0.id == n.id } }
        } else if merge && !groups.isEmpty {
            let fresh = Set(items.map(\.id))
            groups = items + groups.filter { !fresh.contains($0.id) }
            // Expanded days are refreshed in place; their old rows stay until the new ones arrive.
            entries = entries.filter { id, _ in groups.contains { $0.id == id } }
            for id in expanded { if let g = groups.first(where: { $0.id == id }) { Task { await loadDay(g) } } }
            return
        } else {
            groups = items
            entries = [:]
            for id in expanded { if let g = groups.first(where: { $0.id == id }) { Task { await loadDay(g) } } }
        }
        self.page = page
        hasMore = r.hasMore ?? false
    }

    private func load(page: Int, merge: Bool = false) async {
        guard app.credentials.isComplete else { loaded = true; return }
        do {
            let r = try await app.api.history(page: page)
            if page == 1 { app.noteHistory(r) }
            apply(r, page: page, merge: merge)
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
            hasMore = false
        }
        loaded = true
    }
}
