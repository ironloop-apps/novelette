import Foundation

/// Keeps the saved words, highlights and notes in step with the reader's other devices, by the rules of
/// SavedSyncLogic. The list on this device never waits for it, and what couldn't be sent is sent with
/// the next change or return to the app. What is saved is the reader's own: none of it goes in the log.
@MainActor
@Observable
final class SavedSync {
    private let api: APIClient
    private let store: OfflineStore
    @ObservationIgnored weak var wordbank: Wordbank?
    /// Told what other devices did.
    @ObservationIgnored var onNews: ((SavedNews) -> Void)?

    private(set) var state: SavedSyncState
    /// An older server, which keeps no list (404): not asked again until the next launch.
    private(set) var unavailable = false
    @ObservationIgnored private var running = false
    @ObservationIgnored private var again = false
    /// Counts the servers: what one answers says nothing about the next.
    @ObservationIgnored private var server = 0

    init(api: APIClient, store: OfflineStore) {
        self.api = api
        self.store = store
        let loaded = store.load(SavedSyncState.self, key: "saved-sync")
        self.state = loaded.value ?? SavedSyncState()
        unread = loaded.isLocked
    }

    /// The file couldn't be read yet (the device wasn't unlocked): nothing is written over it until it is.
    @ObservationIgnored private var unread = false
    /// Protected files can be read now: what was kept is taken in.
    func reload() {
        guard unread, let loaded = store.load(SavedSyncState.self, key: "saved-sync").value else { return }
        unread = false
        state = loaded
    }

    /// Saved here just now.
    func made(_ id: UUID) {
        SavedSyncLogic.made(id, &state)
        save()
    }

    /// Noted at once, so they are not forgotten when the app is closed before it can say so.
    func deleted(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        SavedSyncLogic.deleted(ids, now: Date(), &state)
        save()
    }

    func sync() async {
        guard !running else { again = true; return }
        guard api.credentials.isComplete, !unavailable, let wordbank else { return }
        let mine = server
        running = true
        defer {
            if mine == server {
                running = false
                save()
                if again { again = false; Task { await self.sync() } }
            }
        }
        wordbank.take { SavedSyncLogic.mend(&$0, &state, now: Date()) }
        var sent = true
        do {
            guard try await push(wordbank, mine) else { return }
        } catch APIError.status(404) {
            if mine == server { unavailable = true }
            return
        } catch APIError.unauthorized {
            return
        } catch {
            // What can't be sent just now is no reason not to hear of the others.
            sent = false
        }
        guard mine == server else { return }
        do {
            guard try await pull(wordbank, mine), sent else { return }
            // The server turned out to lack some.
            _ = try await push(wordbank, mine)
        } catch APIError.status(404) {
            if mine == server { unavailable = true }
        } catch {
            // No connection, most likely: next time.
        }
    }

    /// False: the server was changed meanwhile.
    private func push(_ wordbank: Wordbank, _ mine: Int) async throws -> Bool {
        var run = SavedRun()
        while let push = SavedSyncLogic.next(wordbank.entries, state, run) {
            SavedSyncLogic.sending(push, &state)
            save()
            let reply: SavedPushReply
            do {
                reply = try await api.sendSaved(push)
            } catch APIError.status(let code) where SavedSyncLogic.isAboutContents(code) {
                guard mine == server else { return false }
                SavedSyncLogic.turnedDown(push, &run)
                // Nothing at all is taken: another time.
                if run.isOver { throw APIError.status(code) }
                continue
            }
            guard mine == server else { return false }
            var news = SavedSyncLogic.taken(&run, &state)
            wordbank.take { list in
                news.add(SavedSyncLogic.pushed(push, reply, &list, &state))
                return !news.isEmpty
            }
            tell(news)
        }
        return true
    }

    private func pull(_ wordbank: Wordbank, _ mine: Int) async throws -> Bool {
        if SavedSyncLogic.isCheckDue(state, now: Date()) { state.since = 0 }
        var seen: Set<String>?
        while true {
            let page = try await api.saved(since: state.since)
            guard mine == server else { return false }
            let items = page.items ?? []
            if page.whole == true { seen = [] }
            seen?.formUnion(items.map(\.id))
            var news = SavedNews()
            wordbank.take { list in
                news = SavedSyncLogic.received(items, &list, &state)
                return !news.isEmpty
            }
            tell(news)
            state.since = page.next
            if page.more != true || items.isEmpty { break }
        }
        if let seen { SavedSyncLogic.checked(seen, &state, now: Date()) }
        return true
    }

    private func tell(_ news: SavedNews) {
        guard !news.isEmpty else { return }
        // The list and what is known of it are written together.
        save()
        onNews?(news)
    }

    private func save() { store.write(state, key: "saved-sync") }

    /// Another server: everything here goes up to it.
    func reset() {
        server += 1
        running = false
        again = false
        unavailable = false
        state = SavedSyncState()
    }
}
