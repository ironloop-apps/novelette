import Foundation

// The Cast Map of everybody: every person and every line, however many there are. People who belong
// together stand together, each group a patch of its own, and the patches with the most between them
// are neighbours. Out of that comes which names can be written at which zoom, so that none ever lies
// on another. Foundation-only, so the rules are unit tested in NoveletteTests/Portable.

struct WholeMap: Sendable {
    typealias Point = MapShape.Point
    typealias Size = MapShape.Size
    typealias Rect = MapShape.Rect

    /// Where somebody stands, and the middle of their group: kept with the book, so that the map is the
    /// same picture the next time and reading on only adds to it.
    struct Home: Codable, Hashable, Sendable {
        var x: Int, y: Int
        var groupX: Int, groupY: Int
    }

    /// The places as they are kept, with how far the reader was. Gone back in the book since, they are
    /// not used: people who only come together later would already stand together.
    struct Kept: Codable, Sendable {
        var revision: String
        var upto: Int
        var homes: [String: Home]

        func homes(revision: String, upto: Int) -> [String: Home] { self.revision == revision && self.upto <= upto ? homes : [:] }
    }

    struct Area: Hashable, Sendable {
        /// Its place in the list of groups.
        var group: Int
        /// Its name stands right over this: the middle of its topmost dots.
        var label: Point
        /// Who is in that topmost row.
        var top: [Int]
        var members: [Int]
        /// All of it, the name too.
        var rect: Rect
    }

    var size: Size
    /// One per person: the middle of their dot.
    var places: [Point]
    var areas: [Area]
    /// One per tie: what the line bends towards. A straight one would run through whoever stands between.
    var bends: [Point]
    var homes: [String: Home]

    /// Everything stands on a grid of half places: a person takes two by two of these, the dot at the
    /// top and the name under it.
    static let step = Size(width: 50, height: 30)
    /// From the top of somebody's place to the middle of their dot.
    private static let dot = 15.0
    static let margin = 14.0

    // MARK: Filling the screen

    /// From the map as it is laid out to the map as one window shows it: drawn out along the side that
    /// has room to spare, so that the same arrangement fills an iPad upright and on its side.
    struct Fit: Codable, Hashable, Sendable {
        var stretchX = 1.0, stretchY = 1.0
        var moveX = 0.0, moveY = 0.0

        func of(_ p: Point) -> Point { Point(x: p.x * stretchX + moveX, y: p.y * stretchY + moveY) }
        func undo(_ p: Point) -> Point { Point(x: (p.x - moveX) / stretchX, y: (p.y - moveY) / stretchY) }
        func of(_ r: Rect) -> Rect { let a = of(Point(x: r.x, y: r.y)); return Rect(x: a.x, y: a.y, width: r.width * stretchX, height: r.height * stretchY) }
    }

    /// What is written on the map, of the same size on the screen at every zoom.
    struct Plates: Sendable {
        /// One per person.
        var names: [Size], radii: [Double]
        /// One per area.
        var labels: [Size]
    }

    /// How far a person's ground reaches from their dot, and how far over it with a name on top.
    static let ground = Rect(x: -54, y: -19, width: 108, height: 68)
    static let groundTop = 43.0
    /// Nobody is seen larger than this with everybody on the screen.
    static let nearest = 1.4
    /// How much wider or taller than laid out: more, and a group is no longer together.
    static let most = 1.75

