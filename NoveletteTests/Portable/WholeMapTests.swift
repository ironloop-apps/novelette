import XCTest
@testable import Novelette

final class WholeMapTests: XCTestCase {
    private typealias Point = MapShape.Point
    private typealias Size = MapShape.Size
    private typealias Rect = MapShape.Rect

    /// Households of four around a lead, their youngest acquainted with the next house, and a few people
    /// who belong to nobody. A house comes in with each section.
    private func cast(_ people: Int, sections: Int = .max, shuffled: Bool = false) -> Cast {
        let given = ["Agnes", "Tobias", "Lettice", "Rowan"], half = ["Marsh", "Pell", "Rook", "Sable", "Thorn", "Vale", "Orme"], more = ["", "field", "worth", "ley", "ton", "by", "wick", "combe"]
        var edges: [PublicationRelations.Edge] = [], names = ["Wren Halloway"]
        func tie(_ a: String, _ b: String, _ kind: String, _ at: Int) { edges.append(.init(a: a, b: b, kind: kind, since: .init(position: at))) }
        for i in 1..<people {
            let house = (i - 1) / 4, place = (i - 1) % 4
            if house % 6 == 5 {
                // Loners.
                names.append("Stranger the \(i)th of the lower town")
                tie(names[i], names[i % 3], "enemy", house)
                continue
            }
            names.append("\(given[place]) \(half[house % half.count])\(more[house / half.count])")
            switch place {
            case 0: tie(names[0], names[i], ["ally", "rival", "works-for", "enemy"][house % 4], house)
            case 1: tie(names[i - 1], names[i], "romance", house)
            default: tie(names[i - place], names[i], "family", house)
            }
            if place == 3, i > 8 { tie(names[i], names[i - 7], house % 2 == 0 ? "ally" : "enemy", house) }
        }
        edges = edges.filter { ($0.since?.position ?? 0) <= sections }
        let met = Set(edges.flatMap { [$0.a, $0.b] })
        let who = PublicationWho(upto: 9, items: names.enumerated().filter { met.contains($1) }.map { .init(name: $1, description: "Number \($0).", mentions: 3 + (people - $0) / 9, kind: "person") })
        return CastMapLogic.cast(relations: PublicationRelations(upto: 9, edges: shuffled ? edges.shuffled() : edges), who: who)
    }

    private func place(_ cast: Cast, kept: [String: WholeMap.Home] = [:], wide: Bool = false) -> WholeMap {
        WholeMap.place(cast, groups: PeopleGroups.make(cast), kept: kept, aspect: wide ? 1 : 0.7)
    }

    /// The room a person has: the dot and the name under it.
    private func room(_ p: Point) -> Rect { Rect(x: p.x - WholeMap.step.width + 0.5, y: p.y - 14.5, width: 2 * WholeMap.step.width - 1, height: 2 * WholeMap.step.height - 1) }

    // MARK: Where everybody stands

    func testEverybodyHasRoomAtEverySize() {
        for n in [2, 8, 25, 80, 200] {
            for wide in [false, true] {
                let cast = cast(n), map = place(cast, wide: wide), groups = PeopleGroups.make(cast), what = "\(n) people"
                XCTAssertEqual(cast.people.count, n)
                XCTAssertEqual(map.places.count, n, what)
                XCTAssertEqual(map.bends.count, cast.ties.count, what)
                XCTAssertEqual(map.areas.map(\.group), Array(groups.indices), "\(what): every group has its patch")
                let rooms = map.places.map(room)
                for (i, a) in rooms.enumerated() {
                    XCTAssertTrue(a.minX >= 0 && a.minY >= 0 && a.maxX <= map.size.width && a.maxY <= map.size.height, "\(what): on the map")
                    for b in rooms.dropFirst(i + 1) { XCTAssertFalse(a.intersects(b), "\(what): two in one place") }
                }
                for area in map.areas {
                    let own = Set(groups[area.group].members), strip = Rect(x: area.rect.minX + 1, y: area.rect.minY + 1, width: area.rect.width - 2, height: WholeMap.step.height - 2)
                    XCTAssertGreaterThanOrEqual(area.rect.minY, 0)
                    for (i, room) in rooms.enumerated() where !own.contains(i) { XCTAssertFalse(room.intersects(strip), "\(what): somebody stands on a group's name") }
                }
                XCTAssertLessThan(map.size.width / map.size.height, wide ? 1.7 : 1.35, "\(what): the shape of the screen")
                XCTAssertGreaterThan(map.size.width / map.size.height, wide ? 0.6 : 0.4, "\(what): the shape of the screen")
            }
        }
        XCTAssertTrue(place(Cast(people: [], ties: [])).places.isEmpty)
    }

