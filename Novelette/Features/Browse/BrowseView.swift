import SwiftUI

struct BrowseView: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""
    @State private var results: [NovelSummary] = []
    @State private var searching = false
    @State private var searched = false
    @State private var failedSources: [String] = []
    @State private var sources: [SourceInfo] = []
    @State private var error: String?
    @State private var segment = Segment.sources
    @State private var searchPage = 1
    /// The term the shown results are for; paging uses it, not whatever is in the field now.
    @State private var submittedTerm = ""
    /// Bumped by every new search and every clear, so a late answer can tell it is stale.
    @State private var searchToken = 0
    @State private var searchHasMore = false
    @State private var loadingMore = false
    @State private var genres: [GenreGroup] = []

    enum Segment: String, CaseIterable { case sources = "Sources", forYou = "For You", genres = "Genres" }

    private var columns: [GridItem] { app.gridItems }

    var body: some View {
        NavigationStack {
            Group {
                if searched || searching {
                    resultsView
                } else {
                    // The picker rides in a bar the list scrolls under, rather than on a strip of its own.
                    Group {
                        switch segment {
                        case .sources: sourcesList
                        case .forYou: NovelFeed(id: "for-you") { page in try await app.api.recommendations(page: page) }
                        case .genres: genreList
                        }
                    }
                    .topBar {
                        Picker("Browse", selection: $segment) {
                            ForEach(Segment.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal).padding(.bottom, 6)
                        .accessibilityIdentifier("browse.segment")
                    }
                }
            }
            .navigationTitle("Browse")
            .themedBackground()
            .searchable(text: $query, prompt: "Search all sources")
            .onSubmit(of: .search) { Task { await search() } }
            .onChange(of: query) { _, new in if new.isEmpty { searchToken += 1; searching = false; searched = false; results = []; searchHasMore = false } }
            .navigationDestination(for: Route.self) { routeDestination($0) }
            .task { if sources.isEmpty { await loadSources() } }
        }
    }

    private var sourcesList: some View {
        List {
            Section("Sources") {
                ForEach(sources.filter(\.enabled)) { source in
                    NavigationLink(value: Route.source(source)) {
                        Label(source.name, systemImage: "globe")
                    }
                    .accessibilityIdentifier("browse.source.\(source.key)")
                }
            }
        }
        .overlay {
            if let error, sources.isEmpty {
                ContentUnavailableView("Couldn't load sources", systemImage: "globe", description: Text(error))
            }
        }
        .refreshable { await loadSources() }
    }

    private var genreList: some View {
        let all = Array(Set(genres.flatMap { $0.genres ?? [] })).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        return List(all, id: \.self) { genre in
            NavigationLink(value: Route.genre(genre)) { Text(genre.capitalized) }
                .accessibilityIdentifier("browse.genre.\(genre)")
        }
        .overlay { if genres.isEmpty { ProgressView() } }
        .task { if genres.isEmpty { genres = (try? await app.api.genres()) ?? [] } }
    }

    private var resultsView: some View {
        ScrollView {
            if !failedSources.isEmpty {
                Label("Some sources didn't answer: \(failedSources.joined(separator: ", "))", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal)
            }
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(results) { novel in
                    NavigationLink(value: Route.novel(id: novel.id, title: novel.title)) {
                        NovelCard(title: novel.title, cover: novel.cover, nsfw: novel.nsfwCover ?? false, mode: novel.nsfwCoverMode,
                                  subtitle: app.inLibrary(novel.id) != nil ? "In library" : novel.source)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("result.\(novel.id)")
                    .contextMenu { AddToLibraryButton(novel: novel) }
                }
            }
            .padding()
            if searchHasMore && !results.isEmpty {
                ProgressView().padding().task { await loadMoreResults() }
            }
        }
        .overlay {
            if searching { ProgressView() }
            else if results.isEmpty { ContentUnavailableView.search(text: submittedTerm) }
        }
    }

    private func search() async {
        let term = query.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { return }
        searchToken += 1
        let token = searchToken
        submittedTerm = term
        searching = true
        do {
            let r = try await app.api.search(term)
            guard token == searchToken else { return }
            results = r.items ?? []
            searchPage = 1
            searchHasMore = r.hasNextPage ?? false
            failedSources = (r.failedSources ?? []) + (r.timedOutSources ?? [])
        } catch {
            guard token == searchToken else { return }
            results = []
            failedSources = [error.localizedDescription]
        }
        searching = false
        searched = true
    }

    private func loadMoreResults() async {
        guard !loadingMore else { return }
        loadingMore = true
        defer { loadingMore = false }
        let term = submittedTerm
        let token = searchToken
        let r = try? await app.api.search(term, page: searchPage + 1)
        guard token == searchToken else { return }
        guard let r else { searchHasMore = false; return }
        let new = (r.items ?? []).filter { n in !results.contains { $0.id == n.id } }
        results += new
        searchPage += 1
        searchHasMore = (r.hasNextPage ?? false) && !new.isEmpty
    }

    private func loadSources() async {
        guard app.credentials.isComplete else { return }
        do { sources = try await app.api.sources(); error = nil } catch { self.error = error.localizedDescription }
    }
}

struct SourceListingView: View {
    @Environment(AppModel.self) private var app
    let source: SourceInfo
    @State private var listing: String = ""
    @State private var items: [NovelSummary] = []
    @State private var page = 1
    @State private var hasMore = false
    @State private var loading = false
    @State private var error: String?

