import SwiftUI

// "Find in Book" (inside the reader) and "Search Inside Books" (across the library from the
// Books shelf): semantic/keyword search bounded strictly to what the reader has already read.

@MainActor
@Observable
final class BookFindSession {
    let publicationId: String?
    private let api: APIClient

    var query = ""
    private(set) var lastQuery = ""
    private(set) var results: [BookFindResult] = []
    private(set) var index: BookFindIndex? = nil
    private(set) var searching = false
    private(set) var hasSearched = false
    private(set) var usedLocalFallback = false
    private(set) var error: String? = nil
    /// Asking again can help: not when search is off on the server or the key is wrong.
    private(set) var canRetry = true

    @ObservationIgnored var isAIOff: (() -> Bool)?
    @ObservationIgnored var localSearch: ((String) -> FindLogic.LocalSearchOutput?)?
    @ObservationIgnored private var currentTask: Task<Void, Never>?

    init(publicationId: String? = nil, api: APIClient) {
        self.publicationId = publicationId
        self.api = api
    }

    func submit() async {
        guard let valid = FindLogic.validate(query) else { return }
        currentTask?.cancel()
        let task: Task<Void, Never> = Task { [weak self] in
            guard let self else { return }
            await self.runSearch(valid)
        }
        currentTask = task
        await task.value
    }

    func clear() {
        currentTask?.cancel()
        query = ""
        lastQuery = ""
        results = []
        index = nil
        searching = false
        hasSearched = false
        usedLocalFallback = false
        error = nil
    }

    private func runSearch(_ valid: String) async {
        searching = true
        error = nil
        defer { if !Task.isCancelled { searching = false } }
        if isAIOff?() == true {
            if applyLocalFallback(valid) { return }
            results = []
            index = nil
            usedLocalFallback = false
            canRetry = false
            error = publicationId == nil
                ? "Search isn't turned on, and no downloaded books are on this device."
                : "Search isn't turned on, and this book isn't downloaded on this device."
            hasSearched = true
            return
        }
        do {
            let response: BookFindResponse
            if let publicationId {
                response = try await api.find(publicationId: publicationId, query: valid)
            } else {
                response = try await api.findAll(query: valid)
            }
            guard !Task.isCancelled else { return }
            lastQuery = valid
            results = response.results ?? []
            index = response.index
            usedLocalFallback = false
            hasSearched = true
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            let apiError = error as? APIError
            if apiError?.isOffline == true || apiError == .status(501), applyLocalFallback(valid) {
                return
            }
            // The last search's results would read as this one's.
            results = []
            index = nil
            usedLocalFallback = false
            switch apiError {
            case .unauthorized?, .status(501)?: canRetry = false
            default: canRetry = true
            }
            self.error = errorMessage(for: error)
            hasSearched = true
        }
    }

    private func applyLocalFallback(_ valid: String) -> Bool {
        guard let output = localSearch?(valid), output.booksSearched > 0 else { return false }
        lastQuery = valid
        results = output.results
        index = nil
        usedLocalFallback = true
        error = nil
        hasSearched = true
        return true
    }

    private func errorMessage(for error: Error) -> String {
        switch error as? APIError {
        case .network?: return "Can't connect right now."
        case .unauthorized?: return "Unauthorized — check the API key in Settings."
        case .status(501)?: return "Search isn't turned on."
        default: return "Couldn't search right now."
        }
    }
}

