import XCTest
@testable import Novelette

final class AppPlaceTests: XCTestCase {
    func testTheSidebarHasAnEntryForEach() {
        XCTAssertEqual(AppPlace.allCases.map { $0.tab(in: .sidebar) },
                       ["library", "books", "updates", "history", "browse", "downloads", "words", "settings"], "in this order, Settings last")
    }

    func testANarrowWindowHasThePhonesFive() {
        for place in AppPlace.allCases {
            let tab = place.tab(in: .compact)
            XCTAssertTrue(AppPlace.tabs.contains(tab), "\(place) has a tab there")
            if tab == "settings", place != .settings { XCTAssertNotNil(place.settingsPage, "\(place) is found in Settings") }
        }
    }

    func testBooksIsPartOfTheLibraryWithoutASidebar() {
        XCTAssertEqual(AppPlace.books.tab(in: .bar), "library")
        XCTAssertEqual(AppPlace.chosen(tab: "library", in: .bar, shelf: .books), .books, "Library is the shelf last open")
        XCTAssertEqual(AppPlace.chosen(tab: "library", in: .sidebar, shelf: .books), .novels, "beside Books it is the novels")
        XCTAssertEqual(AppPlace.chosen(tab: "books", in: .sidebar, shelf: .novels), .books)
        XCTAssertNil(AppPlace.chosen(tab: "elsewhere", in: .bar, shelf: .novels))
    }

    /// Turned and back, or made narrow and wide again: the same place.
    func testAPlaceOutlastsEveryForm() {
        for place in AppPlace.allCases {
            for form in [AppPlace.Form.bar, .compact, .sidebar] {
                let shelf = place.shelf ?? .novels
                // What a tap on the tab it is under would choose, unless it is shown there for another.
                let under = AppPlace.chosen(tab: place.tab(in: form), in: form, shelf: shelf)
                XCTAssertTrue(under == place || (form == .compact && under == .settings), "\(place) in \(form)")
            }
        }
    }

    func testOpensWhereItWasLeft() {
        XCTAssertEqual(AppPlace.opening(saved: "words", shelf: .novels), .words)
        XCTAssertEqual(AppPlace.opening(saved: "novels", shelf: .books), .books, "the shelf was switched since")
        XCTAssertEqual(AppPlace.opening(saved: nil, shelf: .books), .books)
        XCTAssertEqual(AppPlace.opening(saved: "gone", shelf: .novels), .novels)
    }
}