    /// Everybody on the screen, with their names and the groups' names: this map drawn out for a window,
    /// and the zoom at which it fills it.
    func fitted(to view: Size, plates: Plates) -> (map: WholeMap, fit: Fit, scale: Double) {
        guard !places.isEmpty, view.width > 60, view.height > 60 else { return (self, Fit(), Self.nearest) }
        let edge = 6.0, grouped = Set(areas.flatMap(\.members))
        /// From the left or the top to the right or the bottom, with so many points on the screen for one of the map.
        func across(_ k: Double) -> (Double, Double) {
            var from = Double.infinity, to = -Double.infinity
            for i in places.indices {
                let half = max(plates.names[i].width / 2 + NameLevels.gap, plates.radii[i] * NameLevels.growth(k) + 4, grouped.contains(i) ? Self.ground.width / 2 * k : 0)
                from = min(from, places[i].x * k - half); to = max(to, places[i].x * k + half)
            }
            for (area, label) in zip(areas, plates.labels) {
                from = min(from, area.label.x * k - label.width / 2); to = max(to, area.label.x * k + label.width / 2)
            }
            return (from - edge, to + edge)
        }
        func down(_ k: Double) -> (Double, Double) {
            var from = Double.infinity, to = -Double.infinity
            for i in places.indices {
                let dot = plates.radii[i] * NameLevels.growth(k)
                from = min(from, places[i].y * k - dot - 4)
                to = max(to, places[i].y * k + max(dot + NameLevels.gap + plates.names[i].height, grouped.contains(i) ? Self.ground.maxY * k : 0))
            }
            for (area, label) in zip(areas, plates.labels) {
                let dot = (area.top.map { plates.radii[$0] }.max() ?? 0) * NameLevels.growth(k)
                from = min(from, area.label.y * k - max(dot + NameLevels.gap + label.height, Self.groundTop * k))
            }
            return (from - edge, to + edge)
        }
        func largest(_ room: Double, _ reach: (Double) -> (Double, Double)) -> Double {
            var low = 0.02, high = Self.nearest * Self.most
            for _ in 0..<30 {
                let k = (low + high) / 2, ends = reach(k)
                if ends.1 - ends.0 <= room { low = k } else { high = k }
            }
            return low
        }
        let kx = largest(view.width, across), ky = largest(view.height, down), scale = min(kx, ky, Self.nearest)
        let sx = min(kx / scale, Self.most), sy = min(ky / scale, Self.most), x = across(scale * sx), y = down(scale * sy)
        // In the middle of a map of exactly the window's shape.
        let fit = Fit(stretchX: sx, stretchY: sy, moveX: (view.width - x.0 - x.1) / 2 / scale, moveY: (view.height - y.0 - y.1) / 2 / scale)
        var out = self
        out.size = Size(width: view.width / scale, height: view.height / scale)
        out.places = places.map(fit.of)
        out.bends = bends.map(fit.of)
        for i in out.areas.indices { out.areas[i].label = fit.of(areas[i].label); out.areas[i].rect = fit.of(areas[i].rect) }
        return (out, fit, scale)
    }

    /// The windows a map is made for: an iPad's both ways up, or an iPhone's.
    static func windows(wide: Bool) -> [Size] {
        wide ? [Size(width: 860, height: 1040), Size(width: 1180, height: 700)] : [Size(width: 393, height: 610)]
    }

    /// The places of a cast. A new map is tried in a few shapes, and the one that everybody is seen
    /// largest in is taken; one that is known already only grows.
    static func place(_ cast: Cast, groups: [PeopleGroup], kept: [String: Home] = [:], wide: Bool, plates: (WholeMap) -> Plates) -> WholeMap {
        let shapes = wide ? [1.0, 0.75, 1.3] : [0.7, 0.35, 0.5, 0.95]
        let known = cast.people.contains { kept[TieLogic.key($0.name)] != nil }
        var best: (map: WholeMap, worth: Double)?
        // An iPhone's grows downwards: what it lacks is width.
        for shape in known ? [wide ? 1.0 : 0.4] : shapes {
            let map = place(cast, groups: groups, kept: kept, aspect: shape)
            guard !known, map.places.count > 1 else { return map }
            let plates = plates(map)
            let worth = windows(wide: wide).reduce(1) { product, window in
                let seen = map.fitted(to: window, plates: plates)
                return product * seen.scale * (1 - 0.1 * abs(log(seen.fit.stretchX / seen.fit.stretchY)))
            }
            if worth > (best?.worth ?? 0) * 1.01 { best = (map, worth) }
        }
        return best?.map ?? place(cast, groups: groups, kept: kept, aspect: shapes[0])
    }

    // MARK: Placing

    private struct Spot: Hashable {
        var x: Int, y: Int
        static func + (a: Spot, b: Spot) -> Spot { Spot(x: a.x + b.x, y: a.y + b.y) }
    }

    private struct Patch {
        var members: [Int]
        var group: Int?
        /// Where its people stand, from its first seat.
        var seats: [Spot] = []
        /// All it takes up: its people, its name over them and a strip beside them.
        var ground: [Spot] = []
        var at: Spot?
    }

