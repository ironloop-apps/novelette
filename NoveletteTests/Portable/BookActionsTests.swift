import XCTest
@testable import Novelette

final class BookActionsTests: XCTestCase {
    private let allAI = Set(AIFeature.allCases)

    private func actions(_ facts: BookActionFacts, _ group: BookActionGroup) -> [BookAction] {
        BookActions.sections(facts).first { $0.group == group }?.actions ?? []
    }

    private func page(started: Bool = true, finished: Bool = false, ai: Set<AIFeature>? = nil,
                      offline: BookOfflineState = .none) -> BookActionFacts {
        BookActionFacts(context: .bookPage, ai: ai ?? allAI, started: started, finished: finished, hasContents: true,
                        offline: offline)
    }

    func testABookBegunListsEveryActionInThreeGroups() {
        var facts = page()
        facts.timelineReady = true
        facts.inSeries = true
        let sections = BookActions.sections(facts)
        XCTAssertEqual(sections.map(\.group), [.reading, .understand, .more, .book])
        XCTAssertEqual(actions(facts, .more), [.similar])
        XCTAssertEqual(actions(facts, .reading), [.read, .goTo, .find])
        XCTAssertEqual(actions(facts, .understand),
                       [.catchUp, .who, .timeline, .ask, .theories],
                       "no ending before the end")
        XCTAssertEqual(actions(facts, .book), [.finish, .startOver, .download])
    }

    func testAFinishedBookIsReadAgain() {
        func again(_ finished: Bool, _ progress: Double?, _ again: Bool = false) -> Bool { PlaceLogic.readsAgain(finished: finished, progress: progress, again: again) }
        XCTAssertTrue(again(true, 1))
        XCTAssertTrue(again(true, 0.92), "finished before the pages after the story")
        XCTAssertFalse(again(true, 0.3), "begun anew: read on from there")
        XCTAssertFalse(again(true, 0.92, true), "also near the end the second time")
        XCTAssertTrue(again(true, 1, true))
        XCTAssertFalse(again(false, 0.98))
        XCTAssertFalse(again(true, nil), "without a place it opens at the start anyway")
    }

    func testABookNotBegunOffersOnlyWhatNeedsNoPlace() {
        var facts = page(started: false)
        facts.inSeries = true
        facts.timelineReady = true
        XCTAssertEqual(actions(facts, .reading), [.read, .goTo], "nothing to find before the first page")
        XCTAssertEqual(actions(facts, .understand), [.catchUp], "the earlier volumes")
        XCTAssertEqual(actions(facts, .book), [.finish, .download], "nothing to start over")
        XCTAssertEqual(BookAction.read.title(started: false), "Read")
        XCTAssertEqual(BookAction.read.title(started: true), "Continue Reading")
        XCTAssertEqual(BookAction.read.title(started: true, again: true), "Read Again")

        facts.inSeries = false
        XCTAssertEqual(actions(facts, .understand), [], "nothing to catch up on before the first page")
    }

    func testOnlyWhatIsSwitchedOnIsListed() {
        let facts = page(ai: [.who, .ask])
        XCTAssertEqual(actions(facts, .understand), [.who, .ask])
        let none = page(ai: [])
        XCTAssertEqual(BookActions.sections(none).map(\.group), [.reading, .book], "no empty group")
        XCTAssertTrue(BookActions.strip(none).isEmpty)
        XCTAssertEqual(actions(page(ai: [.connections]), .understand), [], "the Cast Map is inside People, not an entry of its own")
    }

    func testTheEndingWaitsForTheEnd() {
        XCTAssertFalse(actions(page(), .understand).contains(.afterword))
        let finished = page(finished: true)
        XCTAssertEqual(actions(finished, .understand).last, .afterword)
        XCTAssertEqual(actions(finished, .book).first, .unfinish)
        var reader = BookActionFacts(context: .reader, ai: allAI)
        XCTAssertFalse(actions(reader, .understand).contains(.afterword))
        reader.atEnd = true
        XCTAssertTrue(actions(reader, .understand).contains(.afterword), "turned past the last page")
    }

