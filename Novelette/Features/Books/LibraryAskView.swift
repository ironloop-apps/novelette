import SwiftUI

// "Ask Your Library": a question answered from every book, as far as each has been read.

/// The questions and their answers, kept on the shelves so closing the sheet loses nothing.
@MainActor
@Observable
final class LibraryAskSession {
    private let api: APIClient
    private let store: OfflineStore
    private(set) var items: [LibraryAnswer] = []
    private(set) var loading = false
    private(set) var loaded = false
    private(set) var sending = false
    private(set) var error: String?
    private(set) var loadError: String?
    var draft = "" { didSet { if draft != oldValue { error = nil } } }
    /// An answer opened from its notification: brought into view.
    var focus: String?
    /// How far each book has been read, for the kept copy.
    @ObservationIgnored var reach: (String) -> Int = { _ in -1 }
    @ObservationIgnored private var poller: Task<Void, Never>?
    @ObservationIgnored private var sent: Set<String> = []
    /// The answers are on screen, so somebody is waiting for the ones still being written.
    @ObservationIgnored private var open = false

    init(api: APIClient, store: OfflineStore) {
        self.api = api
        self.store = store
    }

    /// Shows what this device kept at once, but only as far as each book is read now: one may
    /// have been started over since. The server's list then takes its place.
    func load() async {
        open = true
        loading = true
        defer { loading = false }
        set(LibraryAskLogic.visible(items.isEmpty ? kept : items, reach: reach), keep: false)
        do {
            let fetched = try await api.libraryAnswers()
            guard open else { return }
            let listed = Set(fetched.map(\.id))
            set(fetched + items.filter { sent.contains($0.id) && !listed.contains($0.id) })
            loaded = true
            loadError = nil
        } catch is CancellationError {
        } catch {
            loadError = LibraryAskLogic.message(for: (error as? APIError) ?? .status(500))
        }
        poll()
    }

    func send(_ question: String? = nil) async {
        guard let valid = AskLogic.validate(question ?? draft), !sending else { return }
        sending = true
        error = nil
        defer { sending = false }
        do {
            let answer = try await api.askLibrary(question: valid)
            sent.insert(answer.id)
            if question == nil { draft = "" }
            // Asked again, the one that failed has had its day.
            set([answer] + (open ? items : kept).filter { $0.id != answer.id && !($0.question == valid && !$0.isDone) })
            poll()
        } catch is CancellationError {
        } catch {
            self.error = LibraryAskLogic.message(for: (error as? APIError) ?? .status(500))
        }
    }

    private var kept: [LibraryAnswer] { store.read([LibraryAnswer].self, key: "library-asks") ?? [] }

    /// The sheet is gone. Nobody waits here any more (a notification says when an answer is in),
    /// and what it showed is checked again before it is next shown.
    func close() {
        open = false
        poller?.cancel()
        poller = nil
        items = []
    }

    func reset() {
        poller?.cancel()
        poller = nil
        items = []
        loading = false
        loaded = false
        sent = []
        draft = ""
        error = nil
        loadError = nil
    }

    private func set(_ list: [LibraryAnswer], keep: Bool = true) {
        let sorted = LibraryAskLogic.sorted(list)
        // Closed while a question was on its way: it is there when the sheet opens again.
        guard open else { return store.write(sorted, key: "library-asks") }
        guard sorted != items else { return }
        withAnimation(.snappy) { items = sorted }
        if keep { store.write(sorted, key: "library-asks") }
    }

    private func poll() {
        guard poller == nil, open, items.contains(where: \.isPending) else { return }
        poller = Task { [weak self] in
            var patience = AnswerPatience()
            while !Task.isCancelled {
                guard let self, let next = self.items.last(where: \.isPending) else { break }
                // The server says when it is written; asking is for when that doesn't get through.
                await self.api.live.wait(for: next.id, polling: patience.wait(3))
                guard !Task.isCancelled else { return }
                let waiting = self.items.filter(\.isPending)
                for item in waiting {
                    do {
                        let latest = try await self.api.libraryAnswer(id: item.id)
                        guard !Task.isCancelled else { return }
                        patience.reached()
                        self.set(self.items.map { $0.id == latest.id ? latest : $0 })
                    } catch APIError.status(let code) where code == 404 || code == 409 {
                        // Gone, or from further on than the reader is now.
                        guard !Task.isCancelled else { return }
                        self.set(self.items.filter { $0.id != item.id })
                    } catch {
                        // Out of reach for one is out of reach for all.
                        patience.missed()
                        break
                    }
                }
            }
            if !Task.isCancelled { self?.poller = nil }
        }
    }
}