    /// `kept`: where everybody stood the last time. The same cast and the same `kept` give the same map.
    static func place(_ cast: Cast, groups: [PeopleGroup], kept: [String: Home] = [:], aspect: Double) -> WholeMap {
        let n = cast.people.count
        guard n > 0 else { return WholeMap(size: Size(width: 2 * margin, height: 2 * margin), places: [], areas: [], bends: [], homes: [:]) }
        var tied = [[(Int, Double)]](repeating: [], count: n)
        for tie in cast.ties {
            let w = CastMapLayout.pull(tie.kinds)
            tied[tie.a].append((tie.b, w)); tied[tie.b].append((tie.a, w))
        }
        let grouped = Set(groups.flatMap(\.members))
        var patches = groups.enumerated().map { Patch(members: $1.members, group: $0) }
        patches += cast.people.indices.filter { !grouped.contains($0) }.map { Patch(members: [$0], group: nil) }
        var patchOf = [Int](repeating: 0, count: n)
        for (i, patch) in patches.enumerated() { for p in patch.members { patchOf[p] = i } }
        let homes = cast.people.map { kept[TieLogic.key($0.name)] }

        var wanted = [Spot?](repeating: nil, count: patches.count)
        for i in patches.indices {
            // A group stands where most of its people had theirs.
            var votes: [Spot: Int] = [:]
            for home in patches[i].members.compactMap({ homes[$0] }) { votes[Spot(x: home.groupX, y: home.groupY), default: 0] += 1 }
            wanted[i] = votes.max { ($0.value, $1.key.y, $1.key.x) < ($1.value, $0.key.y, $0.key.x) }?.key
            seat(&patches[i], tied: tied, homes: homes, at: wanted[i])
        }
        settle(&patches, wanted: wanted, tied: tied, patchOf: patchOf, aspect: aspect)

        var places = [Point](repeating: Point(x: 0, y: 0), count: n), known: [String: Home] = [:]
        for patch in patches {
            guard let at = patch.at else { continue }
            for (p, seat) in zip(patch.members, patch.seats) {
                let spot = at + seat
                places[p] = Point(x: Double(spot.x + 1) * step.width, y: Double(spot.y) * step.height + dot)
                known[TieLogic.key(cast.people[p].name)] = Home(x: spot.x, y: spot.y, groupX: at.x, groupY: at.y)
            }
        }
        var areas = patches.compactMap { patch -> Area? in
            guard let group = patch.group, let at = patch.at else { return nil }
            let xs = patch.members.map { places[$0].x }, ys = patch.members.map { places[$0].y }
            let left = xs.min()! - step.width, right = xs.max()! + step.width, row = ys.min()!, bottom = ys.max()! - dot + 2 * step.height
            return Area(group: group, label: Point(x: (left + right) / 2, y: row), top: patch.members.filter { places[$0].y == row }, members: patch.members,
                        rect: Rect(x: left, y: row - dot - step.height, width: right - left, height: bottom - row + dot + step.height))
        }
        // From the top left corner.
        let left = places.map(\.x).min()! - step.width - margin, top = min(places.map(\.y).min()! - dot, areas.map(\.rect.minY).min() ?? .infinity) - margin
        let right = places.map(\.x).max()! + step.width + margin, bottom = places.map(\.y).max()! - dot + 2 * step.height + margin
        for i in places.indices { places[i].x -= left; places[i].y -= top }
        for i in areas.indices { areas[i].label.x -= left; areas[i].label.y -= top; areas[i].rect.x -= left; areas[i].rect.y -= top }
        let bends = cast.ties.map { tie -> Point in
            let a = places[tie.a], b = places[tie.b], bow = patchOf[tie.a] == patchOf[tie.b] ? 0.24 : 0.14
            return Point(x: (a.x + b.x) / 2 - (b.y - a.y) * bow, y: (a.y + b.y) / 2 + (b.x - a.x) * bow)
        }
        return WholeMap(size: Size(width: right - left, height: bottom - top), places: places, areas: areas, bends: bends, homes: known)
    }

    /// The seats of a group: rows of people, every other one half a place along, the nearest to the
    /// first seat first. Somebody new takes the next one, and nobody else moves.
    private static func seats(_ count: Int) -> [Spot] {
        let reach = Int(Double(count).squareRoot()) + 2
        var all: [Spot] = []
        for row in -reach...reach { for column in -reach...reach { all.append(Spot(x: column * 2 + (row % 2 == 0 ? 0 : 1), y: row * 2)) } }
        func away(_ s: Spot) -> Double { let x = Double(s.x) * step.width, y = Double(s.y) * step.height * 1.35; return x * x + y * y }
        all.sort { (away($0), $0.y, $0.x) < (away($1), $1.y, $1.x) }
        return Array(all.prefix(count))
    }

