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
    let search: DiscoverSearch
    let open: (DiscoverBook) -> Void
    @State private var pool: [DiscoverBook] = []
    @State private var loaded = false
    @State private var failed = false
    @State private var source: String?
    @State private var tag: String?
    private var query: String { search.text }

    private var filtering: Bool { source != nil || tag != nil || !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        let picks = app.shelves.discoverShown
        let pickIds = Set(picks.map(\.hardcoverId))
        let matches = DiscoverFilter.apply(pool, source: source, tag: tag, query: query)
        // Unfiltered, the picks lead and the rest follow without repeating them.
        let rest = filtering ? matches : matches.filter { !pickIds.contains($0.hardcoverId) }
        List {
            if !filtering {
                Section { RecommendationsRefreshRow(refresher: app.shelves.refresher) }
            }
            if !filtering && !picks.isEmpty {
                Section {
                    ForEach(picks, id: \.hardcoverId) { book in row(book, note: ShelfLogic.discoverSubtitle(book)) }
                } header: {
                    Text("Top Picks")
                } footer: {
                    Text(RecapLogic.modelName(picks.first?.model).map { "Picked by AI · \($0) from your Hardcover reading" } ?? "Picked by AI")
                }
            }
            if !rest.isEmpty {
                Section {
                    ForEach(rest, id: \.hardcoverId) { book in row(book, note: book.vibe ?? sourceLabel(book)) }
                } header: {
                    Text(filtering ? "\(rest.count) \(rest.count == 1 ? "Book" : "Books")" : "More to Explore")
                }
            }
        }
        .accessibilityIdentifier("discover.all")
        .overlay {
            if !loaded && pool.isEmpty {
                ProgressView()
            } else if filtering && rest.isEmpty {
                if query.isEmpty {
                    ContentUnavailableView("No Books", systemImage: "line.3.horizontal.decrease.circle",
                                           description: Text("Nothing here matches these filters."))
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
        .navigationTitle("You Might Like")
        .navigationBarTitleDisplayMode(.inline)
        .themedBackground()
        .toolbar { ToolbarItem(placement: .topBarTrailing) { filterMenu } }
        .task { if !loaded { await load() }; await app.shelves.refresher.check() }
        // A new list came in while this page was open: the picks change by themselves, the rest here.
        .onChange(of: app.shelves.refresher.working) { _, working in if !working { Task { await load() } } }
        .refreshable { await load() }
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
        let tags = DiscoverFilter.topTags(pool)
        return Menu {
            Picker("Source", selection: $source) {
                Text("All Sources").tag(String?.none)
                ForEach(DiscoverFilter.sources(pool)) { s in Text(s.label).tag(Optional(s.rawValue)) }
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

    private func sourceLabel(_ book: DiscoverBook) -> String? {
        book.source.flatMap(DiscoverSource.init(rawValue:))?.label
    }

    private func row(_ book: DiscoverBook, note: String?) -> some View {
        Button { open(book) } label: {
            HStack(alignment: .top, spacing: 12) {
                Color.clear.frame(width: 56, height: 84)
                    .overlay { CoverImage(url: book.cover, title: book.title) }
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(book.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    let meta = [book.author, book.year.map(String.init), ShelfLogic.rating(book.rating).map { "★ \($0)" }]
                        .compactMap { $0 }.joined(separator: " · ")
                    if !meta.isEmpty { Text(meta).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    if let note, !note.isEmpty {
                        Text(note.capitalizedFirst).font(.caption).foregroundStyle(.secondary).lineLimit(3)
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
                withAnimation {
                    app.shelves.dismiss(discover: book.hardcoverId)
                    pool.removeAll { $0.hardcoverId == book.hardcoverId }
                }
            } label: { Label("Not Interested", systemImage: "hand.thumbsdown") }
        }
        .accessibilityIdentifier("discover.row.\(book.hardcoverId)")
    }
}
