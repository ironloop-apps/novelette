import Foundation

// The Cast Map with one person in the middle: who that is, who stands around them, which of those
// belong together and what their group is called, and where everything goes. Foundation-only, so
// the rules are unit tested in NoveletteTests/Portable.

// MARK: Groups

/// People who belong together, by the name a reader would give them.
struct PeopleGroup: Hashable, Sendable {
    var name: String
    /// Indices into the cast, the most important first.
    var members: [Int]
}

enum PeopleGroups {
    /// Made from the whole cast, so a group keeps its colour whoever is on the screen. Everybody is
    /// in one group at most, and nobody shares one with an enemy.
    static func make(_ cast: Cast) -> [PeopleGroup] {
        var found: [PeopleGroup] = [], taken: Set<Int> = []
        func add(_ name: String, _ members: [Int], keep: Int? = nil) {
            let members = peaceful(members.sorted(), cast, keep: keep)
            guard members.count > 1 else { return }
            // Two families of one surname, with nothing between them: each by its head.
            let name = found.contains { $0.name == name } ? "\(name) (\(callName(cast.people[members[0]].name)))" : name
            found.append(PeopleGroup(name: name, members: members))
            taken.formUnion(members)
        }

        // Families: one surname, joined by family ties or a marriage.
        var bySurname: [String: (shown: String, people: [Int])] = [:]
        for (i, person) in cast.people.enumerated() where !person.isGroup {
            guard let surname = surname(person.name) else { continue }
            bySurname[TieLogic.key(surname), default: (surname, [])].people.append(i)
        }
        for entry in bySurname.values.sorted(by: { ($0.people.first ?? 0) < ($1.people.first ?? 0) }) where entry.people.count > 1 {
            for part in joined(entry.people, cast.ties.filter { $0.kinds.contains(.family) || $0.kinds.contains(.romance) }) { add(plural(entry.shown), part) }
        }

        // A crew, a guild: whoever is tied to it, each to the one with the most people.
        let groups = cast.people.indices.filter { cast.people[$0].isGroup }
        var circleOf: [Int: [Int]] = [:]
        for g in groups { circleOf[g] = cast.ties.compactMap { tie in friendly(tie) ? (tie.a == g ? tie.b : tie.b == g ? tie.a : nil) : nil }.filter { !cast.people[$0].isGroup } }
        for g in groups.sorted(by: { ((circleOf[$0] ?? []).count, -$0) > ((circleOf[$1] ?? []).count, -$1) }) {
            let people = (circleOf[g] ?? []).filter { !taken.contains($0) }
            if people.count > 1 { add(cast.people[g].name, people + [g], keep: g) }
        }

        // The rest, where three or more keep to each other.
        let rest = cast.people.indices.filter { !taken.contains($0) }
        let place = Dictionary(uniqueKeysWithValues: rest.enumerated().map { ($1, $0) })
        let small = Cast(people: rest.map { cast.people[$0] }, ties: cast.ties.compactMap { tie in
            guard friendly(tie), let a = place[tie.a], let b = place[tie.b] else { return nil }
            return CastTie(a: a, b: b, kinds: tie.kinds)
        })
        let parts = joined(Array(small.people.indices), small.ties)
        // A handful who all hang together are one; a larger lot falls into its circles.
        let circles = parts.contains { $0.count > 8 } ? CastMapLayout.circles(small) : parts
        for circle in circles where circle.count > 2 {
            let members = circle.map { rest[$0] }
            func ties(_ p: Int) -> Int { small.ties.filter { rest[$0.a] == p || rest[$0.b] == p }.count }
            guard let hub = members.max(by: { (ties($0), -$0) < (ties($1), -$1) }) else { continue }
            add("Around " + callName(cast.people[hub].name), members, keep: hub)
        }
        return found.sorted { ($0.members.first ?? 0) < ($1.members.first ?? 0) }
    }

