import SwiftUI

// "My Theories": guesses jotted down while reading, kept quiet until the book is finished.

/// One book's theories. A guess is never lost to a bad connection: it waits here and goes up
/// the next time the list can be reached.
@MainActor
@Observable
final class TheorySession {
    let bookId: String
    private let api: APIClient
    private let store: OfflineStore
    private(set) var items: [BookTheory] { didSet { store.write(items, key: "theories:\(bookId)") } }
    private(set) var finished: Bool
    private(set) var loaded = false
    private(set) var busy = false
    private(set) var checking = false
    private(set) var error: String?
    var draft = "" { didSet { if draft != oldValue { store.write(draft, key: "theory-draft:\(bookId)") } } }
    /// Changes to a theory typed but neither saved nor cancelled, by its id.
    @ObservationIgnored var edits: [String: String] = [:]
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var poller: Task<Void, Never>?

    init(bookId: String, finished: Bool, api: APIClient, store: OfflineStore) {
        self.bookId = bookId
        self.finished = finished
        self.api = api
        self.store = store
        items = store.read([BookTheory].self, key: "theories:\(bookId)") ?? []
        draft = store.read(String.self, key: "theory-draft:\(bookId)") ?? ""
    }

    /// The book is open: guesses written offline go up.
    func resume() async { if items.contains(where: \.isLocal) { await load() } }

    /// Unsent guesses first go up, then the list is the server's.
    func load() async {
        guard !busy, !closed else { return }
        busy = true
        defer { busy = false }
        var refused = false
        if items.contains(where: \.isLocal) { do {
            // One whose answer got lost on the way back is there already.
            let there = Set((try await api.theories(publicationId: bookId).items ?? []).map(\.text))
            items.removeAll { $0.isLocal && there.contains($0.text) }
            for waiting in items where waiting.isLocal {
                let made = try await api.addTheory(publicationId: bookId, text: waiting.text)
                if let i = items.firstIndex(where: { $0.id == waiting.id }) { items[i] = made }
            }
        } catch APIError.status(409) {
            // Finished meanwhile, or the book is full: it stays here, unsent, to read.
            refused = true
        } catch {} }
        do {
            apply(try await api.theories(publicationId: bookId))
            loaded = true
            error = refused && !finished ? TheoryLogic.message(for: .status(409)) : nil
        } catch is CancellationError {
        } catch {
            self.error = TheoryLogic.message(for: (error as? APIError) ?? .status(500))
        }
    }

    private func apply(_ list: TheoryList) {
        items = TheoryLogic.merge(server: list.items ?? [], here: items)
        finished = list.finished ?? finished
        poll()
    }

    /// Writes the draft down, here at once and on the server when it can be reached.
    func add() async {
        guard let text = TheoryLogic.validate(draft) else { return }
        guard !TheoryLogic.contains(text, in: items) else { draft = ""; return }
        let local = BookTheory(id: BookTheory.localPrefix + UUID().uuidString, publicationId: bookId, text: text, status: "saved",
                               createdAt: ISO8601DateFormatter().string(from: Date()))
        withAnimation(.snappy) { items.append(local) }
        draft = ""
        while busy { try? await Task.sleep(nanoseconds: 100_000_000) }
        await load()
    }

    func edit(_ theory: BookTheory, to text: String) async {
        guard let text = TheoryLogic.validate(text), text != theory.text, let i = items.firstIndex(where: { $0.id == theory.id }) else {
            edits[theory.id] = nil
            return
        }
        if theory.isLocal { items[i].text = text; edits[theory.id] = nil; return }
        // The new text is kept for the editor until the server has accepted it.
        edits[theory.id] = text
        do {
            let changed = try await api.editTheory(id: theory.id, text: text)
            if let i = items.firstIndex(where: { $0.id == theory.id }) { items[i] = changed }
            edits[theory.id] = nil
            error = nil
        } catch {
            self.error = TheoryLogic.message(for: (error as? APIError) ?? .status(500))
        }
    }

    func delete(_ theory: BookTheory) async {
        do {
            if !theory.isLocal { try await api.deleteTheory(id: theory.id) }
            withAnimation(.snappy) { items.removeAll { $0.id == theory.id } }
            error = nil
        } catch {
            self.error = TheoryLogic.message(for: (error as? APIError) ?? .status(500))
        }
    }

    /// How they turned out: asked for the first time by itself, once the reader opens them after
    /// the end. `one`: that one again.
    func check(_ one: BookTheory? = nil) async {
        guard !checking, !closed else { return }
        checking = true
        defer { checking = false }
        do {
            apply(try await api.checkTheories(publicationId: bookId, id: one?.id))
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = TheoryLogic.message(for: (error as? APIError) ?? .status(500))
        }
    }

    func openedAfterTheEnd() async {
        await load()
        if loaded, TheoryLogic.needsCheck(items, finished: finished) { await check() }
    }