    /// Seats a group: whoever stood here before where they stood, the others beside the ones they are tied to.
    private static func seat(_ patch: inout Patch, tied: [[(Int, Double)]], homes: [Home?], at: Spot?) {
        let members = patch.members
        var free = seats(members.count), seat: [Int: Spot] = [:]
        if let at {
            for p in members {
                guard let was = homes[p], let i = free.firstIndex(of: Spot(x: was.x - at.x, y: was.y - at.y)) else { continue }
                seat[p] = free.remove(at: i)
            }
        }
        let own = Set(members)
        let inside = Dictionary(uniqueKeysWithValues: members.map { p in (p, tied[p].filter { own.contains($0.0) }) })
        var left = members.filter { seat[$0] == nil }
        while !left.isEmpty {
            func known(_ p: Int) -> Int { inside[p]!.filter { seat[$0.0] != nil }.count }
            let next = left.max { a, b in (known(a), inside[a]!.count, -a) < (known(b), inside[b]!.count, -b) }!
            left.removeAll { $0 == next }
            var best = 0, least = Double.infinity
            for (i, spot) in free.enumerated() {
                let cost = inside[next]!.reduce(0.05 * length(spot.x, spot.y)) { sum, friend in seat[friend.0].map { sum + length($0.x - spot.x, $0.y - spot.y) } ?? sum }
                if cost < least - 1e-9 { least = cost; best = i }
            }
            seat[next] = free.remove(at: best)
        }
        patch.seats = members.map { seat[$0]! }
        var ground: Set<Spot> = []
        for s in patch.seats { for x in 0...2 { for y in 0...1 { ground.insert(Spot(x: s.x + x, y: s.y + y)) } } }
        if patch.group != nil, let top = patch.seats.map(\.y).min(), let from = patch.seats.map(\.x).min(), let to = patch.seats.map(\.x).max() {
            for x in from...(to + 2) { ground.insert(Spot(x: x, y: top - 1)) }
        }
        patch.ground = ground.sorted { ($0.y, $0.x) < ($1.y, $1.x) }
    }

    /// Puts the patches side by side: the busiest in the middle, each next one where it is nearest to
    /// the ones it has to do with. Those that have a place keep it; one that grew into its neighbour
    /// moves that one as little as it can.
    private static func settle(_ patches: inout [Patch], wanted: [Spot?], tied: [[(Int, Double)]], patchOf: [Int], aspect: Double) {
        let count = patches.count
        var between = [[Int: Double]](repeating: [:], count: count)
        for (p, friends) in tied.enumerated() {
            for (other, w) in friends where patchOf[p] != patchOf[other] { between[patchOf[p]][patchOf[other], default: 0] += w }
        }
        // Sorted, so the same sums come out the same to the last bit.
        let ties = between.map { $0.sorted { $0.key < $1.key } }
        let total = ties.map { $0.reduce(0) { $0 + $1.value } }
        let middle = patches.map { patch -> (x: Double, y: Double) in
            let n = Double(patch.ground.count)
            return (Double(patch.ground.reduce(0) { $0 + $1.x }) / n, Double(patch.ground.reduce(0) { $0 + $1.y }) / n)
        }
        let boxes = patches.map { patch -> (x: ClosedRange<Int>, y: ClosedRange<Int>) in
            let xs = patch.ground.map(\.x), ys = patch.ground.map(\.y)
            return (xs.min()!...xs.max()!, ys.min()!...ys.max()!)
        }
        // The map's own shape: as wide for its height as the screen, corners filled too.
        func lean(_ x: Double, _ y: Double) -> Double {
            let (a, b) = (x * step.width / aspect.squareRoot(), y * step.height * aspect.squareRoot())
            return ((a * a * a * a) + (b * b * b * b)).squareRoot().squareRoot()
        }
        var taken: Set<Spot> = []
        func put(_ i: Int, _ spot: Spot) { patches[i].at = spot; for g in patches[i].ground { taken.insert(spot + g) } }
        func lift(_ i: Int) { guard let at = patches[i].at else { return }; for g in patches[i].ground { taken.remove(at + g) }; patches[i].at = nil }
        func isFree(_ i: Int, _ spot: Spot) -> Bool { !patches[i].ground.contains { taken.contains(spot + $0) } }

        /// The free place that costs least, on or right beside what is there already.
        func best(_ i: Int, _ cost: (Double, Double) -> Double) -> Spot {
            guard !taken.isEmpty else { return Spot(x: 0, y: 0) }
            var (left, right, top, bottom) = (Int.max, Int.min, Int.max, Int.min)
            for j in patches.indices {
                guard let at = patches[j].at else { continue }
                left = min(left, at.x + boxes[j].x.lowerBound); right = max(right, at.x + boxes[j].x.upperBound)
                top = min(top, at.y + boxes[j].y.lowerBound); bottom = max(bottom, at.y + boxes[j].y.upperBound)
            }
            var found = Spot(x: right + 1 - boxes[i].x.lowerBound, y: top), least = Double.infinity
            for y in (top - 1 - boxes[i].y.upperBound)...(bottom + 1 - boxes[i].y.lowerBound) {
                for x in (left - 1 - boxes[i].x.upperBound)...(right + 1 - boxes[i].x.lowerBound) {
                    let c = cost(Double(x) + middle[i].x, Double(y) + middle[i].y)
                    guard c < least - 1e-9, isFree(i, Spot(x: x, y: y)) else { continue }
                    (found, least) = (Spot(x: x, y: y), c)
                }
            }
            return found
        }
        func nearFriends(_ i: Int) -> Spot {
            let friends = ties[i].compactMap { tie in patches[tie.key].at.map { (x: Double($0.x) + middle[tie.key].x, y: Double($0.y) + middle[tie.key].y, w: tie.value) } }
            let pull = 0.9 * max(1, total[i])
            return best(i) { x, y in friends.reduce(pull * lean(x, y)) { $0 + $1.w * length($1.x - x, $1.y - y) } }
        }

        // The ones that had a place, the largest first.
        for i in patches.indices.filter({ wanted[$0] != nil }).sorted(by: { (-patches[$0].members.count, $0) < (-patches[$1].members.count, $1) }) {
            guard let spot = wanted[i] else { continue }
            if isFree(i, spot) { put(i, spot); continue }
            let (x0, y0) = (Double(spot.x) + middle[i].x, Double(spot.y) + middle[i].y)
            put(i, best(i) { length($0 - x0, $1 - y0) })
        }
        var left = patches.indices.filter { patches[$0].at == nil }
        let fresh = left.count == count
        while !left.isEmpty {
            func near(_ i: Int) -> Double { ties[i].reduce(0) { patches[$1.key].at == nil ? $0 : $0 + $1.value } }
            let next = left.max { a, b in (near(a), total[a], patches[a].members.count, -a) < (near(b), total[b], patches[b].members.count, -b) }!
            left.removeAll { $0 == next }
            put(next, nearFriends(next))
        }
        // A new map: everybody looks once more, now that all the others are there.
        if fresh, count > 2 { for _ in 0..<2 { for i in patches.indices { lift(i); put(i, nearFriends(i)) } } }
    }