    private func plates(_ cast: Cast, _ map: WholeMap, _ scale: Double = 1) -> WholeMap.Plates {
        let groups = PeopleGroups.make(cast)
        return .init(names: cast.people.map { size($0.name, scale) }, radii: NameLevels.radii(cast),
                     labels: map.areas.map { Size(width: Double(groups[$0.group].name.count) * 6.4 * scale + 4, height: 15 * scale) })
    }

    /// Everybody is on the screen with all of their name, also the ones at the edge, and the map uses
    /// the room there is, whichever way the screen is held.
    func testEverybodyAndTheirNamesFitTheWindow() {
        let windows = [Size(width: 393, height: 610), Size(width: 375, height: 420), Size(width: 860, height: 1040), Size(width: 762, height: 980), Size(width: 1240, height: 740), Size(width: 320, height: 900)]
        for n in [2, 3, 8, 25, 80, 200] {
            let cast = cast(n), groups = PeopleGroups.make(cast)
            for wide in [false, true] {
                let map = WholeMap.place(cast, groups: groups, wide: wide) { self.plates(cast, $0) }
                XCTAssertEqual(map.homes, WholeMap.place(cast, groups: groups, wide: wide) { self.plates(cast, $0) }.homes, "always the same choice")
                XCTAssertEqual(map.places, WholeMap.place(cast, groups: groups, kept: map.homes, wide: wide) { self.plates(cast, $0) }.places, "and opened again")
                for window in windows {
                    for text in [1.0, 1.8] {
                        let plates = plates(cast, map, text), seen = map.fitted(to: window, plates: plates), what = "\(n) people in \(window), text \(text)"
                        let screen = Rect(x: 0, y: 0, width: window.width, height: window.height)
                        func on(_ r: Rect) -> Bool { r.minX >= screen.minX - 0.01 && r.minY >= screen.minY - 0.01 && r.maxX <= screen.maxX + 0.01 && r.maxY <= screen.maxY + 0.01 }
                        XCTAssertEqual(seen.map.size.width * seen.scale, window.width, accuracy: 0.01, what)
                        XCTAssertEqual(seen.map.size.height * seen.scale, window.height, accuracy: 0.01, what)
                        for i in map.places.indices {
                            let at = zoomed(seen.map.places[i], seen.scale), r = plates.radii[i] * NameLevels.growth(seen.scale)
                            XCTAssertTrue(on(NameLevels.rect(plates.names[i], under: at, radius: r)), "\(what): \(cast.people[i].name) is cut")
                            XCTAssertTrue(on(Rect(centre: at, size: Size(width: 2 * r, height: 2 * r))), what)
                            let back = seen.fit.undo(seen.map.places[i])
                            XCTAssertEqual(back.x, map.places[i].x, accuracy: 0.001); XCTAssertEqual(back.y, map.places[i].y, accuracy: 0.001)
                        }
                        for (area, label) in zip(seen.map.areas, plates.labels) {
                            let r = area.top.map { plates.radii[$0] }.max()! * NameLevels.growth(seen.scale)
                            XCTAssertTrue(on(NameLevels.rect(label, over: zoomed(area.label, seen.scale), radius: r)), "\(what): a group's name is cut")
                        }
                        // Drawn out, nobody comes nearer to anybody.
                        XCTAssertGreaterThanOrEqual(min(seen.fit.stretchX, seen.fit.stretchY), 1 - 1e-9, what)
                        XCTAssertLessThanOrEqual(max(seen.fit.stretchX, seen.fit.stretchY), WholeMap.most + 1e-9, what)
                    }
                }
            }
        }
        // As tall as an iPhone, not a band in the middle of it.
        for n in [25, 80, 200] {
            let cast = cast(n), map = WholeMap.place(cast, groups: PeopleGroups.make(cast), wide: false) { self.plates(cast, $0) }
            let seen = map.fitted(to: windows[0], plates: plates(cast, map)), ys = seen.map.places.map { $0.y * seen.scale }
            XCTAssertGreaterThan(ys.max()! - ys.min()!, windows[0].height * 0.8, "\(n) people")
        }
        XCTAssertEqual(place(cast(8)).fitted(to: Size(width: 0, height: 0), plates: plates(cast(8), place(cast(8)))).fit, WholeMap.Fit(), "no window yet")
    }

