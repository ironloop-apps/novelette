import XCTest
@testable import Novelette

final class CastMapTests: XCTestCase {
    private typealias Layout = CastMapLayout

    /// A made-up cast: a few hubs, families around them, and `islands` of people who know nobody else.
    private func relations(_ n: Int, islands: Int = 0, sections: Int = 6) -> PublicationRelations {
        let kinds = RelationKind.allCases
        var edges: [PublicationRelations.Edge] = []
        func tie(_ a: Int, _ b: Int, _ k: Int) {
            guard a != b else { return }
            edges.append(.init(a: "Person \(a)", b: "Person \(b)", kind: kinds[k % kinds.count].rawValue, since: .init(position: max(a, b) * sections / max(n, 1))))
        }
        let main = n - islands * 3
        for i in 1..<max(main, 2) {
            tie(i, i / 5, i)
            tie(i, (i * 7) % max(main, 1), i / 2)
        }
        for s in 0..<islands { let at = main + s * 3; tie(at, at + 1, 0); tie(at + 1, at + 2, 2) }
        return PublicationRelations(upto: sections, nodes: nil, edges: edges)
    }

    func testOnePersonUnderTwoNamesIsOnTheMapOnce() {
        let who = PublicationWho(upto: 3, items: [
            .init(name: "Edwin Holt", description: "Keeps the light.", mentions: 5, aliases: ["Holt", "the captain"]),
            .init(name: "Mara Finch", description: "Sails.", mentions: 3, aliases: ["the captain"]),
        ])
        let told = PublicationRelations(upto: 3, nodes: [.init(name: "Holt", description: "Somebody."), .init(name: "Edwin Holt", description: "The keeper.")], edges: [
            .init(a: "Holt", b: "Mara Finch", kind: "ally"), .init(a: "Edwin Holt", b: "Ines", kind: "family"), .init(a: "The captain", b: "Ines", kind: "rival"),
        ])
        let one = RelationsLogic.canonical(told, who: who)
        XCTAssertEqual(one.nodes?.map(\.name), ["Edwin Holt"])
        XCTAssertEqual(one.nodes?.first?.description, "The keeper.")
        XCTAssertEqual(Set(CastMapLogic.cast(relations: one, who: who).people.map(\.name)), ["Edwin Holt", "Mara Finch", "Ines", "The captain"],
                       "a name two people go by is left alone")
        XCTAssertEqual(RelationsLogic.groups(for: "Edwin Holt", in: one).flatMap(\.entries).count, 2, "with everyone tied to either name")
        XCTAssertEqual(RelationsLogic.canonical(told, who: nil), told)
    }

    private func size(_ name: String) -> Layout.Size {
        let lines = CastMapLogic.nameLines(name)
        return .init(width: Double(lines.map(\.count).max() ?? 0) * 7 + 20, height: Double(lines.count) * 15 + 12)
    }

    private func place(_ cast: Cast, story: [Cast] = [], wide: Bool = true) -> Layout.Placement {
        Layout.place(cast, sizes: cast.people.map { size($0.name) }, aspect: Layout.aspect(wide: wide), story: story)
    }

    private func check(_ cast: Cast, _ p: Layout.Placement, _ what: String) {
        XCTAssertEqual(p.names.count, cast.people.count, what)
        XCTAssertEqual(p.lines.count, cast.ties.count, what)
        for (i, a) in p.names.enumerated() {
            XCTAssertTrue(a.minX >= 0 && a.minY >= 0 && a.maxX <= p.size.width && a.maxY <= p.size.height, "\(what): \(i) is on the map")
            for b in p.names.dropFirst(i + 1) { XCTAssertFalse(a.intersects(b), "\(what): names overlap") }
        }
        for (tie, line) in zip(cast.ties, p.lines) {
            XCTAssertGreaterThan(line.count, 1)
            XCTAssertEqual(line.first, Layout.Point(x: line[0].x, y: line[0].y))
            XCTAssertEqual(line[0].x, p.names[tie.a].midX, accuracy: 0.01)
            XCTAssertEqual(line[line.count - 1].y, p.names[tie.b].midY, accuracy: 0.01)
            for point in line { XCTAssertTrue(point.x >= 0 && point.y >= 0 && point.x <= p.size.width && point.y <= p.size.height, "\(what): a line leaves the map") }
            for (from, to) in zip(line, line.dropFirst()) {
                for (i, name) in p.names.enumerated() where i != tie.a && i != tie.b {
                    XCTAssertFalse(Layout.crosses(from, to, name), "\(what): a line runs through a name")
                }
            }
        }
    }