    private static func length(_ x: Double, _ y: Double) -> Double {
        let (a, b) = (x * step.width, y * step.height)
        return (a * a + b * b).squareRoot()
    }
    private static func length(_ x: Int, _ y: Int) -> Double { length(Double(x), Double(y)) }

    /// A point of a tie's line, 0 at one end and 1 at the other.
    static func along(_ a: Point, _ bend: Point, _ b: Point, _ t: Double) -> Point {
        let (p, q, r) = ((1 - t) * (1 - t), 2 * t * (1 - t), t * t)
        return Point(x: p * a.x + q * bend.x + r * b.x, y: p * a.y + q * bend.y + r * b.y)
    }
}

// MARK: Looking at somebody

/// Where the map is looked at from: a point of it is on the screen at `origin` and `scale` times itself.
struct MapSight: Equatable, Sendable {
    typealias Point = MapShape.Point
    typealias Size = MapShape.Size
    typealias Rect = MapShape.Rect

    var scale: Double
    var origin: Point

    /// Somebody chosen, or two for the line between them, and what there is to see of them.
    struct Subject: Equatable, Sendable {
        /// Places in the cast: whoever is chosen, and everybody they are tied to.
        var chosen: [Int]
        var tied: [Int] = []
        /// Those of them on the page that is being read.
        var here: Set<Int> = []
        /// Their lines, with the size of what is written on each.
        var lines: [Line] = []
        struct Line: Equatable, Sendable { var a: Int, b: Int; var bend: Point; var word: Size }
    }

    /// The least share of the names that has to have room for everybody to be worth going so far out.
    static let named = 0.6
    /// Nor further out than this: the dots of a group run into each other.
    static let least = 0.2
    static let edge = 8.0

