import SwiftUI

// "Find in Book" (inside the reader) and "Search Inside Books" (across the library from the
// Books shelf): semantic/keyword search bounded strictly to what the reader has already read. Across
// the library the same words can be asked too, for a written answer that takes its time.

@MainActor
@Observable
final class BookFindSession {
    let publicationId: String?
    private let api: APIClient

    var query = ""
    private(set) var lastQuery = ""
    private(set) var results: [BookFindResult] = [] { didSet { at = nil } }
    /// The one the page has gone to, for stepping on from it.
    var at: Int?
    private(set) var index: BookFindIndex? = nil
    private(set) var searching = false
    private(set) var hasSearched = false
    private(set) var usedLocalFallback = false
    private(set) var error: String? = nil
    /// Every mention of somebody, found on this device from their card, and how many there are.
    private(set) var mentions: (name: String, count: Int)? = nil
    /// Asking again can help: not when the key is wrong.
    private(set) var canRetry = true

    /// Searches what is downloaded, where the server can't; nil when there is nothing to search.
    @ObservationIgnored var localSearch: (@MainActor (String) async -> FindLogic.LocalSearchOutput?)?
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

    /// Somebody's card asks for all of it: their name is the query, and `show` follows.
    func look(for name: String) {
        clear()
        query = name
        searching = true
        hasSearched = true
    }

    /// nil: the text isn't on this device, so the server is asked for the name.
    func show(_ found: (results: [BookFindResult], count: Int)?, of name: String) async {
        guard query == name, searching else { return }
        guard let found else { return await submit() }
        lastQuery = name
        results = found.results
        mentions = found.count > 0 ? (name, found.count) : nil
        searching = false
    }

    func clear() {
        currentTask?.cancel()
        mentions = nil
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
        mentions = nil
        defer { if !Task.isCancelled { searching = false } }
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
            // A wrong key is for the person to put right; anything else the device can do by itself.
            if apiError != .unauthorized {
                let found = await localSearch?(valid)
                guard !Task.isCancelled else { return }
                if let found, found.booksSearched > 0 { return showLocal(found, for: valid) }
            }
            // The last search's results would read as this one's.
            results = []
            index = nil
            usedLocalFallback = false
            switch apiError {
            case .unauthorized?: canRetry = false
            default: canRetry = true
            }
            self.error = errorMessage(for: error)
            hasSearched = true
        }
    }

    private func showLocal(_ output: FindLogic.LocalSearchOutput, for valid: String) {
        lastQuery = valid
        results = output.results
        index = nil
        usedLocalFallback = true
        error = nil
        hasSearched = true
    }

    private func errorMessage(for error: Error) -> String {
        let missing = publicationId == nil ? "no books are downloaded to this device" : "this book isn't downloaded to this device"
        let hint = publicationId == nil ? "Downloaded books can be searched without it." : "Once downloaded, it can be searched without it."
        switch error as? APIError {
        case .network?: return "Can't connect to your server, and \(missing). \(hint)"
        case .unauthorized?: return "Unauthorized — check the API key in Settings."
        case .status(404)?, .status(501)?: return "Your server has no search, and \(missing). \(hint)"
        default: return "Couldn't search right now."
        }
    }
}

