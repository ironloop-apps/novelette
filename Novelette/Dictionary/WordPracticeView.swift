import SwiftUI

// Word practice, from Words: a saved word in its sentence, a tap for its meaning, and how well it
// was remembered. Everything is within reach of one thumb, and nothing waits for the network.

/// The words to practise and the answers given, on this device first and then on the server.
@MainActor
@Observable
final class WordPractice {
    private let api: APIClient
    private let store: OfflineStore
    private(set) var state: PracticeState
    /// The last look at the server failed: what shows is this device's own.
    private(set) var offline = false
    private(set) var loading = false
    @ObservationIgnored private var syncing = false
    /// Something changed while a sync was under way: once more.
    @ObservationIgnored private var again = false
    /// Counts the servers: what one was asked says nothing about the next.
    @ObservationIgnored private var server = 0
    /// Words deleted here that the server may still send.
    @ObservationIgnored var deleted: () -> Set<String> = { [] }

    init(api: APIClient, store: OfflineStore) {
        self.api = api
        self.store = store
        let loaded = store.load(PracticeState.self, key: "word-practice")
        state = loaded.value ?? PracticeState()
        unread = loaded.isLocked
    }

    /// The file couldn't be read yet (the device wasn't unlocked): nothing is written over it until it is.
    @ObservationIgnored private var unread = false
    /// Protected files can be read now: what was kept is taken in.
    func reload() {
        guard unread, let loaded = store.load(PracticeState.self, key: "word-practice").value else { return }
        unread = false
        state = loaded
    }

    /// Answers first, so the list that comes back counts them, then the words due.
    func sync() async {
        guard !syncing else { again = true; return }
        guard api.credentials.isComplete else { return }
        let mine = server
        syncing = true
        loading = !state.fetched
        defer {
            if mine == server {
                syncing = false
                loading = false
                if again { again = false; Task { await sync() } }
            }
        }
        while let next = state.unsent.first {
            do {
                let card = try await api.answerWord(id: next.wordId, answer: next.answer.rawValue, answerId: next.id, answeredAt: next.at)
                guard mine == server else { return }
                // Taken back while it was on its way: it is the server's to take back too.
                if state.unsent.contains(where: { $0.id == next.id }) {
                    state.unsent.removeAll { $0.id == next.id }
                    state.take(card)
                } else {
                    _ = try? await takeBack(next.wordId, next.answer)
                    guard mine == server else { return }
                }
            } catch APIError.status(400) where next.at != nil {
                guard mine == server else { return }
                // The two clocks disagree: it counts from when the server hears of it.
                state.sendUndated(next.id)
            } catch APIError.status(403) {
                guard mine == server else { return }
                // Switched off for now: the answers wait for it to be on again.
                offline = false
                save()
                return
            } catch APIError.status(let code) where [400, 404, 409].contains(code) {
                guard mine == server else { return }
                // Deleted elsewhere: there is nothing to count.
                state.unsent.removeAll { $0.id == next.id }
                if code == 404 { state.forget([next.wordId]) }
            } catch {
                guard mine == server else { return }
                offline = true
                save()
                return
            }
            save()
        }
        do {
            let deck = try await api.practice()
            guard mine == server else { return }
            state.merge(deck, now: Date(), deleted: deleted())
            offline = false
        } catch {
            guard mine == server else { return }
            offline = true
        }
        save()
    }

    func answer(_ id: String, _ answer: PracticeAnswer) {
        state.answer(id, answer, answerId: UUID().uuidString, now: Date())
        save()
        Task { await sync() }
    }

    enum Undone { case done, unreachable, tooLate }

    /// Takes the last answer back, here or on the server if it got there already.
    func undo() async -> Undone {
        guard let last = state.last else { return .tooLate }
        if state.unsent.contains(where: { $0.id == last.id }) {
            _ = state.undo()
            save()
            return .done
        }
        do {
            let mine = server
            guard let card = try await takeBack(last.wordId, last.answer) else { return .tooLate }
            guard mine == server else { return .tooLate }
            _ = state.undo()
            state.take(card)
            save()
            return .done
        } catch APIError.status(409) {
            return .tooLate
        } catch { return .unreachable }
    }

    /// The server takes back its own last answer, which may be another device's by now: nil then.
    private func takeBack(_ word: String, _ answer: PracticeAnswer) async throws -> PracticeCard? {
        let mine = server
        let there = try await api.practice(limit: 1).undo
        guard mine == server, there?.wordId == word, there?.answer == answer.rawValue else { return nil }
        return try await api.undoWordAnswer()
    }

    func forget(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        state.forget(ids.map(\.uuidString))
        save()
    }

    /// Another device deleted these words, or they are one with its own.
    func heard(_ news: SavedNews) {
        state.forget(news.removed.map(\.uuidString))
        for pair in news.joined { state.join(pair.from.uuidString, into: pair.into.uuidString) }
        save()
    }