    /// Which group each person is in.
    static func index(_ groups: [PeopleGroup], count: Int) -> [Int?] {
        var out = [Int?](repeating: nil, count: count)
        for (g, group) in groups.enumerated() { for p in group.members where p < count { out[p] = g } }
        return out
    }

    private static func friendly(_ tie: CastTie) -> Bool { tie.kinds.first != .enemy && tie.kinds.first != .rival }

    /// Leaves out whoever is at odds with somebody more important in the group.
    private static func peaceful(_ members: [Int], _ cast: Cast, keep: Int?) -> [Int] {
        var kept = members
        for tie in cast.ties where !friendly(tie) && kept.contains(tie.a) && kept.contains(tie.b) {
            kept.removeAll { $0 == (tie.b == keep ? tie.a : tie.b) }
        }
        return kept
    }

    /// The people joined to each other by these ties, part by part.
    private static func joined(_ people: [Int], _ ties: [CastTie]) -> [[Int]] {
        var left = Set(people), parts: [[Int]] = []
        for start in people where left.contains(start) {
            var part = [start], next = 0
            left.remove(start)
            while next < part.count {
                let here = part[next]
                next += 1
                for tie in ties where tie.a == here || tie.b == here {
                    let other = tie.a == here ? tie.b : tie.a
                    if left.remove(other) != nil { part.append(other) }
                }
            }
            parts.append(part)
        }
        return parts
    }

    private static func core(_ name: String) -> (words: [NameToken], bytes: [UInt8]) {
        let bytes = Array(name.utf8)
        let words = NameToken.tokens(bytes).prefix { $0.capital || WhoLogic.titles.contains($0.key) }
        return (words.filter { !WhoLogic.titles.contains($0.key) && !NameIndex.openers.contains($0.key) && $0.key.count > 1 }, bytes)
    }

    /// "Halloway" of "Old Bram Halloway"; nil for "Wren", "The clerk", "Nils the ropemaker". A title
    /// makes a surname of one name: "Mr. Sallow".
    static func surname(_ name: String) -> String? {
        let (words, bytes) = core(name)
        guard let last = words.last else { return nil }
        let first = NameToken.tokens(bytes).first
        let titled = first.map { WhoLogic.titles.contains($0.key) && !WhoLogic.articles.contains($0.key) } ?? false
        return words.count > 1 || titled ? String(decoding: bytes[last.start..<last.end], as: UTF8.self) : nil
    }

    /// What somebody is called for short: "Wren", "the clerk".
    static func callName(_ name: String) -> String {
        if name.hasPrefix("The ") { return "the" + String(name.dropFirst(3)) }
        let (words, bytes) = core(name)
        guard let first = words.first else { return name }
        return String(decoding: bytes[first.start..<first.end], as: UTF8.self)
    }

    /// "The Halloways", "The Marshes".
    static func plural(_ surname: String) -> String {
        let hissing = ["s", "x", "z", "ch", "sh"].contains { surname.lowercased().hasSuffix($0) }
        return "The " + surname + (hissing ? "es" : "s")
    }
}

// MARK: One person

/// Somebody around the person in the middle.
struct MapSpoke: Hashable, Identifiable, Sendable {
    var person: Int
    var name: String
    var tie: PersonTie
    /// Named in the chapter being read.
    var here: Bool
    var group: Int?

    var id: String { name }
}

/// One person and the people they are something to.
struct PersonMap: Hashable, Sendable {
    var centre: Int
    /// Clockwise, a group's people side by side.
    var around: [MapSpoke] = []
    /// Who there was no room for, the nearest first.
    var more: [MapSpoke] = []
}

enum PersonMapLogic {
    static func limit(wide: Bool) -> Int { wide ? 12 : 8 }