    func testMoreLikeThisIsOnThePageAndInItsStripAtTheEnd() {
        XCTAssertEqual(actions(page(started: false), .more), [.similar], "of an unopened book too")
        XCTAssertFalse(BookActions.strip(page()).contains(.similar), "not while it is being read")
        XCTAssertEqual(BookActions.strip(page(finished: true)).last, .similar)
        XCTAssertEqual(actions(page(ai: [.who]), .more), [], "it goes with Recommendations")
        XCTAssertEqual(actions(BookActionFacts(context: .reader, ai: allAI), .more), [])
    }

    func testTheReaderHasTheSameMenuForItsOwnPlace() {
        var reader = BookActionFacts(context: .reader, ai: allAI, hasContents: true, offline: .current)
        reader.timelineReady = true
        XCTAssertEqual(actions(reader, .reading), [.goTo, .find], "the book is open already")
        XCTAssertEqual(actions(reader, .understand), [.catchUp, .who, .timeline, .ask, .theories],
                       "begun by being open; never Before You Start")
        XCTAssertEqual(actions(reader, .book), [.finish], "the copy being read isn't removed under it")
        reader.ai = [.series]
        XCTAssertEqual(actions(reader, .understand), [], "only earlier books are on, and there are none")
        reader.inSeries = true
        XCTAssertEqual(actions(reader, .understand), [.catchUp])
        reader.finished = true
        reader.offline = .none
        XCTAssertEqual(actions(reader, .book), [.download])
        XCTAssertTrue(BookActions.strip(reader).isEmpty, "the strip is the page's")
    }

    func testAnExplanationNobodyHasOpenedIsInTheMenuUntilItIs() {
        var reader = BookActionFacts(context: .reader, ai: allAI)
        XCTAssertFalse(actions(reader, .understand).contains(.explanation))
        reader.newExplanation = true
        XCTAssertEqual(actions(reader, .understand), [.catchUp, .who, .ask, .explanation, .theories], "after Ask")
        reader.ai.remove(.explain)
        XCTAssertFalse(actions(reader, .understand).contains(.explanation), "switched off since")
    }

    func testOfflineCopyActions() {
        XCTAssertEqual(Array(actions(page(offline: .none), .book).suffix(1)), [.download])
        XCTAssertEqual(Array(actions(page(offline: .downloading), .book).suffix(1)), [.cancelOffline])
        XCTAssertEqual(Array(actions(page(offline: .failed), .book).suffix(1)), [.retryOffline])
        XCTAssertEqual(Array(actions(page(offline: .current), .book).suffix(1)), [.removeOffline])
        XCTAssertEqual(Array(actions(page(offline: .outdated), .book).suffix(2)), [.updateOffline, .removeOffline])
    }

    func testTheStripLeadsWithTheThreeMostUsed() {
        var facts = page()
        facts.timelineReady = true
        XCTAssertEqual(BookActions.strip(facts), [.catchUp, .who, .ask, .theories, .timeline], "it comes late, and moves none of the others")
        facts.timelineReady = false
        XCTAssertEqual(BookActions.strip(facts), [.catchUp, .who, .ask, .theories], "a book told in order has no Timeline")
        XCTAssertTrue(BookActions.strip(page(started: false)).isEmpty, "nothing before the first page")
        facts.mapReady = true
        XCTAssertEqual(BookActions.strip(facts), [.catchUp, .who, .ask, .theories, .castMap], "a map found late is added at the end")
        facts.mapKnown = true
        XCTAssertEqual(BookActions.strip(facts), [.catchUp, .who, .castMap, .ask, .theories], "one known before is beside People")
    }

    func testTheCastMapIsBesidePeopleWhenThereIsOne() {
        var facts = page()
        XCTAssertFalse(actions(facts, .understand).contains(.castMap), "nobody is anything to anybody yet")
        facts.mapReady = true
        XCTAssertEqual(Array(actions(facts, .understand).prefix(3)), [.catchUp, .who, .castMap])
        facts.context = .reader
        XCTAssertEqual(Array(actions(facts, .understand).prefix(3)), [.catchUp, .who, .castMap], "in the reader too")
        facts.ai.remove(.connections)
        XCTAssertFalse(actions(facts, .understand).contains(.castMap), "it goes with its switch")
        var unread = page(started: false)
        unread.mapReady = true
        XCTAssertFalse(actions(unread, .understand).contains(.castMap))
    }

