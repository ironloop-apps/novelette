import Foundation

// What the card of one person says, wherever a person is tapped: who they are, what they are to
// the people on this page, and where they were last. Foundation-only, for the unit tests.

/// What somebody is to somebody else, as it stands now.
struct PersonTie: Hashable, Identifiable {
    var other: String
    var kind: RelationKind
    var label: String?
    /// The tie runs from the person the card is about; nil when it runs both ways.
    var outgoing: Bool?
    var since: PublicationWho.Appearance?
    /// What it was before it changed, the latest first.
    var before: [PublicationRelations.Change] = []
    var quote: PlacedText?
    /// Relatives who are something more: "enemy" beside "family".
    var besides: String?

    var id: String { other }

    /// "To Wren Halloway", "Wren Halloway to them", "With Wren Halloway".
    var lead: String {
        switch outgoing {
        case true?: return "To \(other)"
        case false?: return "\(other) to them"
        case nil: return "With \(other)"
        }
    }

    /// "Works for · hired her".
    var words: String {
        var parts = [kind == .other ? nil : TieLogic.noun(kind), label, besides].compactMap { $0 }
        if parts.isEmpty { parts = ["Connected"] }
        return parts.joined(separator: " · ")
    }

    /// What fits on a line of the map.
    var short: String { TieLogic.short(label, kind) }
}

enum TieLogic {
    /// Longer than this, a label is a sentence, and the kind of tie says it on the line.
    static let labelLimit = 22