    /// Who the map opens on: the one asked for, else whoever is named most on this page, else in
    /// this chapter, else the book's lead. A crew is only in the middle when it was asked for.
    static func centre(_ cast: Cast, asked: String?, here: PeopleHere) -> Int? {
        func find(_ name: String) -> Int? { cast.people.firstIndex { TieLogic.key($0.name) == TieLogic.key(name) } }
        if let asked, let i = find(asked) { return i }
        func most(_ counts: [String: Int]) -> Int? {
            counts.compactMap { name, n in find(name).map { (i: $0, n: n) } }.filter { !cast.people[$0.i].isGroup }
                .max { ($0.n, -$0.i) < ($1.n, -$1.i) }?.i
        }
        return most(here.pageCounts) ?? most(here.chapter) ?? cast.people.firstIndex { !$0.isGroup } ?? (cast.people.isEmpty ? nil : 0)
    }

    /// Everybody tied to the one in the middle: this chapter's people first, then the most named.
    static func ranked(_ centre: Int, cast: Cast, relations: PublicationRelations, here: PeopleHere, groups: [Int?], upto: Int = .max) -> [MapSpoke] {
        guard cast.people.indices.contains(centre) else { return [] }
        let index = Dictionary(cast.people.enumerated().map { (TieLogic.key($1.name), $0) }, uniquingKeysWith: { a, _ in a })
        let chapter = Set(here.chapter.keys.map(TieLogic.key))
        return TieLogic.ties(of: cast.people[centre].name, in: relations, upto: upto).compactMap { tie -> MapSpoke? in
            guard let i = index[TieLogic.key(tie.other)], i != centre else { return nil }
            return MapSpoke(person: i, name: cast.people[i].name, tie: tie, here: chapter.contains(TieLogic.key(tie.other)), group: groups[i])
        }
        .sorted { x, y in
            if x.here != y.here { return x.here }
            let (a, b) = (cast.people[x.person].mentions, cast.people[y.person].mentions)
            return a != b ? a > b : x.person < y.person
        }
    }

    /// The first `count` of them in a ring, and the rest. One left over takes the place its own
    /// "+1 more" would have had.
    static func ring(_ ranked: [MapSpoke], centre: Int, count: Int) -> PersonMap {
        let count = ranked.count == count + 1 ? ranked.count : min(count, ranked.count)
        let shown = Array(ranked.prefix(count))
        // Each group where its first member stands in the ranking.
        var order: [MapSpoke] = [], placed: Set<Int> = []
        for spoke in shown where !placed.contains(spoke.person) {
            let together = spoke.group == nil ? [spoke] : shown.filter { $0.group == spoke.group }
            order += together
            placed.formUnion(together.map(\.person))
        }
        return PersonMap(centre: centre, around: order, more: Array(ranked.dropFirst(count)))
    }

    /// Ties among the people around, as pairs of places in the ring.
    static func across(_ map: PersonMap, cast: Cast) -> [(Int, Int)] {
        let place = Dictionary(map.around.enumerated().map { ($1.person, $0) }, uniquingKeysWith: { a, _ in a })
        return cast.ties.compactMap { tie in
            guard let a = place[tie.a], let b = place[tie.b] else { return nil }
            return (min(a, b), max(a, b))
        }
    }

    /// The groups with two or more of their people on the map: which, and where in the ring. Only
    /// these have a name and a colour there; a colour of one person says nothing.
    static func groupsAround(_ map: PersonMap, groups: [Int?]) -> [(group: Int, places: [Int])] {
        var found: [(group: Int, places: [Int])] = []
        for (i, spoke) in map.around.enumerated() {
            guard let g = spoke.group else { continue }
            if let at = found.firstIndex(where: { $0.group == g }) { found[at].places.append(i) } else { found.append((g, [i])) }
        }
        let own = groups.indices.contains(map.centre) ? groups[map.centre] : nil
        return found.filter { $0.places.count > 1 || $0.group == own }
    }