struct BookFindView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @Bindable var session: BookFindSession
    var sectionLabel: (Int) -> String? = { _ in nil }
    /// Across the library: opens a passage a written answer names.
    var openPassage: ((LibraryAnswer.Citation) -> Void)? = nil
    /// Opens at the answers, from the notification of one.
    var answers = false
    /// Beside the page's text on iPad, instead of a sheet over it: no bar, a tap beside it closes it.
    var popover = false
    let onSelect: (BookFindResult) -> Void

    @FocusState private var fieldFocused: Bool
    @State private var path: [Page] = []
    @State private var opened = false
    private enum Page: Hashable { case answers }

    private var isCrossBook: Bool { session.publicationId == nil }
    /// The written answers, where they are offered.
    private var asks: LibraryAskSession? { isCrossBook && openPassage != nil && app.shelves.shows(.libraryAsk) ? app.shelves.libraryAsk : nil }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Group {
                    if let asks { askRow(asks) }
                    if isCrossBook, session.results.isEmpty { crossBookStatus }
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
                            } header: {
                                if let mentions = session.mentions {
                                    Text(mentions.count == 1 ? "Named once so far" : "Named \(mentions.count) times so far, the latest first")
                                        .textCase(nil)
                                        .accessibilityIdentifier("find.mentions")
                                }
                            }
                        }
                    }
                }
                .readerCards()
            }
            .scrollDismissesKeyboard(.interactively)
            .overlay { if !isCrossBook { emptyOrStatusOverlay } }
            .safeAreaInset(edge: .top, spacing: 0) { searchBar }
            .sheetSearchedByKey($fieldFocused)
            .readerSurfaceInside()
            .navigationTitle(isCrossBook ? "Search Inside Books" : "Find in Book")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("find.done")
                }
            }
            .toolbar(popover ? .hidden : .automatic, for: .navigationBar)
            .navigationDestination(for: Page.self) { _ in
                LibraryAnswersView(done: { dismiss() }) { cite in
                    dismiss()
                    openPassage?(cite)
                }
            }
            .onAppear {
                configureFallback()
                if answers, path.isEmpty, !opened {
                    path = [.answers]
                } else if !opened, session.results.isEmpty && !session.hasSearched {
                    fieldFocused = true
                }
                opened = true
            }
        }
        .modifier(AnswersKept(session: asks))
        // The notification of an answer, tapped with the search open.
        .onChange(of: asks?.focus) { _, id in if id != nil { path = [.answers] } }
        .modifier(FindFrame(popover: popover, half: !isCrossBook, filled: !session.results.isEmpty))
    }

    // MARK: Written answers

    /// First in the list: the words in the field, asked; under them the last question asked, or how many.
    @ViewBuilder private func askRow(_ asks: LibraryAskSession) -> some View {
        let offer = LibraryAskLogic.offer(session.query, on: true)
        if offer != nil || !asks.items.isEmpty {
            Section {
                if let offer {
                    Button { ask(offer, asks) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: BookAction.ask.icon).foregroundStyle(Color.accentColor).frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Ask: “\(offer)”").font(.body.weight(.medium)).foregroundStyle(Color.primary).lineLimit(3)
                                Text("A written answer from everything you've read").font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            if asks.sending { ProgressView().controlSize(.small) }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(asks.sending)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("find.ask")
                    if let error = asks.error {
                        Text(error).font(.footnote).foregroundStyle(.red).accessibilityIdentifier("find.ask.error")
                    }
                }
                if !asks.items.isEmpty {
                    NavigationLink(value: Page.answers) {
                        HStack(spacing: 12) {
                            Image(systemName: "clock").foregroundStyle(.secondary).frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(asks.items.contains(where: \.isPending) ? "An answer is being written" : "Your answers")
                                    .font(.body)
                                Text(asks.items[0].question).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .frame(minHeight: 44)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("find.answers")
                }
            }
            .onChange(of: session.query) { _, _ in asks.clearError() }
        }
    }

    private func ask(_ question: String, _ asks: LibraryAskSession) {
        fieldFocused = false
        Task { if await asks.send(question) { path = [.answers] } }
    }

    /// In the list, under the way to ask, not over it.
    private var crossBookStatus: some View {
        Section {
            VStack(spacing: 12) {
                emptyOrStatusOverlay
                if asks != nil, !session.hasSearched, !session.searching, session.query.isEmpty {
                    ForEach(Array(LibraryAskLogic.examples.enumerated()), id: \.offset) { index, example in
                        Button(example) {
                            session.query = example
                            fieldFocused = true
                        }
                        .multilineTextAlignment(.center)
                        .glassButton()
                        .accessibilityIdentifier("find.example.\(index)")
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    /// One book at a time and off the main thread: each is megabytes to read and strip of its tags.
    @MainActor private func configureFallback() {
        let app = self.app
        let publicationId = session.publicationId
        session.localSearch = { query in
            let books = Dictionary(app.publications.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            // The last read first, where the results of all of them stop at a number.
            let ids = publicationId.map { [$0] } ?? app.books.installed.keys.sorted {
                (books[$0]?.lastReadAt ?? "", $1) > (books[$1]?.lastReadAt ?? "", $0)
            }
            let limit = publicationId == nil ? 30 : 20
            var output = FindLogic.LocalSearchOutput(results: [], booksSearched: 0)
            for id in ids where output.results.count < limit {
                guard !Task.isCancelled, let package = await app.books.open(id), let items = package.content.items else { continue }
                let book = FindLogic.LocalBook(
                    publicationId: id, title: books[id]?.title ?? package.title, revisionId: package.revisionId, items: items,
                    navigation: package.navigation, book: books[id],
                    locator: app.store.read(PublicationLocator.self, key: "book-position:\(id)"),
                    sectionPosition: app.store.read(Int.self, key: "book-section:\(id)"))
                let left = limit - output.results.count
                let found = await Task.detached(priority: .userInitiated) {
                    FindLogic.searchLocal(query: query, books: [book], singleBook: publicationId != nil, limit: left)
                }.value
                output.results += found?.results ?? []
                output.booksSearched += 1
            }
            return output
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(asks != nil ? "Search or ask" : isCrossBook ? "Search across your books" : "Find in book", text: $session.query)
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

/// A sheet, or on iPad in a book a popover as tall as it has something to show; the keyboard may take
/// some of that.
private struct FindFrame: ViewModifier {
    let popover: Bool
    let half: Bool
    let filled: Bool

    func body(content: Content) -> some View {
        if popover {
            content
                .frame(width: 420)
                .frame(minHeight: 200, idealHeight: filled ? 640 : 380, maxHeight: .infinity)
                .closesByDrag()
        } else {
            content.toolSheet(half: half)
        }
    }
}

/// Find in Book on iPad: from the page's top corner, clear of what it finds as far as the window lets
/// it. It hangs from a layer of its own: a view has one popover.
struct FindPopover<Panel: View>: ViewModifier {
    @Binding var shown: Bool
    let wide: Bool
    /// The page's size, bars and all.
    let page: CGSize
    @ViewBuilder let panel: () -> Panel

    func body(content: Content) -> some View {
        content.background {
            Color.clear.popover(isPresented: Binding(get: { wide && shown }, set: { shown = $0 }), attachmentAnchor: .rect(.rect(corner)), content: panel)
        }
    }

    private var corner: CGRect { CGRect(x: max(page.width - 64, 0), y: 48, width: 24, height: 24) }
}

/// The written answers are followed while the sheet is open, whichever of its pages shows.
private struct AnswersKept: ViewModifier {
    let session: LibraryAskSession?

    func body(content: Content) -> some View {
        if let session {
            content
                .answersOnScreen("ask_library")
                .task { await session.load() }
                .onDisappear { session.close() }
        } else {
            content
        }
    }
}
