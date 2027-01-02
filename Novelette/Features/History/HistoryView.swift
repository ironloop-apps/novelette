import SwiftUI

struct HistoryView: View {
    @Environment(AppModel.self) private var app
    @State private var groups: [HistoryGroup] = []
    @State private var page = 1
    @State private var hasMore = false
    /// A load of the next page failed: the first page's word on more pages counts again.
    @State private var stopped = false
    @State private var error: String?
    @State private var loaded = false
    @State private var expanded: Set<String> = []
    @State private var entries: [String: [HistoryEntry]] = [:]
    @State private var confirmClear: String?
    @State private var query = ""
    @State private var searchOpen = false
    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    private var days: [(String, [HistoryGroup])] {
        var order: [String] = []
        var map: [String: [HistoryGroup]] = [:]
        for g in HistoryLogic.matching(groups, query) {
            if map[g.day] == nil { order.append(g.day) }
            map[g.day, default: []].append(g)
        }
        return order.map { ($0, map[$0] ?? []) }
    }

    var body: some View {
        let days = self.days
        return RoutedStack {
            List {
                ForEach(days, id: \.0) { day, items in
                    Section {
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
                    } header: {
                        if app.roomy { Text(dayLabel(day)).font(.headline).foregroundStyle(.primary) } else { Text(dayLabel(day)) }
                    }
                    .listSectionSeparator(app.roomy ? .hidden : .automatic)
                }
                if hasMore {
                    // A search goes on through the earlier days until what it finds fills the screen.
                    HStack(spacing: 8) {
                        ProgressView()
                        if searching { Text("Looking through earlier days").font(.subheadline).foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: .infinity)
                        // Keyed to the page: a short page leaves this row on screen, and it must ask again.
                        .task(id: page) { await load(page: page + 1) }
                }
            }
            .modifier(HistoryStyle(pad: app.roomy))
            .overlay { emptyPage(found: !days.isEmpty) }
            .searchable(text: $query, isPresented: $searchOpen, prompt: "Novels, Chapters")
            .searchedByKey("Search History", open: $searchOpen)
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
                                catch { refused(error) }
                            }
                        }
                    } message: { Text("Read marks are not affected; only the history list is cleared.") }
                }
            }
            .navigationDestination(for: Route.self) { routeDestination($0) }
            .task {
                // Fetched at launch: show it now, without a spinner.
                if !loaded, let first = app.historyFeed { apply(first, page: 1); loaded = true }
                // Or how it was last time, until the server answers: it may be out of reach.
                if !loaded, let saved = app.savedHistory {
                    apply(saved, page: 1)
                    hasMore = false
                    loaded = true
                }
                // Then again if it is old, or something was read since.
                if !loaded || app.historyStale { await load(page: 1, merge: app.historyFeed != nil) }
            }
            .refreshable { await load(page: 1) }
            .onChange(of: app.readerClosed) { _, _ in Task { await load(page: 1, merge: true) } }
            // Tapped again at the top: straight back into the last chapter read.
            .onChange(of: app.historyReselected) { _, _ in
                // While searching it leads back to the whole list.
                guard !searchOpen, !searching else { query = ""; searchOpen = false; return }
                guard let last = groups.first, let chapter = resume(last) else { return }
                app.read(novel: last.novelId, title: last.novelTitle, chapter: chapter, from: zoomSource(last))
            }
            .onChange(of: app.historyRefreshed) { _, _ in if loaded, let first = app.historyFeed { apply(first, page: 1, merge: true) } }
            .onChange(of: app.credentials.baseURL) { _, _ in
                // Another server's history: nothing of the old one stays.
                groups = []; entries = [:]; expanded = []; hasMore = false; page = 1; loaded = false
                Task { await load(page: 1) }
            }
        }
    }

    @ViewBuilder private func emptyPage(found: Bool) -> some View {
        if !loaded {
            ProgressView()
        } else if groups.isEmpty {
            ContentUnavailableView(error == nil ? "No history yet" : "Couldn't load history",
                                   systemImage: "clock", description: Text(error ?? "Chapters you read appear here."))
        } else if searching, !found, !hasMore {
            if let error {
                ContentUnavailableView("Couldn't look further back", systemImage: "magnifyingglass", description: Text(error))
            } else {
                ContentUnavailableView.search(text: query.trimmingCharacters(in: .whitespaces))
            }
        }
    }

    /// Where a row's play button leads. On the novel's latest day, on from where it was left, half-way
    /// through a chapter or at the next one: the last chapter read there is finished. On an earlier
    /// day, that day's last chapter.
    private func resume(_ g: HistoryGroup) -> String? {
        HistoryLogic.resume(g, in: groups, place: app.progress[g.novelId]?.resumeChapterId)
    }

    private func row(_ g: HistoryGroup) -> some View {
        // Between two buttons there is room for a finger that is a little off.
        HStack(spacing: 8) {
            RowLink(route: .novel(id: g.novelId, title: g.novelTitle)) {
                HStack(spacing: 12) {
                    Color.clear.frame(width: app.roomy ? 48 : 40, height: app.roomy ? 72 : 60)
                        .overlay { CoverImage(url: g.novelCover, title: g.novelTitle, nsfw: g.nsfwCover ?? false, mode: g.nsfwCoverMode) }
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        // Resuming, or a chapter of this day, opens the reader out of this cover.
                        .readerZoomSource(zoomSource(g)).routeZoomSource(cornerRadius: 5)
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
                    toggle(g)
                } label: {
                    Image(systemName: expanded.contains(g.id) ? "chevron.up.circle" : "chevron.down.circle").font(.title3)
                        .rowButton()
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(expanded.contains(g.id) ? "Hide chapters" : "Show chapters")
                .accessibilityIdentifier("history.expand.\(g.novelId)")
            }
            if let chapter = resume(g) {
                Button { read(g, chapter) } label: {
                    Image(systemName: "play.circle.fill").font(.title2).rowButton()
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Resume \(g.novelTitle)")
                .accessibilityIdentifier("history.resume.\(g.novelId)")
            }
        }
        .swipeActions {
            Button(role: .destructive) { delete(g) } label: { Label("Delete", systemImage: "trash") }
        }
        .contextMenu {
            if let chapter = resume(g) {
                Button { read(g, chapter) } label: { Label("Continue Reading", systemImage: "book") }
            }
            OpenNovelButton(id: g.novelId, title: g.novelTitle)
            if g.chapterCount > 1 {
                Button { toggle(g) } label: {
                    Label(expanded.contains(g.id) ? "Hide Chapters" : "Show Chapters", systemImage: "list.bullet")
                }
            }
            Divider()
            Button(role: .destructive) { delete(g) } label: { Label("Delete from History", systemImage: "trash") }
        }
    }

    /// A delete or clear the server didn't take.
    private func refused(_ error: Error) { app.say("History couldn't be changed. \(error.localizedDescription)") }

    private func read(_ g: HistoryGroup, _ chapter: String) {
        app.read(novel: g.novelId, title: g.novelTitle, chapter: chapter, from: zoomSource(g))
    }

    private func toggle(_ g: HistoryGroup) {
        withAnimation {
            if expanded.contains(g.id) { expanded.remove(g.id) } else { expanded.insert(g.id); Task { await loadDay(g) } }
        }
    }

    private func delete(_ g: HistoryGroup) {
        guard let index = groups.firstIndex(where: { $0.id == g.id }) else { return }
        groups.remove(at: index)
        Task {
            do { try await app.api.deleteHistoryDay(novel: g.novelId, day: g.day) }
            catch {
                // Still on the server: put it back rather than let it return later.
                if !groups.contains(where: { $0.id == g.id }) { groups.insert(g, at: min(index, groups.count)) }
                refused(error)
            }
        }
    }

    private func entryRow(_ entry: HistoryEntry, group: HistoryGroup) -> some View {
        Button { read(group, entry.chapterId) } label: {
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
            Button(role: .destructive) { remove(entry, of: group) } label: { Label("Remove", systemImage: "trash") }
        }
        .contextMenu {
            Button { read(group, entry.chapterId) } label: { Label("Read This Chapter", systemImage: "book") }
            Divider()
            Button(role: .destructive) { remove(entry, of: group) } label: { Label("Remove from History", systemImage: "trash") }
        }
    }

    private func remove(_ entry: HistoryEntry, of group: HistoryGroup) {
        entries[group.id]?.removeAll { $0.id == entry.id }
        Task {
            do {
                try await app.api.deleteHistoryEntry(chapter: entry.chapterId)
                if entries[group.id]?.isEmpty == true { groups.removeAll { $0.id == group.id } }
                // The day's count and latest chapter come from the server.
                await load(page: 1, merge: true)
            } catch {
                refused(error)
                await loadDay(group)
            }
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
        // The server's day, whatever calendar the phone is set to.
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        guard let date = f.date(from: day) else { return day }
        return WireDate.dayLabel(date)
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
            hasMore = HistoryLogic.hasMore(afterMerge: r.hasMore, pagesLoaded: self.page, stopped: stopped, was: hasMore)
            stopped = false
            return
        } else {
            groups = items
            entries = [:]
            for id in expanded { if let g = groups.first(where: { $0.id == id }) { Task { await loadDay(g) } } }
        }
        self.page = page
        hasMore = r.hasMore ?? false
        stopped = false
    }

    private func load(page: Int, merge: Bool = false) async {
        guard app.credentials.isComplete else { loaded = true; return }
        do {
            let reads = app.readerClosed
            let r = try await app.api.history(page: page)
            if page == 1 { app.noteHistory(r, reads: reads) }
            apply(r, page: page, merge: merge)
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
            hasMore = false
            stopped = true
        }
        loaded = true
    }
}

/// On iPad as Updates beside it: rows from edge to edge under the day.
private struct HistoryStyle: ViewModifier {
    let pad: Bool

    func body(content: Content) -> some View {
        if pad { content.listStyle(.plain) } else { content.listStyle(.insetGrouped) }
    }
}
