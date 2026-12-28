import SwiftUI

/// Sends saved words to the server, which writes an AI explanation of each (the meaning in its
/// sentence, the dictionary sense, an example, a memory hook), and keeps those explanations on
/// the device. The list itself is kept in step by SavedSync, with or without AI. Words still live on
/// the device first: syncing never blocks the word bank, and anything that fails is simply tried again
/// on the next change or return to the app.
@MainActor
@Observable
final class WordbankSync {
    private let api: APIClient
    private let store: OfflineStore
    @ObservationIgnored weak var wordbank: Wordbank?
    /// The list itself, which is brought in step first: a word another device saved is then explained too.
    @ObservationIgnored weak var saved: SavedSync?

    private(set) var state: WordbankSyncState
    /// The server has no AI (501) or no word sync (404): stop asking until the next launch.
    private(set) var unavailable = false
    @ObservationIgnored private var running = false
    @ObservationIgnored private var again = false
    @ObservationIgnored private var debounce: Task<Void, Never>?

    init(api: APIClient, store: OfflineStore) {
        self.api = api
        self.store = store
        let loaded = store.load(WordbankSyncState.self, key: "wordbank-sync")
        self.state = loaded.value ?? WordbankSyncState()
        unread = loaded.isLocked
    }

    /// The file couldn't be read yet (the device wasn't unlocked): nothing is written over it until it is.
    @ObservationIgnored private var unread = false
    /// Protected files can be read now: what was kept is taken in.
    func reload() {
        guard unread, let loaded = store.load(WordbankSyncState.self, key: "wordbank-sync").value else { return }
        unread = false
        state = loaded
    }

    func display(_ id: UUID) -> WordbankSyncLogic.Display { WordbankSyncLogic.display(id.uuidString, state: state) }

    /// The word bank changed: deletions are noted at once, the sync runs a moment later so a run
    /// of saves goes up together.
    func edited(deleted: [UUID]) {
        for id in deleted { WordbankSyncLogic.deleted(id.uuidString, in: &state) }
        if !deleted.isEmpty { save() }
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            await self?.sync()
        }
    }

    /// Another device deleted these, or they are one with its own.
    func heard(_ news: SavedNews) {
        for id in news.removed { WordbankSyncLogic.forget(id.uuidString, in: &state) }
        for pair in news.joined { WordbankSyncLogic.join(pair.from.uuidString, into: pair.into.uuidString, in: &state) }
        save()
    }

    /// The list with the other devices, then deletions, then new and edited words, then any explanations
    /// written since the last look.
    func sync() async {
        await saved?.sync()
        guard !running else { again = true; return }
        guard api.credentials.isComplete, !unavailable, let wordbank else { return }
        running = true
        defer {
            running = false
            if again { again = false; Task { await self.sync() } }
        }
        for id in state.pendingDeletes {
            guard (try? await api.deleteSyncedWord(id)) != nil else { break }
            state.pendingDeletes.removeAll { $0 == id }
        }
        let words = wordbank.words.map(Self.syncWord)
        for batch in WordbankSyncLogic.uploads(words, state: state) {
            do {
                try await api.syncWords(batch)
                WordbankSyncLogic.markSent(batch, in: &state)
            } catch APIError.status(let code) where code == 501 || code == 404 {
                unavailable = true
                save()
                return
            } catch {
                save()
                return
            }
        }
        let known = Set(wordbank.words.map(\.id.uuidString))
        var pages = 0
        while pages < 10, let items = try? await api.syncedWords(since: state.since) {
            let before = state.since
            WordbankSyncLogic.merge(items, into: &state, known: known)
            pages += 1
            // A full page means more may follow; stop if the boundary didn't move.
            if items.count < 500 || state.since == before { break }
        }
        // The older words, whose answers the pages by date never reach.
        for ids in WordbankSyncLogic.unanswered(wordbank.words.map(\.id.uuidString), state: state) {
            guard let items = try? await api.syncedWords(ids: ids) else { break }
            WordbankSyncLogic.merge(items, into: &state, known: known)
        }
        save()
    }

    private func save() { store.write(state, key: "wordbank-sync") }

    /// Another server: what the old one had is no business of the new one; everything goes up again.
    func reset() {
        state = WordbankSyncState()
        unavailable = false
    }

    /// What the server accepts: word up to 80 characters, sentence up to 1200, progression 0...1.
    static func syncWord(_ e: WordbankEntry) -> SyncWord {
        SyncWord(id: e.id.uuidString, word: String(e.word.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)),
                 lemma: e.lemma, sentence: String(e.sentence.prefix(1200)), publicationId: e.publicationId,
                 resourceId: e.resourceId, progression: e.progression.map { min(1, max(0, $0)) },
                 createdAt: ISO8601DateFormatter().string(from: e.createdAt))
    }
}