    func testTheWorldIsBesideTheTimelineWhereTheBookExplainsOne() {
        var facts = page()
        XCTAssertFalse(actions(facts, .understand).contains(.world), "not a word of it in a book that explains nothing")
        facts.timelineReady = true
        facts.world = .ready
        XCTAssertEqual(actions(facts, .understand), [.catchUp, .who, .timeline, .world, .ask, .theories])
        XCTAssertEqual(BookActions.strip(facts), [.catchUp, .who, .ask, .theories, .timeline, .world])
        facts.world = .writing
        XCTAssertTrue(actions(facts, .understand).contains(.world), "the menu can say that it is being written")
        XCTAssertFalse(BookActions.strip(facts).contains(.world), "a button can't")
        facts.ai.remove(.world)
        XCTAssertFalse(actions(facts, .understand).contains(.world))
        var unread = page(started: false)
        unread.world = .ready
        XCTAssertFalse(actions(unread, .understand).contains(.world))
    }

    func testOpenQuestionsAloneAreReasonEnoughForCatchUp() {
        var facts = page(ai: [.openQuestions])
        XCTAssertFalse(actions(facts, .understand).contains(.catchUp), "none raised")
        facts.inSeries = true
        XCTAssertFalse(actions(facts, .understand).contains(.catchUp), "earlier books are switched off")
        facts.hasQuestions = true
        XCTAssertTrue(actions(facts, .understand).contains(.catchUp))
        facts.ai = []
        XCTAssertFalse(actions(facts, .understand).contains(.catchUp))
    }

    func testEveryActionHasWordsAndAnIcon() {
        XCTAssertEqual(BookActions.understanding.map { $0.title(started: true) },
                       ["Catch Up", "People", "Cast Map", "Timeline", "How This World Works", "Ask", "Explanation", "My Theories", "After the Last Page"])
        for action in BookAction.allCases {
            XCTAssertFalse(action.title(started: true).isEmpty)
            XCTAssertFalse(action.icon.isEmpty)
        }
        XCTAssertTrue(BookActions.understanding.allSatisfy { !$0.features.isEmpty })
        for feature in [AIFeature.previously, .lost, .series] {
            XCTAssertTrue(actions(page(ai: [feature]), .understand).contains(.catchUp) == (feature != .series), "one switch is reason enough: \(feature)")
        }
    }

    func testTheSavedPlaceIsFoundAsTheReaderFindsIt() {
        func item(_ position: Int, _ id: String, _ href: String) -> PublicationReadingOrderItem {
            PublicationReadingOrderItem(position: position, resource: PublicationResource(id: id, href: href))
        }
        let order = [item(0, "a0", "ch0.xhtml"), item(1, "a1", "ch1.xhtml"), item(2, "a2", "ch2.xhtml")]
        XCTAssertEqual(BookActions.position(of: PublicationLocator(revisionId: "r", resourceId: "a1"), in: order), 1)
        XCTAssertEqual(BookActions.position(of: PublicationLocator(revisionId: "old", resourceId: "gone", href: "ch2.xhtml"), in: order), 2,
                       "imported again: the file name finds it")
        XCTAssertNil(BookActions.position(of: PublicationLocator(revisionId: "r", resourceId: "gone"), in: order))
        XCTAssertNil(BookActions.position(of: nil, in: order))
    }

    func testTheBookBeingReadKeepsItself() {
        func keeps(_ state: BookOfflineState, on: Bool = true, begun: Bool = true, finished: Bool = false, declined: Bool = false) -> Bool {
            state.keepsItself(on: on, begun: begun, finished: finished, declined: declined)
        }
        XCTAssertTrue(keeps(.none))
        XCTAssertTrue(keeps(.outdated), "a new version of the book")
        XCTAssertFalse(keeps(.none, on: false))
        XCTAssertFalse(keeps(.none, begun: false), "only opened")
        XCTAssertFalse(keeps(.none, finished: true))
        XCTAssertFalse(keeps(.none, declined: true), "removed by the person")
        for state in [BookOfflineState.current, .downloading, .failed] { XCTAssertFalse(keeps(state)) }
    }
}
