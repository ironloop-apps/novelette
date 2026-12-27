import Foundation

/// Words and highlighted passages saved while reading. A word carries its lemma and the sentence it was
/// read in; a passage is the selection itself. Both keep the place (in a book its resource, progression
/// and a quote; in a web novel the chapter and how far into its text), so an entry can jump back.
struct WordbankEntry: Codable, Hashable, Identifiable {
    enum Kind: String, Codable { case word, passage }
    var id: UUID = UUID()
    var kind: Kind
    var word: String
    var lemma: String?
    var sentence: String
    var publicationId: String?
    var publicationTitle: String?
    var resourceId: String?
    var progression: Double?
    var quoteBefore: String?
    var quoteHighlight: String?
    var quoteAfter: String?
    var createdAt: Date
    /// Saved in a web novel; absent in one saved by an older version, which kept only the title.
    var chapter: ChapterSpot? = nil
    /// The reader's own words on a highlight.
    var note: String? = nil
    /// The section's file in the book, by which it is found when the book is imported again.
    var href: String? = nil
    /// When the note was last written or cleared: of two devices' notes the later stands.
    var noteAt: Date? = nil
    /// The book's file has changed and the server no longer finds the words in it.
    var placeLost: Bool? = nil

    /// Whether there is a page to go back to.
    var opens: Bool {
        if chapter != nil { return true }
        return publicationId != nil && resourceId != nil && placeLost != true
    }
}

/// A place in a web novel's chapter.
struct ChapterSpot: Codable, Hashable {
    var novelId: String
    var chapterId: String
    var title: String?
    /// Into the chapter's text, in UTF-16 units, as the reader keeps its own place.
    var offset: Int
}

/// What is saved, in the order and under the names it is shown with.
enum SavedPassages {
    /// Where an entry leads.
    enum Place: Equatable {
        case book(id: String, resource: String)
        case chapter(ChapterSpot)
        /// From a novel, saved before its place was kept, or gone from the book's new file.
        case lost
        /// Looked up without a page.
        case nowhere
    }

    static func place(_ e: WordbankEntry) -> Place {
        if let spot = e.chapter { return .chapter(spot) }
        if e.placeLost == true { return .lost }
        if let id = e.publicationId, let resource = e.resourceId { return .book(id: id, resource: resource) }
        return title(e) == nil ? .nowhere : .lost
    }

    /// Why an entry has no page to open; nil for one that has.
    static func lostNotice(_ e: WordbankEntry) -> String? {
        guard place(e) == .lost else { return nil }
        if e.placeLost == true { return "The book has a new file without these words, so the page can't be opened." }
        return "Saved before the page was kept, so it can't be opened."
    }

    struct Group: Identifiable, Equatable {
        var id: String
        /// Nil for what was looked up without a page.
        var title: String?
        var entries: [WordbankEntry]
    }

    /// By book or novel, the one saved in last first; within each as they came.
    static func groups(_ list: [WordbankEntry]) -> [Group] {
        // An older version kept a novel's title alone: those join the novel they are from.
        var novels: [String: String] = [:]
        for e in list { if let spot = e.chapter, let title = title(e) { novels[fold(title)] = spot.novelId } }
        var order: [String] = [], found: [String: Group] = [:]
        for e in list {
            let name = title(e), folded = name.map(fold)
            // Step by step: as one expression the compiler took seconds over it.
            let id: String
            if let book = e.publicationId {
                id = "book:" + book
            } else if let novel = e.chapter?.novelId ?? folded.flatMap({ novels[$0] }) {
                id = "novel:" + novel
            } else {
                id = folded.map { "title:" + $0 } ?? ""
            }
            if found[id] == nil { order.append(id); found[id] = Group(id: id, title: name, entries: []) }
            found[id]?.entries.append(e)
        }
        return order.compactMap { found[$0] }
    }

    /// Those with every word of the search somewhere in them: the words, their sentence, title or note.
    static func search(_ query: String, in list: [WordbankEntry]) -> [WordbankEntry] {
        let wanted = fold(query).split(whereSeparator: \.isWhitespace)
        guard !wanted.isEmpty else { return list }
        return list.filter { e in
            let text = fold([e.word, e.lemma, e.sentence, e.publicationTitle, e.chapter?.title, e.note].compactMap { $0 }.joined(separator: "\n"))
            return wanted.allSatisfy(text.contains)
        }
    }

    /// A book's highlights as they stand in it. `sections`: its resources from the first page on. One in
    /// a section the book no longer has comes last.
    static func inOrder(_ list: [WordbankEntry], sections: [String]) -> [WordbankEntry] {
        let at = Dictionary(sections.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        func key(_ e: WordbankEntry) -> (Int, Double) { (e.resourceId.flatMap { at[$0] } ?? .max, e.progression ?? 0) }
        return list.sorted { key($0) != key($1) ? key($0) < key($1) : $0.createdAt < $1.createdAt }
    }

    /// The name of the chapter a resource belongs to: its own entry in the contents, or the last before it.
    static func chapter(of resource: String?, sections: [String], contents: [(title: String, resource: String?)]) -> String? {
        guard let resource, let at = sections.firstIndex(of: resource) else { return nil }
        for i in stride(from: at, through: 0, by: -1) {
            if let named = contents.first(where: { $0.resource == sections[i] }) { return named.title }
        }
        return nil
    }

    /// One of them to send to somebody: the quote and where it is from. A word comes before its sentence.
    static func shared(_ e: WordbankEntry, author: String?) -> String {
        let words = e.word.trimmingCharacters(in: .whitespacesAndNewlines), sentence = e.sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        var lines = e.kind == .passage ? ["“\(words)”"] : [words]
        if e.kind == .word, !sentence.isEmpty, fold(sentence) != fold(words) { lines.append("“\(sentence)”") }
        if let title = title(e) {
            let author = author?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            lines.append("— " + (author.isEmpty ? title : "\(title), \(author)"))
        }
        return lines.joined(separator: "\n")
    }

    /// A note as it is kept: nil for one with nothing in it.
    static func note(_ text: String) -> String? {
        let note = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return note.isEmpty ? nil : note
    }

    private static func title(_ e: WordbankEntry) -> String? {
        let title = e.publicationTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title.isEmpty ? nil : title
    }

    private static func fold(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\u{2019}", with: "'")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
