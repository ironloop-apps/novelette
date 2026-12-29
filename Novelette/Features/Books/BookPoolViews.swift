import SwiftUI

// Books that aren't here yet, among all those the server knows of: what a search finds (at the foot of
// You Might Like), the ones like a book of the library, and one of them opened.

/// The search in all books, a moment after the typing stops.
@MainActor
@Observable
final class PoolSearchSession {
    private(set) var found: PoolSearch?
    /// The words `found` is for.
    private(set) var query: String?
    private(set) var searching = false
    private(set) var trouble: PoolLogic.Trouble?

    /// Run it in a task that the next letter replaces.
    func search(_ typed: String, api: APIClient, wait: Bool = true) async {
        guard let words = PoolLogic.query(typed) else { found = nil; query = nil; trouble = nil; searching = false; return }
        guard words != query || trouble != nil else { searching = false; return }
        searching = true
        if wait {
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
        }
        do {
            let answer = try await api.searchBooks(words)
            guard !Task.isCancelled else { return }
            (found, query, trouble) = (answer, words, nil)
        } catch {
            guard !Task.isCancelled else { return }
            (found, query, trouble) = (nil, nil, PoolLogic.trouble(error, in: .search))
        }
        searching = false
    }
}

/// What was cut off by leaving the app is asked once more on the return. The system often reports it
/// only after the app is active again, so a failure in the first seconds counts too.
private struct AsksAgain: ViewModifier {
    let trouble: PoolLogic.Trouble?
    let phase: ScenePhase
    let again: () -> Void
    @State private var away = false
    @State private var back: Date?

    func body(content: Content) -> some View {
        content
            .onChange(of: phase) { _, phase in
                if phase == .background { away = true }
                guard phase == .active else { return }
                if trouble?.cutOff == true {
                    again()
                } else if away {
                    back = .now
                }
                away = false
            }
            .onChange(of: trouble) { _, trouble in
                guard trouble?.cutOff == true, let since = back, Date.now.timeIntervalSince(since) < 5 else { return }
                back = nil
                again()
            }
    }
}

extension View {
    func asksAgain(after trouble: PoolLogic.Trouble?, phase: ScenePhase, again: @escaping () -> Void) -> some View {
        modifier(AsksAgain(trouble: trouble, phase: phase, again: again))
    }
}

/// One of them, in a list: as the suggestions look, with where the reader already is with it.
struct PoolBookRow: View {
    @Environment(\.dynamicTypeSize) private var size
    let book: PoolBook
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: 12) {
                Color.clear.frame(width: 56, height: 84)
                    .overlay { CoverImage(url: book.cover, title: book.title) }
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .accessibilityHidden(true) // the title is read anyway, a missing cover would read as letters
                VStack(alignment: .leading, spacing: 3) {
                    Text(book.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    let meta = PoolLogic.meta(book)
                    if !meta.isEmpty { Text(meta).font(.caption).foregroundStyle(.secondary).lineLimit(size.isAccessibilitySize ? nil : 1) }
                    if let standing = PoolLogic.standing(book) {
                        Label(standing, systemImage: "checkmark.circle.fill").font(.caption.weight(.medium)).foregroundStyle(Color.accentColor)
                            .labelStyle(CloseLabelStyle())
                    }
                    if let why = book.why, !why.isEmpty {
                        Text(why.capitalizedFirst).font(.footnote).fixedSize(horizontal: false, vertical: true)
                    } else if let text = book.description, !text.isEmpty {
                        Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("pool.row.\(book.id)")
    }
}

/// The books in as many columns as there is room for.
struct PoolBookGrid: View {
    let books: [PoolBook]
    let open: (PoolBook) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 28, alignment: .topLeading)], alignment: .leading, spacing: 20) {
            ForEach(books) { book in PoolBookRow(book: book) { open(book) } }
        }
    }
}

/// "All Books" under what a search finds among the suggestions.
struct PoolSearchResults: View {
    let session: PoolSearchSession
    let open: (PoolBook) -> Void
    let retry: () -> Void

    private var books: [PoolBook] { session.found?.items ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text("All Books").font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                if session.searching { ProgressView().accessibilityIdentifier("pool.searching") }
            }
            if let trouble = session.trouble, !session.searching {
                PoolTroubleLine(trouble: trouble, retry: retry)
            } else if books.isEmpty, !session.searching {
                Text("Nothing found. Try a few words about what happens in it.").font(.subheadline).foregroundStyle(.secondary)
                    .accessibilityIdentifier("pool.none")
            }
            if session.found?.meaning == false, !books.isEmpty {
                Text("Only the words were matched just now, not what they mean.").font(.footnote).foregroundStyle(.secondary)
            }
            // The last answer stays until the next one is here.
            PoolBookGrid(books: books, open: open).opacity(session.searching ? 0.5 : 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pool.results")
    }
}

