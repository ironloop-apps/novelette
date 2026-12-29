import XCTest

/// Books that aren't in the library: searched for from You Might Like, and the ones like a book.
final class BookPoolTours: ScreenshotTests {
    private var sides: [UIDeviceOrientation] { UIDevice.current.userInterfaceIdiom == .pad ? [.portrait, .landscapeLeft] : [.portrait] }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    private func books() {
        wait("library.shelf", 20)
        app.segmentedControls.buttons["Books"].tap()
        wait("shelf.continue", 15)
        sleep(1)
    }

    /// The same place on every side, looked at.
    private func look(_ name: String) {
        for side in sides {
            XCUIDevice.shared.orientation = side
            sleep(2)
            snap("pool-\(name)-\(side == .portrait ? "upright" : "sideways")")
        }
        XCUIDevice.shared.orientation = .portrait
        sleep(1)
    }

    private func type(_ words: String) {
        let field = app.searchFields.firstMatch
        // On an iPad held upright it is a magnifying glass until it is tapped.
        let glass = app.navigationBars.buttons["Search"].firstMatch
        if !field.exists, glass.waitForExistence(timeout: 5) { glass.tap() }
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        if app.buttons["Clear text"].exists {
            app.buttons["Clear text"].tap()
            sleep(1)
            // Turned before, an iPad folds the emptied field back into its glass.
            if !field.exists { glass.tap(); XCTAssertTrue(field.waitForExistence(timeout: 5)); field.tap() }
        }
        field.typeText(words)
    }

    func testAllBooksAreSearched() {
        launch(["-aiBooks"])
        books()
        scrollTo("shelf.discover.all").tap()
        wait("discover.updated")
        type("sea")
        XCTAssertTrue(wait("pool.row.pool-1", 10).label.contains("Oona Trell"))
        XCTAssertTrue(wait("pool.row.pool-2").label.contains("In Your Library"), "one that is here says so")
        look("results")

        // One that isn't here: its sheet, which can fetch it once it has been looked up.
        wait("pool.row.pool-1").tap()
        let get = wait("getsheet.get", 10)
        XCTAssertTrue(waitHittable(get))
        look("sheet")
        wait("getsheet.done").tap()
        XCTAssertTrue(element("getsheet.done").waitForNonExistence(timeout: 5))

        // One Hardcover doesn't have.
        scrollTo("pool.row.pool-4").tap()
        XCTAssertTrue(wait("getsheet.cannot", 10).label.contains("doesn't have"))
        XCTAssertFalse(element("getsheet.get").exists)
        look("sheet-cannot")
        wait("getsheet.done").tap()
        XCTAssertTrue(element("getsheet.done").waitForNonExistence(timeout: 5))

        // One that is here opens as itself.
        scrollTo("pool.row.pool-2", up: true).tap()
        XCTAssertTrue(wait("bookdetail.title", 10).label.contains("Notes from a Lighthouse"))
        app.navigationBars.buttons.matching(identifier: "BackButton").firstMatch.tap()
        XCTAssertTrue(wait("pool.row.pool-1").exists, "back at what was found")
    }

    func testNothingFoundAndTrouble() {
        // Turned with its search open, the 13-inch iPad lets the test tool wait a minute a step for an animation's end.
        executionTimeAllowance = 600
        launch(["-aiBooks"])
        books()
        scrollTo("shelf.discover.all").tap()
        wait("discover.updated")
        type("1984")
        wait("pool.short", 10)
        look("short")
        type("nowhere")
        wait("pool.none", 10)
        look("none")
        type("broken")
        XCTAssertTrue(wait("pool.trouble", 10).label.contains("problem"))
        XCTAssertTrue(app.buttons["Try Again"].exists)
        look("trouble")
        // Cleared, the suggestions are back.
        app.buttons["Clear text"].firstMatch.tap()
        XCTAssertTrue(wait("discover.updated", 10).exists)
    }

    func testMoreLikeThis() {
        launch(["-aiBooks", "-longText"])
        books()
        scrollTo("book.b-1").tap()
        wait("bookdetail.more", 10).tap()
        // A menu's rows go by their words.
        XCTAssertTrue(menuItem("book.similar", "More Like This").waitForExistence(timeout: 4))
        let entry = menuItem("book.similar", "More Like This")
        snap("pool-menu")
        entry.tap()
        XCTAssertTrue(wait("pool.row.pool-1", 10).exists, "the books at once")
        XCTAssertTrue(wait("similar.note").label.contains("Writing"))
        snap("pool-similar-writing")
        let written = expectation(for: NSPredicate(format: "label CONTAINS 'keeps the records'"), evaluatedWith: element("pool.row.pool-1"))
        wait(for: [written], timeout: 20)
        look("similar")
        wait("pool.row.pool-3").tap()
        XCTAssertTrue(waitHittable(wait("getsheet.get", 10)))
        XCTAssertTrue(scrollTo("getsheet.reason").label.contains("cold coast"))
        look("similar-sheet")
    }
}
