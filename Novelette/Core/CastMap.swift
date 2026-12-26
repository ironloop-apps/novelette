import Foundation

// The Cast Map: everyone who matters so far on one map, families and allies together. Pure
// Foundation: who is on it, and who belongs together. Where they stand: WholeMap.swift for all of
// them, PeopleMap.swift for one person's.

struct CastPerson: Hashable, Identifiable {
    var name: String
    var description: String?
    /// A crew, a household, an army: drawn a little differently from one person.
    var isGroup: Bool
    var firstPosition: Int
    var mentions: Int
    /// How many others they are tied to.
    var ties: Int

    var id: String { name }
}

/// One line on the map: everything between two people, whichever way round it was told.
struct CastTie: Hashable {
    var a: Int
    var b: Int
    /// How they stand now first, which gives the line its colour; the others in `sortOrder`.
    var kinds: [RelationKind]
}

struct Cast: Hashable {
    /// Most important first.
    var people: [CastPerson]
    /// Indices into `people`.
    var ties: [CastTie]
}

enum CastMapLogic {
    private static func key(_ name: String) -> String { TieLogic.key(name) }

    /// People and groups with at least one tie. Places and things stay off the map; People
    /// has them on its other side.
    static func cast(relations: PublicationRelations?, who: PublicationWho?) -> Cast {
        guard let relations else { return Cast(people: [], ties: []) }
        var known: [String: PublicationWho.Item] = [:]
        for item in who?.items ?? [] {
            for name in (item.aliases ?? []) where known[key(name)] == nil { known[key(name)] = item }
        }
        // A name of one's own wins over the same name as somebody's alias.
        for item in (who?.items ?? []).reversed() { known[key(item.name)] = item }
        var nodes: [String: PublicationRelations.Node] = [:]
        for node in relations.nodes ?? [] where nodes[key(node.name)] == nil { nodes[key(node.name)] = node }

        func onMap(_ k: String) -> Bool {
            guard let kind = known[k]?.kind?.lowercased() else { return true }
            return kind == "person" || kind == "group"
        }
        struct Pair: Hashable { var a: String; var b: String }
        var told: [Pair: [PublicationRelations.Edge]] = [:]
        var display: [String: String] = [:]
        var since: [String: Int] = [:]
        for edge in relations.edges ?? [] {
            let a = key(edge.a), b = key(edge.b)
            guard a != b, !a.isEmpty, !b.isEmpty, onMap(a), onMap(b) else { continue }
            told[a < b ? Pair(a: a, b: b) : Pair(a: b, b: a), default: []].append(edge)
            for (k, name) in [(a, edge.a), (b, edge.b)] {
                if display[k] == nil { display[k] = nodes[k]?.name ?? name }
                since[k] = min(since[k] ?? .max, edge.since?.position ?? .max)
            }
        }
        var degree: [String: Int] = [:]
        for pair in told.keys { degree[pair.a, default: 0] += 1; degree[pair.b, default: 0] += 1 }
        var people = display.map { k, name -> CastPerson in
            CastPerson(name: name, description: known[k]?.description ?? nodes[k]?.description,
                       isGroup: (known[k]?.kind ?? nodes[k]?.kind)?.lowercased() == "group",
                       firstPosition: (nodes[k]?.firstAppearance ?? known[k]?.firstAppearance)?.position ?? since[k] ?? .max,
                       mentions: known[k]?.mentions ?? 0, ties: degree[k] ?? 0)
        }
        let mostTies = Double(max(1, people.map(\.ties).max() ?? 1)), mostMentions = Double(max(1, people.map(\.mentions).max() ?? 1))
        func weight(_ p: CastPerson) -> Double {
            (Double(p.ties) / mostTies + Double(p.mentions) / mostMentions) * (p.isGroup ? 0.7 : 1)
        }
        people.sort {
            let (x, y) = (weight($0), weight($1))
            return x != y ? x > y : key($0.name) < key($1.name)
        }
        let index = Dictionary(uniqueKeysWithValues: people.enumerated().map { (key($1.name), $0) })
        let ties = told.compactMap { pair, edges -> CastTie? in
            guard let a = index[pair.a], let b = index[pair.b] else { return nil }
            return CastTie(a: min(a, b), b: max(a, b), kinds: TieLogic.kinds(edges))
        }
        .sorted { ($0.a, $0.b) < ($1.a, $1.b) }
        return Cast(people: people, ties: ties)
    }

    /// Two people who are something to each other are already worth a look.
    static func worthAMap(_ cast: Cast) -> Bool { !cast.ties.isEmpty }

    /// Every kind of tie on the map, for its legend.
    static func legend(_ cast: Cast) -> [RelationKind] {
        Array(Set(cast.ties.flatMap(\.kinds))).sorted { $0.sortOrder < $1.sortOrder }
    }