    func testEverySizeIsClear() {
        for (n, islands) in [(2, 0), (12, 0), (12, 2), (30, 0), (30, 4), (80, 0), (80, 6)] {
            for wide in [false, true] {
                let r = relations(n, islands: islands)
                let cast = CastMapLogic.cast(relations: r, who: nil)
                XCTAssertEqual(cast.people.count, n)
                check(cast, place(cast, wide: wide), "\(n) people, \(islands) islands")
                check(cast, place(cast, story: CastMapLogic.story(relations: r, who: nil), wide: wide), "\(n) people with the story")
            }
        }
    }

    func testHardCases() {
        check(Cast(people: [], ties: []), place(Cast(people: [], ties: [])), "nobody")
        func person(_ name: String) -> CastPerson { CastPerson(name: name, isGroup: false, firstPosition: 0, mentions: 0, ties: 0) }
        let strangers = Cast(people: (0..<20).map { person("Stranger \($0)") }, ties: [])
        check(strangers, place(strangers), "no ties at all")
        // Everybody knows everybody, with very long names.
        let long = (0..<14).map { person("The Honourable Company of Lamplighters and Bridge Wardens \($0)") }
        var ties: [CastTie] = []
        for a in 0..<14 { for b in (a + 1)..<14 { ties.append(CastTie(a: a, b: b, kinds: [.ally])) } }
        let knot = Cast(people: long, ties: ties)
        check(knot, place(knot), "a knot")
    }

    func testTheSameEveryTime() {
        let r = relations(30, islands: 2)
        let first = CastMapLogic.cast(relations: r, who: nil), story = CastMapLogic.story(relations: r, who: nil)
        let once = place(first, story: story)
        for _ in 0..<3 {
            var shuffled = r
            shuffled.edges = r.edges?.shuffled()
            let again = CastMapLogic.cast(relations: shuffled, who: nil)
            XCTAssertEqual(again, first, "whatever order the server sends")
            XCTAssertEqual(place(again, story: CastMapLogic.story(relations: shuffled, who: nil)), once)
        }
    }

    /// Reading on adds to the map; the people already on it stay about where they were.
    func testReadingOnKeepsTheMap() {
        let all = relations(40, sections: 10)
        func at(_ end: Int) -> [String: (Double, Double)] {
            var r = all
            r.edges = all.edges?.filter { ($0.since?.position ?? 0) <= end }
            let cast = CastMapLogic.shown(CastMapLogic.cast(relations: r, who: nil), count: 28)
            let p = place(cast, story: CastMapLogic.story(relations: r, who: nil))
            return Dictionary(uniqueKeysWithValues: zip(cast.people, p.names).map { ($0.name, ($1.midX / p.size.width, $1.midY / p.size.height)) })
        }
        var moves: [Double] = []
        for end in 4..<9 {
            let (before, after) = (at(end), at(end + 1))
            for (name, a) in before { if let b = after[name] { moves.append(((a.0 - b.0) * (a.0 - b.0) + (a.1 - b.1) * (a.1 - b.1)).squareRoot()) } }
        }
        moves.sort()
        XCTAssertGreaterThan(moves.count, 50)
        XCTAssertLessThan(moves[moves.count / 2], 0.15, "half of them move less than a seventh of the map")
    }

    func testQuick() {
        let r = relations(80, sections: 40)
        let start = Date()
        let cast = CastMapLogic.cast(relations: r, who: nil)
        _ = place(cast, story: CastMapLogic.story(relations: r, who: nil))
        // Unoptimised here; the app's own build is many times faster.
        XCTAssertLessThan(Date().timeIntervalSince(start), 20)
    }

    // MARK: Who is on it

    private func who(_ items: [(String, String?, Int)]) -> PublicationWho {
        PublicationWho(upto: 3, items: items.map { .init(name: $0.0, description: "About \($0.0)", mentions: $0.2, kind: $0.1) })
    }
    private func edge(_ a: String, _ b: String, _ kind: String, _ at: Int = 0) -> PublicationRelations.Edge {
        .init(a: a, b: b, kind: kind, since: .init(position: at))
    }

