import XCTest
@testable import Novelette

final class BookAIFeaturesTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    private let people: [PublicationWho.Item] = [
        .init(name: "Wren Halloway", description: "A mapmaker.", mentions: 9, aliases: ["the cartographer"]),
        .init(name: "Doctor Émile Brandt", description: "The ship's doctor.", mentions: 3),
        .init(name: "Lena Brandt", description: "His sister.", mentions: 5),
        .init(name: "Lantern Hall", description: "The counting-house.", mentions: 2),
        .init(name: "Wren's father", description: "Lost at sea.", mentions: 1),
    ]

    func testSomeoneNewIsSaidPlainlyAndCanBeAskedAbout() {
        XCTAssertEqual(WhoLogic.find("Harrow", in: people), .unknown)
        XCTAssertEqual(WhoLogic.question(" Harrow\n"), "Who is Harrow?")
    }

    private func found(_ selection: String) -> [String] {
        if case .found(let items) = WhoLogic.find(selection, in: people) { return items.map(\.name) }
        return []
    }

    // MARK: Who is this?

    func testFindsWholePartialAndOtherNames() {
        XCTAssertEqual(found("Wren Halloway"), ["Wren Halloway"])
        XCTAssertEqual(found("Halloway’s"), ["Wren Halloway"], "a possessive is still the name")
        XCTAssertEqual(found("HALLOWAY,"), ["Wren Halloway"])
        XCTAssertEqual(found("Miss Halloway"), ["Wren Halloway"])
        XCTAssertEqual(found("cartographer"), ["Wren Halloway"], "another name of theirs")
        XCTAssertEqual(found("Emile Brandt"), ["Doctor Émile Brandt"], "accents don't matter")
        XCTAssertEqual(found("Lantern Hall"), ["Lantern Hall"])
        XCTAssertEqual(found("said Halloway"), ["Wren Halloway"], "a name inside a longer selection")
        XCTAssertEqual(found("asked the tired Halloway about Lantern Hall").sorted(), ["Lantern Hall", "Wren Halloway"])
    }

    func testAnAmbiguousNameListsEveryone() {
        XCTAssertEqual(found("Brandt"), ["Lena Brandt", "Doctor Émile Brandt"], "the one met most comes first")
        XCTAssertEqual(found("Wren").first, "Wren Halloway")
    }

    func testTitlesAndFirstNamesPointAtTheRightPerson() {
        XCTAssertEqual(found("Doctor Brandt").first, "Doctor Émile Brandt", "the title says which one")
        let court: [PublicationWho.Item] = [
            .init(name: "Mr Marlow", description: "", mentions: 4), .init(name: "King Aldric", description: "", mentions: 4),
            .init(name: "Anna", description: "", mentions: 4), .init(name: "Rose", description: "", mentions: 4),
        ]
        func names(_ text: String) -> [String] {
            if case .found(let items) = WhoLogic.find(text, in: court) { return items.map(\.name) }
            return []
        }
        XCTAssertEqual(names("Mrs Marlow"), [])
        XCTAssertEqual(names("Marlow"), ["Mr Marlow"])
        XCTAssertEqual(names("Prince Aldric"), [])
        XCTAssertEqual(names("Anna Jones"), ["Anna"], "nothing says she is somebody else")
        XCTAssertEqual(names("said Anna"), ["Anna"])
        XCTAssertEqual(names("Then Anna"), ["Anna"])
        XCTAssertEqual(names("the rose garden"), [])
        XCTAssertEqual(names("the Marlows"), ["Mr Marlow"], "the family")
    }

    private func who(_ selection: String, _ items: [(String, String?, [String]?)]) -> [String] {
        let list = items.map { PublicationWho.Item(name: $0.0, description: $0.1, mentions: 1, aliases: $0.2) }
        if case .found(let hits) = WhoLogic.find(selection, in: list) { return hits.map(\.name) }
        return []
    }

    func testAFirstNameAloneMatchesTheFullName() {
        let lena: [(String, String?, [String]?)] = [("Lena", "A diver.", nil), ("Mark", nil, nil)]
        for text in ["Lena Brandt", "said Lena Brandt", "Lena. She", "Lena’s", "“Lena,” she", "Then Lena", "Lena M. Brandt", "Lena's Hall", "lena", "Miss Lena Brandt"] {
            XCTAssertEqual(who(text, lena), ["Lena"], text)
        }
        XCTAssertEqual(who("Lena, Mark", lena).sorted(), ["Lena", "Mark"])
        XCTAssertEqual(who("Lena Marlowe", [("Lena", nil, ["Lena Brandt"])]), [], "her surname is known")
        XCTAssertEqual(who("Lena Marlowe", [("Lena", "Lena Brandt keeps the light.", nil)]), [])
        XCTAssertEqual(who("Lena Brandt", [("Lena", "Lena Brandt keeps the light.", nil)]), ["Lena"])
        XCTAssertEqual(who("Lizzy Bennet", [("Elizabeth Bennet", nil, ["Lizzy"])]), ["Elizabeth Bennet"])
        XCTAssertEqual(who("Lizzy Jones", [("Elizabeth Bennet", nil, ["Lizzy"])]), [])
    }

    func testASurnameAloneIsNotTheRelativesFirstName() {
        XCTAssertEqual(who("Anna Marlow", [("Mr Marlow", nil, nil), ("Anna", nil, nil)]), ["Anna"])
        XCTAssertEqual(who("Anna Brandt", [("Brandt", nil, ["Émile Brandt"])]), [], "his first name is known")
        XCTAssertEqual(who("said Émile Brandt", [("Brandt", nil, ["Émile Brandt"])]), ["Brandt"])
        XCTAssertEqual(who("Charles Marlow", [("Mr Marlow", nil, nil)]), ["Mr Marlow"], "it may be him, so he is shown")
        XCTAssertEqual(who("Then Marlow", [("Mr Marlow", nil, nil), ("Anna", nil, nil)]), ["Mr Marlow"])
    }

    func testOneOtherNameDoesNotHideAPerson() {
        XCTAssertEqual(who("Prince Henry", [("Henry", nil, ["Prince Hal", "King Henry"])]), ["Henry"])
        XCTAssertEqual(who("Mrs Smith", [("Mary M. Smith", nil, nil)]), ["Mary M. Smith"], "an initial, not Monsieur")
        XCTAssertEqual(who("Mrs Leroy", [("M. Leroy", nil, nil)]), [])
        XCTAssertEqual(who("said M. Leroy", [("Monsieur Leroy", nil, nil)]), ["Monsieur Leroy"])
    }

    func testSurnameFirstNames() {
        XCTAssertEqual(who("Kirigaya Suguha", [("Kazuto", nil, ["Kirigaya Kazuto"]), ("Suguha", nil, nil)]), ["Suguha"])
        XCTAssertEqual(who("Lin Feng", [("Lin Mei", nil, nil), ("Feng", nil, nil)]), ["Feng"])
    }

    func testShortTitlesAreTheSameTitle() {
        XCTAssertEqual(who("Doctor Brandt", [("Mrs Brandt", nil, nil), ("Dr Brandt", nil, nil)]).first, "Dr Brandt")
        XCTAssertEqual(who("Prof. Lind", [("Anna Lind", nil, nil), ("Professor Otto Lind", nil, nil)]).first, "Professor Otto Lind")
        XCTAssertEqual(who("Captain Reyes", [("Ana Reyes", nil, nil), ("Capt. Reyes", nil, nil)]).first, "Capt. Reyes")
        XCTAssertEqual(who("Mister Marlow", [("Mrs Marlow", nil, nil), ("Mr Marlow", nil, nil)]), ["Mr Marlow"])
    }

    func testANameEndingInSIsNotAFamily() {
        XCTAssertEqual(who("Lucas", [("Luca", nil, nil)]), [])
        XCTAssertEqual(who("Elias", [("Elia Brandt", nil, nil)]), [])
        XCTAssertEqual(who("Brandts", [("Elia Brandt", nil, nil)]), ["Elia Brandt"])
        XCTAssertEqual(who("the Brandts", [("Brandt", nil, nil)]), ["Brandt"])
        XCTAssertEqual(who("the Lins", [("Lin Mei", nil, nil)]), ["Lin Mei"])
    }

    func testNamesThatMustKeepMatching() {
        XCTAssertEqual(who("the captain", [("the Captain", nil, nil)]), ["the Captain"])
        XCTAssertEqual(who("O'Neil", [("Jack O’Neil", nil, nil)]), ["Jack O’Neil"])
        XCTAssertEqual(who("Jean-Luc", [("Jean-Luc Picard", nil, nil)]), ["Jean-Luc Picard"])
        XCTAssertEqual(who("d'Artagnan", [("d’Artagnan", nil, nil)]), ["d’Artagnan"])
        XCTAssertEqual(who("van Beethoven", [("Ludwig van Beethoven", nil, nil)]), ["Ludwig van Beethoven"])
        XCTAssertEqual(who("Анна", [("Анна Каренина", nil, nil)]), ["Анна Каренина"])
    }

    func testAnUnknownNameSaysSo() {
        XCTAssertEqual(WhoLogic.find("Marlowe", in: people), .unknown)
        XCTAssertEqual(WhoLogic.find("Wren Marlowe", in: people), .unknown, "a shared first name is not the same person")
        XCTAssertEqual(WhoLogic.find("  … ", in: people), .notAName)
        XCTAssertEqual(WhoLogic.find("it was a cold and quiet night over the harbour", in: people), .notAName)
        XCTAssertEqual(WhoLogic.find("Wren", in: []), .unknown)
    }

    func testWhoDecodesWithAndWithoutOtherNames() throws {
        let who = try decode(PublicationWho.self, #"{"upto":2,"items":[{"name":"A","aliases":["B"]},{"name":"C"}]}"#)
        XCTAssertEqual(who.items?.map(\.aliases), [["B"], nil])
    }

    // MARK: Switches

    func testEverythingStartsOnAndConnectionsGoWithWhosWho() throws {
        var state = AISwitchState()
        XCTAssertTrue(AIFeature.allCases.filter { !AISwitches.newest.contains($0) }.allSatisfy(state.shown.on))
        XCTAssertFalse(state.shown.on(.libraryAsk), "offered only once the server names it")
        XCTAssertTrue(try decode(AISwitches.self, #"{"enabled":true,"features":{"libraryAsk":true}}"#).on(.libraryAsk))
        state.set(.who, false)
        XCTAssertFalse(state.shown.on(.connections))
        XCTAssertTrue(state.shown.chosen(.connections), "its own choice is kept")
        state.set(enabled: false)
        XCTAssertFalse(AIFeature.allCases.contains(where: state.shown.on))
        XCTAssertTrue(state.shown.chosen(.ask), "and comes back with the master")
        let old = try decode(AISwitches.self, #"{"enabled":true,"features":{"ask":false}}"#)
        XCTAssertFalse(old.on(.ask))
        XCTAssertTrue(old.on(.lost), "a tool the server doesn't name is on")
    }

    func testAnOfflineChangeWaitsAndWins() {
        var state = AISwitchState()
        let then = Date(timeIntervalSince1970: 1_800_000_000)
        state.set(.lost, false, now: then)
        // Another device turned Ask off meanwhile: both changes hold.
        state.apply(AISwitches(enabled: true, features: ["ask": false, "lost": true]))
        XCTAssertFalse(state.shown.on(.lost))
        XCTAssertFalse(state.shown.on(.ask))
        XCTAssertEqual(state.unsent, AISwitchChange(enabled: nil, features: ["lost": false], changedAt: ["lost": PlaceLogic.stamp(then)]))
        // Sent, but changed again while it was on its way.
        let sent = state.unsent
        state.set(.lost, true)
        state.apply(AISwitches(enabled: true, features: ["ask": false, "lost": false]), sent: sent)
        XCTAssertTrue(state.shown.on(.lost))
        XCTAssertFalse(state.unsent.isEmpty)
        state.apply(AISwitches(enabled: true, features: ["ask": false, "lost": true]), sent: state.unsent)
        XCTAssertTrue(state.unsent.isEmpty)
        XCTAssertTrue(state.shown.on(.lost))
    }

    func testOnlyTheChangeIsSent() throws {
        var state = AISwitchState()
        state.set(.mood, false)
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(state.unsent)) as? [String: Any]
        XCTAssertEqual(json?.keys.sorted(), ["changedAt", "features"])
        XCTAssertEqual((json?["changedAt"] as? [String: String])?.keys.sorted(), ["mood"])
    }

    /// Flipped offline, then the other way on another device: the server keeps the later one, and
    /// its answer is what holds here too.
    func testAnOldOfflineChangeCanLose() {
        var state = AISwitchState()
        let then = Date(timeIntervalSince1970: 1_800_000_000)
        state.set(enabled: false, now: then)
        state.set(.ask, false, now: then.addingTimeInterval(1.5))
        XCTAssertEqual(state.unsent.changedAt?.count, 2)
        XCTAssertEqual(PlaceLogic.date(state.unsent.changedAt?["ask"]), then.addingTimeInterval(1.5))
        state.apply(AISwitches(enabled: true, features: ["ask": true]), sent: state.unsent)
        XCTAssertTrue(state.shown.on(.ask))
        XCTAssertEqual(state.unsent, AISwitchChange())
        // Off and on again while the first was on its way: the newer time still goes up.
        state.set(.ask, false, now: then)
        let sent = state.unsent
        state.set(.ask, false, now: then.addingTimeInterval(60))
        state.apply(AISwitches(enabled: true, features: ["ask": true]), sent: sent)
        XCTAssertFalse(state.shown.on(.ask))
        XCTAssertEqual(state.unsent.changedAt?["ask"], PlaceLogic.stamp(then.addingTimeInterval(60)))
    }

    func testEverySwitchHasAGroupAndALine() {
        XCTAssertEqual(Set(AIFeature.Group.allCases.flatMap(\.features).flatMap(\.together)), Set(AIFeature.allCases), "every switch is in one row")
        XCTAssertFalse(AIFeature.allCases.filter(\.isPart).contains { part in AIFeature.Group.allCases.flatMap(\.features).contains(part) }, "Ask and What to Read Next are one tool each")
        XCTAssertTrue(AIFeature.allCases.allSatisfy { !$0.title.isEmpty && $0.line.count < 70 })
    }

    // MARK: Briefs

    func testBriefDecodesAndSplitsIntoLines() throws {
        let b = try decode(BookBrief.self, """
        {"id":"lost-1","kind":"lost","status":"done","model":"claude","books":[],
         "parts":[{"title":"Who is here","text":"- Wren: a mapmaker\\n- The clerk\\n\\nBoth are tired."}]}
        """)
        XCTAssertTrue(b.isDone)
        XCTAssertEqual(BriefLogic.lines(b.parts?.first?.text ?? ""),
                       [.item(lead: "Wren", text: "a mapmaker"), .item(lead: nil, text: "The clerk"), .paragraph("Both are tired.")])
        XCTAssertEqual(BriefLogic.attribution(b), "Written by AI · Claude")
    }

    func testMessagesSayWhatToDo() {
        XCTAssertTrue(BriefLogic.message(for: .status(409), kind: .afterword).contains("finished"))
        XCTAssertTrue(BriefLogic.message(for: .status(409), kind: .lost).contains("Read a little"))
        XCTAssertTrue(BriefLogic.message(for: .status(403), kind: .lost).contains("Book AI"))
        XCTAssertTrue(BriefLogic.message(for: .network("x"), kind: .nextRead).contains("connect"))
        XCTAssertTrue(RefreshLogic.message(for: .status(500)).contains("unchanged"))
    }

    func testReadingTime() {
        XCTAssertEqual(BriefLogic.readingTime(3.5), "About 4 hours")
        XCTAssertEqual(BriefLogic.readingTime(0.6), "About an hour")
        XCTAssertNil(BriefLogic.readingTime(0))
    }

    func testRefreshStateAndWhenItWasMade() throws {
        let r = try decode(RecommendationsRefresh.self, #"{"state":"running","updatedAt":"2026-12-24T10:00:00Z","model":"claude"}"#)
        XCTAssertTrue(r.isWorking)
        let made = try XCTUnwrap(RecapLogic.date(r.updatedAt))
        XCTAssertEqual(RefreshLogic.updated(r.updatedAt, now: made.addingTimeInterval(20)), "Updated just now")
        XCTAssertEqual(RefreshLogic.updated(r.updatedAt, now: made.addingTimeInterval(3700)), "Updated 1 hour ago")
        XCTAssertEqual(RefreshLogic.updated(r.updatedAt, now: made.addingTimeInterval(3 * 86_400)), "Updated 3 days ago")
        XCTAssertNil(RefreshLogic.updated(nil))
    }
}