/// A saved word: its AI explanation first, then where it was read.
struct WordDetailView: View {
    @Environment(AppModel.self) private var app
    let entry: WordbankEntry
    @State private var cannotOpen = false

    var body: some View {
        let display = app.wordbankSync.display(entry.id)
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.word).font(.largeTitle.weight(.semibold)).accessibilityIdentifier("word.title")
                    if let lemma = entry.lemma, lemma.lowercased() != entry.word.lowercased() {
                        Text("from “\(lemma)”").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .listRowBackground(Color.clear)
            }
            if app.ai.on(.words) { explanation(display) }
            Section("Where You Read It") {
                if !entry.sentence.isEmpty {
                    Text(entry.sentence).font(.body).italic().textSelection(.enabled)
                }
                if let title = entry.publicationTitle {
                    Button { Task { cannotOpen = await !app.open(saved: entry) } } label: {
                        Label(title, systemImage: "book")
                    }
                    .disabled(!entry.opens)
                    .accessibilityIdentifier("word.open")
                    if let why = SavedPassages.lostNotice(entry) {
                        Text(why).font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("word.lost")
                    }
                }
            }
        }
        .navigationTitle(entry.word)
        .navigationBarTitleDisplayMode(.inline)
        .themedBackground()
        .refreshable { await app.wordbankSync.sync() }
        // A word still being explained is checked again when its page opens.
        .task { if display != .notSynced || !app.wordbankSync.unavailable { await app.wordbankSync.sync() } }
        .alert("Can't open the book", isPresented: $cannotOpen) { Button("OK") {} } message: {
            Text("The book could not be reached. Try again when you are online.")
        }
    }

    @ViewBuilder private func explanation(_ display: WordbankSyncLogic.Display) -> some View {
        switch display {
        case .ready(let e):
            Section {
                row("In This Sentence", e.meaning, id: "word.meaning")
                row("Meaning", e.sense, id: "word.sense")
                row("Example", e.example, id: "word.example", italic: true)
                row("Remember It", e.hook, id: "word.hook")
            } header: {
                Text(RecapLogic.modelName(e.model).map { "Explained by AI · \($0)" } ?? "Explained by AI").textCase(nil)
            }
        case .pending:
            Section {
                Label("Being written…", systemImage: "sparkles").foregroundStyle(.secondary).accessibilityIdentifier("word.pending")
            } footer: { Text("An AI explanation of this word will appear here.") }
        case .failed:
            Section {
                Label("No explanation could be written for this word.", systemImage: "exclamationmark.bubble")
                    .foregroundStyle(.secondary).accessibilityIdentifier("word.failed")
            }
        case .notSynced:
            if !app.wordbankSync.unavailable {
                Section {
                    Label("Waiting to sync", systemImage: "icloud.and.arrow.up").foregroundStyle(.secondary)
                        .accessibilityIdentifier("word.unsynced")
                } footer: { Text("The word will sync when you're online, and an AI explanation follows.") }
            }
        }
    }

    @ViewBuilder private func row(_ title: String, _ text: String?, id: String, italic: Bool = false) -> some View {
        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(Self.markdown(text)).font(.body).italic(italic)
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(id)
        }
    }

    /// The explanations use inline Markdown (*Latin* for a word's origin).
    static func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}
