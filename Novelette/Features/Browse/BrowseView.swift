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

    private let columns = [GridItem(.adaptive(minimum: 100, maximum: 180), spacing: 14, alignment: .top)]

    var body: some View {
        NavigationStack {
            Group {
                if searched || searching {
                    resultsView
                } else {
                    sourcesList
                }
            }
            .navigationTitle("Browse")
            .searchable(text: $query, prompt: "Search all sources")
            .onSubmit(of: .search) { Task { await search() } }
            .onChange(of: query) { _, new in if new.isEmpty { searched = false; results = [] } }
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
                }
            }
            .padding()
        }
        .overlay {
            if searching { ProgressView() }
            else if results.isEmpty { ContentUnavailableView.search(text: query) }
        }
    }

    private func search() async {
        let term = query.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { return }
        searching = true
        defer { searching = false; searched = true }
        do {
            let r = try await app.api.search(term)
            results = r.items ?? []
            failedSources = (r.failedSources ?? []) + (r.timedOutSources ?? [])
        } catch {
            results = []
            failedSources = [error.localizedDescription]
        }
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

    private let columns = [GridItem(.adaptive(minimum: 100, maximum: 180), spacing: 14, alignment: .top)]

    var body: some View {
        ScrollView {
            if let listings = source.supportedListings, listings.count > 1 {
                Picker("Listing", selection: $listing) {
                    ForEach(listings, id: \.key) { Text($0.label).tag($0.key) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
            }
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
        .overlay {
            if loading && items.isEmpty { ProgressView() }
            else if let error, items.isEmpty { ContentUnavailableView("Couldn't load", systemImage: "globe", description: Text(error)) }
        }
        .navigationTitle(source.name)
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
