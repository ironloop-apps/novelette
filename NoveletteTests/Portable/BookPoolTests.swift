import XCTest
@testable import Novelette

final class BookPoolTests: XCTestCase {
    private func book(_ change: (inout PoolBook) -> Void = { _ in }) -> PoolBook {
        var b = PoolBook(id: "p1", title: "Salt Roads", author: "Ines Vale", year: 2019, pages: 352, rating: 4.12)
        change(&b)
        return b
    }

    func testASearchNeedsThreeLetters() {
        XCTAssertNil(PoolLogic.query("  ab "))
        XCTAssertNil(PoolLogic.query("12 34 56"), "numbers alone say nothing")
        XCTAssertEqual(PoolLogic.query("  a  ship\nthat thinks "), "a ship that thinks")
        XCTAssertNil(PoolLogic.query(String(repeating: "a", count: 501)))
        XCTAssertNil(PoolLogic.whyNot("  "))
        XCTAssertNil(PoolLogic.whyNot("dune"))
        XCTAssertEqual(PoolLogic.whyNot("1984")?.contains("3 letters"), true)
        XCTAssertEqual(PoolLogic.whyNot(String(repeating: "a", count: 501))?.contains("too long"), true)
    }

    func testTheLineAndWhereTheReaderIs() {
        XCTAssertEqual(PoolLogic.meta(book()), "Ines Vale · 2019 · 352 pages · ★ 4.1")
        XCTAssertEqual(PoolLogic.meta(book { $0.author = ""; $0.year = 0; $0.pages = 0; $0.rating = 0 }), "")
        XCTAssertNil(PoolLogic.standing(book()))
        XCTAssertNil(PoolLogic.standing(book { $0.status = "unread" }))
        XCTAssertEqual(PoolLogic.standing(book { $0.owned = true; $0.publicationId = "b"; $0.status = "unread" }), "In Your Library")
        XCTAssertEqual(PoolLogic.standing(book { $0.owned = true; $0.publicationId = "b"; $0.status = "reading" }), "In Your Library · Reading")
        XCTAssertEqual(PoolLogic.standing(book { $0.owned = true; $0.status = "read" }), "Read", "no copy to open")
        XCTAssertEqual(PoolLogic.standing(book { $0.status = "want-to-read" }), "Want to Read")
    }

    func testItsPageIsLaidOverWhatTheListHad() {
        let listed = book { $0.why = "Both are about the sea."; $0.description = "Short…" }
        let before = PoolLogic.suggestion(listed, page: nil, like: true)
        XCTAssertNil(before.number, "not looked up yet")
        XCTAssertEqual(before.reason, "Both are about the sea.")
        XCTAssertEqual(before.source, "like")
        let after = PoolLogic.suggestion(listed, page: book { $0.matched = true; $0.hardcoverId = 77; $0.cover = "c"; $0.description = "Long." }, like: false)
        XCTAssertEqual(after.number, 77)
        XCTAssertEqual(after.description, "Long.")
        XCTAssertEqual(after.cover, "c")
        XCTAssertEqual(after.reason, "Both are about the sea.", "the page doesn't carry it")
    }

    func testOnlyABookHardcoverHasCanBeFetched() {
        XCTAssertNil(PoolLogic.cannotGet(book { $0.matched = true; $0.hardcoverId = 5 }))
        XCTAssertNil(PoolLogic.cannotGet(book { $0.owned = true; $0.publicationId = "b" }))
        XCTAssertNotNil(PoolLogic.cannotGet(book { $0.owned = true }), "a way on is always said")
        XCTAssertEqual(PoolLogic.cannotGet(book { $0.matched = false })?.contains("doesn't have"), true)
        XCTAssertEqual(PoolLogic.cannotGet(book { $0.lookup = "unavailable" })?.contains("right now"), true)
    }

    func testTroubleIsSaidPlainly() {
        XCTAssertFalse(PoolLogic.trouble(APIError.status(501), in: .search).retry)
        XCTAssertEqual(PoolLogic.trouble(APIError.network("x"), in: .search).title, "Can't Connect")
        XCTAssertTrue(PoolLogic.trouble(APIError.network("x"), in: .similar).cutOff)
        XCTAssertTrue(PoolLogic.trouble(APIError.status(404), in: .search).title.contains("Update"), "an older server")
        XCTAssertEqual(PoolLogic.trouble(APIError.status(404), in: .similar).title, "Not Found")
        XCTAssertTrue(PoolLogic.trouble(APIError.status(500), in: .search).retry)
        XCTAssertEqual(PoolLogic.trouble(APIError.status(500), in: .similar).title, "Couldn't Load", "nothing was searched there")
        XCTAssertFalse(PoolLogic.trouble(APIError.unauthorized, in: .search).retry, "the same key fails again")
        XCTAssertFalse(PoolLogic.trouble(APIError.status(400), in: .search).retry)
        XCTAssertFalse(PoolLogic.trouble(APIError.status(500), in: .search).cutOff)
    }

    func testTheNoteUnderAList() {
        XCTAssertEqual(PoolLogic.note(SimilarBooks(meaning: false, items: []), waited: 0), "There's too little about this book to compare it by.")
        XCTAssertEqual(PoolLogic.note(SimilarBooks(meaning: true, items: []), waited: 0), "No books like this one were found.")
        XCTAssertEqual(PoolLogic.note(SimilarBooks(items: [book()], writing: true), waited: 10), "Writing why each one fits…")
        XCTAssertEqual(PoolLogic.note(SimilarBooks(items: [book()], writing: true), waited: 200)?.contains("later"), true)
        XCTAssertNil(PoolLogic.note(SimilarBooks(items: [book()]), waited: 0))
        XCTAssertEqual(PoolLogic.note(SimilarBooks(items: [book { $0.why = "Yes." }]), waited: 0), "Chosen and explained by AI")
    }

    func testAnAnswerIsRead() throws {
        let json = #"{"meaning":true,"poolDate":"2026-12-27","items":[{"id":"a","title":"T","author":"A","subjects":[],"owned":false}]}"#
        XCTAssertEqual(try JSONDecoder().decode(PoolSearch.self, from: Data(json.utf8)).items?.first?.id, "a")
    }
}
