import XCTest

/// Not part of the usual tours: finds what makes the novel page's menu stall. Opened after chapters
/// were selected further down the list, it stays half open and the app isn't idle for minutes (seen
/// on the iPhone and iPad simulators). Each test changes one thing. Run them with the profile
/// workflow, `video` on: it samples the app's threads at "SAMPLE NOW" and at each stall.
final class MenuStallTours: ScreenshotTests {
    func testScrolledOnly() {
        launch()
        openFirstNovel()
        app.swipeUp()
        openMenu("scrolled")
    }

    func testSelectedOnly() {
        launch()
        openFirstNovel()
        wait("novel.select").tap()
        wait("novel.selectDone").tap()
        openMenu("selected")
    }

    func testSelectedAndScrolled() {
        launch()
        openFirstNovel()
        wait("novel.select").tap()
        app.swipeUp()
        wait("novel.selectDone").tap()
        openMenu("selected and scrolled")
    }

    private func openMenu(_ after: String) {
        sleep(3)
        // Counted in the app: "page" its body's passes and what changed, "list.moved" the list's scroll
        // or size, "list.header" its header shown, "list.focus" the system asking it for focus.
        print("before \(after): \(element("app.animations").label)")
        print("SAMPLE NOW")
        let tapped = Date()
        wait("novel.more").tap()
        XCTAssertTrue(app.buttons["Select Chapters"].firstMatch.waitForExistence(timeout: 5))
        let took = Date().timeIntervalSince(tapped)
        print("menu \(after): \(String(format: "%.1f", took))s | \(element("app.animations").label)")
        XCTAssertLessThan(took, 20, "the menu opens and the app settles, \(after)")
        snap("menu-\(after)")
    }
}