    /// The way here: going on adds a step, going back to somebody on it cuts it there.
    static func trail(_ trail: [String], to name: String) -> [String] {
        if let at = trail.firstIndex(of: name) { return Array(trail[...at]) }
        return Array((trail + [name]).suffix(12))
    }
}

/// Where the names, the words on the lines and the groups' names go, for one person in the middle.
/// Nothing lies on anything else, whatever the screen and the text size.
enum RingLayout {
    typealias Point = MapShape.Point
    typealias Size = MapShape.Size
    typealias Rect = MapShape.Rect

    struct Placement: Hashable, Sendable {
        var centre: Rect
        var nodes: [Rect]
        var more: Rect?
        /// The words on each line: which of the ones offered, and where. nil where none had room.
        var words: [Word?]
        /// Above or below one of its people; nil where it had no room.
        var groups: [Rect?]
    }

    struct Word: Hashable, Sendable {
        var choice: Int
        var rect: Rect
    }

    static let margin = 8.0
    private static let gap = 8.0
    private static let phases = 20

    /// `words`: for each line, what may be written on it, the best first; empty for a line without
    /// words. nil when the names don't fit.
    static func place(centre: Size, nodes: [Size], more: Size? = nil, words: [[Size]], groups: [(places: [Int], name: Size)] = [], in area: Size) -> (placement: Placement, cost: Int)? {
        let all = nodes + (more.map { [$0] } ?? [])
        let middle = Rect(centre: Point(x: area.width / 2, y: area.height / 2), size: centre)
        guard !all.isEmpty else { return (Placement(centre: middle, nodes: [], more: nil, words: [], groups: groups.map { _ in nil }), 0) }
        let widest = all.map(\.width).max() ?? 0, tallest = all.map(\.height).max() ?? 0
        // On a narrow screen nobody stands straight beside the middle: no words would fit between.
        let longest = words.compactMap { $0.first?.width }.max() ?? 0
        let beside = (area.width - centre.width) / 2 - widest - margin
        let band = beside < longest + 12 ? (centre.height + tallest) / 2 + 24 : 0
        let path = ring(rx: (area.width - widest) / 2 - margin, ry: (area.height - tallest) / 2 - margin, centre: Point(x: middle.midX, y: middle.midY), without: band)
        guard let path else { return nil }
        var best: (placement: Placement, cost: Int)?
        for phase in 0..<phases {
            var rects = all.indices.map { i in
                inside(Rect(centre: path((Double(i) + Double(phase) / Double(phases)) / Double(all.count)), size: all[i]), area)
            }
            guard apart(&rects, from: middle, in: area) else { continue }
            var cost = 0
            var taken = rects + [middle]
            // The shortest lines have the least room, so they choose first.
            var written = [Word?](repeating: nil, count: nodes.count)
            let order = nodes.indices.sorted { length(middle, rects[$0]) < length(middle, rects[$1]) }
            let lines = nodes.indices.map { visible(middle, rects[$0]) }
            for i in order where i < words.count && !words[i].isEmpty {
                let others = lines.indices.filter { $0 != i }.map { lines[$0] }
                if let word = word(words[i], on: lines[i], avoiding: taken, lines: others, in: area) {
                    written[i] = word
                    taken.append(word.rect)
                    // Shorter words, or ones that hide a bit of another line, are second best.
                    cost += word.choice * 3 + (others.contains { CastMapLayout.crosses($0.from, $0.to, word.rect) } ? 1 : 0)
                } else { cost += 20 }
            }
            let names = groups.map { group -> Rect? in
                let people = group.places.map { rects[$0] }
                let spot = name(group.name, beside: people, avoiding: taken, lines: lines, in: area) ?? name(group.name, beside: people, avoiding: taken, lines: [], in: area)
                if let spot { taken.append(spot) } else { cost += 4 }
                return spot
            }
            if cost < best?.cost ?? .max {
                best = (Placement(centre: middle, nodes: Array(rects.prefix(nodes.count)), more: more == nil ? nil : rects.last, words: written, groups: names), cost)
                if cost == 0 { break }
            }
        }
        return best
    }