struct BookFindView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @Bindable var session: BookFindSession
    var sectionLabel: (Int) -> String? = { _ in nil }
    let onSelect: (BookFindResult) -> Void

    @FocusState private var fieldFocused: Bool

    private var isCrossBook: Bool { session.publicationId == nil }

    var body: some View {
        NavigationStack {
            List {
                Group {
                    if session.searching, !session.results.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("Searching…").font(.footnote).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("find.searching")
                    }
                    if FindLogic.isIndexBuilding(session.index), session.hasSearched, !session.results.isEmpty {
                        Section {
                            buildingBanner
                        }
                    }
                    if session.usedLocalFallback, session.hasSearched, !session.results.isEmpty {
                        Section {
                            downloadedOnlyBanner
                        }
                    }
                    if !session.results.isEmpty {
                        if isCrossBook {
                            crossBookSections
                        } else {
                            Section {
                                ForEach(Array(session.results.enumerated()), id: \.offset) { idx, result in
                                    resultRow(result, index: idx)
                                }
                            }
                        }
                    }
                }
                .readerCards()
            }
            .overlay { emptyOrStatusOverlay }
            .safeAreaInset(edge: .top, spacing: 0) { searchBar }
            .readerSurfaceInside()
            .navigationTitle(isCrossBook ? "Search Inside Books" : "Find in Book")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("find.done")
                }
            }
            .onAppear {
                configureFallback()
                if session.results.isEmpty && !session.hasSearched {
                    fieldFocused = true
                }
            }
        }
        .presentationDetents(isCrossBook ? [.large] : [.medium, .large])
    }

    private func configureFallback() {
        let app = self.app
        let publicationId = session.publicationId
        session.isAIOff = { !app.ai.enabled || app.ai.server == .off || app.ai.server == .unsupported }
        session.localSearch = { query in
            var localBooks: [FindLogic.LocalBook] = []
            if let publicationId {
                if let pkg = app.books.package(publicationId), let items = pkg.content.items {
                    let book = app.publications.first { $0.id == publicationId }
                    localBooks.append(FindLogic.LocalBook(
                        publicationId: publicationId,
                        title: book?.title ?? pkg.title,
                        revisionId: pkg.revisionId,
                        items: items,
                        navigation: pkg.navigation,
                        book: book,
                        locator: app.store.read(PublicationLocator.self, key: "book-position:\(publicationId)"),
                        sectionPosition: app.store.read(Int.self, key: "book-section:\(publicationId)")
                    ))
                }
            } else {
                for id in app.books.installed.keys.sorted() {
                    guard let pkg = app.books.package(id), let items = pkg.content.items else { continue }
                    let book = app.publications.first { $0.id == id }
                    localBooks.append(FindLogic.LocalBook(
                        publicationId: id,
                        title: book?.title ?? pkg.title,
                        revisionId: pkg.revisionId,
                        items: items,
                        navigation: pkg.navigation,
                        book: book,
                        locator: app.store.read(PublicationLocator.self, key: "book-position:\(id)"),
                        sectionPosition: app.store.read(Int.self, key: "book-section:\(id)")
                    ))
                }
            }
            return FindLogic.searchLocal(
                query: query,
                books: localBooks,
                singleBook: publicationId != nil,
                limit: publicationId == nil ? 30 : 20
            )
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(isCrossBook ? "Search across your books" : "Find in book", text: $session.query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(false)
                .submitLabel(.search)
                .focused($fieldFocused)
                .onSubmit { Task { await session.submit() } }
                .accessibilityIdentifier("find.field")
            if !session.query.isEmpty {
                Button {
                    session.clear()
                    fieldFocused = true
                } label: {
                    // A full-size target that doesn't make the field any taller.
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, -12)
                .padding(.trailing, -12)
                .accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .readerFieldBar()
    }

    private var buildingBanner: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text(isCrossBook
                 ? "Still preparing books, some passages may be missing"
                 : "Still preparing this book, some passages may be missing")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var downloadedOnlyBanner: some View {
        Label(
            isCrossBook
                ? "Only downloaded books were searched, up to where you've read."
                : "Only downloaded text was searched, up to where you've read.",
            systemImage: "arrow.down.circle"
        )
        .font(.footnote)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("find.localBanner")
    }

    @ViewBuilder
    private var crossBookSections: some View {
        let groups = FindLogic.groupedByBook(session.results)
        let offsets = groupOffsets(groups)
        ForEach(Array(groups.enumerated()), id: \.element.id) { gIdx, group in
            let start = offsets[gIdx]
            Section {
                ForEach(Array(group.results.enumerated()), id: \.offset) { rIdx, result in
                    resultRow(result, index: start + rIdx)
                }
            } header: {
                bookHeader(group)
            }
        }
    }

    private func groupOffsets(_ groups: [BookFindGroup]) -> [Int] {
        var result: [Int] = []
        var running = 0
        for group in groups {
            result.append(running)
            running += group.results.count
        }
        return result
    }

    private func bookHeader(_ group: BookFindGroup) -> some View {
        let book = app.publications.first { $0.id == group.publicationId }
        return HStack(spacing: 10) {
            Color.clear
                .frame(width: 28, height: 42)
                .overlay { CoverImage(url: book?.cover, title: group.title) }
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(group.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .textCase(nil)
                    .lineLimit(1)
                if let author = book?.author, !author.isEmpty {
                    Text(author)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textCase(nil)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func resultRow(_ result: BookFindResult, index: Int) -> some View {
        Button {
            dismiss()
            onSelect(result)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                if let label = resolvedSectionLabel(for: result) {
                    Text(label)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                Text(highlightedSnippet(result))
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("find.result.\(index)")
    }

    private func resolvedSectionLabel(for result: BookFindResult) -> String? {
        if let label = result.sectionLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            return label
        }
        if let pos = result.position, let label = sectionLabel(pos), !label.isEmpty {
            return label
        }
        return nil
    }

    private func highlightedSnippet(_ result: BookFindResult) -> AttributedString {
        var text = AttributedString(result.snippet)
        let ranges = FindLogic.emphasisRanges(
            in: result.snippet,
            sentence: result.sentence,
            highlight: result.locator?.highlight
        )
        for range in ranges {
            if let lower = AttributedString.Index(range.lowerBound, within: text),
               let upper = AttributedString.Index(range.upperBound, within: text) {
                text[lower..<upper].font = .subheadline.weight(.semibold)
                text[lower..<upper].backgroundColor = Color.accentColor.opacity(0.18)
            }
        }
        return text
    }

    @ViewBuilder
    private var emptyOrStatusOverlay: some View {
        if session.searching && session.results.isEmpty {
            VStack(spacing: 10) {
                ProgressView()
                Text(isCrossBook ? "Searching your books…" : "Searching…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        } else if let error = session.error, session.results.isEmpty {
            ContentUnavailableView {
                Label("Couldn't Search", systemImage: "exclamationmark.magnifyingglass")
            } description: {
                Text(error)
            } actions: {
                if session.canRetry { Button("Try Again") { Task { await session.submit() } }.glassButton() }
            }
        } else if session.hasSearched && session.results.isEmpty {
            ContentUnavailableView {
                Label("Nothing Found", systemImage: "text.magnifyingglass")
            } description: {
                Text(FindLogic.isIndexBuilding(session.index)
                     ? "Still preparing this book, some passages may be missing."
                     : session.usedLocalFallback
                     ? (isCrossBook
                        ? "Nothing in the downloaded books matched that. Only downloaded books were searched, up to where you've read."
                        : "Nothing in what you've read matched that. Only downloaded text was searched.")
                     : "Nothing in what you've read matched that.")
            }
            .accessibilityIdentifier("find.none")
        } else if !session.hasSearched && session.results.isEmpty {
            ContentUnavailableView {
                Label(isCrossBook ? "Search Inside Books" : "Find in Book", systemImage: "text.magnifyingglass")
            } description: {
                Text("Describe a scene, a person or an idea. Only searches what you've read.")
            }
        }
    }
}