    /// Everybody of `subject` with their names in the part of the window a card leaves free (`room`), moved
    /// and further out than now only as far as that takes. With too many of them to be read like that: the
    /// ones on this page; and if that is too much as well, whoever is chosen. `seen`: who it was made for.
    static func showing(_ subject: Subject, on map: WholeMap, plates: WholeMap.Plates, levels: [Double?], room: Rect, from now: MapSight) -> (sight: MapSight, seen: [Int]) {
        guard let first = subject.chosen.first, room.width > 2 * edge, room.height > 2 * edge, now.scale > 0 else { return (now, []) }
        let all = subject.chosen + subject.tied, inside = Rect(x: room.x + edge, y: room.y + edge, width: room.width - 2 * edge, height: room.height - 2 * edge)
        var tries = [all, subject.chosen + subject.tied.filter(subject.here.contains), subject.chosen]
        if tries[1].count == all.count { tries.remove(at: 1) }
        for (n, people) in tries.enumerated() {
            let reach = Reach(people, of: subject, on: map, plates: plates)
            var scale = now.scale
            if !reach.fits(inside, at: scale) {
                var low = 0.0, high = scale
                for _ in 0..<30 { let k = (low + high) / 2; if reach.fits(inside, at: k) { low = k } else { high = k } }
                scale = low
            }
            let last = n == tries.count - 1
            func isWritten(_ i: Int) -> Bool { levels[i].map { $0 <= scale + 1e-6 } ?? false }
            let readable = scale >= least && subject.chosen.allSatisfy(isWritten) && Double(people.filter(isWritten).count) >= named * Double(people.count)
            // Nothing is gone out for that was to be seen from here already.
            guard scale == now.scale || readable || last else { continue }
            if last, !readable { scale = max(scale, min(now.scale, least)) }
            // Whoever is chosen stays where they are on the screen, and gives way only as far as needed.
            let at = map.places[first], ends = reach.ends(at: scale)
            var origin = Point(x: now.origin.x + at.x * (now.scale - scale), y: now.origin.y + at.y * (now.scale - scale))
            origin.x += shift(ends.minX + origin.x, ends.maxX + origin.x, into: inside.minX, inside.maxX)
            origin.y += shift(ends.minY + origin.y, ends.maxY + origin.y, into: inside.minY, inside.maxY)
            return (MapSight(scale: scale, origin: origin), people)
        }
        return (now, [])
    }

    private static func shift(_ from: Double, _ to: Double, into low: Double, _ high: Double) -> Double {
        if to - from > high - low { return (low + high - from - to) / 2 }
        return from < low ? low - from : to > high ? high - to : 0
    }

    /// How much room some people take, with their names, their lines and the words on those.
    private struct Reach {
        private var marks: [(at: Point, left: Double, up: Double, down: Double, radius: Double)] = []

        init(_ people: [Int], of subject: Subject, on map: WholeMap, plates: WholeMap.Plates) {
            for i in people { marks.append((map.places[i], plates.names[i].width / 2 + NameLevels.gap, 4, NameLevels.gap + plates.names[i].height, plates.radii[i])) }
            let seen = Set(people)
            for line in subject.lines where seen.contains(line.a) && seen.contains(line.b) {
                for t in [0.25, 0.5, 0.75] {
                    let word = t == 0.5 ? line.word : Size(width: 4, height: 4)
                    marks.append((WholeMap.along(map.places[line.a], line.bend, map.places[line.b], t), word.width / 2, word.height / 2, word.height / 2, 0))
                }
            }
        }

        /// From the map's own corner.
        func ends(at k: Double) -> Rect {
            var (left, right, top, bottom) = (Double.infinity, -Double.infinity, Double.infinity, -Double.infinity)
            for m in marks {
                let r = m.radius * NameLevels.growth(k), half = max(m.left, r + 4)
                left = min(left, m.at.x * k - half); right = max(right, m.at.x * k + half)
                top = min(top, m.at.y * k - r - m.up); bottom = max(bottom, m.at.y * k + r + m.down)
            }
            return Rect(x: left, y: top, width: right - left, height: bottom - top)
        }

        func fits(_ room: Rect, at k: Double) -> Bool { let e = ends(at: k); return e.width <= room.width && e.height <= room.height }
    }
}

/// Which names are written at which zoom. A name has the same size on the screen at every zoom, and
/// once it is there it stays while one goes nearer.
enum NameLevels {
    typealias Point = MapShape.Point
    typealias Size = MapShape.Size
    typealias Rect = MapShape.Rect

    static let gap = 2.0

    /// The dots grow a little with the zoom, by this.
    static func growth(_ zoom: Double) -> Double { min(max(zoom, 0.6), 1.5) }

    /// The most connected are the largest.
    static func radii(_ cast: Cast) -> [Double] {
        let most = Double(max(1, cast.people.map(\.ties).max() ?? 1))
        return cast.people.map { 4.5 + 8.5 * (Double($0.ties) / most).squareRoot() }
    }

    /// Who is written first: whoever has the most ties.
    static func order(_ cast: Cast) -> [Int] { cast.people.indices.sorted { (cast.people[$0].ties, -$0) > (cast.people[$1].ties, -$1) } }

    /// A group's name: over `at`, clear of dots of this radius.
    struct Label { var at: Point; var size: Size; var radius: Double }

    /// Something of a fixed size on the screen at a point of the map: how far it reaches from there, and
    /// how much of that grows with the dots.
    private struct Mark {
        var at: Point
        var left: Double, right: Double, top: Double, bottom: Double
        var grow = 0.0, growTop = 0.0, growBottom = 0.0