    /// As many as have room with their words, no more than `most`; `make` lays out that many. At
    /// very large text sizes only a few do, and the rest wait under "more".
    static func fitting<T>(most: Int, least: Int = 1, _ make: (Int) -> (T, cost: Int)?) -> (count: Int, made: T)? {
        var fallback: (count: Int, made: T, cost: Int)?
        for count in stride(from: max(most, least), through: least, by: -1) {
            guard let (made, cost) = make(count) else { continue }
            if cost < 20 { return (count, made) }
            // A line without its words is still better than few people.
            if cost < fallback?.cost ?? .max { fallback = (count, made, cost) }
        }
        return fallback.map { ($0.count, $0.made) }
    }

    /// Points evenly along a rounded frame, from the middle of its top, clockwise, by the share of
    /// the way round. An ellipse would crowd its narrow ends on a tall screen.
    /// `without`: how near the middle's height the way leaves out, on both sides.
    private static func ring(rx: Double, ry: Double, centre: Point, without band: Double) -> ((Double) -> Point)? {
        guard rx > 0, ry > 0 else { return nil }
        let band = band < ry * 0.8 ? band : 0
        let steps = 240
        var points: [Point] = [], lengths: [Double] = [0]
        for i in 0...steps {
            let t = Double(i) / Double(steps) * 2 * .pi - .pi / 2
            let (c, s) = (cos(t), sin(t))
            // Between an ellipse and a rectangle.
            let r = pow(pow(abs(c), 3) + pow(abs(s), 3), -1 / 3)
            points.append(Point(x: centre.x + rx * r * c, y: centre.y + ry * r * s))
            guard i > 0 else { continue }
            let leftOut = abs(points[i].y - centre.y) < band && abs(points[i - 1].y - centre.y) < band
            lengths.append(lengths[i - 1] + (leftOut ? 0 : distance(points[i - 1], points[i])))
        }
        let whole = lengths[steps]
        return { share in
            let wanted = (share - share.rounded(.down)) * whole
            let i = max(1, lengths.firstIndex { $0 >= wanted } ?? steps)
            let part = lengths[i] > lengths[i - 1] ? (wanted - lengths[i - 1]) / (lengths[i] - lengths[i - 1]) : 0
            let (a, b) = (points[i - 1], points[i])
            return Point(x: a.x + (b.x - a.x) * part, y: a.y + (b.y - a.y) * part)
        }
    }

    private static func distance(_ a: Point, _ b: Point) -> Double { ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot() }

    private static func inside(_ r: Rect, _ area: Size) -> Rect {
        var r = r
        r.x = min(max(r.x, margin), max(margin, area.width - margin - r.width))
        r.y = min(max(r.y, margin), max(margin, area.height - margin - r.height))
        return r
    }

    /// Pushes neighbours off each other and off the middle; false when there is no room for all.
    private static func apart(_ rects: inout [Rect], from middle: Rect, in area: Size) -> Bool {
        for _ in 0..<60 {
            var clash = false
            for i in rects.indices {
                for j in rects.indices where j > i && rects[i].intersects(rects[j], gap: gap - 0.01) {
                    clash = true
                    let (a, b) = (rects[i], rects[j])
                    let x = (a.width + b.width) / 2 + gap - abs(a.midX - b.midX), y = (a.height + b.height) / 2 + gap - abs(a.midY - b.midY)
                    if y <= x {
                        let push = (y / 2 + 0.1) * (b.midY < a.midY ? -1 : 1)
                        rects[i].y -= push; rects[j].y += push
                    } else {
                        let push = (x / 2 + 0.1) * (b.midX < a.midX ? -1 : 1)
                        rects[i].x -= push; rects[j].x += push
                    }
                }
                if rects[i].intersects(middle, gap: gap * 2) {
                    clash = true
                    let y = (rects[i].height + middle.height) / 2 + gap * 2 - abs(rects[i].midY - middle.midY)
                    rects[i].y += (y + 0.1) * (rects[i].midY < middle.midY ? -1 : 1)
                }
                rects[i] = inside(rects[i], area)
            }
            if !clash { return rects.allSatisfy { $0.maxX <= area.width && $0.maxY <= area.height } }
        }
        return false
    }