    static func key(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    static func noun(_ kind: RelationKind) -> String {
        switch kind {
        case .family: return "Family"
        case .romance: return "Romance"
        case .ally: return "Ally"
        case .mentor: return "Mentor"
        case .worksFor: return "Works for"
        case .rival: return "Rival"
        case .enemy: return "Enemy"
        case .other: return "Other"
        }
    }

    static func short(_ label: String?, _ kind: RelationKind) -> String {
        if let label = tidy(label), label.count <= labelLimit { return label }
        return kind == .other ? "" : kind.shortLabel
    }

    private static func tidy(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    /// Everything between somebody and each of the others, one line for each, as it stands at the
    /// last section read. `upto`: nothing told after it counts, whatever the data holds.
    static func ties(of person: String, in relations: PublicationRelations?, upto: Int = .max) -> [PersonTie] {
        guard let relations else { return [] }
        let me = key(person)
        var display: [String: String] = [:]
        for node in relations.nodes ?? [] where display[key(node.name)] == nil { display[key(node.name)] = node.name }
        var order: [String] = [], edges: [String: [(edge: PublicationRelations.Edge, out: Bool)]] = [:]
        for edge in relations.edges ?? [] {
            let a = key(edge.a), b = key(edge.b)
            guard a != b, a == me || b == me, (edge.since?.position ?? 0) <= upto else { continue }
            let other = a == me ? b : a
            if display[other] == nil { display[other] = a == me ? edge.b : edge.a }
            if edges[other] == nil { order.append(other) }
            edges[other, default: []].append((edge, a == me))
        }
        return order.compactMap { other -> PersonTie? in
            guard let list = edges[other], let now = list.max(by: { rank($0.edge) < rank($1.edge) }) else { return nil }
            let kind = RelationKind(raw: now.edge.kind)
            var label = tidy(now.edge.label)
            if let l = label, l.lowercased() == kind.shortLabel || l.lowercased() == kind.rawValue { label = nil }
            var before = (now.edge.history ?? []).filter { ($0.position ?? 0) <= upto }
            // The history may end with how it stands now.
            if let last = before.last, RelationKind(raw: last.kind) == kind, tidy(last.label) == tidy(now.edge.label) { before.removeLast() }
            let beside = now.edge.now.flatMap { ($0.position ?? 0) <= upto ? tidy($0.label) ?? noun(RelationKind(raw: $0.kind)).lowercased() : nil }
                ?? list.first { $0.edge != now.edge && RelationKind(raw: $0.edge.kind) != kind && kind == .family }.map { noun(RelationKind(raw: $0.edge.kind)).lowercased() }
            let earliest = list.compactMap(\.edge.since).min { $0.position < $1.position }
            let quote = now.edge.quote.flatMap { ($0.position ?? 0) <= upto ? $0 : nil }
            return PersonTie(other: display[other] ?? other, kind: kind, label: label, outgoing: now.edge.directed == true ? now.out : nil,
                             since: before.isEmpty ? earliest : now.edge.since, before: before.reversed(), quote: quote, besides: beside)
        }
    }

    static func hasTies(_ person: String, in relations: PublicationRelations?) -> Bool {
        let me = key(person)
        return relations?.edges?.contains { edge in key(edge.a) != key(edge.b) && (key(edge.a) == me || key(edge.b) == me) } ?? false
    }

    /// Of several told of one pair: family stays family; otherwise the latest, and of the same
    /// section the plainer one.
    private static func rank(_ edge: PublicationRelations.Edge) -> (Int, Int, Int) {
        let kind = RelationKind(raw: edge.kind)
        return (kind == .family ? 1 : 0, edge.since?.position ?? -1, -kind.sortOrder)
    }
}

/// The card's words, all from the server's list and the text on this device.
struct PersonCard: Equatable {
    var name: String
    /// "Also called Holt".
    var also: String?
    var who: String?
    /// "Dead · Part 3".
    var status: String?
    /// To the people on the page first; to somebody else only when none of those is tied to them.
    var ties: [PersonTie]
    var isGroup = false
    /// As the server knows it; the text may know an earlier one.
    var first: PublicationWho.Appearance?
    /// Not in the chapters finished: all there is to say comes from the text.
    var isNew = false
}

enum PersonCardLogic {
    /// As many ties as fit a small card.
    static let mostTies = 3

    static func card(_ item: PublicationWho.Item, relations: PublicationRelations?, here: PeopleHere = PeopleHere(), upto: Int = .max,
                     label: (Int) -> String? = { _ in nil }) -> PersonCard {
        let newest = item.latest.flatMap { ($0.position ?? 0) <= upto ? $0.text : nil }
        let also = (item.aliases ?? []).filter { TieLogic.key($0) != TieLogic.key(item.name) }
        let status = item.status.flatMap { s -> String? in
            guard (s.position ?? 0) <= upto, !["alive", "unknown", "active", "none"].contains(s.text.lowercased()) else { return nil }
            let where_ = s.label ?? s.position.flatMap(label)
            return [s.text.prefix(1).uppercased() + s.text.dropFirst(), where_].compactMap { $0 }.joined(separator: " · ")
        }
        return PersonCard(name: item.name, also: also.isEmpty ? nil : "Also called " + also.prefix(3).joined(separator: ", "),
                          who: tidy(newest) ?? tidy(item.description), status: status,
                          ties: tiesHere(TieLogic.ties(of: item.name, in: relations, upto: upto), here: here),
                          isGroup: item.kind?.lowercased() == "group", first: item.firstAppearance)
    }

    /// Somebody the finished chapters don't have.
    static func new(_ name: String) -> PersonCard { PersonCard(name: name, ties: [], isNew: true) }

    private static func tidy(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    static func tiesHere(_ ties: [PersonTie], here: PeopleHere) -> [PersonTie] {
        let onPage = here.page.compactMap { name in ties.first { TieLogic.key($0.other) == TieLogic.key(name) } }
        if !onPage.isEmpty { return Array(onPage.prefix(mostTies)) }
        let chapter = Dictionary(here.chapter.map { (TieLogic.key($0.key), $0.value) }, uniquingKeysWith: +)
        let near = ties.enumerated().sorted {
            let (x, y) = (chapter[TieLogic.key($0.element.other)] ?? 0, chapter[TieLogic.key($1.element.other)] ?? 0)
            return x != y ? x > y : $0.offset < $1.offset
        }
        return Array(near.map(\.element).prefix(1))
    }

    /// "since Part 1", or "since Part 4 · before: rival".
    static func sinceLine(_ tie: PersonTie, label: (Int) -> String?) -> String? {
        let since = tie.since.flatMap { tidy($0.label) ?? label($0.position) }.map { "since \($0)" }
        let before = tie.before.first.map { "before: " + (tidy($0.label) ?? TieLogic.noun(RelationKind(raw: $0.kind)).lowercased()) }
        let line = [since, before].compactMap { $0 }.joined(separator: " · ")
        return line.isEmpty ? nil : line
    }

    /// Over the sentence they were last named in.
    static func lastTitle(_ last: Mention, label: (Int) -> String?) -> String {
        if last.inChapter { return "Last seen earlier in this chapter" }
        return label(last.position).map { "Last seen in \($0)" } ?? "Last seen"
    }

    /// Over the sentence they were first named in.
    static func firstTitle(_ first: Mention, label: (Int) -> String?) -> String {
        if first.onPage { return "First named on this page" }
        if first.inChapter { return "First named earlier in this chapter" }
        return label(first.position).map { "First named in \($0)" } ?? "First named"
    }

    /// The words selected as somebody's name, for one the list doesn't have: "said Maren" is Maren.
    /// nil when no name is in them.
    static func nameIn(_ selection: String) -> String? {
        let tokens = NameToken.tokens(Array(selection.utf8)), bytes = Array(selection.utf8)
        guard !tokens.isEmpty, tokens.count <= 12 else { return nil }
        func words(_ list: ArraySlice<NameToken>) -> String? {
            guard let first = list.first, let last = list.last else { return nil }
            return String(decoding: bytes[first.start..<last.end], as: UTF8.self)
        }
        func isWord(_ t: NameToken) -> Bool { !WhoLogic.titles.contains(t.key) && !NameIndex.openers.contains(t.key) }
        // Each run of capitals; the longest that names somebody.
        var runs: [ArraySlice<NameToken>] = [], start: Int?
        for i in tokens.indices {
            let capital = tokens[i].capital && !(NameIndex.openers.contains(tokens[i].key) || WhoLogic.articles.contains(tokens[i].key))
            if let from = start, !capital || !tokens[i].joined { runs.append(tokens[from..<i]); start = nil }
            if capital, start == nil { start = i }
        }
        if let from = start { runs.append(tokens[from...]) }
        if let best = runs.filter({ $0.contains(where: isWord) }).max(by: { $0.count < $1.count }) { return words(best) }
        // "The harbour master", "the clerk": a by-name of a few words.
        if let first = tokens.first, first.key == "the", (2...4).contains(tokens.count), tokens.dropFirst().allSatisfy(\.joined) { return words(tokens[...]) }
        return nil
    }

    /// The cast as the text is searched for it, and with somebody the list doesn't have.
    static func cast(_ who: PublicationWho?, adding name: String? = nil) -> [NamedPerson] {
        let known = (who?.items ?? []).map { NamedPerson(name: $0.name, aliases: $0.aliases ?? [], kind: $0.kind) }
        guard let name else { return known }
        return known + [NamedPerson(name: name)]
    }

    static func question(_ card: PersonCard) -> String {
        card.isNew ? WhoLogic.question(card.name) : "What do I know about \(card.name) so far?"
    }
}