private struct PoolTroubleLine: View {
    let trouble: PoolLogic.Trouble
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(trouble.title). \(trouble.line)").font(.subheadline).foregroundStyle(.secondary)
                .accessibilityIdentifier("pool.trouble")
            if trouble.retry { Button("Try Again", action: retry).glassButton() }
        }
    }
}

/// One that was picked: the suggestion's sheet, filled in once the server has looked it up.
struct PoolBookSheet: View {
    @Environment(AppModel.self) private var app
    let book: PoolBook
    let like: Bool
    @State private var page: PoolBook?
    @State private var failed = false

    var body: some View {
        DiscoverBookSheet(book: PoolLogic.suggestion(book, page: page, like: like), looking: page == nil && !failed,
                          cannotGet: failed ? "This book couldn't be looked up. Close it and try again." : page.flatMap(PoolLogic.cannotGet),
                          standing: PoolLogic.standing(page ?? book), isHere: PoolLogic.isHere(page ?? book), turnedDown: page?.dismissed == true,
                          copy: { await app.ownedCopy(page ?? book) })
            .task {
                do { page = try await app.api.poolBook(book.id) } catch { failed = !Task.isCancelled }
            }
    }
}

extension AppModel {
    /// The library's own copy of one of them, to open its page instead; asked for where the list here
    /// hasn't got it yet.
    func ownedCopy(_ book: PoolBook) async -> Publication? {
        guard PoolLogic.isHere(book), let id = book.publicationId else { return nil }
        if let mine = publications.first(where: { $0.id == id }) { return mine }
        return try? await api.publication(id)
    }
}

/// What a tap on one of them opens. Its copy may have to be asked for: one at a time, and nothing once the
/// page was left or another was tapped.
@MainActor
final class PoolOpening {
    private var task: Task<Void, Never>?

    func open(_ book: PoolBook, app: AppModel, here: @escaping (Publication) -> Void, new: @escaping (PoolBook) -> Void) {
        task?.cancel()
        task = Task {
            let mine = await app.ownedCopy(book)
            guard !Task.isCancelled else { return }
            if let mine { here(mine) } else { new(book) }
        }
    }

    func cancel() { task?.cancel() }
}

/// Books like one of the library. Asked for only when it is opened, as the reasons are written by AI.
struct SimilarBooksView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.router) private var router
    let book: Publication
    @State private var found: SimilarBooks?
    @State private var trouble: PoolLogic.Trouble?
    @State private var waited: TimeInterval = 0
    @State private var tries = 0
    @State private var opened: PoolBook?
    @State private var opening = PoolOpening()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(book.title).font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                    if let note = found.flatMap({ PoolLogic.note($0, waited: waited) }) {
                        HStack(spacing: 8) {
                            if found?.writing == true, waited < PoolLogic.patience { ProgressView().controlSize(.small) }
                            Text(note).font(.subheadline).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("similar.note")
                    }
                }
                if let trouble, found == nil {
                    PoolTroubleLine(trouble: trouble) { tries += 1 }
                }
                PoolBookGrid(books: found?.items ?? []) { pick in
                    opening.open(pick, app: app, here: { router?.push(.book($0)) }, new: { opened = $0 })
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, ShelfMetrics.margin)
            .padding(.vertical, 12)
        }
        .overlay { if found == nil, trouble == nil { ProgressView("Finding books like this one…") } }
        .navigationTitle("More Like This")
        .navigationBarTitleDisplayMode(.inline)
        .themedBackground()
        .accessibilityIdentifier("similar.all")
        .task(id: tries) { await load() }
        .asksAgain(after: found == nil ? trouble : nil, phase: app.scenePhase) { tries += 1 }
        .onDisappear { opening.cancel() }
        .sheet(item: $opened) { pick in PoolBookSheet(book: pick, like: true).environment(app) }
    }

    /// The nearest books at once; asked again while why they fit is being written.
    private func load() async {
        trouble = nil
        waited = 0
        while !Task.isCancelled {
            do {
                found = try await app.api.similarBooks(book.id)
            } catch {
                guard !Task.isCancelled else { return }
                // One missed answer while waiting takes nothing away.
                if found == nil { trouble = PoolLogic.trouble(error, in: .similar); return }
            }
            guard found?.writing == true, waited < PoolLogic.patience else { return }
            try? await Task.sleep(nanoseconds: UInt64(PoolLogic.again * 1_000_000_000))
            waited += PoolLogic.again
        }
    }
}