    func testPeopleWhoBelongTogetherStandTogether() {
        let cast = cast(80), map = place(cast), groups = PeopleGroups.make(cast)
        func away(_ a: Int, _ b: Int) -> Double { hypot(map.places[a].x - map.places[b].x, map.places[a].y - map.places[b].y) }
        for group in groups where group.members.count <= 6 {
            for a in group.members { for b in group.members { XCTAssertLessThan(away(a, b), 320, group.name) } }
        }
        let tied = cast.ties.map { away($0.a, $0.b) }.reduce(0, +) / Double(cast.ties.count)
        let all = cast.people.indices.flatMap { a in cast.people.indices.map { away(a, $0) } }.reduce(0, +) / Double(80 * 80)
        XCTAssertLessThan(tied, all * 0.75, "lines are shorter than chance would have them")
    }

    func testTheSamePictureEveryTime() {
        let once = place(cast(80))
        for _ in 0..<3 { XCTAssertEqual(place(cast(80, shuffled: true)).places, once.places, "whatever order the server sends") }
        // Opened again, from where everybody stood.
        let again = place(cast(80), kept: once.homes)
        XCTAssertEqual(again.places, once.places)
        XCTAssertEqual(again.homes, once.homes)
    }

    func testPlacesFromFurtherOnAreNotUsed() {
        let homes = place(cast(80)).homes, kept = WholeMap.Kept(revision: "r1", upto: 12, homes: homes)
        XCTAssertEqual(kept.homes(revision: "r1", upto: 12), homes)
        XCTAssertEqual(kept.homes(revision: "r1", upto: 20), homes, "reading on only adds")
        XCTAssertTrue(kept.homes(revision: "r1", upto: 11).isEmpty, "gone back: nothing hints at what comes")
        XCTAssertTrue(kept.homes(revision: "r2", upto: 20).isEmpty)
    }

    /// The story goes on: the ones on the map stay where they were, and the new ones find a place.
    func testReadingOnOnlyAdds() {
        var kept = place(cast(120, sections: 3)).homes, stayed = 0, seen = 0
        for section in 4..<30 {
            let now = cast(120, sections: section), map = place(now, kept: kept)
            for (name, home) in map.homes { if let was = kept[name] { seen += 1; if was.x == home.x && was.y == home.y { stayed += 1 } } }
            let rooms = map.places.map(room)
            for (i, a) in rooms.enumerated() { for b in rooms.dropFirst(i + 1) { XCTAssertFalse(a.intersects(b), "after section \(section)") } }
            XCTAssertEqual(Set(map.homes.keys), Set(now.people.map { TieLogic.key($0.name) }), "nobody is kept who isn't on the map")
            kept = map.homes
        }
        XCTAssertGreaterThan(seen, 500)
        XCTAssertGreaterThan(Double(stayed) / Double(seen), 0.95, "nearly everybody stays exactly where they were")
        XCTAssertLessThan(place(cast(120), kept: kept).size.height, place(cast(120)).size.height * 1.8, "and the map doesn't run away")
    }

    /// Grown chapter by chapter, which is how a reader comes to it, everybody is about as large on the
    /// screen as on a map made at once.
    func testAGrownMapFillsTheScreenToo() {
        for wide in [false, true] {
            for n in [25, 80] {
                var kept: [String: WholeMap.Home] = [:], grown: WholeMap?
                for section in 1...(n / 4 + 1) {
                    let now = cast(n, sections: section), map = WholeMap.place(now, groups: PeopleGroups.make(now), kept: kept, wide: wide) { self.plates(now, $0) }
                    (kept, grown) = (map.homes, map)
                }
                let all = cast(n), fresh = WholeMap.place(all, groups: PeopleGroups.make(all), wide: wide) { self.plates(all, $0) }
                guard let grown else { return XCTFail("no map") }
                for window in WholeMap.windows(wide: wide) {
                    let a = grown.fitted(to: window, plates: plates(all, grown)).scale, b = fresh.fitted(to: window, plates: plates(all, fresh)).scale
                    XCTAssertGreaterThan(a, b * 0.7, "\(n) people in \(window)")
                }
            }
        }
    }