        static func dot(_ at: Point, _ r: Double) -> Mark { Mark(at: at, left: 0, right: 0, top: 0, bottom: 0, grow: r, growTop: -r, growBottom: r) }
        static func name(_ at: Point, _ size: Size, _ r: Double) -> Mark {
            Mark(at: at, left: -size.width / 2 - gap, right: size.width / 2 + gap, top: gap, bottom: gap + size.height, growTop: r, growBottom: r)
        }
        static func label(_ l: Label) -> Mark {
            Mark(at: l.at, left: -l.size.width / 2 - gap, right: l.size.width / 2 + gap, top: -gap - l.size.height, bottom: -gap, growTop: -l.radius, growBottom: -l.radius)
        }
    }

    /// The names a map shows from far out, before those of the groups; a story has few main people.
    static let leading = 5
    /// Everybody else is a dot until one is this near, or the edge of a large map would be named and its middle not.
    static let near = 0.45

    /// From which zoom on each name has room. `order`: whose names are wanted, the first first; the others
    /// get none. `leading`: how many of them come before the groups' names (`labels`), and may lie over
    /// a dot that isn't one of theirs. `dots`: whom no other name may hide.
    static func levels(places: [Point], radii: [Double], names: [Size], order: [Int], dots: [Int], labels: [Label] = [],
                       leading: Int = 0, near: Double = 0) -> (people: [Double?], labels: [Double]) {
        var tops: [Double] = [], out = [Double?](repeating: nil, count: places.count)
        var written: [(mark: Mark, from: Double)] = []
        func marks(_ of: [Int]) -> [(i: Int, mark: Mark)] { of.map { ($0, Mark.dot(places[$0], radii[$0])) } }
        func write(_ mark: Mark, over dots: [(i: Int, mark: Mark)], but own: Int?, from start: Double) -> Double {
            var level = start
            for d in dots where d.i != own { level = max(level, clear(mark, d.mark)) }
            for other in written {
                // Two that never meet at a zoom where both are there are no trouble.
                let zoom = clear(mark, other.mark)
                if zoom > other.from { level = max(level, zoom) }
            }
            written.append((mark, level))
            return level
        }
        let first = Array(order.prefix(leading)), all = marks(dots), main = marks(first)
        for i in first { out[i] = write(.name(places[i], names[i], radii[i]), over: main, but: i, from: 0) }
        for label in labels { tops.append(write(.label(label), over: all, but: nil, from: 0)) }
        for i in order.dropFirst(leading) { out[i] = write(.name(places[i], names[i], radii[i]), over: all, but: i, from: near) }
        return (out, tops)
    }

    /// The zoom from which two things are clear of each other for good: beside, over or under.
    private static func clear(_ a: Mark, _ b: Mark) -> Double {
        let dx = b.at.x - a.at.x, dy = b.at.y - a.at.y
        return min(least(dx, a.right - b.left, a.grow + b.grow), least(-dx, b.right - a.left, a.grow + b.grow),
                   least(dy, a.bottom - b.top, a.growBottom - b.growTop), least(-dy, b.bottom - a.top, b.growBottom - a.growTop))
    }

    /// The least zoom from which `distance` holds `fixed` points and `growing` more with the dots.
    private static func least(_ distance: Double, _ fixed: Double, _ growing: Double) -> Double {
        if abs(distance) <= 1e-6 { return fixed + max(0.6 * growing, 1.5 * growing) <= 1e-6 ? 0 : .infinity }
        guard distance > 0 else { return .infinity }
        let far = (fixed + 0.6 * growing) / distance
        if far <= 0.6, (fixed + 1.5 * growing) / distance <= 1.5 { return max(0, far) }
        if distance > growing, fixed / (distance - growing) <= 1.5 { return max(0.6, fixed / (distance - growing)) }
        return max(1.5, (fixed + 1.5 * growing) / distance)
    }

    /// Where a name stands on the screen: under its dot.
    static func rect(_ name: Size, under dot: Point, radius: Double) -> Rect {
        Rect(x: dot.x - name.width / 2, y: dot.y + radius + gap, width: name.width, height: name.height)
    }

    /// Where a group's name stands: over its topmost dots.
    static func rect(_ name: Size, over dots: Point, radius: Double) -> Rect {
        Rect(x: dots.x - name.width / 2, y: dots.y - radius - gap - name.height, width: name.width, height: name.height)
    }

