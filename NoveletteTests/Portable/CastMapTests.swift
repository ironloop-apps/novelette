import XCTest
@testable import Novelette

final class CastMapTests: XCTestCase {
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
        XCTAssertEqual(TieLogic.ties(of: "Edwin Holt", in: one).count, 2, "with everyone tied to either name")
        XCTAssertEqual(RelationsLogic.canonical(told, who: nil), told)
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
        XCTAssertFalse(CastMapLogic.worthAMap(CastMapLogic.cast(relations: nil, who: nil)))
        XCTAssertTrue(CastMapLogic.worthAMap(CastMapLogic.cast(relations: relations(12), who: nil)))
    }

    func testFamiliesFallTogether() {
        var edges: [PublicationRelations.Edge] = []
        for family in ["Ash", "Birch"] {
            for a in 0..<4 { for b in (a + 1)..<4 { edges.append(edge("\(family) \(a)", "\(family) \(b)", "family")) } }
        }
        edges.append(edge("Ash 0", "Birch 0", "enemy"))
        let cast = CastMapLogic.cast(relations: PublicationRelations(upto: 1, edges: edges), who: nil)
        let circles = CastMapLayout.circles(cast)
        XCTAssertEqual(circles.count, 2)
        for circle in circles { XCTAssertEqual(Set(circle.map { cast.people[$0].name.prefix(3) }).count, 1) }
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
