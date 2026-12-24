import SwiftUI

// "Ask Your Library": a question answered from every book, as far as each has been read.

/// The questions and their answers, kept on the shelves so closing the sheet loses nothing.
@MainActor
@Observable
final class LibraryAskSession {
    private let api: APIClient
    private let store: OfflineStore
    private(set) var items: [LibraryAnswer]
    private(set) var sending = false
    private(set) var error: String?
    private(set) var loadError: String?
    var draft = "" { didSet { if draft != oldValue { error = nil } } }
    @ObservationIgnored private var poller: Task<Void, Never>?
    @ObservationIgnored private var sent: Set<String> = []

    init(api: APIClient, store: OfflineStore) {
        self.api = api
        self.store = store
        items = store.read([LibraryAnswer].self, key: "library-asks") ?? []
    }

    func load() async {
        do {
            let fetched = try await api.libraryAnswers()
            let listed = Set(fetched.map(\.id))
            set(fetched + items.filter { sent.contains($0.id) && !listed.contains($0.id) })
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
            set([answer] + items.filter { $0.id != answer.id && !($0.question == valid && !$0.isDone) })
            poll()
        } catch is CancellationError {
        } catch {
            self.error = LibraryAskLogic.message(for: (error as? APIError) ?? .status(500))
        }
    }

    func reset() {
        poller?.cancel()
        poller = nil
        items = []
        sent = []
        draft = ""
        error = nil
        loadError = nil
    }

    private func set(_ list: [LibraryAnswer]) {
        let sorted = LibraryAskLogic.sorted(list)
        guard sorted != items else { return }
        withAnimation(.snappy) { items = sorted }
        store.write(sorted, key: "library-asks")
    }

    private func poll() {
        guard poller == nil, items.contains(where: \.isPending) else { return }
        poller = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard !Task.isCancelled, let self else { return }
                let waiting = self.items.filter(\.isPending)
                if waiting.isEmpty { break }
                for item in waiting {
                    do {
                        let latest = try await self.api.libraryAnswer(id: item.id)
                        guard !Task.isCancelled else { return }
                        self.set(self.items.map { $0.id == latest.id ? latest : $0 })
                    } catch APIError.status(404) {
                        self.set(self.items.filter { $0.id != item.id })
                    } catch {}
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
            List {
                ForEach(session.items) { item in
                    Section { row(item) }
                }
                if !session.items.isEmpty {
                    Section {} footer: { Text(footer(session)).accessibilityIdentifier("library.ask.model") }
                }
            }
            .accessibilityIdentifier("library.ask.list")
            .overlay { if session.items.isEmpty { empty(session) } }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ToolField(prompt: "Ask about anything you've read", text: $session.draft, limit: AskLogic.maxQuestionLength,
                          busy: session.sending, error: session.error, id: "library.ask", focus: $typing) {
                    typing = false
                    Task { await session.send() }
                }
            }
            .themedBackground()
            .navigationTitle("Ask Your Library")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("library.ask.done")
                }
            }
            .task { await session.load() }
        }
        .presentationDetents([.large])
    }

    private func empty(_ session: LibraryAskSession) -> some View {
        ContentUnavailableView {
            Label("Ask Your Library", systemImage: "books.vertical.circle")
        } description: {
            Text(session.loadError ?? "Answers come from every book you've read, each only as far as you got.")
                .accessibilityIdentifier("library.ask.empty")
        } actions: {
            VStack(spacing: 8) {
                ForEach(Array(LibraryAskLogic.examples.enumerated()), id: \.offset) { index, example in
                    Button(example) {
                        session.draft = example
                        typing = true
                    }
                    .glassButton()
                    .controlSize(.small)
                    .accessibilityIdentifier("library.ask.example.\(index)")
                }
            }
        }
    }

    private func footer(_ session: LibraryAskSession) -> String {
        (session.loadError == nil ? "" : "Your server can't be reached; these are the answers kept on this device. ")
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
            CitedText(segments: LibraryAskLogic.segments(item)) { number in
                if let cite = item.citations?.first(where: { $0.number == number }) { open(cite) }
            }
            .textSelection(.enabled)
            .accessibilityIdentifier("library.ask.answer")
            ForEach(LibraryAskLogic.books(item.citations ?? []) { id in app.publications.first { $0.id == id }?.title }) { book in
                passages(book)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("The server couldn't answer this one.").font(.subheadline).foregroundStyle(.secondary)
                Button("Try Again") { Task { await app.shelves.libraryAsk.send(item.question) } }
                    .buttonStyle(.borderless)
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
                    CitationChips.Chip(number: cite.number, label: cite.sectionLabel.flatMap { $0.isEmpty ? nil : $0 } ?? "Passage \(cite.number)")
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