    /// The book is on screen again.
    func reopen() {
        guard closed else { return }
        closed = false
        // Both may have changed in the reader, or on the book's page.
        items = store.read([BookTheory].self, key: "theories:\(bookId)") ?? items
        draft = store.read(String.self, key: "theory-draft:\(bookId)") ?? ""
        poll()
    }

    func close() {
        closed = true
        poller?.cancel()
        poller = nil
    }

    private func poll() {
        guard poller == nil, !closed, items.contains(where: \.isChecking) else { return }
        poller = Task { [weak self] in
            var patience = AnswerPatience()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(patience.wait(4) * 1_000_000_000))
                guard !Task.isCancelled, let self, !self.closed else { return }
                if let list = try? await self.api.theories(publicationId: self.bookId) {
                    guard !Task.isCancelled else { return }
                    patience.reached()
                    self.items = TheoryLogic.merge(server: list.items ?? [], here: self.items)
                } else { patience.missed() }
                if !self.items.contains(where: \.isChecking) { break }
            }
            if !Task.isCancelled { self?.poller = nil }
        }
    }
}

struct BookTheoriesView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.readerSurface) private var surface
    @Environment(\.readerCard) private var card
    @Environment(\.colorScheme) private var scheme
    @Bindable var session: TheorySession
    let sectionLabel: (Int) -> String?
    let jump: (PublicationLocator?, Int?) -> Void
    @FocusState private var typing: Bool
    @State private var editing: BookTheory?

    var body: some View {
        NavigationStack {
            List {
                Group {
                    if !session.items.isEmpty {
                        Section {
                            ForEach(session.finished ? session.items : session.items.reversed()) { theory in
                                TheoryRow(theory: theory, finished: session.finished, label: sectionLabel, jump: go,
                                          again: { Task { await session.check(theory) } })
                                    .swipeActions { actions(theory) }
                                    .contextMenu { actions(theory) }
                            }
                        } header: {
                            if let score = TheoryLogic.score(session.items) {
                                Text(score.capitalizedFirst).textCase(nil).accessibilityIdentifier("theories.score")
                            }
                        } footer: {
                            TheoryFooter(session: session)
                        }
                    }
                }
                .readerCards()
            }
            .scrollDismissesKeyboard(.interactively)
            .accessibilityIdentifier("theories.list")
            .overlay { if session.items.isEmpty { empty } }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !session.finished {
                    ToolField(prompt: "What do you think will happen?", text: $session.draft, limit: TheoryLogic.maxLength,
                              icon: "plus.circle.fill", sendLabel: "Save Theory", id: "theories", focus: $typing) {
                        Task { await session.add() }
                    }
                }
            }
            .themedBackground()
            .navigationTitle("My Theories")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("theories.done")
                }
            }
            .task { if session.finished { await session.openedAfterTheEnd() } else { await session.load() } }
            // Opened to write one down: the keyboard is up already.
            .onAppear { if !session.finished { typing = true } }
            .sheet(item: $editing) { theory in
                TheoryEditor(theory: theory, save: { text in Task { await session.edit(theory, to: text) } },
                             kept: Binding(get: { session.edits[theory.id] }, set: { session.edits[theory.id] = $0 }))
                    .modifier(SheetOverPage(surface: surface, card: card, scheme: scheme))
            }
        }
        .toolSheet()
        .answersOnScreen("theory")
    }

    @ViewBuilder private var empty: some View {
        if !session.loaded && session.busy && session.error == nil {
            ProgressView()
        } else {
            GeometryReader { proxy in
                ScrollView {
                    if !session.loaded, let error = session.error {
                        ContentUnavailableView {
                            Label("Couldn't Load Theories", systemImage: "lightbulb")
                        } description: {
                            Text(error).accessibilityIdentifier("theories.error")
                        } actions: {
                            Button("Try Again") {
                                Task { if session.finished { await session.openedAfterTheEnd() } else { await session.load() } }
                            }
                            .glassButton()
                            .accessibilityIdentifier("theories.retry")
                        }
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                    } else {
                        ContentUnavailableView {
                            Label("My Theories", systemImage: "lightbulb")
                        } description: {
                            Text(session.finished ? "You didn't write any down for this book." : TheoryLogic.promise)
                                .accessibilityIdentifier("theories.promise")
                        } actions: {
                            // The list came; something done to it since didn't work.
                            if let error = session.error {
                                Text(error).font(.footnote).foregroundStyle(.red).accessibilityIdentifier("theories.error")
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                    }
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
    }

    @ViewBuilder private func actions(_ theory: BookTheory) -> some View {
        Button(role: .destructive) { Task { await session.delete(theory) } } label: { Label("Delete", systemImage: "trash") }
        if !session.finished {
            Button { editing = theory } label: { Label("Edit", systemImage: "pencil") }
        }
    }

    private func go(_ locator: PublicationLocator?, _ position: Int?) {
        dismiss()
        jump(locator, position)
    }
}

private struct TheoryFooter: View {
    let session: TheorySession

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let error = session.error {
                Text(error).foregroundStyle(.red).accessibilityIdentifier("theories.error")
            }
            if session.finished {
                let name = RecapLogic.modelName(session.items.last { $0.model != nil }?.model)
                Text((name.map { "Compared with the book by AI · \($0)." } ?? "Compared with the book by AI.") + " AI can make mistakes.")
            } else {
                Text(TheoryLogic.promise).accessibilityIdentifier("theories.promise")
            }
        }
    }
}

/// A guess, where it was made, and how it turned out once that may be known.
struct TheoryRow: View {
    let theory: BookTheory
    let finished: Bool
    let label: (Int) -> String?
    let jump: (PublicationLocator?, Int?) -> Void
    let again: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let ruling = theory.ruling {
                Label(ruling.title, systemImage: ruling.symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ruling == .right ? Color.green : ruling == .partly ? Color.orange : Color.secondary)
                    .accessibilityIdentifier("theory.verdict")
            }
            Text(theory.text).font(.body).accessibilityIdentifier("theory.text")
            placeLine
            if theory.isChecking {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Comparing it with the book…").font(.subheadline).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("theory.checking")
            } else if finished, theory.failed || (theory.status == "saved" && !theory.isLocal) {
                Button(action: again) {
                    Text(theory.failed ? "Couldn't Check It. Try Again" : "How Did It Turn Out?")
                        .font(.subheadline.weight(.medium))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("theory.again")
            } else if let why = theory.why, theory.ruling != nil {
                CitedText(segments: AskLogic.segments(answer: why, citations: theory.citations ?? []), jump: open)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("theory.why")
                if let cites = theory.citations, !cites.isEmpty {
                    CitationChips(chips: CitationChips.chips(cites, label: label), id: "theory", jump: open)
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var placeLine: some View {
        if let line = where_ {
            if !theory.isLocal, let place = theory.place, place.locator != nil || place.position != nil {
                Button { jump(place.locator, place.position) } label: {
                    Text(line).font(.caption).foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.borderless)
                .accessibilityHint("Opens that place in the book")
                .accessibilityIdentifier("theory.place")
            } else {
                Text(line).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var where_: String? {
        if theory.isLocal { return finished ? "Kept on this device only" : "Saved on this device until you're online" }
        guard let place = theory.place else { return "Before you opened the book" }
        return (place.label ?? place.position.flatMap(label)).map { "Written in \($0)" }
    }

    private func open(_ number: Int) {
        guard let cite = theory.citations?.first(where: { $0.number == number }) else { return }
        jump(cite.locator, cite.position)
    }
}

private struct TheoryEditor: View {
    @Environment(\.dismiss) private var dismiss
    let theory: BookTheory
    let save: (String) -> Void
    /// Typed before and neither saved nor cancelled.
    @Binding var kept: String?
    @State private var decided = false
    /// Saved: the session keeps the text until the server has it.
    @State private var saved = false
    @State private var text = ""
    @FocusState private var typing: Bool

    var body: some View {
        NavigationStack {
            Form {
                TextField("Your theory", text: $text, axis: .vertical)
                    .lineLimit(3...12)
                    .focused($typing)
                    .readerCards()
                    .accessibilityIdentifier("theory.edit.field")
            }
            .themedBackground()
            .navigationTitle("Edit Theory")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { decided = true; dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { decided = true; saved = true; save(text); dismiss() }
                        .disabled(TheoryLogic.validate(text) == nil)
                        .accessibilityIdentifier("theory.edit.save")
                }
            }
            .onAppear { text = kept ?? theory.text; typing = true }
        }
        .smallSheet()
        // Dragged away, or closed by a tap beside it: what was typed is there again the next time.
        .onDisappear { if !saved { kept = decided || text == theory.text ? nil : text } }
    }
}

/// A sheet presented from a reader's sheet: the page's colour and light or dark carry over.
struct SheetOverPage: ViewModifier {
    let surface: Color?
    let card: Color?
    let scheme: ColorScheme

    func body(content: Content) -> some View {
        if let surface {
            content
                .environment(\.readerSurface, surface)
                .environment(\.readerCard, card)
                .preferredColorScheme(scheme)
                .presentationBackground(surface)
        } else {
            content
        }
    }
}

/// After the Last Page, below the ending: the reader's guesses and how they turned out.
struct AfterwordTheories: View {
    let session: TheorySession
    @Environment(\.dismiss) private var dismiss
    let label: (Int) -> String?
    let jump: (PublicationLocator?, Int?) -> Void

    init(session: TheorySession, label: @escaping (Int) -> String?, jump: @escaping (PublicationLocator?, Int?) -> Void) {
        self.session = session
        self.label = label
        self.jump = jump
    }

    var body: some View {
        if !session.items.isEmpty {
            Section {
                ForEach(session.items) { theory in
                    TheoryRow(theory: theory, finished: true, label: label, jump: { dismiss(); jump($0, $1) }, again: { Task { await session.check(theory) } })
                }
            } header: {
                Text("Your Theories").textCase(nil).accessibilityIdentifier("afterword.theories")
            } footer: {
                TheoryFooter(session: session)
            }
        }
    }
}