    func reset() {
        server += 1
        syncing = false
        again = false
        loading = false
        state = PracticeState()
    }

    private func save() { store.write(state, key: "word-practice") }
}

/// At the top of Words.
struct WordPracticeRow: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let state = app.practice.state, now = Date()
        let due = state.due(now).count
        HStack(spacing: 14) {
            Image(systemName: "rectangle.on.rectangle.angled")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text("Practice").font(.body.weight(.semibold)).foregroundStyle(Color.primary)
                Text(PracticeLogic.summary(due: due, next: state.nextDue(now), waiting: state.withoutMeaning, now: now))
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

struct WordPracticeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var current: PracticeState.Word?
    @State private var shown = false
    @State private var done = 0
    @State private var undoFailed: String?
    @State private var undoing = false
    @State private var now = Date()
    @State private var cannotOpen = false

    var body: some View {
        NavigationStack {
            Group {
                if let current { card(current) } else { finished }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .themedBackground()
            .safeAreaInset(edge: .bottom, spacing: 0) { if let current { controls(current) } }
            .navigationTitle(left > 0 ? "\(left) to Go" : "Practice")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("practice.done")
                }
            }
            .task {
                next()
                await app.practice.sync()
                // The word on screen stays; the ones after it are now the server's.
                if current == nil { next() }
            }
            // A forgotten word comes back a few minutes later in the same sitting.
            .task(id: current == nil) {
                while current == nil, !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    now = Date()
                    if done > 0 || app.practice.state.due(now).isEmpty == false { next() }
                }
            }
            .alert("Can't Undo", isPresented: Binding(get: { undoFailed != nil }, set: { if !$0 { undoFailed = nil } })) {
                Button("OK") {}
            } message: { Text(undoFailed ?? "") }
            .alert("Book Not Available", isPresented: $cannotOpen) {
                Button("OK") {}
            } message: { Text("This book couldn't be found in your library.") }
        }
    }

    private var left: Int { app.practice.state.due(now).count }

    private func next() {
        now = Date()
        shown = false
        current = app.practice.state.due(now).first
    }

    // MARK: The word

    private func card(_ word: PracticeState.Word) -> some View {
        let card = word.card
        let target = resolvedPlace(for: card)
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(card.word).font(.largeTitle.weight(.semibold)).accessibilityIdentifier("practice.word")
                if let sentence = card.sentence, !sentence.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(marked(sentence, card.word)).font(.title3).lineSpacing(4).accessibilityIdentifier("practice.sentence")
                        if let book = card.bookTitle, !book.isEmpty { bookTitle(book, target: target) }
                    }
                } else if let book = card.bookTitle, !book.isEmpty {
                    bookTitle(book, target: target)
                }
                if shown {
                    Divider()
                    VStack(alignment: .leading, spacing: 12) {
                        part("In This Sentence", card.meaning, id: "practice.meaning")
                        part("Meaning", card.sense, id: "practice.sense")
                        part("Example", card.example, id: "practice.example")
                        part("Remember It", card.hook, id: "practice.hook")
                        Text(RecapLogic.modelName(card.model).map { "Explained by AI · \($0)" } ?? "Explained by AI")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    .transition(.opacity)
                }
            }
            .padding(24)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .contentShape(Rectangle())
        // The whole card turns over, not only the button.
        .onTapGesture { reveal() }
        .id("\(card.id)-\(word.review.reviews)")
    }

    private func reveal() {
        guard !shown else { return }
        withAnimation(.snappy) { shown = true }
    }

    @ViewBuilder private func bookTitle(_ title: String, target: (place: PracticeLogic.Place, highlight: String?)?) -> some View {
        if shown, let target {
            Button { Task { await openBook(target.place, highlight: target.highlight) } } label: {
                Label(title, systemImage: "book").font(.footnote)
            }
            .buttonStyle(.borderless)
            .accessibilityHint("Opens the page where you saved this word")
            .accessibilityIdentifier("practice.book")
        } else {
            Text(title).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func resolvedPlace(for card: PracticeCard) -> (place: PracticeLogic.Place, highlight: String?)? {
        let entry = UUID(uuidString: card.id).flatMap { id in app.wordbank.entries.first { $0.id == id } }
        if let direct = PracticeLogic.place(for: card) {
            return (direct, entry?.quoteHighlight ?? card.word)
        }
        if let entry, let res = entry.resourceId, !res.isEmpty,
           let pubId = (entry.publicationId ?? card.publicationId)?.trimmingCharacters(in: .whitespacesAndNewlines), !pubId.isEmpty {
            return (PracticeLogic.Place(publicationId: pubId, resourceId: res, progression: entry.progression ?? card.progression),
                    entry.quoteHighlight ?? card.word)
        }
        return nil
    }

    private func openBook(_ place: PracticeLogic.Place, highlight: String?) async {
        let found: Publication?
        if let local = app.publications.first(where: { $0.id == place.publicationId }) {
            found = local
        } else if let fetched = try? await app.api.publication(place.publicationId) {
            found = app.heard(fetched)
        } else {
            found = nil
        }
        guard let book = found else { cannotOpen = true; return }
        let locator = PublicationLocator(revisionId: book.activeRevisionId, resourceId: place.resourceId,
                                         progression: place.progression ?? 0, highlight: highlight)
        app.open(book: book, at: locator, visit: true)
    }

    private func marked(_ sentence: String, _ word: String) -> AttributedString {
        guard let (before, middle, after) = PracticeLogic.parts(sentence, word: word) else { return AttributedString(sentence) }
        var strong = AttributedString(middle)
        strong.font = .title3.weight(.bold)
        return AttributedString(before) + strong + AttributedString(after)
    }

    @ViewBuilder private func part(_ title: String, _ text: String?, id: String) -> some View {
        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(WordDetailView.markdown(text)).font(.body)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(id)
        }
    }

    // MARK: Under the thumb

    private func controls(_ word: PracticeState.Word) -> some View {
        VStack(spacing: 10) {
            if shown {
                if dynamicTypeSize.isAccessibilitySize {
                    let cases = Array(PracticeAnswer.allCases)
                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            ForEach(cases.prefix(2)) { answer in answerButton(answer, word) }
                        }
                        HStack(spacing: 8) {
                            ForEach(cases.dropFirst(2)) { answer in answerButton(answer, word) }
                        }
                    }
                } else {
                    HStack(spacing: 8) {
                        ForEach(PracticeAnswer.allCases) { answer in answerButton(answer, word) }
                    }
                }
            } else {
                Button(action: reveal) {
                    Text("Show Meaning").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 8)
                }
                .glassProminentButton()
                .keyboardShortcut(.space, modifiers: [])
                .accessibilityIdentifier("practice.show")
            }
            undoButton
        }
        .frame(maxWidth: 640)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        // A long card scrolls under it.
        .readerFieldBar()
    }

    private func answerButton(_ answer: PracticeAnswer, _ word: PracticeState.Word) -> some View {
        let due = PracticeSchedule.next(word.review, answer, now: now).due
        let rest = PracticeSchedule.interval(due.timeIntervalSince(now))
        let number = (PracticeAnswer.allCases.firstIndex(of: answer) ?? 0) + 1
        return Button {
            app.practice.answer(word.card.id, answer)
            done += 1
            withAnimation(.snappy) { next() }
        } label: {
            VStack(spacing: 2) {
                Text(answer.title).font(.subheadline.weight(.semibold))
                Text(rest).font(.caption2).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .glassButton()
        .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: [])
        .accessibilityLabel("\(answer.title), comes back in \(rest)")
        .accessibilityIdentifier("practice.\(answer.rawValue)")
    }

    private var undoButton: some View {
        Button {
            undoing = true
            Task {
                defer { undoing = false }
                let taken = app.practice.state.last?.wordId
                switch await app.practice.undo() {
                case .done:
                    done = max(0, done - 1)
                    now = Date()
                    withAnimation(.snappy) {
                        shown = false
                        current = taken.flatMap { app.practice.state.words[$0] }
                    }
                case .unreachable:
                    undoFailed = "That answer is already saved online, and you can't connect right now."
                case .tooLate:
                    undoFailed = "Another answer was given since, perhaps on another device."
                }
            }
        } label: {
            Label("Undo Last Answer", systemImage: "arrow.uturn.backward")
                .font(.subheadline)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        // Its place is kept, so the buttons above never shift under the thumb.
        .opacity(app.practice.state.last == nil ? 0 : 1)
        .disabled(app.practice.state.last == nil || undoing)
        .accessibilityIdentifier("practice.undo")
    }

    // MARK: Nothing due

    @ViewBuilder private var finished: some View {
        let practice = app.practice
        if practice.loading {
            ProgressView()
        } else {
            ContentUnavailableView {
                Label(done > 0 ? "Done for Now" : "Nothing to Practise", systemImage: done > 0 ? "checkmark.circle" : "rectangle.on.rectangle.angled")
            } description: {
                Text(closing).accessibilityIdentifier("practice.finished")
            } actions: {
                if practice.offline {
                    Button("Try Again") {
                        Task {
                            await practice.sync()
                            if current == nil { next() }
                        }
                    }
                    .glassButton()
                    .accessibilityIdentifier("practice.retry")
                }
                if practice.state.last != nil { undoButton }
            }
        }
    }

    private var closing: String {
        let practice = app.practice
        var lines: [String] = []
        if done > 0 { lines.append(done == 1 ? "1 word practised." : "\(done) words practised.") }
        lines.append(PracticeLogic.summary(due: 0, next: practice.state.nextDue(now), waiting: practice.state.withoutMeaning, now: now) + ".")
        if practice.offline {
            lines.append(practice.state.unsent.isEmpty ? "Can't connect right now." : "Your answers are saved here and will sync when you're online.")
        }
        return lines.joined(separator: " ")
    }
}
