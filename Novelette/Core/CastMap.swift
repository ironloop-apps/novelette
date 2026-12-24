import Foundation

// The Cast Map: everyone who matters so far on one map, families and allies together. Pure
// Foundation: who is on it, where each name goes, and how the lines run around the names.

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
    /// In `RelationKind.sortOrder`; the first gives the line its colour.
    var kinds: [RelationKind]
}

struct Cast: Hashable {
    /// Most important first.
    var people: [CastPerson]
    /// Indices into `people`.
    var ties: [CastTie]
}

enum CastMapLogic {
    /// Fewer than this and a person's own Connections page already says it all.
    static let fewestPeople = 5
    static let fewestTies = 4

    /// How many names the map starts with, and how many each Show More adds.
    static func firstCount(wide: Bool) -> Int { wide ? 28 : 14 }
    static func step(wide: Bool) -> Int { wide ? 20 : 12 }

    private static func key(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// People and groups with at least one tie. Places and things stay off the map; Who's Who
    /// has them.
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
        var kinds: [Pair: Set<RelationKind>] = [:]
        var display: [String: String] = [:]
        var since: [String: Int] = [:]
        for edge in relations.edges ?? [] {
            let a = key(edge.a), b = key(edge.b)
            guard a != b, !a.isEmpty, !b.isEmpty, onMap(a), onMap(b) else { continue }
            kinds[a < b ? Pair(a: a, b: b) : Pair(a: b, b: a), default: []].insert(RelationKind(raw: edge.kind))
            for (k, name) in [(a, edge.a), (b, edge.b)] {
                if display[k] == nil { display[k] = nodes[k]?.name ?? name }
                since[k] = min(since[k] ?? .max, edge.since?.position ?? .max)
            }
        }
        var degree: [String: Int] = [:]
        for pair in kinds.keys { degree[pair.a, default: 0] += 1; degree[pair.b, default: 0] += 1 }
        var people = display.map { k, name -> CastPerson in
            CastPerson(name: name, description: known[k]?.description ?? nodes[k]?.description,
                       isGroup: known[k]?.kind?.lowercased() == "group",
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
        let ties = kinds.compactMap { pair, set -> CastTie? in
            guard let a = index[pair.a], let b = index[pair.b] else { return nil }
            return CastTie(a: min(a, b), b: max(a, b), kinds: set.sorted { $0.sortOrder < $1.sortOrder })
        }
        .sorted { ($0.a, $0.b) < ($1.a, $1.b) }
        return Cast(people: people, ties: ties)
    }

    static func worthAMap(_ cast: Cast) -> Bool { cast.people.count >= fewestPeople && cast.ties.count >= fewestTies }

    /// The `count` most important people who have a tie to somebody else shown, as a cast of
    /// its own: a name with no line on the map would only puzzle.
    static func shown(_ cast: Cast, count: Int) -> Cast {
        guard count < cast.people.count else { return cast }
        var picked = Set(0..<max(2, min(count, cast.people.count)))
        var next = picked.count
        while true {
            var tied: Set<Int> = []
            for tie in cast.ties where picked.contains(tie.a) && picked.contains(tie.b) { tied.insert(tie.a); tied.insert(tie.b) }
            let missing = count - tied.count
            guard missing > 0, next < cast.people.count else { picked = tied; break }
            let more = min(cast.people.count, next + missing)
            picked.formUnion(next..<more)
            next = more
        }
        let order = picked.sorted()
        // Someone who only found a tie among the last ones added may bring it over by a few.
        let place = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        return Cast(people: order.map { cast.people[$0] }, ties: cast.ties.compactMap { tie in
            guard let a = place[tie.a], let b = place[tie.b] else { return nil }
            return CastTie(a: a, b: b, kinds: tie.kinds)
        })
    }

    /// The cast as it stood after each section that brought a new tie, by ties alone: what an
    /// earlier place in the book had is always the beginning of what a later one has.
    static func story(relations: PublicationRelations?, who: PublicationWho?, limit: Int = 40) -> [Cast] {
        guard let relations else { return [] }
        var plain = who
        plain?.items = who?.items?.map { var item = $0; item.mentions = nil; return item }
        let ends = Set((relations.edges ?? []).compactMap { $0.since?.position }).sorted()
        return ends.map { end in
            var then = relations
            then.edges = (relations.edges ?? []).filter { ($0.since?.position ?? .max) <= end }
            return shown(cast(relations: then, who: plain), count: limit)
        }
    }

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

/// Where everything on the Cast Map goes. The same cast always gives the same map, and since
/// people are placed in the order the book brings them in, reading on adds to it rather than
/// dealing it afresh.
enum CastMapLayout {
    typealias Point = ConnectionsGraphLayout.Point
    typealias Rect = ConnectionsGraphLayout.Rect
    typealias Size = ConnectionsGraphLayout.Size

    struct Placement: Hashable {
        var size: Size
        /// One per person, in the cast's order.
        var names: [Rect]
        /// One per tie: from name to name, around the others.
        var lines: [[Point]]
        /// People who belong together, two or more.
        var circles: [[Int]]
    }

    static let gap = 20.0
    /// Between a line and a name it passes.
    static let clearance = 4.0
    /// Where a line may bend round a name: a second one takes the outer way.
    private static let bendsAt = [7.0, 12.0]
    static let margin = 20.0

    // MARK: Who belongs together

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

    // MARK: Placing

    /// The shape to aim for. Fixed for each kind of screen, not measured, so that turning the
    /// iPad doesn't deal a different map.
    static func aspect(wide: Bool) -> Double { wide ? 1.05 : 0.68 }

    /// How far apart names like to be.
    private static let ideal = 135.0
    /// Names are wide and low: distances are measured where they are nearly square.
    private static let wide = 1.25

    /// The map of `cast`, starting from where the story so far put everyone: the book is
    /// played through once, section by section, so a later place in it continues the same map.
    /// `sizes`: each name's own size. `aspect`: the screen's width over its height.
    static func place(_ cast: Cast, sizes: [Size], aspect: Double, story: [Cast] = []) -> Placement {
        let n = cast.people.count
        guard n > 0, sizes.count == n else { return Placement(size: Size(width: 2 * margin, height: 2 * margin), names: [], lines: [], circles: []) }
        var board: [String: Point] = [:]
        for stage in story { settle(stage, circles: circles(stage), sizes: nil, aspect: aspect, board: &board, rounds: 30) }
        let circles = circles(cast)
        settle(cast, circles: circles, sizes: sizes, aspect: aspect, board: &board, rounds: story.isEmpty ? 200 : 60)
        var x = cast.people.map { board[$0.name]?.x ?? 0 }, y = cast.people.map { board[$0.name]?.y ?? 0 }
        // The lines need a way through between the names; if one is ever shut, spread them out.
        while true {
            if separate(&x, &y, sizes) {
                let names = rects(x, y, sizes)
                if let lines = route(cast.ties, names: names) { return finish(names: names, lines: lines, circles: circles) }
            }
            for p in 0..<n { x[p] *= 1.15; y[p] *= 1.15 }
        }
    }

    /// Lets the names find their places: everybody apart, ties and circles together, newcomers
    /// beside the people they know. With `sizes`, names also step off other people's lines.
    private static func settle(_ cast: Cast, circles: [[Int]], sizes: [Size]?, aspect: Double, board: inout [String: Point], rounds: Int) {
        let n = cast.people.count, k = ideal
        var circleOf = [Int](repeating: -1, count: n)
        for (i, circle) in circles.enumerated() { for p in circle { circleOf[p] = i } }
        var neighbours = [[(Int, Double)]](repeating: [], count: n)
        for tie in cast.ties {
            let w = pull(tie.kinds)
            neighbours[tie.a].append((tie.b, w)); neighbours[tie.b].append((tie.a, w))
        }
        // Towards the middle, more so along the screen's short side: the map takes its shape.
        let lean = min(max(aspect, 0.5), 1.8)
        let inX = 0.55 / lean, inY = 0.55 * lean
        var x = [Double](repeating: 0, count: n), y = x
        var isPresent = [Bool](repeating: false, count: n)
        var present: [Int] = []

        func relax(_ rounds: Int, from hot: Double, to cold: Double, lines: Bool = false) {
            guard present.count > 1 else { return }
            for round in 0..<rounds {
                let limit = hot + (cold - hot) * Double(round) / Double(max(1, rounds - 1))
                var fx = [Double](repeating: 0, count: n), fy = fx
                for (i, a) in present.enumerated() {
                    for b in present[(i + 1)...] {
                        var dx = (x[a] - x[b]) / wide, dy = y[a] - y[b]
                        var d = (dx * dx + dy * dy).squareRoot()
                        if d < 0.01 { dx = 0.7; dy = 0.7; d = 1 }
                        let apart = circleOf[a] >= 0 && circleOf[a] == circleOf[b] ? 0.8 : 1.15
                        // Only neighbours push: far ends of the map needn't drive each other further off.
                        guard d < 2.2 * k else { continue }
                        let push = min(k * k * apart * (1 / d - 1 / (2.2 * k)) * 1.5, 6 * k)
                        fx[a] += dx / d * push; fy[a] += dy / d * push
                        fx[b] -= dx / d * push; fy[b] -= dy / d * push
                    }
                }
                for a in present {
                    for (b, w) in neighbours[a] where a < b && isPresent[b] {
                        let dx = (x[a] - x[b]) / wide, dy = y[a] - y[b]
                        let d = (dx * dx + dy * dy).squareRoot()
                        fx[a] -= dx * d / k * w; fy[a] -= dy * d / k * w
                        fx[b] += dx * d / k * w; fy[b] += dy * d / k * w
                    }
                }
                for circle in circles {
                    let here = circle.filter { isPresent[$0] }
                    guard here.count > 1 else { continue }
                    let cx = here.reduce(0) { $0 + x[$1] } / Double(here.count), cy = here.reduce(0) { $0 + y[$1] } / Double(here.count)
                    for p in here { fx[p] += (cx - x[p]) * 0.5; fy[p] += (cy - y[p]) * 0.5 }
                }
                if lines, let sizes {
                    for tie in cast.ties {
                        for p in present where p != tie.a && p != tie.b {
                            let (qx, qy) = nearest(x[p], y[p], x[tie.a], y[tie.a], x[tie.b], y[tie.b])
                            var dx = x[p] - qx, dy = y[p] - qy
                            var d = (dx * dx + dy * dy).squareRoot()
                            guard abs(dx) < sizes[p].width / 2 + 8, abs(dy) < sizes[p].height / 2 + 8 else { continue }
                            if d < 0.5 { dx = y[tie.a] - y[tie.b]; dy = x[tie.b] - x[tie.a]; d = max(1, (dx * dx + dy * dy).squareRoot()) }
                            fx[p] += dx / d * k * 1.2; fy[p] += dy / d * k * 1.2
                        }
                    }
                }
                for p in present {
                    fx[p] -= x[p] * inX; fy[p] -= y[p] * inY
                    let f = (fx[p] * fx[p] + fy[p] * fy[p]).squareRoot()
                    guard f > 0.001 else { continue }
                    let step = min(f * 0.1, limit)
                    x[p] += fx[p] / f * step
                    y[p] += fy[p] / f * step
                }
            }
        }

        let order = (0..<n).sorted {
            let (a, b) = (cast.people[$0], cast.people[$1])
            return a.firstPosition != b.firstPosition ? a.firstPosition < b.firstPosition : a.name < b.name
        }
        let fresh = order.filter { board[cast.people[$0].name] == nil }
        for p in order {
            guard let spot = board[cast.people[p].name] else { continue }
            x[p] = spot.x; y[p] = spot.y
            present.append(p); isPresent[p] = true
        }
        let settled = present.count
        for p in fresh {
            let angle = Double(hash(cast.people[p].name) % 3600) / 3600 * 2 * .pi
            let friends = neighbours[p].filter { isPresent[$0.0] }
            let total = friends.reduce(0) { $0 + $1.1 }
            if total > 0 {
                x[p] = friends.reduce(0) { $0 + x[$1.0] * $1.1 } / total + cos(angle) * k * 0.8
                y[p] = friends.reduce(0) { $0 + y[$1.0] * $1.1 } / total + sin(angle) * k * 0.8
            } else if !present.isEmpty {
                let reach = k * (Double(present.count).squareRoot() * 0.6 + 0.5)
                x[p] = cos(angle) * reach * lean.squareRoot()
                y[p] = sin(angle) * reach / lean.squareRoot()
            }
            present.append(p); isPresent[p] = true
            if settled < 3 { relax(12, from: k * 0.25, to: k * 0.08) }
        }
        relax(rounds, from: k * (settled < 3 ? 0.22 : 0.1), to: k * 0.02)
        if sizes != nil { relax(80, from: k * 0.1, to: k * 0.02, lines: true) }
        for p in 0..<n { board[cast.people[p].name] = Point(x: x[p], y: y[p]) }
    }

    private static func rects(_ x: [Double], _ y: [Double], _ sizes: [Size]) -> [Rect] {
        sizes.indices.map { Rect(x: x[$0] - sizes[$0].width / 2, y: y[$0] - sizes[$0].height / 2, width: sizes[$0].width, height: sizes[$0].height) }
    }

    private static func finish(names: [Rect], lines: [[Point]], circles: [[Int]]) -> Placement {
        let points = lines.flatMap { $0 }
        let left = min(names.map(\.minX).min() ?? 0, points.map(\.x).min() ?? .infinity) - margin
        let top = min(names.map(\.minY).min() ?? 0, points.map(\.y).min() ?? .infinity) - margin
        let right = max(names.map(\.maxX).max() ?? 0, points.map(\.x).max() ?? -.infinity) + margin
        let bottom = max(names.map(\.maxY).max() ?? 0, points.map(\.y).max() ?? -.infinity) + margin
        return Placement(size: Size(width: right - left, height: bottom - top),
                         names: names.map { Rect(x: $0.x - left, y: $0.y - top, width: $0.width, height: $0.height) },
                         lines: lines.map { $0.map { Point(x: $0.x - left, y: $0.y - top) } }, circles: circles)
    }

    /// The same for the same name on every device and launch, unlike Swift's own hashes.
    private static func hash(_ text: String) -> UInt64 {
        text.utf8.reduce(14_695_981_039_346_656_037) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
    }

    private static func nearest(_ px: Double, _ py: Double, _ ax: Double, _ ay: Double, _ bx: Double, _ by: Double) -> (Double, Double) {
        let dx = bx - ax, dy = by - ay
        let length = dx * dx + dy * dy
        guard length > 0 else { return (ax, ay) }
        let t = min(max(((px - ax) * dx + (py - ay) * dy) / length, 0), 1)
        return (ax + t * dx, ay + t * dy)
    }

    /// Pushes names apart until every pair has the gap between them; false if it gave up.
    private static func separate(_ x: inout [Double], _ y: inout [Double], _ sizes: [Size]) -> Bool {
        let n = x.count
        for round in 0..<600 {
            var clash = false
            for i in 0..<n {
                for j in (i + 1)..<max(n, i + 1) {
                    let needX = (sizes[i].width + sizes[j].width) / 2 + gap, needY = (sizes[i].height + sizes[j].height) / 2 + gap
                    let dx = x[j] - x[i], dy = y[j] - y[i]
                    let overX = needX - abs(dx), overY = needY - abs(dy)
                    guard overX > 0.001, overY > 0.001 else { continue }
                    clash = true
                    if overY <= overX {
                        let push = (overY / 2 + 0.01) * (dy < 0 ? -1 : 1)
                        y[i] -= push; y[j] += push
                    } else {
                        let push = (overX / 2 + 0.01) * (dx < 0 ? -1 : 1)
                        x[i] -= push; x[j] += push
                    }
                }
            }
            if !clash { return true }
            // Boxed in on all sides: loosen the whole map.
            if round % 60 == 59 { for i in 0..<n { x[i] *= 1.08; y[i] *= 1.08 } }
        }
        return false
    }

    // MARK: Lines

    /// Straight where nothing is in the way, otherwise the shortest way round the names in
    /// between; nil if some line has no way through.
    static func route(_ ties: [CastTie], names: [Rect]) -> [[Point]]? {
        let walls = names.map { grown($0, by: clearance) }
        var bends: [(point: Point, used: Int)] = []
        for (i, name) in names.enumerated() {
            for reach in bendsAt {
                for p in corners(grown(name, by: reach)) where !walls.enumerated().contains(where: { $0.offset != i && inside(p, $0.element) }) {
                    bends.append((p, 0))
                }
            }
        }
        var out: [[Point]] = []
        for tie in ties {
            let from = Point(x: names[tie.a].midX, y: names[tie.a].midY), to = Point(x: names[tie.b].midX, y: names[tie.b].midY)
            func clear(_ p: Point, _ q: Point, leaving: Bool, arriving: Bool) -> Bool {
                for (i, wall) in walls.enumerated() where crosses(p, q, wall) {
                    if (leaving && i == tie.a) || (arriving && i == tie.b) { continue }
                    return false
                }
                return true
            }
            if clear(from, to, leaving: true, arriving: true) { out.append([from, to]); continue }

            // The shortest path over the names' corners.
            struct Stop { var point: Point; var cost: Double; var via: Int; var done: Bool }
            var stops: [Stop] = [Stop(point: from, cost: 0, via: -1, done: false), Stop(point: to, cost: .infinity, via: -1, done: false)]
            stops += bends.map { Stop(point: $0.point, cost: .infinity, via: -1, done: false) }
            var arrived = false
            while true {
                var here = -1, least = Double.infinity
                for (i, stop) in stops.enumerated() where !stop.done && stop.cost < .infinity {
                    let guess = stop.cost + distance(stop.point, to)
                    if guess < least { least = guess; here = i }
                }
                guard here >= 0 else { break }
                if here == 1 { arrived = true; break }
                stops[here].done = true
                let p = stops[here].point, cost = stops[here].cost
                for next in stops.indices where !stops[next].done && next != 0 {
                    // Each bend costs a little: a plain line reads better than a short crooked one.
                    // Where another line already bends costs more, or the two would look like one.
                    let total = cost + distance(p, stops[next].point) + 12 + (next > 1 && bends[next - 2].used > 0 ? 40 : 0)
                    guard total < stops[next].cost, clear(p, stops[next].point, leaving: here == 0, arriving: next == 1) else { continue }
                    stops[next].cost = total
                    stops[next].via = here
                }
            }
            guard arrived else { return nil }
            var path = [to], at = stops[1].via
            while at >= 0 {
                path.append(stops[at].point)
                if at > 1 { bends[at - 2].used += 1 }
                at = stops[at].via
            }
            out.append(path.reversed())
        }
        return out
    }

    private static func grown(_ r: Rect, by d: Double) -> Rect { Rect(x: r.x - d, y: r.y - d, width: r.width + 2 * d, height: r.height + 2 * d) }
    private static func corners(_ r: Rect) -> [Point] {
        [Point(x: r.minX, y: r.minY), Point(x: r.maxX, y: r.minY), Point(x: r.maxX, y: r.maxY), Point(x: r.minX, y: r.maxY)]
    }
    private static func inside(_ p: Point, _ r: Rect) -> Bool { p.x > r.minX && p.x < r.maxX && p.y > r.minY && p.y < r.maxY }
    private static func distance(_ a: Point, _ b: Point) -> Double { ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot() }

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