    /// The part of the line between two names that shows.
    static func visible(_ a: Rect, _ b: Rect) -> (from: Point, to: Point) {
        let p = Point(x: a.midX, y: a.midY), q = Point(x: b.midX, y: b.midY)
        func leave(_ r: Rect, _ from: Point, _ to: Point) -> Point {
            let dx = to.x - from.x, dy = to.y - from.y
            let t = min(dx == 0 ? 1 : r.width / 2 / abs(dx), dy == 0 ? 1 : r.height / 2 / abs(dy), 1)
            return Point(x: from.x + dx * t, y: from.y + dy * t)
        }
        return (leave(a, p, q), leave(b, q, p))
    }

    private static func length(_ a: Rect, _ b: Rect) -> Double { let line = visible(a, b); return distance(line.from, line.to) }

    /// Somewhere along the line where the words lie on nothing else: the middle, if that is free.
    private static func word(_ choices: [Size], on line: (from: Point, to: Point), avoiding taken: [Rect], lines: [(from: Point, to: Point)], in area: Size) -> Word? {
        for (choice, size) in choices.enumerated() {
            var second: Word?
            for share in [0.5, 0.42, 0.58, 0.34, 0.66, 0.26, 0.74, 0.18, 0.82] {
                let at = Point(x: line.from.x + (line.to.x - line.from.x) * share, y: line.from.y + (line.to.y - line.from.y) * share)
                let rect = Rect(centre: at, size: size)
                guard fits(rect, taken, area, gap: 1) else { continue }
                if !lines.contains(where: { CastMapLayout.crosses($0.from, $0.to, rect) }) { return Word(choice: choice, rect: rect) }
                if second == nil { second = Word(choice: choice, rect: rect) }
            }
            if let second { return second }
        }
        return nil
    }

    private static func fits(_ r: Rect, _ taken: [Rect], _ area: Size, gap: Double) -> Bool {
        r.minX >= 2 && r.minY >= 0 && r.maxX <= area.width - 2 && r.maxY <= area.height && !taken.contains { $0.intersects(r, gap: gap) }
    }

    /// A group's name over or under one of its people, the middle ones first.
    private static func name(_ size: Size, beside people: [Rect], avoiding taken: [Rect], lines: [(from: Point, to: Point)], in area: Size) -> Rect? {
        let order = people.indices.sorted { abs(Double($0) - Double(people.count - 1) / 2) < abs(Double($1) - Double(people.count - 1) / 2) }
        for i in order {
            let p = people[i]
            for y in [p.minY - size.height - 1, p.maxY + 1] {
                for x in [p.midX - size.width / 2, p.minX, p.maxX - size.width] {
                    let rect = Rect(x: min(max(x, 2), area.width - 2 - size.width), y: y, width: size.width, height: size.height)
                    if fits(rect, taken, area, gap: 0), !lines.contains(where: { CastMapLayout.crosses($0.from, $0.to, rect) }) { return rect }
                }
            }
        }
        return nil
    }
}

// MARK: Everyone

/// A heading and its people in the list of everyone.
struct PeopleSection: Hashable, Identifiable, Sendable {
    var title: String
    var people: [Int]
    var id: String { title }
}

enum EveryoneLogic {
    /// More than this in one picture is a tangle: then the groups stand for their people.
    static let mostInOnePicture = 25

    static func inThisChapter(_ cast: Cast, here: PeopleHere) -> Set<Int> {
        let names = Set(here.chapter.keys.map(TieLogic.key))
        return Set(cast.people.indices.filter { names.contains(TieLogic.key(cast.people[$0].name)) })
    }