    /// What is kept of another edition, or of a cast that has gone, does no harm.
    func testWhatWasKeptMayBeWrong() {
        let cast = cast(25)
        let odd = Dictionary(uniqueKeysWithValues: cast.people.map { (TieLogic.key($0.name), WholeMap.Home(x: 3, y: 3, groupX: 0, groupY: 0)) })
        let rooms = place(cast, kept: odd).places.map(room)
        for (i, a) in rooms.enumerated() { for b in rooms.dropFirst(i + 1) { XCTAssertFalse(a.intersects(b)) } }
        XCTAssertEqual(place(cast, kept: ["nobody": .init(x: 900, y: 900, groupX: 0, groupY: 0)]).places, place(cast).places)
    }

    // MARK: Names

    private func size(_ name: String, _ scale: Double) -> Size {
        let lines = CastMapLogic.nameLines(name)
        return Size(width: Double(lines.map(\.count).max() ?? 0) * 6.4 * scale, height: Double(lines.count) * 14 * scale)
    }

    private func zoomed(_ p: Point, _ z: Double) -> Point { Point(x: p.x * z, y: p.y * z) }

    func testNoNameLiesOnAnotherAtAnyZoom() {
        for n in [8, 25, 80, 200] {
            for scale in [1, 1.7] {
                let cast = cast(n), map = place(cast), groups = PeopleGroups.make(cast), radii = NameLevels.radii(cast), what = "\(n) people, text \(scale)"
                let sizes = cast.people.map { size($0.name, scale) }
                let labels = map.areas.map { area in
                    NameLevels.Label(at: area.label, size: Size(width: Double(groups[area.group].name.count) * 6.4 * scale, height: 14 * scale), radius: area.top.map { radii[$0] }.max() ?? 0)
                }
                let order = NameLevels.order(cast), leading = Set(order.prefix(NameLevels.leading))
                let levels = NameLevels.levels(places: map.places, radii: radii, names: sizes, order: order, dots: Array(cast.people.indices), labels: labels,
                                               leading: NameLevels.leading, near: NameLevels.near)
                XCTAssertLessThan(levels.people.map { $0 ?? .infinity }.max() ?? 0, 3, "\(what): going near enough shows every name")
                XCTAssertLessThan(levels.labels.max() ?? 0, 1.5, "\(what): and every group's")
                for z in stride(from: 0.08, through: 3.2, by: 0.04) {
                    let grow = NameLevels.growth(z)
                    var written: [Rect] = []
                    for (i, level) in levels.people.enumerated() where level ?? .infinity <= z {
                        let rect = NameLevels.rect(sizes[i], under: zoomed(map.places[i], z), radius: radii[i] * grow)
                        written.append(rect)
                        guard !leading.contains(i) else { continue }
                        for (d, p) in map.places.enumerated() where d != i {
                            let at = zoomed(p, z), r = radii[d] * grow * 0.7
                            XCTAssertFalse(rect.intersects(Rect(x: at.x - r, y: at.y - r, width: 2 * r, height: 2 * r)), "\(what): a name hides somebody at \(z)")
                        }
                    }
                    for (j, level) in levels.labels.enumerated() where level <= z { written.append(NameLevels.rect(labels[j].size, over: zoomed(labels[j].at, z), radius: labels[j].radius * grow)) }
                    for (i, a) in written.enumerated() { for b in written.dropFirst(i + 1) { XCTAssertFalse(a.intersects(b), "\(what): two names meet at \(z)") } }
                }
            }
        }
    }

    /// The whole map of eighty on a phone still says who it is about.
    func testFarOutTheMainPeopleAndTheGroupsAreNamed() {
        let cast = cast(80), map = place(cast), groups = PeopleGroups.make(cast), radii = NameLevels.radii(cast)
        let labels = map.areas.map { NameLevels.Label(at: $0.label, size: Size(width: Double(groups[$0.group].name.count) * 6.2, height: 14), radius: $0.top.map { radii[$0] }.max() ?? 0) }
        let levels = NameLevels.levels(places: map.places, radii: radii, names: cast.people.map { size($0.name, 1) }, order: NameLevels.order(cast), dots: Array(cast.people.indices),
                                       labels: labels, leading: NameLevels.leading, near: NameLevels.near)
        let fitted = min(393 / map.size.width, 560 / map.size.height)
        XCTAssertLessThanOrEqual(levels.people[NameLevels.order(cast)[0]] ?? .infinity, fitted, "the most connected first")
        XCTAssertGreaterThan(Double(levels.labels.filter { $0 <= fitted }.count), Double(labels.count) * 0.5, "most groups say who they are")
    }

