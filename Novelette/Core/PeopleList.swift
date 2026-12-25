import Foundation

// Who is on the People list, and in which part of it. It is opened for one name, most often one on
// this page, so those stand first. Foundation-only, for the unit tests.

/// Somebody from a volume before this one, as far as that was read. Where things stood in that
/// book says nothing about places in this one, so only the words are kept.
struct EarlierPerson: Hashable, Sendable {
    var item: PublicationWho.Item
    /// "Book 1, Notes from a Lighthouse".
    var book: String

    init(_ item: PublicationWho.Item, book: String) {
        var item = item
        item.firstAppearance = nil
        item.latest?.position = nil
        item.latest?.label = nil
        item.status?.position = nil
        item.status?.place = nil
        self.item = item
        self.book = book
    }
}

enum PeopleListLogic {
    enum Part: String, Hashable {
        case page, chapter, others, earlier

        var title: String {
            switch self {
            case .page: return "On This Page"
            case .chapter: return "In This Chapter"
            case .others: return "Everyone Else"
            case .earlier: return "From Earlier Books"
            }
        }
    }

    struct Section: Hashable, Identifiable {
        var part: Part
        var people: [PublicationWho.Item]
        var id: Part { part }
    }

    /// Crews and households stand among the people; places, ships and terms don't. What an older
    /// server says nothing about counts as somebody.
    static func isPerson(_ item: PublicationWho.Item) -> Bool {
        guard let kind = item.kind?.lowercased(), !kind.isEmpty else { return true }
        return kind == "person" || kind == "group"
    }

    /// This page's people as they come on it, then the chapter's by how often they are named, then
    /// the rest as the server ranks them, and whoever hasn't come back yet from the books before.
    static func sections(_ items: [PublicationWho.Item], earlier: [EarlierPerson] = [], here: PeopleHere) -> [Section] {
        let now = items.filter(isPerson), before = earlier.map(\.item).filter(isPerson)
        let all = now + before
        func find(_ name: String) -> PublicationWho.Item? { all.first { TieLogic.key($0.name) == TieLogic.key(name) } }
        let page = here.page.compactMap(find)
        var taken = Set(page.map { TieLogic.key($0.name) })
        let chapter = all.enumerated().compactMap { i, item -> (item: PublicationWho.Item, n: Int, i: Int)? in
            guard !taken.contains(TieLogic.key(item.name)), let n = here.chapter[item.name], n > 0 else { return nil }
            return (item, n, i)
        }
        .sorted { ($0.n, -$0.i) > ($1.n, -$1.i) }.map(\.item)
        taken.formUnion(chapter.map { TieLogic.key($0.name) })
        func rest(_ list: [PublicationWho.Item]) -> [PublicationWho.Item] { list.filter { !taken.contains(TieLogic.key($0.name)) } }
        return [Section(part: .page, people: page), Section(part: .chapter, people: chapter), Section(part: .others, people: rest(now)),
                Section(part: .earlier, people: rest(before))].filter { !$0.people.isEmpty }
    }

    /// The people of the earlier books who aren't on this book's own list, under any name.
    static func returning(_ earlier: [EarlierPerson], beside items: [PublicationWho.Item]) -> [EarlierPerson] {
        func names(_ item: PublicationWho.Item) -> Set<String> { Set(([item.name] + (item.aliases ?? [])).map(TieLogic.key)) }
        let own = Set(items.map { TieLogic.key($0.name) }), all = items.reduce(into: Set<String>()) { $0.formUnion(names($1)) }
        var seen: Set<String> = []
        return earlier.filter { person in
            let name = TieLogic.key(person.item.name)
            return !all.contains(name) && own.isDisjoint(with: names(person.item)) && seen.insert(name).inserted
        }
    }

    /// By name first, then by another name of theirs, then by what is said of them.
    static func search(_ query: String, in items: [PublicationWho.Item]) -> [PublicationWho.Item] {
        let wanted = fold(query)
        guard !wanted.isEmpty else { return items }
        func has(_ text: String?) -> Bool { text.map { fold($0).contains(wanted) } ?? false }
        func rank(_ item: PublicationWho.Item) -> Int? {
            if has(item.name) { return 0 }
            if ((item.aliases ?? []) + (item.names ?? [])).contains(where: has) { return 1 }
            return has(item.description) || has(item.latest?.text) ? 2 : nil
        }
        return items.enumerated().compactMap { i, item in rank(item).map { (rank: $0, i: i, item: item) } }.sorted { ($0.rank, $0.i) < ($1.rank, $1.i) }.map(\.item)
    }

    private static func fold(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
