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
    @State private var genresError: String?
    /// Set when the search request itself failed, so that isn't shown as "No Results".
    @State private var searchError: String?
    @State private var searchOpen = false
    /// Past searches, newest first, one to a line.
    @AppStorage("browse.recentSearches") private var recentLines = ""

    private var recents: [String] { recentLines.split(separator: "\n").map(String.init) }

    enum Segment: String, CaseIterable { case sources = "Sources", forYou = "For You", genres = "Genres" }

    private var columns: [GridItem] { app.gridItems }

    var body: some View {
        RoutedStack {
            Group {
                if searched || searching {
                    resultsView
                } else if searchOpen && !recents.isEmpty {
                    recentsList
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
            .searchable(text: $query, isPresented: $searchOpen, prompt: "Search all sources")
            .searchedByKey("Search All Sources", open: $searchOpen)
            .onSubmit(of: .search) { Task { await search() } }
            .onChange(of: query) { _, new in if new.isEmpty { searchToken += 1; searching = false; searched = false; results = []; searchHasMore = false; searchError = nil } }
            .navigationDestination(for: Route.self) { routeDestination($0) }
            .task { if sources.isEmpty { await loadSources() } }
            .onChange(of: app.credentials.baseURL) { _, _ in sources = []; genres = []; error = nil; Task { await loadSources() } }
        }
    }

    /// The search field is open with nothing searched yet.
    private var recentsList: some View {
        List {
            Section {
                ForEach(recents, id: \.self) { term in
                    Button {
                        if query != term { query = term }
                        Task {
                            // As submitting from the keyboard does: the results get the whole screen.
                            try? await Task.sleep(for: .milliseconds(50))
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                            await search()
                        }
                    } label: {
                        Label { Text(term).foregroundStyle(.primary) } icon: { Image(systemName: "clock").foregroundStyle(.secondary) }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("browse.recent.\(term)")
                }
                .onDelete { offsets in
                    var kept = recents
                    kept.remove(atOffsets: offsets)
                    recentLines = kept.joined(separator: "\n")
                }
            } header: {
                HStack {
                    Text("Recent Searches")
                    Spacer()
                    Button("Clear") { recentLines = "" }.font(.subheadline)
                }
                .textCase(nil)
            }
        }
        .scrollDismissesKeyboard(.immediately)
    }

    private func remember(_ term: String) {
        let others = recents.filter { $0.caseInsensitiveCompare(term) != .orderedSame }
        recentLines = ([term] + others).prefix(15).joined(separator: "\n")
    }

    private var sourcesList: some View {
        List {
            ForEach(sources.filter(\.enabled)) { source in
                NavigationLink(value: Route.source(source)) {
                    Label(source.name, systemImage: "globe")
                }
                .accessibilityIdentifier("browse.source.\(source.key)")
            }
        }
        .overlay {
            if sources.isEmpty {
                if !app.credentials.isComplete {
                    ContentUnavailableView("Not Connected", systemImage: "server.rack", description: Text("Add your server in Settings to browse its sources."))
                } else if let error {
                    ContentUnavailableView {
                        Label("Couldn't Load Sources", systemImage: "globe")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Try Again") { self.error = nil; Task { await loadSources() } }
                    }
                } else { ProgressView() }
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
        .overlay {
            if genres.isEmpty {
                if let genresError {
                    ContentUnavailableView {
                        Label("Couldn't load genres", systemImage: "tag")
                    } description: {
                        Text(genresError)
                    } actions: {
                        Button("Try Again") { Task { await loadGenres() } }
                    }
                } else { ProgressView() }
            }
        }
        .task { if genres.isEmpty { await loadGenres() } }
    }

    private func loadGenres() async {
        genresError = nil
        do {
            genres = try await app.api.genres()
            if genres.isEmpty { genresError = "No genres were returned." }
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { genresError = error.localizedDescription }
        }
    }

    /// An iPad folds the search field into its button at a tap beside it, a past search too: the page says what
    /// was searched for, and is the way back from it.
    private var searchedFor: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Results for “\(submittedTerm)”").font(.headline).lineLimit(2)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("browse.results.term")
            Spacer(minLength: 16)
            Button("Clear") { query = "" }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .accessibilityLabel("Clear Search")
                .accessibilityIdentifier("browse.results.clear")
        }
        .padding(.horizontal, ShelfMetrics.margin)
    }

    private var resultsView: some View {
        ScrollView {
            if app.isPad { searchedFor }
            if !failedSources.isEmpty {
                Label("Some sources didn't answer: \(failedSources.joined(separator: ", "))", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal)
            }
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(results) { novel in
                    RouteLink(.novel(id: novel.id, title: novel.title), zoom: true) {
                        NovelCard(title: novel.title, cover: novel.cover, nsfw: novel.nsfwCover ?? false, mode: novel.nsfwCoverMode,
                                  subtitle: app.inLibrary(novel.id) != nil ? "In library" : app.sourceName(novel.source))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("result.\(novel.id)")
                    .contextMenu { AddToLibraryButton(novel: novel) }
                }
            }
            .padding(ShelfMetrics.page(pad: app.isPad))
            if searchHasMore && !results.isEmpty {
                // Lazy, so it only runs once scrolled to; keyed to the page, so each next page is fetched in turn.
                LazyVStack {
                    ProgressView().padding().task(id: searchPage) { await loadMoreResults() }
                }
            }
        }
        .overlay {
            if searching { ProgressView() }
            else if results.isEmpty {
                if let searchError {
                    ContentUnavailableView {
                        Label("Couldn't Search", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(searchError)
                    } actions: {
                        Button("Try Again") { Task { await search() } }
                    }
                } else { ContentUnavailableView.search(text: submittedTerm) }
            }
        }
    }

    private func search() async {
        let term = query.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { return }
        searchToken += 1
        let token = searchToken
        submittedTerm = term
        remember(term)
        searching = true
        searchError = nil
        failedSources = []
        do {
            let r = try await app.api.search(term)
            guard token == searchToken else { return }
            results = r.items ?? []
            searchPage = 1
            searchHasMore = r.hasNextPage ?? false
            failedSources = ((r.failedSources ?? []) + (r.timedOutSources ?? [])).map { app.sourceName($0) }
        } catch {
            guard token == searchToken else { return }
            results = []
            searchError = error.localizedDescription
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
        let r: SearchResponse
        do { r = try await app.api.search(term, page: searchPage + 1) }
        catch {
            // Scrolled away mid-request: leave it to try again when the end is next reached.
            if !Task.isCancelled && token == searchToken { searchHasMore = false }
            return
        }
        guard token == searchToken else { return }
        let new = (r.items ?? []).filter { n in !results.contains { $0.id == n.id } }
        results += new
        searchPage += 1
        searchHasMore = (r.hasNextPage ?? false) && !new.isEmpty
    }

    private func loadSources() async {
        guard app.credentials.isComplete else { return }
        do {
            sources = try await app.api.sources()
            app.noteSources(sources)
            error = sources.contains(where: \.enabled) ? nil : "The server has no sources turned on."
        } catch is CancellationError {
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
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
    /// Bumped by every page-1 load, so an answer for a listing the reader has left is dropped.
    @State private var loadToken = 0
    @State private var searchOpen = false
    @State private var query = ""
    /// The search the items are for; empty while showing a listing.
    @State private var term = ""

    private var columns: [GridItem] { app.gridItems }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(items) { novel in
                    RouteLink(.novel(id: novel.id, title: novel.title), zoom: true) {
                        NovelCard(title: novel.title, cover: novel.cover, nsfw: novel.nsfwCover ?? false, mode: novel.nsfwCoverMode,
                                  subtitle: app.inLibrary(novel.id) != nil ? "In library" : nil)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("listing.\(novel.id)")
                    .contextMenu { AddToLibraryButton(novel: novel) }
                }
                if hasMore {
                    // Keyed to the page, so reaching the end loads the next one each time.
                    ProgressView().task(id: page) { await load(page: page + 1) }
                }
            }
            .padding(ShelfMetrics.page(pad: app.isPad))
        }
        .topBar {
            if term.isEmpty, let listings = source.supportedListings, listings.count > 1 {
                Picker("Listing", selection: $listing) {
                    ForEach(listings, id: \.key) { Text($0.label).tag($0.key) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal).padding(.bottom, 6)
            }
        }
        .overlay {
            if loading && items.isEmpty { ProgressView() }
            else if let error, items.isEmpty {
                ContentUnavailableView {
                    Label("Couldn't Load", systemImage: "globe")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { Task { await load(page: 1) } }
                }
            } else if items.isEmpty && !term.isEmpty { ContentUnavailableView.search(text: term) }
        }
        .navigationTitle(source.name)
        .searchable(text: $query, isPresented: $searchOpen, prompt: "Search \(source.name)")
        .searchedByKey("Search \(source.name)", open: $searchOpen)
        .onSubmit(of: .search) { show(term: query.trimmingCharacters(in: .whitespaces)) }
        .onChange(of: query) { _, new in if new.isEmpty { show(term: "") } }
        .themedBackground()
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if listing.isEmpty { listing = source.supportedListings?.first?.key ?? "latest" }
        }
        .onChange(of: listing) { _, _ in restart() }
        .refreshable { await load(page: 1) }
    }

    private func show(term new: String) {
        guard new != term else { return }
        term = new
        restart()
    }

    private func restart() {
        items = []; hasMore = false; error = nil; page = 1; loading = true
        Task { await load(page: 1) }
    }

    private struct Silent: LocalizedError { let name: String; var errorDescription: String? { "\(name) didn't answer." } }

    private func load(page: Int) async {
        guard !listing.isEmpty else { return }
        // A next page waits for the one in flight; a first page (new listing, refresh) always goes.
        if page > 1 && loading { return }
        loadToken += 1
        let token = loadToken
        let requested = listing
        let searched = term
        loading = true
        defer { if token == loadToken { loading = false } }
        do {
            let r = searched.isEmpty
                ? try await app.api.listing(source: source.key, listing: requested, page: page)
                : try await app.api.search(searched, source: source.key, page: page)
            guard token == loadToken, requested == listing, searched == term else { return }
            let fresh = r.items ?? []
            // The search answers for a source that failed with an empty list: say so instead of "No Results".
            if !searched.isEmpty, fresh.isEmpty, !((r.failedSources ?? []) + (r.timedOutSources ?? [])).isEmpty { throw Silent(name: source.name) }
            items = page == 1 ? fresh : items + fresh.filter { n in !items.contains { $0.id == n.id } }
            self.page = page
            hasMore = (r.hasNextPage ?? false) && !fresh.isEmpty
            error = nil
        } catch {
            // Scrolled away mid-request, or an answer for a listing no longer shown.
            guard !Task.isCancelled, token == loadToken else { return }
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
                app.attempt { try await app.api.addToLibrary(novel.id); await app.loadLibrary() }
            } label: { Label("Add to Library", systemImage: "bookmark") }
        } else {
            Button(role: .destructive) {
                app.attempt { try await app.removeFromLibrary(novel.id) }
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
                    RouteLink(.novel(id: novel.id, title: novel.title), zoom: true) {
                        NovelCard(title: novel.title, cover: novel.cover, nsfw: novel.nsfwCover ?? false, mode: novel.nsfwCoverMode,
                                  subtitle: app.inLibrary(novel.id) != nil ? "In library" : app.sourceName(novel.source))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("feed.\(novel.id)")
                    .contextMenu { AddToLibraryButton(novel: novel) }
                }
            }
            .padding(ShelfMetrics.page(pad: app.isPad))
            if hasMore && !items.isEmpty {
                // Lazy, so it only runs once scrolled to; keyed to the page, so each next page is fetched in turn.
                LazyVStack {
                    ProgressView().padding().task(id: page) { await load(page + 1) }
                }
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
            // Scrolled away mid-request: the sentinel asks again when the end is next reached.
            guard !Task.isCancelled else { return }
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
                        ForEach(groups.filter { $0.genres?.contains(genre) == true }.map(\.source), id: \.self) { Text(app.sourceName($0)).tag($0) }
                    }
                } label: {
                    // The bar draws its own glass circle, so the plain glyph; filled while a source is picked.
                    Image(systemName: source.isEmpty ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                }
                .accessibilityLabel("Filter by source")
            }
        }
        .task { groups = (try? await app.api.genres()) ?? [] }
    }
}
