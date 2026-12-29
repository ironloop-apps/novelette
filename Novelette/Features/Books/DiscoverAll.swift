import SwiftUI

/// You Might Like in full, as See All on a Books shelf opens it: the AI's ranked picks first, then
/// everything else the server found on Hardcover for this reader (Want to Read, books like ones
/// they loved, their authors, series, genres), filtered by where a book came from or by a tag, and
/// searchable. A book opens its sheet (Get, the synopsis, why it was suggested).
/// The page's search text, typed into UIKit's search field: the page is pushed on the Library's
/// UIKit stack, where SwiftUI's searchable shows no field.
@MainActor
@Observable
final class DiscoverSearch: NSObject, UISearchResultsUpdating {
    var text = ""
    func updateSearchResults(for searchController: UISearchController) { text = searchController.searchBar.text ?? "" }
}

struct DiscoverAllView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var size
    let search: DiscoverSearch
    let open: (DiscoverBook) -> Void
    let openAny: (PoolBook) -> Void
    /// The page was left: what a tap still had on the way isn't opened over the next one.
    let left: () -> Void
    @State private var everywhere = PoolSearchSession()
    @State private var tries = 0
    @State private var pool: [DiscoverBook] = []
    @State private var loaded = false
    @State private var failed = false
    @State private var source: String?
    @State private var tag: String?
    private var query: String { search.text }

    /// Words to search all books for; a filter alone is only for this list.
    private var searchesAll: Bool { source == nil && tag == nil && PoolLogic.query(query) != nil }

    private var filtering: Bool { source != nil || tag != nil || !query.trimmingCharacters(in: .whitespaces).isEmpty }

    /// The pool without the picks, and without what was turned down.
    private var others: [DiscoverBook] {
        let picks = Set(app.shelves.discoverShown.map(\.hardcoverId))
        return pool.filter { !picks.contains($0.hardcoverId) && !app.shelves.isDismissed($0) }
    }

    var body: some View {
        let picks = app.shelves.discoverShown
        // Unfiltered, the picks lead and the rest follow without repeating them; a filter goes over
        // both, as the server's own ideas aren't all in the pool.
        let rest = filtering ? DiscoverFilter.apply(picks + others, source: source, tag: tag, query: query) : others
        Group {
            if !filtering, let sections = DiscoverSection.sections(picks) {
                DiscoverIdeas(sections: sections, rest: rest, attribution: attribution(picks)) { book, note, whole in
                    row(book, note: note, whole: whole)
                }
            } else if searchesAll {
                found(rest)
            } else if app.roomy {
                // In columns too: one long row to a book left most of an iPad's width empty.
                DiscoverIdeas(sections: filtering || picks.isEmpty ? [] : [DiscoverSection(id: "picks", title: "Top Picks", groups: [.init(idea: nil, books: picks)])],
                              rest: rest, restTitle: restTitle(rest), refresh: !filtering,
                              attribution: filtering || picks.isEmpty ? "" : attribution(picks)) { book, note, whole in
                    row(book, note: note, whole: whole)
                }
            } else {
                list(picks: picks, rest: rest)
            }
        }
        .accessibilityIdentifier("discover.all")
        .overlay {
            if searchesAll {
                EmptyView()
            } else if !loaded && pool.isEmpty {
                ProgressView()
            } else if filtering && rest.isEmpty {
                if query.isEmpty {
                    ContentUnavailableView("No Books", systemImage: "line.3.horizontal.decrease.circle",
                                           description: Text("Nothing here matches these filters."))
                } else if source == nil, tag == nil, let why = PoolLogic.whyNot(query) {
                    ContentUnavailableView("Not in Your Suggestions", systemImage: "magnifyingglass", description: Text(why))
                        .accessibilityIdentifier("pool.short")
                } else {
                    ContentUnavailableView.search(text: query)
                }
            } else if failed && pool.isEmpty && picks.isEmpty {
                ContentUnavailableView {
                    Label("Couldn't Load", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("Couldn't load the list right now.")
                } actions: {
                    Button("Try Again") { loaded = false; Task { await load() } }.glassButton()
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let gone = app.shelves.undoable { UndoBar(title: gone.title) { app.shelves.undoDismiss() } }
        }
        .navigationTitle("You Might Like")
        .navigationBarTitleDisplayMode(.inline)
        .themedBackground()
        .toolbar { ToolbarItem(placement: .topBarTrailing) { filterMenu } }
        .task { if !loaded { await load() }; await app.shelves.refresher.check() }
        // A new list came in while this page was open: the picks change by themselves, the rest here.
        .onChange(of: app.shelves.refresher.working) { _, working in if !working { Task { await load() } } }
        .refreshable { await load() }
        .asksAgain(after: searchesAll ? everywhere.trouble : nil, phase: app.scenePhase) { tries += 1 }
        .onDisappear(perform: left)
        // Not with a filter on: what it finds isn't shown then.
        .task(id: "\(tries) \(searchesAll ? query : "")") { await everywhere.search(searchesAll ? query : "", api: app.api) }
    }

    /// While searching: what is among the suggestions first, then all books.
    private func found(_ rest: [DiscoverBook]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                if !rest.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("You Might Like").font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 28, alignment: .topLeading)], alignment: .leading, spacing: 20) {
                            ForEach(rest, id: \.hardcoverId) { book in row(book, note: note(book), whole: book.reason != nil) }
                        }
                    }
                }
                PoolSearchResults(session: everywhere, open: openAny) { tries += 1 }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, ShelfMetrics.margin)
            .padding(.vertical, 12)
        }
        .scrollDismissesKeyboard(.immediately)
    }

    /// Without named ideas, and for what a filter finds: one plain list.
    private func list(picks: [DiscoverBook], rest: [DiscoverBook]) -> some View {
        List {
            if !filtering {
                Section { RecommendationsRefreshRow(refresher: app.shelves.refresher) }
            }
            if !filtering && !picks.isEmpty {
                Section {
                    ForEach(picks, id: \.hardcoverId) { book in row(book, note: ShelfLogic.discoverSubtitle(book), whole: true) }
                } header: {
                    Text("Top Picks")
                } footer: {
                    Text(attribution(picks))
                }
            }
            if !rest.isEmpty {
                Section {
                    ForEach(rest, id: \.hardcoverId) { book in row(book, note: note(book), whole: book.reason != nil) }
                } header: {
                    Text(restTitle(rest))
                }
            }
        }
    }

    private func restTitle(_ rest: [DiscoverBook]) -> String {
        filtering ? "\(rest.count) \(rest.count == 1 ? "Book" : "Books")" : "More to Explore"
    }

    private func attribution(_ picks: [DiscoverBook]) -> String {
        RecapLogic.modelName(picks.first?.model).map { "Picked by AI · \($0) from your Hardcover reading" } ?? "Picked by AI"
    }

    private func load() async {
        do {
            pool = try await app.api.catalogBooks()
            failed = false
        } catch {
            failed = true
        }
        loaded = true
    }

    /// Where the book came from and what it's like, in the Library's filter style: one menu.
    private var filterMenu: some View {
        let all = app.shelves.discoverShown + others
        let tags = DiscoverFilter.topTags(all)
        return Menu {
            Picker("Source", selection: $source) {
                Text("All Sources").tag(String?.none)
                ForEach(DiscoverFilter.sources(all)) { s in Text(s.label).tag(Optional(s.rawValue)) }
            }
            if !tags.isEmpty {
                Picker("Tag", selection: $tag) {
                    Text("Any Tag").tag(String?.none)
                    ForEach(tags, id: \.self) { t in Text(t).tag(Optional(t)) }
                }
                .pickerStyle(.menu)
            }
            if source != nil || tag != nil {
                Button("Clear Filters", systemImage: "xmark.circle") { source = nil; tag = nil }
            }
        } label: {
            Label("Filter", systemImage: source != nil || tag != nil
                  ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .accessibilityIdentifier("discover.filter")
    }

    private func note(_ book: DiscoverBook) -> String? {
        book.reason ?? book.vibe ?? book.source.flatMap(DiscoverSource.init(rawValue:))?.label
    }

    /// `whole`: the reason is why the book is here, so all of it shows.
    private func row(_ book: DiscoverBook, note: String?, whole: Bool = false) -> some View {
        Button { open(book) } label: {
            HStack(alignment: .top, spacing: 12) {
                Color.clear.frame(width: 56, height: 84)
                    .overlay { CoverImage(url: book.cover, title: book.title) }
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .accessibilityHidden(true) // the title is read anyway, a missing cover would read as letters
                VStack(alignment: .leading, spacing: 3) {
                    Text(book.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    let meta = [book.author, book.year.map(String.init), ShelfLogic.rating(book.rating).map { "★ \($0)" }]
                        .compactMap { $0 }.joined(separator: " · ")
                    if !meta.isEmpty { Text(meta).font(.caption).foregroundStyle(.secondary).lineLimit(size.isAccessibilitySize ? nil : 1) }
                    if let note, !note.isEmpty {
                        Text(note.capitalizedFirst).font(whole ? .footnote : .caption).foregroundStyle(whole ? .primary : .secondary)
                            .lineLimit(whole ? nil : 3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { open(book) } label: { Label("Get", systemImage: "arrow.down.circle") }
            Button {
                withAnimation { app.shelves.dismiss(discover: book) }
            } label: { Label("Not Interested", systemImage: "hand.thumbsdown") }
        }
        .accessibilityIdentifier("discover.row.\(book.hardcoverId)")
    }
}

/// You Might Like by idea, as the App Store sets out its lists: a large heading, then the books in
/// as many columns as the screen has room for.
private struct DiscoverIdeas<Row: View>: View {
    @Environment(AppModel.self) private var app
    let sections: [DiscoverSection]
    let rest: [DiscoverBook]
    var restTitle = "More to Explore"
    var refresh = true
    let attribution: String
    /// A book, what to say about it, and whether all of that shows.
    let row: (DiscoverBook, String?, Bool) -> Row

    private let columns = [GridItem(.adaptive(minimum: 320), spacing: 28, alignment: .topLeading)]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 32) {
                if refresh { RecommendationsRefreshRow(refresher: app.shelves.refresher) }
                ForEach(sections) { section in
                    VStack(alignment: .leading, spacing: 14) {
                        heading(section.title).accessibilityIdentifier("discover.section.\(section.id)")
                        ForEach(section.groups) { group in
                            if let idea = group.idea {
                                Text(idea).font(.headline).foregroundStyle(.secondary)
                                    .accessibilityAddTraits(.isHeader)
                                    .padding(.top, group == section.groups.first ? 0 : 8)
                            }
                            grid(group.books) { row($0, ShelfLogic.discoverSubtitle($0), true) }
                        }
                    }
                }
                if !attribution.isEmpty { Text(attribution).font(.footnote).foregroundStyle(.secondary) }
                if !rest.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        heading(restTitle)
                        grid(rest) { row($0, $0.vibe ?? $0.source.flatMap(DiscoverSource.init(rawValue:))?.label, false) }
                    }
                }
            }
            .padding(.horizontal, ShelfMetrics.margin)
            .padding(.vertical, 12)
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
    }

    private func grid(_ books: [DiscoverBook], row: @escaping (DiscoverBook) -> Row) -> some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
            ForEach(books, id: \.hardcoverId) { book in row(book) }
        }
    }
}

/// Not Interested, taken back: at the foot of the page for a few seconds.
private struct UndoBar: View {
    let title: String
    let undo: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text("“\(title)” won't be suggested again").font(.subheadline).lineLimit(2)
            Spacer(minLength: 8)
            Button("Undo", action: undo)
                .font(.subheadline.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityIdentifier("discover.undo")
        }
        .padding(.leading, 18).padding(.trailing, 14).padding(.vertical, 2)
        .frame(maxWidth: 520)
        .glassSurface(in: Capsule())
        .padding(.horizontal, 16).padding(.bottom, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}