    /// What is written on the lines of somebody chosen: near each line's middle, clear of everything
    /// taken and of each other. nil where there is no room at this zoom. Only the zoom decides, so that
    /// moving the map moves the words with it.
    static func words(_ lines: [(a: Point, bend: Point, b: Point)], sizes: [Size], avoiding: [Rect]) -> [Rect?] {
        var taken = avoiding, out = [Rect?](repeating: nil, count: lines.count)
        // The shortest lines have the least room, so they choose first.
        func length(_ i: Int) -> Double { let l = lines[i]; return abs(l.a.x - l.b.x) + abs(l.a.y - l.b.y) }
        for i in lines.indices.sorted(by: { (length($0), $0) < (length($1), $1) }) {
            for share in [0.5, 0.42, 0.58, 0.34, 0.66, 0.26, 0.74] {
                let rect = Rect(centre: WholeMap.along(lines[i].a, lines[i].bend, lines[i].b, share), size: sizes[i])
                guard !taken.contains(where: { $0.intersects(rect, gap: 1) }) else { continue }
                out[i] = rect
                taken.append(rect)
                break
            }
        }
        return out
    }
}

// MARK: Touching

/// What a fingertip means on the map.
enum MapTouch: Equatable, Sendable {
    /// Places in the cast, the groups and the ties.
    case person(Int), group(Int), tie(Int)

    /// Everything as it is on the screen. `names` and `labels`: where one is written, nil where it isn't.
    /// `lines`: the ones that can be touched, each with its place among the ties.
    static func find(at p: MapShape.Point, dots: [(at: MapShape.Point, radius: Double)], names: [MapShape.Rect?], labels: [MapShape.Rect?],
                     lines: [(tie: Int, a: MapShape.Point, bend: MapShape.Point, b: MapShape.Point)]) -> MapTouch? {
        func away(_ r: MapShape.Rect) -> Double { hypot(max(r.minX - p.x, 0, p.x - r.maxX), max(r.minY - p.y, 0, p.y - r.maxY)) }
        var person: (i: Int, away: Double)?
        for (i, dot) in dots.enumerated() {
            let near = min(max(hypot(p.x - dot.at.x, p.y - dot.at.y) - dot.radius, 0), names[i].map(away) ?? .infinity)
            if near < person?.away ?? .infinity { person = (i, near) }
        }
        // Right on somebody; then a group's name; then the nearest within a fingertip.
        if let person, person.away <= 0 { return .person(person.i) }
        if let g = labels.firstIndex(where: { $0.map { away($0) <= 6 } ?? false }) { return .group(g) }
        if let person, person.away <= 14 { return .person(person.i) }
        var line: (tie: Int, away: Double)?
        for l in lines {
            var from = l.a
            for step in 1...12 {
                let to = WholeMap.along(l.a, l.bend, l.b, Double(step) / 12)
                let dx = to.x - from.x, dy = to.y - from.y, length = dx * dx + dy * dy
                let t = length == 0 ? 0 : min(max(((p.x - from.x) * dx + (p.y - from.y) * dy) / length, 0), 1)
                let off = hypot(p.x - from.x - t * dx, p.y - from.y - t * dy)
                if off < line?.away ?? 10 { line = (l.tie, off) }
                from = to
            }
        }
        return line.map { .tie($0.tie) }
    }
}

// MARK: A small drawing

/// The map in small, for its card in People: somebody and the ones nearest to them, without names.
struct MapSketch: Equatable, Sendable {
    struct Dot: Equatable, Sendable {
        /// Shares of the drawing's width and height.
        var x: Double, y: Double
        var group: Int?
    }
    struct Line: Equatable, Sendable {
        var from: Int
        var to: Int
        var kind: RelationKind
    }
    /// The one in the middle first.
    var dots: [Dot]
    var lines: [Line]

    static func make(_ cast: Cast, groups: [Int?], relations: PublicationRelations, here: PeopleHere, upto: Int = .max) -> MapSketch? {
        guard let centre = PersonMapLogic.centre(cast, asked: nil, here: here) else { return nil }
        let map = PersonMapLogic.ring(PersonMapLogic.ranked(centre, cast: cast, relations: relations, here: here, groups: groups, upto: upto), centre: centre, count: 7)
        guard !map.around.isEmpty else { return nil }
        var dots = [Dot(x: 0.5, y: 0.5, group: groups[centre])], lines: [Line] = []
        for (i, spoke) in map.around.enumerated() {
            let angle = (Double(i) + 0.2) / Double(map.around.count) * 2 * .pi - .pi / 2, reach = i % 2 == 0 ? 0.42 : 0.32
            dots.append(Dot(x: 0.5 + cos(angle) * reach, y: 0.5 + sin(angle) * reach, group: spoke.group))
            lines.append(Line(from: 0, to: i + 1, kind: spoke.tie.kind))
        }
        for tie in PersonMapLogic.across(map, cast: cast) { lines.append(Line(from: tie.0 + 1, to: tie.1 + 1, kind: .other)) }
        return MapSketch(dots: dots, lines: lines)
    }
}
