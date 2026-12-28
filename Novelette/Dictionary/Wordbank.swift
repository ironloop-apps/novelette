import Foundation
import Observation

/// An open book, whose page shows its highlights.
@MainActor
protocol ShowsHighlights: AnyObject {
    /// Another device added some, or took these away.
    func highlightsChanged(gone: [UUID])
}

@MainActor
@Observable
final class Wordbank {
    private let store: OfflineStore
    private(set) var entries: [WordbankEntry] = []
    /// What this version can't read of the file, kept in it.
    @ObservationIgnored private var unread: [KeptJSON] = []
    /// Told after every change, with the ids removed, so the server's copy follows.
    @ObservationIgnored var onEdit: ((_ deleted: [UUID]) -> Void)?
    /// Told of each one saved here, before `onEdit`.
    @ObservationIgnored var onAdd: ((UUID) -> Void)?
    @ObservationIgnored weak var page: ShowsHighlights?
    /// Entries that turned out to be another device's: a sheet open on one still has its old id.
    @ObservationIgnored private var joined: [UUID: UUID] = [:]

    init(store: OfflineStore) {
        self.store = store
        switch store.load(SavedEntries.self, key: "wordbank") {
        case .value(let saved):
            entries = saved.entries
            unread = saved.unread
        case .locked:
            // Not unlocked yet: not set aside, and nothing is written over it (see `reload`).
            lockedAtStart = true
        case .missing:
            store.setAside(key: "wordbank")
        }
    }

    @ObservationIgnored private var lockedAtStart = false
    /// Protected files can be read now: the words and highlights kept come in, with any saved meanwhile.
    func reload() {
        guard lockedAtStart, case .value(let saved) = store.load(SavedEntries.self, key: "wordbank") else { return }
        lockedAtStart = false
        let since = entries
        entries = saved.entries
        unread = saved.unread
        let known = Set(entries.map(\.id))
        entries.insert(contentsOf: since.filter { !known.contains($0.id) }, at: 0)
        if !since.isEmpty { save() }
    }

    var words: [WordbankEntry] { entries.filter { $0.kind == .word } }
    var passages: [WordbankEntry] { entries.filter { $0.kind == .passage } }

    func highlights(in publication: String) -> [WordbankEntry] {
        entries.filter { $0.kind == .passage && $0.publicationId == publication }
    }

    func contains(word: String, publication: String?, novel: String? = nil) -> Bool {
        entries.contains { (entry: WordbankEntry) -> Bool in
            guard entry.publicationId == publication,
                  entry.word.caseInsensitiveCompare(word) == .orderedSame else { return false }
            // One saved before the novel was kept may be from this one.
            guard let novel, let kept = entry.chapter?.novelId else { return true }
            return kept == novel
        }
    }

    func add(_ entry: WordbankEntry) {
        entries.insert(entry, at: 0)
        save()
        onAdd?(entry.id)
        onEdit?([])
    }

    func delete(_ old: UUID) {
        let id = joined[old] ?? old
        entries.removeAll { $0.id == id }
        save()
        onEdit?([id])
    }

    /// `before`: the note it was written over. If another device's came in meanwhile, both are kept.
    func setNote(_ note: String, on old: UUID, over before: String) {
        let id = joined[old] ?? old
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        let kept = SavedSyncLogic.written(note, over: before, on: entries[i])
        guard entries[i].note != kept else { return }
        let at = SavedSyncLogic.editTime(after: entries[i], now: Date())
        entries[i].note = kept
        entries[i].noteAt = at
        save()
        onEdit?([])
    }

    /// What the server has from other devices, worked into the list; true where that changed it. Not an
    /// edit made here, so nobody is told to send it.
    func take(_ change: (inout [WordbankEntry]) -> Bool) {
        var list = entries
        guard change(&list) else { return }
        entries = list
        save()
    }

    /// Two entries became one, or some went: the open page follows.
    func heard(_ news: SavedNews) {
        for pair in news.joined {
            for (old, now) in joined where now == pair.from { joined[old] = pair.into }
            joined[pair.from] = pair.into
        }
        page?.highlightsChanged(gone: news.removed + news.joined.map(\.from))
    }

    func clear(kind: WordbankEntry.Kind) {
        let gone = entries.filter { $0.kind == kind }.map(\.id)
        entries.removeAll { $0.kind == kind }
        save()
        onEdit?(gone)
    }

    private func save() { store.write(SavedEntries(entries: entries, unread: unread), key: "wordbank") }

    // MARK: Export

    nonisolated private static func flatten(_ s: String) -> String {
        s.replacingOccurrences(of: "[\\t\\r\\n]+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    /// Anki two-column TSV: the word in front, the sentence behind it.
    nonisolated static func tsv(_ list: [WordbankEntry]) -> String {
        list.map { e in
            let back = [
                (e.lemma != nil && e.lemma != e.word) ? "(\(e.lemma!))" : "",
                e.sentence,
                e.publicationTitle.map { "— \($0)" } ?? "",
            ].filter { !$0.isEmpty }.map(flatten).joined(separator: " ")
            return "\(flatten(e.word))\t\(back)"
        }.joined(separator: "\n")
    }

    /// Highlights are quotes, not cards.
    nonisolated static func quotes(_ list: [WordbankEntry]) -> String {
        list.map { (e: WordbankEntry) -> String in
            var text = "“" + e.word.trimmingCharacters(in: .whitespacesAndNewlines) + "”"
            if let title = e.publicationTitle { text += "\n— " + flatten(title) }
            if let note = e.note { text += "\nNote: " + note }
            return text
        }.joined(separator: "\n\n")
    }

    // MARK: Import from the React Native app

    /// When this app replaces the old one under the same bundle id it inherits its
    /// container, including `Documents/SQLite/webnovel.db`. Entries there are copied in
    /// once; the old file is left untouched.
    func importLegacyIfPresent(defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: "wordbank.legacyImported") else { return }
        let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SQLite/webnovel.db")
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        let imported = Self.legacyEntries(at: file.path)
        guard let imported else { return }
        let existing = Set(entries.map { "\($0.word)|\($0.publicationId ?? "")|\($0.createdAt.timeIntervalSince1970)" })
        let fresh = imported.filter { !existing.contains("\($0.word)|\($0.publicationId ?? "")|\($0.createdAt.timeIntervalSince1970)") }
        entries = (entries + fresh).sorted { $0.createdAt > $1.createdAt }
        save()
        defaults.set(true, forKey: "wordbank.legacyImported")
    }

    nonisolated static func legacyEntries(at path: String) -> [WordbankEntry]? {
        guard let db = SQLiteFile(path: path),
              let rows = db.rows("""
                SELECT kind, word, lemma, sentence, publication_id, publication_title, resource_id, progression,
                       quote_before, quote_highlight, quote_after, created_at FROM wordbank_entries ORDER BY created_at DESC
                """) else { return nil }
        return rows.compactMap { row in
            guard let word = row["word"] else { return nil }
            let millis = Double(row["created_at"] ?? "") ?? 0
            return WordbankEntry(kind: row["kind"] == "passage" ? .passage : .word, word: word, lemma: row["lemma"],
                                 sentence: row["sentence"] ?? "", publicationId: row["publication_id"],
                                 publicationTitle: row["publication_title"], resourceId: row["resource_id"],
                                 progression: row["progression"].flatMap(Double.init), quoteBefore: row["quote_before"],
                                 quoteHighlight: row["quote_highlight"], quoteAfter: row["quote_after"],
                                 createdAt: Date(timeIntervalSince1970: millis / 1000))
        }
    }
}