    /// This chapter's people first, then group by group, then whoever belongs to none. Everybody is
    /// in it once.
    static func sections(_ cast: Cast, groups: [PeopleGroup], here: PeopleHere) -> [PeopleSection] {
        let near = inThisChapter(cast, here: here)
        var out = [PeopleSection(title: "In This Chapter", people: near.sorted())]
        for group in groups { out.append(PeopleSection(title: group.name, people: group.members.filter { !near.contains($0) })) }
        let grouped = Set(groups.flatMap(\.members))
        out.append(PeopleSection(title: groups.isEmpty ? "Everyone Else" : "Others", people: cast.people.indices.filter { !grouped.contains($0) && !near.contains($0) }))
        return out.filter { !$0.people.isEmpty }
    }

    /// The bubbles of a large cast: every group, this chapter's first, then the ones in none.
    static func bubbles(_ cast: Cast, groups: [PeopleGroup], here: PeopleHere) -> [PeopleSection] {
        let near = inThisChapter(cast, here: here)
        let grouped = Set(groups.flatMap(\.members))
        let single = cast.people.indices.filter { !grouped.contains($0) }
        let named = groups.map { PeopleSection(title: $0.name, people: $0.members) }.enumerated().sorted {
            let (x, y) = ($0.element.people.filter(near.contains).count, $1.element.people.filter(near.contains).count)
            return x != y ? x > y : $0.offset < $1.offset
        }.map(\.element)
        return named + (single.isEmpty ? [] : [PeopleSection(title: "Others", people: single)])
    }

    /// Who a few letters mean: by name first, then by another name of theirs, then by what is said of them.
    static func search(_ query: String, _ cast: Cast, who: PublicationWho?) -> [Int] {
        let wanted = fold(query)
        guard !wanted.isEmpty else { return Array(cast.people.indices) }
        let aliases = Dictionary((who?.items ?? []).map { (TieLogic.key($0.name), $0.aliases ?? []) }, uniquingKeysWith: +)
        func has(_ text: String?) -> Bool { text.map { fold($0).contains(wanted) } ?? false }
        var found = cast.people.indices.filter { fold(cast.people[$0].name).hasPrefix(wanted) }
        for test in [{ has(cast.people[$0].name) }, { (aliases[TieLogic.key(cast.people[$0].name)] ?? []).contains(where: has) }, { has(cast.people[$0].description) }] as [(Int) -> Bool] {
            found += cast.people.indices.filter { !found.contains($0) && test($0) }
        }
        return found
    }

    private static func fold(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Some of the cast as a cast of its own: one group's people, with the ties among them.
    static func only(_ people: [Int], of cast: Cast) -> Cast {
        let order = people.sorted(), place = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        return Cast(people: order.map { cast.people[$0] }, ties: cast.ties.compactMap { tie in
            guard let a = place[tie.a], let b = place[tie.b] else { return nil }
            return CastTie(a: a, b: b, kinds: tie.kinds)
        })
    }

    /// Where each group's name goes on the map of everyone: over or under one of its people, clear
    /// of every name. nil where there is no such place.
    static func labels(_ groups: [(members: [Int], name: MapShape.Size)], names: [MapShape.Rect]) -> [MapShape.Rect?] {
        var taken = names
        return groups.map { group in
            for p in group.members.map({ names[$0] }).sorted(by: { ($0.minY, $0.minX) < ($1.minY, $1.minX) }) {
                for y in [p.minY - group.name.height - 1, p.maxY + 1] {
                    let rect = MapShape.Rect(x: p.midX - group.name.width / 2, y: y, width: group.name.width, height: group.name.height)
                    if !taken.contains(where: { $0.intersects(rect) }) { taken.append(rect); return rect }
                }
            }
            return nil
        }
    }
}