    func testOnlyTheAskedForAreNamed() {
        let cast = cast(25), map = place(cast)
        let levels = NameLevels.levels(places: map.places, radii: NameLevels.radii(cast), names: cast.people.map { size($0.name, 1) }, order: [3, 5], dots: [3, 5], leading: 1)
        XCTAssertEqual(levels.people.compactMap { $0 }.count, 2)
        XCTAssertEqual(levels.people[3], 0, "somebody chosen always has their name")
    }

    func testWordsOnTheLinesAreClear() {
        let from = Point(x: 200, y: 200)
        let lines = (0..<10).map { i -> (a: Point, bend: Point, b: Point) in
            let to = Point(x: 200 + 180 * cos(Double(i) * 0.63), y: 200 + 180 * sin(Double(i) * 0.63))
            return (from, Point(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2), to)
        }
        let taken = [Rect(centre: from, size: Size(width: 90, height: 40))]
        let words = NameLevels.words(lines, sizes: lines.map { _ in Size(width: 60, height: 15) }, avoiding: taken)
        XCTAssertGreaterThan(words.compactMap { $0 }.count, 6)
        let all = taken + words.compactMap { $0 }
        for (i, a) in all.enumerated() { for b in all.dropFirst(i + 1) { XCTAssertFalse(a.intersects(b)) } }
    }

    // MARK: Touching

    func testWhatAFingertipMeans() {
        let dots = [(at: Point(x: 100, y: 100), radius: 8.0), (at: Point(x: 220, y: 100), radius: 8.0)]
        let names: [Rect?] = [Rect(x: 70, y: 110, width: 60, height: 14), nil], labels: [Rect?] = [Rect(x: 130, y: 60, width: 60, height: 14)]
        let lines = [(tie: 7, a: dots[0].at, bend: Point(x: 160, y: 130), b: dots[1].at)]
        func at(_ x: Double, _ y: Double) -> MapTouch? { MapTouch.find(at: Point(x: x, y: y), dots: dots, names: names, labels: labels, lines: lines) }
        XCTAssertEqual(at(101, 99), .person(0))
        XCTAssertEqual(at(75, 122), .person(0), "the name is them as well")
        XCTAssertEqual(at(240, 100), .person(1), "a fingertip beside")
        XCTAssertEqual(at(160, 66), .group(0))
        XCTAssertEqual(at(160, 117), .tie(7), "along the bent line")
        XCTAssertNil(at(160, 180), "nothing there")
        XCTAssertNil(MapTouch.find(at: Point(x: 0, y: 0), dots: [], names: [], labels: [], lines: []))
    }

    // MARK: The small drawing

    func testTheSketch() throws {
        let cast = cast(80), groups = PeopleGroups.index(PeopleGroups.make(cast), count: cast.people.count)
        let relations = PublicationRelations(upto: 9, edges: cast.ties.map { .init(a: cast.people[$0.a].name, b: cast.people[$0.b].name, kind: $0.kinds[0].rawValue) })
        let sketch = try XCTUnwrap(MapSketch.make(cast, groups: groups, relations: relations, here: PeopleHere()))
        XCTAssertTrue((3...9).contains(sketch.dots.count))
        XCTAssertTrue(sketch.dots.allSatisfy { (0.05...0.95).contains($0.x) && (0.05...0.95).contains($0.y) })
        XCTAssertTrue(sketch.lines.allSatisfy { sketch.dots.indices.contains($0.from) && sketch.dots.indices.contains($0.to) && $0.from != $0.to })
        XCTAssertEqual(sketch.lines.filter { $0.from == 0 }.count, sketch.dots.count - 1, "everybody around has a line to the middle")
        XCTAssertNil(MapSketch.make(Cast(people: [], ties: []), groups: [], relations: relations, here: PeopleHere()))
    }

    // MARK: Time

    func testQuickEnough() {
        for n in [25, 80, 200] {
            let start = Date()
            let cast = cast(n), groups = PeopleGroups.make(cast)
            let map = WholeMap.place(cast, groups: groups, aspect: 1), placed = Date()
            _ = NameLevels.levels(places: map.places, radii: NameLevels.radii(cast), names: cast.people.map { size($0.name, 1) }, order: NameLevels.order(cast), dots: Array(cast.people.indices))
            print("whole map of \(n): \(Int(placed.timeIntervalSince(start) * 1000)) ms, names \(Int(Date().timeIntervalSince(placed) * 1000)) ms")
            // Unoptimised here; the app's own build is many times faster.
            XCTAssertLessThan(Date().timeIntervalSince(start), 4)
        }
    }
}