    /// The kind a line is drawn as with only `picked` kinds showing (none picked: all); nil hides it.
    static func drawn(_ tie: CastTie, picked: Set<RelationKind>) -> RelationKind? {
        picked.isEmpty ? tie.kinds.first : tie.kinds.first { picked.contains($0) }
    }

    /// A name over one, two or three lines, as even as its words allow.
    static func nameLines(_ name: String) -> [String] {
        let short = name.count > 60 ? name.prefix(58).trimmingCharacters(in: .whitespaces) + "…" : name
        let words = short.split(separator: " ").map(String.init)
        let count = min(words.count, short.count <= 13 ? 1 : short.count <= 34 ? 2 : 3)
        guard count > 1 else { return [short] }
        func split(_ words: ArraySlice<String>, _ count: Int) -> [String] {
            guard count > 1, words.count > 1 else { return [words.joined(separator: " ")] }
            var best: [String] = []
            for cut in (words.startIndex + 1)..<words.endIndex {
                let lines = [words[words.startIndex..<cut].joined(separator: " ")] + split(words[cut...], count - 1)
                if best.isEmpty || (lines.map(\.count).max() ?? 0) < (best.map(\.count).max() ?? 0) { best = lines }
            }
            return best
        }
        return split(words[...], count)
    }

    /// "Family 3 · Allies 2": under a person's name in the map's card and list.
    static func summary(of person: Int, in cast: Cast) -> String {
        var counts: [RelationKind: Int] = [:]
        for tie in cast.ties where tie.a == person || tie.b == person { for kind in tie.kinds { counts[kind, default: 0] += 1 } }
        return counts.keys.sorted { $0.sortOrder < $1.sortOrder }.map { "\($0.sectionTitle) \(counts[$0] ?? 0)" }.joined(separator: " · ")
    }
}

/// Who belongs together, by the ties alone, and what runs through what.
enum CastMapLayout {
    typealias Point = MapShape.Point
    typealias Rect = MapShape.Rect

    /// How strongly a tie pulls two people together.
    static func pull(_ kinds: [RelationKind]) -> Double {
        kinds.map { kind -> Double in
            switch kind {
            case .family: return 1.6
            case .romance: return 1.6
            case .ally: return 1.1
            case .mentor: return 1.0
            case .worksFor: return 0.9
            case .other: return 0.45
            case .rival: return 0.3
            case .enemy: return 0.22
            }
        }.max() ?? 0.45
    }

    /// Families and allied groups: people joined, two groups at a time, as long as it leaves
    /// more of the friendly ties inside groups than chance would.
    static func circles(_ cast: Cast) -> [[Int]] {
        let n = cast.people.count
        var weight = [[Double]](repeating: [Double](repeating: 0, count: n), count: n)
        var total = 0.0
        for tie in cast.ties {
            let friendly = tie.kinds.filter { $0 != .enemy && $0 != .rival && $0 != .other }
            guard !friendly.isEmpty else { continue }
            let w = pull(friendly)
            weight[tie.a][tie.b] += w; weight[tie.b][tie.a] += w; total += w
        }
        guard total > 0 else { return [] }
        var groups = (0..<n).map { [$0] }
        var share = weight.map { $0.reduce(0, +) / (2 * total) }
        var between = weight.map { $0.map { $0 / (2 * total) } }
        while true {
            var best = (gain: 1e-9, i: -1, j: -1)
            for i in groups.indices {
                for j in groups.indices where j > i && between[i][j] > 0 {
                    let gain = 2 * (between[i][j] - share[i] * share[j])
                    if gain > best.gain { best = (gain, i, j) }
                }
            }
            guard best.i >= 0 else { break }
            groups[best.i] += groups[best.j]
            share[best.i] += share[best.j]
            for k in groups.indices { between[best.i][k] += between[best.j][k]; between[k][best.i] = between[best.i][k] }
            groups.remove(at: best.j); share.remove(at: best.j); between.remove(at: best.j)
            for k in between.indices { between[k].remove(at: best.j) }
        }
        return groups.filter { $0.count > 1 }.map { $0.sorted() }
    }

    /// Whether the line from p to q goes through the rectangle.
    static func crosses(_ p: Point, _ q: Point, _ r: Rect) -> Bool {
        if max(p.x, q.x) <= r.minX || min(p.x, q.x) >= r.maxX || max(p.y, q.y) <= r.minY || min(p.y, q.y) >= r.maxY { return false }
        var from = 0.0, to = 1.0
        for (start, delta, low, high) in [(p.x, q.x - p.x, r.minX, r.maxX), (p.y, q.y - p.y, r.minY, r.maxY)] {
            if abs(delta) < 1e-9 {
                if start <= low || start >= high { return false }
            } else {
                let a = (low - start) / delta, b = (high - start) / delta
                from = max(from, min(a, b)); to = min(to, max(a, b))
                if from >= to { return false }
            }
        }
        return true
    }
}