struct LibraryAskView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    let openPassage: (LibraryAnswer.Citation) -> Void
    @FocusState private var typing: Bool

    var body: some View {
        @Bindable var session = app.shelves.libraryAsk
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    ForEach(session.items) { item in
                        Section { row(item) }.id(item.id)
                    }
                    if !session.items.isEmpty {
                        Section {} footer: { Text(footer(session)).accessibilityIdentifier("library.ask.model") }
                    }
                }
                .scrollDismissesKeyboard(.interactively)
                .refreshable { await session.load() }
                .accessibilityIdentifier("library.ask.list")
                .overlay { if session.items.isEmpty { empty(session) } }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    ToolField(prompt: "Ask about anything you've read", text: $session.draft, limit: AskLogic.maxQuestionLength,
                              busy: session.sending, error: session.error, id: "library.ask", focus: $typing) {
                        typing = false
                        Task { await session.send() }
                    }
                }
                .task(id: "\(session.focus ?? "") \(session.items.contains { $0.id == session.focus })") {
                    guard let id = session.focus, session.items.contains(where: { $0.id == id }) else { return }
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    withAnimation(.snappy) { proxy.scrollTo(id, anchor: .top) }
                    session.focus = nil
                }
            }
            .answersOnScreen("ask_library")
            .themedBackground()
            .readerSurfaceInside()
            .navigationTitle("Ask Your Library")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("library.ask.done")
                }
            }
            .task { await session.load() }
            .onDisappear { session.close() }
        }
        .presentationDetents([.large])
    }

    @ViewBuilder private func empty(_ session: LibraryAskSession) -> some View {
        if !session.loaded && session.loading && session.loadError == nil {
            ProgressView()
        } else {
            GeometryReader { proxy in
                ScrollView {
                    ContentUnavailableView {
                        Label("Ask Your Library", systemImage: "books.vertical.circle")
                    } description: {
                        Text(session.loadError ?? "Answers come from every book you've read, each only as far as you got.")
                            .accessibilityIdentifier("library.ask.empty")
                    } actions: {
                        VStack(spacing: 8) {
                            if session.loadError != nil {
                                Button("Try Again") { Task { await session.load() } }
                                    .glassButton()
                                    .accessibilityIdentifier("library.ask.reload")
                            }
                            ForEach(Array(LibraryAskLogic.examples.enumerated()), id: \.offset) { index, example in
                                Button(example) {
                                    session.draft = example
                                    typing = true
                                }
                                .multilineTextAlignment(.center)
                                .glassButton()
                                .accessibilityIdentifier("library.ask.example.\(index)")
                            }
                        }
                    }
                    .frame(minHeight: proxy.size.height)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
    }

    private func footer(_ session: LibraryAskSession) -> String {
        (session.loadError == nil ? "" : "You're offline; these are the answers kept on this device. ")
            + AskLogic.attribution(session.items.first { $0.model != nil }?.model) + ". Only from what you've read. AI can make mistakes."
    }

    @ViewBuilder private func row(_ item: LibraryAnswer) -> some View {
        Text(item.question).font(.headline).accessibilityIdentifier("library.ask.question")
        if item.isPending {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Looking through your books… You can close this.").font(.subheadline).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("library.ask.pending")
        } else if item.isDone {
            CitedText(segments: LibraryAskLogic.segments(item), closed: Set((item.citations ?? []).filter { !$0.opens }.map(\.number))) { number in
                if let cite = item.citations?.first(where: { $0.number == number }) { open(cite) }
            }
            .textSelection(.enabled)
            .accessibilityIdentifier("library.ask.answer")
            ForEach(LibraryAskLogic.books(item.citations ?? []) { id in app.publications.first { $0.id == id }?.title }) { book in
                passages(book)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("Couldn't answer this one.").font(.subheadline).foregroundStyle(.secondary)
                Button("Try Again") { Task { await app.shelves.libraryAsk.send(item.question) } }
                    .glassButton()
                    .accessibilityIdentifier("library.ask.retry")
            }
        }
    }

    /// A book the answer draws on: its cover, and its passages to open.
    private func passages(_ book: LibraryAskLogic.Book) -> some View {
        let cover = app.publications.first { $0.id == book.id }?.cover
        return HStack(alignment: .top, spacing: 12) {
            Color.clear.frame(width: 34, height: 51)
                .overlay { CoverImage(url: cover, title: book.title) }
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(book.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                CitationChips(chips: book.citations.map { cite in
                    CitationChips.Chip(number: cite.number, label: cite.sectionLabel.flatMap { $0.isEmpty ? nil : $0 } ?? "Passage \(cite.number)",
                                       opens: cite.opens)
                }, id: "library.ask") { number in
                    if let cite = book.citations.first(where: { $0.number == number }) { open(cite) }
                }
            }
        }
    }

    private func open(_ cite: LibraryAnswer.Citation) {
        dismiss()
        openPassage(cite)
    }
}