    func testPlacesStayOffAndPairsMerge() {
        let r = PublicationRelations(upto: 3, edges: [
            edge("Wren", "Clerk", "works-for"), edge("clerk ", "Wren", "family"), edge("Wren", "Clerk", "family"),
            edge("Wren", "The Hall", "works-for"), edge("Wren", "The city", "other"), edge("Wren", "Wren", "ally"),
        ])
        let cast = CastMapLogic.cast(relations: r, who: who([("Wren", "person", 5), ("Clerk", "person", 3), ("The Hall", "group", 9), ("The city", "place", 9)]))
        XCTAssertEqual(cast.people.map(\.name), ["Wren", "The Hall", "Clerk"])
        XCTAssertEqual(cast.ties.count, 2)
        XCTAssertEqual(cast.ties.first { cast.people[$0.b].name == "Clerk" }?.kinds, [.family, .worksFor])
        XCTAssertTrue(cast.people[1].isGroup)
        XCTAssertEqual(cast.people[0].description, "About Wren")
        XCTAssertEqual(CastMapLogic.summary(of: 0, in: cast), "Family 1 · Works for 2")
    }

    func testTooFewForAMap() {
        let two = CastMapLogic.cast(relations: relations(2), who: nil)
        XCTAssertFalse(CastMapLogic.worthAMap(two))
        XCTAssertFalse(CastMapLogic.worthAMap(CastMapLogic.cast(relations: nil, who: nil)))
        XCTAssertTrue(CastMapLogic.worthAMap(CastMapLogic.cast(relations: relations(12), who: nil)))
    }

    func testShownPeopleAllHaveATieAndStepsOnlyAdd() {
        let all = CastMapLogic.cast(relations: relations(80, islands: 5), who: nil)
        var before: Set<String> = []
        for count in [14, 26, 38, 50, 200] {
            let cast = CastMapLogic.shown(all, count: count)
            let names = Set(cast.people.map(\.name))
            XCTAssertTrue(before.isSubset(of: names), "Show More takes nobody away")
            XCTAssertGreaterThanOrEqual(names.count, min(count, 80))
            let tied = Set(cast.ties.flatMap { [$0.a, $0.b] })
            XCTAssertEqual(tied.count, cast.people.count, "nobody without a line")
            before = names
        }
        XCTAssertEqual(before.count, 80)
    }

    func testFamiliesFallTogether() {
        var edges: [PublicationRelations.Edge] = []
        for family in ["Ash", "Birch"] {
            for a in 0..<4 { for b in (a + 1)..<4 { edges.append(edge("\(family) \(a)", "\(family) \(b)", "family")) } }
        }
        edges.append(edge("Ash 0", "Birch 0", "enemy"))
        let cast = CastMapLogic.cast(relations: PublicationRelations(upto: 1, edges: edges), who: nil)
        let circles = Layout.circles(cast)
        XCTAssertEqual(circles.count, 2)
        for circle in circles { XCTAssertEqual(Set(circle.map { cast.people[$0].name.prefix(3) }).count, 1) }
        let p = place(cast)
        func distance(_ a: Int, _ b: Int) -> Double { hypot(p.names[a].midX - p.names[b].midX, p.names[a].midY - p.names[b].midY) }
        func mean(_ x: [Double]) -> Double { x.reduce(0, +) / Double(x.count) }
        let inside = circles.flatMap { c in c.flatMap { a in c.filter { $0 != a }.map { distance(a, $0) } } }
        let across = circles[0].flatMap { a in circles[1].map { distance(a, $0) } }
        XCTAssertLessThan(mean(inside), mean(across) * 0.7)
    }

    func testFilterPicksTheLinesKind() {
        let tie = CastTie(a: 0, b: 1, kinds: [.family, .enemy])
        XCTAssertEqual(CastMapLogic.drawn(tie, picked: []), .family)
        XCTAssertEqual(CastMapLogic.drawn(tie, picked: [.enemy]), .enemy)
        XCTAssertNil(CastMapLogic.drawn(tie, picked: [.ally]))
    }

    func testNamesOverLines() {
        XCTAssertEqual(CastMapLogic.nameLines("Wren"), ["Wren"])
        XCTAssertEqual(CastMapLogic.nameLines("Captain Ysolde Crake"), ["Captain", "Ysolde Crake"])
        XCTAssertEqual(CastMapLogic.nameLines("Ashdown Land and Reclamation Company").count, 3)
        XCTAssertEqual(CastMapLogic.nameLines(String(repeating: "x", count: 90)).joined().count, 59)
        XCTAssertEqual(CastMapLogic.nameLines(""), [""])
    }
}