    private var columns: [GridItem] { app.gridItems }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(items) { novel in
                    NavigationLink(value: Route.novel(id: novel.id, title: novel.title)) {
                        NovelCard(title: novel.title, cover: novel.cover, nsfw: novel.nsfwCover ?? false, mode: novel.nsfwCoverMode,
                                  subtitle: app.inLibrary(novel.id) != nil ? "In library" : nil)
                    }
                    .buttonStyle(.plain)
                }
                if hasMore {
                    ProgressView().task { await load(page: page + 1) }
                }
            }
            .padding()
        }
        .topBar {
            if let listings = source.supportedListings, listings.count > 1 {
                Picker("Listing", selection: $listing) {
                    ForEach(listings, id: \.key) { Text($0.label).tag($0.key) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal).padding(.bottom, 6)
            }
        }
        .overlay {
            if loading && items.isEmpty { ProgressView() }
            else if let error, items.isEmpty { ContentUnavailableView("Couldn't load", systemImage: "globe", description: Text(error)) }
        }
        .navigationTitle(source.name)
        .themedBackground()
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if listing.isEmpty { listing = source.supportedListings?.first?.key ?? "latest" }
        }
        .onChange(of: listing) { _, _ in items = []; Task { await load(page: 1) } }
        .refreshable { await load(page: 1) }
    }

    private func load(page: Int) async {
        guard !listing.isEmpty, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let r = try await app.api.listing(source: source.key, listing: listing, page: page)
            let fresh = r.items ?? []
            items = page == 1 ? fresh : items + fresh.filter { n in !items.contains { $0.id == n.id } }
            self.page = page
            hasMore = (r.hasNextPage ?? false) && !fresh.isEmpty
            error = nil
        } catch {
            self.error = error.localizedDescription
            hasMore = false
        }
    }
}

/// Long-press action shared by every novel grid outside the Library.
struct AddToLibraryButton: View {
    @Environment(AppModel.self) private var app
    let novel: NovelSummary
    var body: some View {
        if app.inLibrary(novel.id) == nil {
            Button {
                Task { try? await app.api.addToLibrary(novel.id); await app.loadLibrary() }
            } label: { Label("Add to Library", systemImage: "bookmark") }
        } else {
            Button(role: .destructive) {
                app.library.removeAll { $0.id == novel.id }
                Task { try? await app.api.removeFromLibrary(novel.id) }
            } label: { Label("Remove from Library", systemImage: "bookmark.slash") }
        }
    }
}

/// A paged grid of novels from any search-shaped endpoint.
struct NovelFeed: View {
    @Environment(AppModel.self) private var app
    let id: String
    let fetch: (Int) async throws -> SearchResponse
    @State private var items: [NovelSummary] = []
    @State private var page = 0
    @State private var hasMore = true
    @State private var loading = false
    @State private var error: String?

    private var columns: [GridItem] { app.gridItems }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(items) { novel in
                    NavigationLink(value: Route.novel(id: novel.id, title: novel.title)) {
                        NovelCard(title: novel.title, cover: novel.cover, nsfw: novel.nsfwCover ?? false, mode: novel.nsfwCoverMode,
                                  subtitle: app.inLibrary(novel.id) != nil ? "In library" : novel.source)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("feed.\(novel.id)")
                    .contextMenu { AddToLibraryButton(novel: novel) }
                }
            }
            .padding()
            if hasMore && !items.isEmpty {
                ProgressView().padding().task { await load(page + 1) }
            }
        }
        .overlay {
            if items.isEmpty {
                if loading { ProgressView() }
                else if let error { ContentUnavailableView("Couldn't load", systemImage: "exclamationmark.triangle", description: Text(error)) }
                else if page > 0 { ContentUnavailableView("Nothing here yet", systemImage: "sparkles", description: Text("Read a few chapters and recommendations appear here.")) }
            }
        }
        .refreshable { await load(1) }
        .task(id: id) { if items.isEmpty { await load(1) } }
    }

    private func load(_ next: Int) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let r = try await fetch(next)
            let new = r.items ?? []
            items = next == 1 ? new : items + new.filter { n in !items.contains { $0.id == n.id } }
            page = next
            hasMore = (r.hasNextPage ?? false) && !new.isEmpty
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
            hasMore = false
        }
    }
}

struct GenreView: View {
    @Environment(AppModel.self) private var app
    let genre: String
    @State private var source: String

    /// `initialSource` opens the genre already filtered to one source (a genre tapped
    /// on a novel's page); the filter menu still widens it to all sources.
    init(genre: String, initialSource: String = "") {
        self.genre = genre
        _source = State(initialValue: initialSource)
    }
    @State private var groups: [GenreGroup] = []

    var body: some View {
        NovelFeed(id: "genre:\(genre):\(source)") { page in
            try await app.api.genre(genre, source: source.isEmpty ? nil : source, page: page)
        }
        .id(source)
        .navigationTitle(genre.capitalized)
        .themedBackground()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Source", selection: $source) {
                        Text("All Sources").tag("")
                        ForEach(groups.filter { $0.genres?.contains(genre) == true }.map(\.source), id: \.self) { Text($0).tag($0) }
                    }
                } label: { Image(systemName: source.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill") }
            }
        }
        .task { groups = (try? await app.api.genres()) ?? [] }
    }
}
