import XCTest

/// Drives every screen against the in-app sample server, asserts that each interaction
/// actually did something, and attaches a screenshot of each state for review.
/// Shared helpers. The tours live in subclasses so Xcode can run them on parallel simulators
/// (it splits work by class).
class ScreenshotTests: XCTestCase {
    var app: XCUIApplication!

    func launch(_ extra: [String] = []) {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments += ["-uiTesting"] + extra
        // iPad landscape runs (profile workflow, device: ipad-landscape).
        XCUIDevice.shared.orientation = ProcessInfo.processInfo.environment["NOVELETTE_LANDSCAPE"] == "1" ? .landscapeLeft : .portrait
        app.launch()
    }

    func snap(_ name: String) {
        let shot: XCTAttachment
        if onPad {
            guard let png = picture(name).flatMap({ UIImage(cgImage: $0).pngData() }) else { return }
            shot = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        } else {
            // An iPhone's is upright and whole as it comes.
            shot = XCTAttachment(screenshot: app.screenshot())
        }
        shot.name = name + ".png"
        shot.lifetime = .keepAlways
        add(shot)
    }

    // MARK: Pictures

    private var onPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// The screen as the reader sees it: upright, all of it, whichever way an iPad is held. The app's own
    /// screenshot of an iPad on its side is a canvas with the screen lying in it, its right quarter cut
    /// off and a quarter black; so it is taken from the screen, and turned the way the iPad is held.
    func picture(_ what: String, file: StaticString = #filePath, line: UInt = #line) -> CGImage? {
        guard var image = (onPad ? XCUIScreen.main.screenshot() : app.screenshot()).image.cgImage else {
            XCTFail("no picture of \(what)", file: file, line: line)
            return nil
        }
        guard onPad else { return image }
        if XCUIDevice.shared.orientation.isLandscape {
            if image.width < image.height {
                // The whole screen, as the device has it: its top is at the reader's left, or right.
                image = turned(image, left: XCUIDevice.shared.orientation == .landscapeLeft) ?? image
            } else if blackQuarter(of: image), !element("picture.close").exists, !element("cover.close").exists {
                // That canvas again. (A picture on the whole screen may well have black beside it.)
                XCTFail("the picture of \(what) is cut: a quarter of it is black", file: file, line: line)
            }
        }
        let window = app.frame, scale = UIScreen.main.scale, screen = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        // On its side the picture is as well, and nothing of the window is missing.
        XCTAssertEqual(screen.height, window.height, accuracy: 2, "the picture of \(what) is \(screen), the window \(window)", file: file, line: line)
        XCTAssertGreaterThan(screen.width, window.maxX - 2, "the picture of \(what) is \(screen), the window \(window)", file: file, line: line)
        guard window.width < screen.width - 2 else { return image }
        // Beside another app: only its own part, so that a share of the picture is one of the window.
        return image.cropping(to: CGRect(x: window.minX * scale, y: window.minY * scale, width: window.width * scale, height: window.height * scale)) ?? image
    }

    /// A quarter turn, to the left or to the right.
    private func turned(_ image: CGImage, left: Bool) -> CGImage? {
        let width = image.height, height = image.width
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.translateBy(x: left ? CGFloat(width) : 0, y: left ? 0 : CGFloat(height))
        context.rotate(by: left ? .pi / 2 : -.pi / 2)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    /// The picture in small, row by row from the top.
    private func small(_ image: CGImage, side: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return bytes
    }

    /// Whether nothing at all is drawn on the right or the left, not even the clock.
    private func blackQuarter(of image: CGImage) -> Bool {
        let side = 100, bytes = small(image, side: side)
        // Not to the very edge, where a pixel is mixed from both.
        return [77..<100, 0..<23].contains { (columns: Range<Int>) -> Bool in
            (0..<side).allSatisfy { row in columns.allSatisfy { column in (0..<3).allSatisfy { bytes[(row * side + column) * 4 + $0] == 0 } } }
        }
    }

    /// What the app says of its own animations. A reader covers the page that says it: nothing then, not a failed test.
    var animationsSaid: String { let said = element("app.animations"); return said.exists ? said.label : "" }

    func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @discardableResult
    func wait(_ id: String, _ timeout: TimeInterval = 8, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let e = element(id)
        XCTAssertTrue(e.waitForExistence(timeout: timeout), "\(id) did not appear", file: file, line: line)
        return e
    }

    var readerState: String { element("reader.state").label }

    /// iPad landscape shows two pages a screen, as Books does, and the reader state names
    /// the right-hand page: screen N ends on page 2N, or on the chapter's last page.
    var twoPages: Bool {
        ProcessInfo.processInfo.environment["NOVELETTE_LANDSCAPE"] == "1" && UIDevice.current.userInterfaceIdiom == .pad
    }

    /// The state text for the Nth screen of a chapter (1-based).
    func page(_ screen: Int) -> String {
        guard twoPages else { return "page \(screen) of" }
        let total = Int(readerState.components(separatedBy: " of ").last ?? "") ?? Int.max
        return "page \(min(screen * 2, total)) of"
    }

    func waitForState(containing text: String, timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if readerState.contains(text) { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTFail("reader state '\(readerState)' never contained '\(text)'", file: file, line: line)
    }

    /// The book's page has settled: its fonts are in and its page numbers stand. Before that the
    /// numbers are of a page still being laid out, and a turn is lost. `part`: the section's
    /// heading, when another section was asked for; the page before it counts as settled still.
    func waitForBookPage(_ part: String? = nil, timeout: TimeInterval = 40, file: StaticString = #filePath, line: UInt = #line) {
        if let part {
            XCTAssertTrue(app.webViews.descendants(matching: .any)[part].waitForExistence(timeout: timeout), "\(part) should render", file: file, line: line)
        }
        let settled = expectation(for: NSPredicate(format: "value CONTAINS 'shown=1'"), evaluatedWith: element("book.page"))
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: max(20, timeout)), .completed, "the book's page should settle", file: file, line: line)
    }

    /// The page's search field, ready to type in. On iPad the bar folds it into a Search button,
    /// and on iPhone it can be scrolled away.
    @discardableResult
    func openSearch(_ prompt: String? = nil, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let field = prompt.map { app.searchFields[$0] } ?? app.searchFields.firstMatch
        if !(field.exists && field.isHittable) {
            let button = app.navigationBars.buttons["Search"].firstMatch
            if button.exists { button.tap() } else { app.swipeDown() }
        }
        XCTAssertTrue(field.waitForExistence(timeout: 3), "the page has a search field", file: file, line: line)
        field.tap()
        return field
    }

    /// Back from a page of Settings; on a wide iPad the list is beside it all the time.
    func backToSettings() {
        if !element("settings.list").exists { app.navigationBars.buttons.firstMatch.tap() }
    }

    /// Swipes until a lazily built row exists and can be tapped.
    @discardableResult
    /// `up`: the row is above what shows (back from a page lower down), so look upward first.
    func scrollTo(_ id: String, up: Bool = false, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let e = element(id)
        // Inside a popover (iPad), swipe the popover: a swipe on the page behind closes it.
        // Settings on a wide iPad is a list beside its page: its rows scroll in the list.
        let pages = ["connection", "reader", "display", "categories", "ai", "dictionaries", "pronunciation", "wordbank",
                     "notifications", "background", "downloads", "storage", "logs"].map { "settings.\($0)" }
        let list = element("settings.list")
        let area: XCUIElement = app.popovers.firstMatch.exists ? app.popovers.firstMatch : pages.contains(id) && list.exists ? list : app
        // On iPad a sheet is a card, in the middle of the screen or in its lower half: only a drag
        // that starts on it scrolls it.
        let middle = UIDevice.current.userInterfaceIdiom == .pad
        let low: CGFloat = middle ? 0.7 : 0.85, high: CGFloat = middle ? 0.52 : 0.65
        // Short drags low on the screen: a half-height sheet's top edge sits mid-screen, where a
        // swipe tugs the sheet instead of scrolling it, and full swipes can skip over a row.
        func drag(_ from: CGFloat, _ to: CGFloat) {
            area.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from))
                .press(forDuration: 0.05, thenDragTo: area.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: to)))
        }
        // One in a row that scrolls sideways can be past the screen's edge, where asking whether it
        // can be tapped is an error.
        func canTap() -> Bool {
            guard e.exists else { return false }
            let screen = app.frame
            for _ in 0..<6 {
                let f = e.frame
                guard f.midY > 0, f.midY < screen.height, f.minX < -2 || f.maxX > screen.width + 2, f.width < screen.width else { break }
                let y = f.midY / screen.height, left = f.minX < 0
                app.coordinate(withNormalizedOffset: CGVector(dx: left ? 0.3 : 0.7, dy: y))
                    .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: left ? 0.7 : 0.3, dy: y)))
            }
            // The last points at the bottom are the system's, for going home: a tap there opens nothing.
            let at = CGPoint(x: e.frame.midX, y: e.frame.midY)
            return at.x > 0 && at.x < screen.width && at.y < screen.height - 24 && e.isHittable
        }
        var tries = 0
        if up { while !canTap() && tries < 16 { drag(high, low); tries += 1 } }
        tries = 0
        while !canTap() && tries < 12 { drag(low, high); tries += 1 }
        tries = 0
        if !up { while !canTap() && tries < 16 { drag(high, low); tries += 1 } }
        XCTAssertTrue(e.exists, "\(id) not found after scrolling", file: file, line: line)
        return e
    }

    /// With 25 people on the Cast Map and Wren chosen: she and the twelve she is tied to are on the map
    /// with their names, and none of them is under her card.
    func assertWrensPeopleAreClear(_ named: String, file: StaticString = #filePath, line: UInt = #line) {
        let map = wait("castmap.everyone").frame.insetBy(dx: -1, dy: -1), card = wait("castmap.card", 5).frame
        for who in ["Wren Halloway", "The clerk", "Isolde Halloway", "Corin Halloway", "Old Bram Halloway", "Lantern Hall", "Odalys Venn", "The harbour master", "Captain Ysolde Crake",
                    "Magister Orrin Thule", "Inspector Halvard Stroud", "Constable Ines Farrow", "Lady Perpetua Ashdown"] {
            let name = element("castmap.name.\(who)")
            guard name.exists else { XCTFail("\(named): \(who) is off the map", file: file, line: line); continue }
            let frame = name.frame
            XCTAssertFalse(frame.intersects(card), "\(named): \(who) at \(frame) is under the card at \(card)", file: file, line: line)
            XCTAssertTrue(map.contains(frame), "\(named): \(who) at \(frame) is cut by the edge of \(map)", file: file, line: line)
        }
    }

    /// Closes an iPad popover the way a person does: a tap outside it.
    func dismissPopover() {
        let region = app.otherElements["PopoverDismissRegion"]
        if region.exists { region.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.97)).tap() }
    }

    /// A tab: the bottom tab bar on iPhone, the tab bar at the top on iPad.
    func tab(_ name: String) -> XCUIElement {
        let bar = app.tabBars.buttons[name]
        // Upright on an 11-inch iPad one end of the row is behind an arrow.
        for arrow in ["Next Page", "Previous Page"] where app.buttons[arrow].exists {
            let there = app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch
            // Behind the arrow a tab still says it can be tapped: its frame runs on under it.
            guard !there.exists || !there.isHittable || there.frame.intersects(app.buttons[arrow].frame) else { break }
            app.buttons[arrow].tap()
            sleep(1)
        }
        return bar.exists ? bar : app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch
    }

    /// The app's own timings (excluding test-tool overhead) and its worst main-thread stall.
    var perf: String { element("perf.probe").label }


    /// The sheet's own surface, read off the screen in its left margin, is warm (red well over
    /// blue), as sepia is; white and glass are not.
    /// `inset`, `below`: where to look, for something smaller than a sheet.
    func assertSepia(under bar: XCUIElement, _ what: String, inset: CGFloat = 11, below: CGFloat = 160, file: StaticString = #filePath, line: UInt = #line) {
        guard let image = picture(what, file: file, line: line) else { return }
        // The keyboard's own keys are white and not ours.
        let keys = app.keyboards.firstMatch
        let end = keys.exists ? keys.frame.minY : app.frame.maxY
        let white = whiteShare(of: image, from: bar.frame.minY / app.frame.height, to: end / app.frame.height)
        XCTAssertLessThan(white, 0.05, "\(what): \(Int(white * 100))% of it is white, not the page's colour", file: file, line: line)
        let scale = CGFloat(image.width) / app.frame.width
        for y in [bar.frame.midY, min(bar.frame.maxY + below, end - 60)] {
            let spot = CGRect(x: (bar.frame.minX + inset) * scale, y: y * scale, width: 2, height: 2)
            var rgba = [UInt8](repeating: 0, count: 4)
            guard let cut = image.cropping(to: spot) else { return XCTFail("no pixel", file: file, line: line) }
            rgba.withUnsafeMutableBytes { buffer in
                let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                context?.draw(cut, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            XCTAssertGreaterThan(Int(rgba[0]) - Int(rgba[2]), 15, "\(what) is sepia at y \(Int(y)), not \(rgba)", file: file, line: line)
        }
    }

    /// How much of the screen below a height is plain white (a selected segment is; a card must not be).
    func whiteShare(of image: CGImage, from top: CGFloat, to bottom: CGFloat) -> Double {
        let side = 100, bytes = small(image, side: side)
        let first = min(side - 1, max(0, Int(top * CGFloat(side))))
        let last = min(side, max(first + 1, Int(bottom * CGFloat(side))))
        var white = 0
        for i in stride(from: first * side * 4, to: last * side * 4, by: 4) where bytes[i] > 248 && bytes[i + 1] > 248 && bytes[i + 2] > 246 { white += 1 }
        return Double(white) / Double((last - first) * side)
    }

    /// The first element whose identifier starts with a prefix, whatever the sort order.
    func first(_ prefix: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
    }

    func appTiming(_ name: String) -> Double? {
        perf.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix(name + "=") }
            .flatMap { Double($0.dropFirst(name.count + 1).dropLast()) }
    }

    /// Speed limits are reported in the log and attached to the run, but do not block a
    /// release: the numbers come from a shared CI simulator, not a phone.
    func reportSlow(_ value: Double, _ limit: Double, _ message: String) {
        guard value >= limit else { return }
        print("SLOW: \(message)")
        let note = XCTAttachment(string: message)
        note.name = "slow"
        note.lifetime = .keepAlways
        add(note)
    }

    /// The reader's kept place: "<chapter> <offset> | text from there", plus in scroll the top line.
    struct Place { var offset: Int; var text: String; var line: String }
    var place: Place {
        let label = element("reader.anchor").label
        let parts = label.components(separatedBy: " | ")
        let head = parts.first?.split(separator: " ") ?? []
        let rest = parts.dropFirst().joined(separator: " | ").components(separatedBy: " || line: ")
        return Place(offset: Int(head.last ?? "") ?? -1, text: rest.first ?? "", line: rest.count > 1 ? rest[1] : "")
    }

    /// Closes the reading settings: a tap outside the popover on iPad; on iPhone one drag down
    /// on the half-height sheet (it must close in one move, not scroll the form first).
    func closeReaderSettings() {
        if app.popovers.firstMatch.exists { dismissPopover() }
        else {
            XCTAssertTrue(element("settings.done").exists, "the settings sheet has a Done button")
            // One drag down on the panel's title bar closes it, whatever the form is scrolled to.
            let bar = app.navigationBars["Reading"]
            bar.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
                .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.98)))
        }
        XCTAssertTrue(app.navigationBars["Reading"].waitForNonExistence(timeout: 3), "the reading settings close")
    }

    /// Half under the settings popover's lower edge a row counts as in reach, but a tap there does nothing.
    func bringClear(_ row: XCUIElement) {
        let panel = app.popovers.firstMatch
        for _ in 0..<4 where panel.exists && row.frame.maxY > panel.frame.maxY - 60 {
            panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
                .press(forDuration: 0.05, thenDragTo: panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.52)))
            sleep(1)
        }
    }

    /// Switches a row of the reading settings off: on the switch itself, the row's words do nothing.
    /// Held for a moment, as a finger is. The test's own tap is up again after 0.07 s, and with the simulator's
    /// keyboard the system looks through the page for what could have the focus just then (0.2 s of the main
    /// thread, in UIFocusSystem, seen in a recording): the switch loses that tap.
    func holdSwitchOff(_ row: XCUIElement) {
        for _ in 0..<2 where (row.value as? String) != "0" {
            let inner = row.switches.firstMatch
            (inner.exists ? inner.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)) : row.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)))
                .press(forDuration: 0.35)
            sleep(2)
        }
    }

    /// A menu item, by its identifier where the app gives one, else by its title. A submenu's
    /// label can carry its subtitle after a comma ("Sort By, Latest Chapter").
    func menuItem(_ id: String?, _ title: String) -> XCUIElement {
        let predicate = id.map { NSPredicate(format: "identifier == %@ OR label == %@ OR label BEGINSWITH %@", $0, title, title + ",") }
            ?? NSPredicate(format: "label == %@ OR label BEGINSWITH %@", title, title + ",")
        let button = app.buttons.matching(predicate).firstMatch
        return button.exists ? button : app.descendants(matching: .any).matching(predicate).firstMatch
    }

    /// Opens the Library's More menu (select, layout, sort, filters), as Aidoku's library has.
    func openLibraryMore(file: StaticString = #filePath, line: UInt = #line) {
        wait("library.more", file: file, line: line).tap()
    }

    /// Opens a submenu of the Library's More menu.
    func openLibraryMenu(_ id: String?, _ title: String, file: StaticString = #filePath, line: UInt = #line) {
        openLibraryMore(file: file, line: line)
        let item = menuItem(id, title)
        XCTAssertTrue(item.waitForExistence(timeout: 3), "the More menu has \(title)", file: file, line: line)
        item.tap()
    }

    /// Starts selecting novels: Select is the first item of the More menu.
    func startSelecting(file: StaticString = #filePath, line: UInt = #line) {
        openLibraryMore(file: file, line: line)
        let select = menuItem("library.select", "Select")
        XCTAssertTrue(select.waitForExistence(timeout: 3), "the More menu offers Select", file: file, line: line)
        select.tap()
        XCTAssertTrue(wait("library.done", file: file, line: line).exists)
    }

    /// Closes an open menu with a tap in the grid's left margin, beside it: on iOS 26 a tap on the
    /// status bar leaves menus open.
    func closeMenu() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.6)).tap()
    }

    /// Brings up the reader's controls unless they're already up (they stay a while after a panel closes).
    /// The controls are the reader's navigation bar and bottom bar; hidden, their buttons are gone.
    func showControls() {
        if !element("reader.close").exists { tapAt(0.5, 0.3) }
    }

    /// From iOS 18 the readers open with the system zoom transition, which closes them with a
    /// swipe down; before it only the close button does.
    var swipeDownCloses: Bool {
        if #available(iOS 18, *) { return true } else { return false }
    }

    /// A swipe down from the upper part of the screen, as a person closes a zoomed reader.
    func swipeDownFromUpperScreen() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
    }

    /// Waits until an element can be tapped (it exists and nothing covers it).
    func waitHittable(_ e: XCUIElement, _ timeout: TimeInterval = 5) -> Bool {
        let hittable = expectation(for: NSPredicate(format: "exists == true AND hittable == true"), evaluatedWith: e)
        return XCTWaiter.wait(for: [hittable], timeout: timeout) == .completed
    }

    func tapAt(_ x: CGFloat, _ y: CGFloat) {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
    }

    func openFirstNovel() {
        wait("library.novel.n-ember").tap()
        wait("novel.title")
        XCTAssertTrue(app.staticTexts["The Ember Cartographer"].waitForExistence(timeout: 5))
    }

    // MARK: Tours
}

extension ScreenshotTests {
    /// ⌘F as the first key after a launch can get lost before the app hears of it (its key log stays empty,
    /// with the page holding the keys): pressed once more, as a person would. Said in the log when it was.
    func pressFind(until shown: () -> Bool) {
        for press in 1...2 {
            app.typeKey("f", modifierFlags: .command)
            let deadline = Date().addingTimeInterval(4)
            while !shown(), Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
            if shown() { return }
            print("FIND-KEY press \(press) came to nothing | \(perf)")
        }
    }
}

final class LibraryTours: ScreenshotTests {
    private var pad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    /// The Library's way to search: a field under the title on iPhone, on iPad a magnifying glass at
    /// the top right.
    private var search: XCUIElement { pad ? app.navigationBars.buttons["Search"].firstMatch : app.searchFields.firstMatch }

    func testLibraryTour() {
        launch()
        wait("library.novel.n-ember")
        sleep(1) // covers fade in
        snap("01-library")
        // Everything under the navigation bar shares its left edge.
        let edge = (pad ? app.navigationBars.staticTexts["Library"].firstMatch : search).frame.minX
        for (name, x) in [("shelf picker", element("library.shelf").frame.minX),
                          ("first column of covers", leftmostCover())] {
            XCTAssertEqual(x, edge, accuracy: 1.5, "\(name) should line up with the \(pad ? "title" : "search field")")
        }

        // Categories are a menu in the row above the covers, as in Aidoku: the category on show, with a chevron.
        wait("library.category").tap()
        snap("02a-library-category-menu")
        app.buttons["Plan to read"].firstMatch.tap()
        XCTAssertTrue(element("library.novel.n-lamp").waitForExistence(timeout: 3), "category filter should show its novels")
        XCTAssertFalse(element("library.novel.n-ember").exists, "category filter should hide other novels")
        XCTAssertTrue(element("library.category").label.contains("Plan to read"),
                      "the category menu names the category on show: \(element("library.category").label)")
        snap("02-library-category")
        wait("library.category").tap()
        app.buttons["All Novels"].firstMatch.tap()
        XCTAssertTrue(element("library.novel.n-ember").waitForExistence(timeout: 3))

        app.segmentedControls.buttons["Books"].tap()
        wait("book.b-1")
        sleep(1)
        XCTAssertTrue(element("book.b-1").label.contains("42%"), "progress is read out with the cover: \(element("book.b-1").label)")
        XCTAssertTrue(element("book.b-2").label.contains("Finished"), "finished books say so: \(element("book.b-2").label)")
        snap("03-books")
        openLibraryMenu("books.view", "View As")
        app.buttons["By Series"].tap()
        XCTAssertTrue(wait("books.group.The Lighthouse Years").exists, "books group by series")
        XCTAssertFalse(element("book.b-2").exists, "standalone books are not in a series shelf")
        snap("03b-books-by-series")
        openLibraryMenu("books.view", "View As")
        app.buttons["All Books"].tap()
        wait("book.b-2")
        element("book.b-1").tap()
        wait("bookdetail.title")
        sleep(1)
        snap("05-book-detail")

        // Offline package from the detail menu.
        wait("bookdetail.more").tap()
        app.buttons["Download for Offline"].tap()
        XCTAssertTrue(element("bookdetail.offline").waitForExistence(timeout: 10), "the book should be stored for offline reading")

        // Paged book reader: restored place, tap to turn, table of contents.
        wait("bookdetail.read").tap()
        // WebKit's page process can take tens of seconds to start on a loaded CI simulator
        // (the app's own work is ~0.1 s, printed below as book.data); the wait allows for it.
        XCTAssertTrue(app.webViews.descendants(matching: .any)["Part 2"].waitForExistence(timeout: 40), "book content should render")
        let pageLabel = wait("book.page")
        sleep(2)
        snap("06-book-reader-paged")
        let before = pageLabel.label
        // Controls start hidden, as in the chapter reader: a tap on the right edge turns the page; the middle shows them.
        tapAt(0.92, 0.5)
        sleep(1)
        snap("06b-book-reader-turned")
        tapAt(0.5, 0.4)
        wait("book.page")
        XCTAssertNotEqual(element("book.page").label, before, "tapping the right edge should turn the page [\(element("book.page").value ?? "")]")
        XCTAssertFalse(app.webViews.descendants(matching: .any)["Part 2"].isHittable, "the turned page no longer shows the section heading")
        // A drag follows the finger and settles on the next page, as chapters do.
        tapAt(0.5, 0.5) // hide the controls
        let turned = element("book.page").label
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)))
        // On a section's last page the drag loads the next section, which WebKit can take a while over on CI.
        let dragDeadline = Date().addingTimeInterval(40)
        while element("book.page").label == turned && Date() < dragDeadline { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
        XCTAssertNotEqual(element("book.page").label, turned, "dragging should turn the page [\(element("book.page").value ?? "")]")
        tapAt(0.5, 0.4)
        wait("book.contents").tap()
        wait("contents.nav-0")
        let here = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'contents.' AND selected == true"))
        XCTAssertEqual(here.count, 1, "contents marks the section being read")
        snap("06c-book-contents")
        element("contents.nav-0").tap()
        let deadline = Date().addingTimeInterval(40) // a section switch loads a new page in WebKit
        while !element("book.page").label.hasPrefix("Page 1 of") && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
        XCTAssertTrue(element("book.page").label.hasPrefix("Page 1 of"),
                      "contents should jump to the first part, got \(element("book.page").label) [\(element("book.page").value ?? "")]")
        snap("07-book-reader-contents-jump")
        // The controls leave with the jump, and a tap brings them back and puts them away.
        XCTAssertTrue(element("book.close").waitForNonExistence(timeout: 5), "the controls go after a jump")
        tapAt(0.5, 0.5)
        XCTAssertTrue(wait("book.close").exists, "the controls show a close button")
        if element("book.close").exists { tapAt(0.5, 0.5) }
        XCTAssertTrue(element("book.close").waitForNonExistence(timeout: 3), "a tap on the page hides the bars")
        let web = wait("book.web")
        if swipeDownCloses {
            // From the bare page, as in Books: the system's zoom dismissal, back into the cover.
            swipeDownFromUpperScreen()
            XCTAssertTrue(web.waitForNonExistence(timeout: 5), "swiping down closes the book | app: \(perf)")
        } else {
            tapAt(0.5, 0.4)
            wait("book.close").tap()
            XCTAssertTrue(web.waitForNonExistence(timeout: 5), "the close button closes the book")
        }
        XCTAssertTrue(wait("bookdetail.title").exists, "closing the book returns to its page")
        print("book opened | app: \(perf)")
        app.navigationBars.buttons.firstMatch.tap()
        wait("book.b-1")
        sleep(1) // let the shelf settle: a press during the transition lands as a tap and opens the book
        element("book.b-1").press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Remove Offline Copy"].waitForExistence(timeout: 3), "book menu should offer removing the offline copy")
        snap("08-book-context-menu")
        app.buttons["Mark as Finished"].tap()
        app.segmentedControls.buttons["Novels"].tap()

        element("library.novel.n-tide").press(forDuration: 1.0)
        XCTAssertTrue(app.buttons["Remove from Library"].waitForExistence(timeout: 3), "context menu should open")
        XCTAssertTrue(app.buttons["Migrate Source"].exists)
        snap("04-library-context-menu")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Categories'")).firstMatch.tap()
        let favourites = wait("categories.pick.Favourites")
        favourites.tap()
        XCTAssertTrue(favourites.isSelected, "tapping a category row should check it")
        snap("09-category-picker")
        wait("categories.save").tap()
    }

    /// Books curl like chapters when Curl is chosen, and Sepia bars stay sepia.
    func testBookCurlInSepia() {
        launch(["-readerTurn", "curl", "-readerTheme", "sepia"])
        wait("library.novel.n-ember")
        app.segmentedControls.buttons["Books"].tap()
        wait("book.b-1").tap()
        wait("bookdetail.read").tap()
        XCTAssertTrue(app.webViews.descendants(matching: .any)["Part 2"].waitForExistence(timeout: 40), "book content should render")
        let pageLabel = wait("book.page")
        sleep(2)
        tapAt(0.5, 0.4)
        wait("book.close")
        sleep(1)
        snap("06s-book-sepia-chrome")
        tapAt(0.5, 0.4)
        sleep(1)
        let before = pageLabel.label
        tapAt(0.92, 0.5)
        snap("06c-book-curl-mid-turn")
        sleep(2)
        snap("06d-book-curl-turned")
        tapAt(0.5, 0.4)
        XCTAssertNotEqual(wait("book.page").label, before, "a curl turns the page [\(element("book.page").value ?? "")]")
        XCTAssertFalse(app.webViews.descendants(matching: .any)["Part 2"].isHittable, "the turned page no longer shows the section heading")
        // And back, from the bottom middle (the edges both read forward by default).
        tapAt(0.5, 0.4)
        tapAt(0.5, 0.88)
        sleep(2)
        // The page number, not the total: the total can settle once the book's fonts arrive.
        XCTAssertEqual(element("book.page").label.components(separatedBy: " of ").first, before.components(separatedBy: " of ").first,
                       "curling back returns to the first page")
    }

    /// Book curls follow the finger, as in Apple Books: a slow drag held halfway keeps the
    /// page half curled (checked on the recording), and letting go turns it, forward and back.
    func testBookCurlFollowsFinger() {
        launch(["-readerTurn", "curl"])
        wait("library.novel.n-ember")
        app.segmentedControls.buttons["Books"].tap()
        wait("book.b-1").tap()
        wait("bookdetail.read").tap()
        XCTAssertTrue(app.webViews.descendants(matching: .any)["Part 2"].waitForExistence(timeout: 40), "book content should render")
        let first = wait("book.page").label.components(separatedBy: " of ").first ?? ""
        // The pictures of the neighbouring pages are made once the page settles.
        sleep(3)
        print("book curl hold: drag starts")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.6))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.55)),
                   withVelocity: .slow, thenHoldForDuration: 2.5)
        sleep(2)
        let second = element("book.page").label.components(separatedBy: " of ").first ?? ""
        print("book curl hold: first \(first), after drag \(second)")
        XCTAssertNotEqual(second, first, "a curl dragged past halfway turns the page")
        sleep(2)
        print("book curl hold back: drag starts")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.6))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.55)),
                   withVelocity: .slow, thenHoldForDuration: 2.5)
        sleep(2)
        let back = element("book.page").label.components(separatedBy: " of ").first ?? ""
        print("book curl hold back: after drag \(back)")
        XCTAssertEqual(back, first, "curling back returns to the first page")
    }

    /// Books in Slide, going back: by tap and by a held drag. The recording is the check that
    /// the page sliding in is the previous one from its first frame; the page number is checked here.
    func testBookSlideBack() {
        launch(["-readerTurn", "slide"])
        wait("library.novel.n-ember")
        app.segmentedControls.buttons["Books"].tap()
        wait("book.b-1").tap()
        wait("bookdetail.read").tap()
        XCTAssertTrue(app.webViews.descendants(matching: .any)["Part 2"].waitForExistence(timeout: 40), "book content should render")
        let pageLabel = wait("book.page")
        sleep(2)
        // The book opens at its saved place. Two turns must stay inside the section: crossing
        // into the next one loads it, and that's not what this test is about.
        for _ in 0..<4 {
            let numbers = pageLabel.label.split(separator: " ").compactMap { Int($0) }
            guard numbers.count == 2, numbers[1] - numbers[0] < 2, numbers[0] > 1 else { break }
            tapAt(0.5, 0.88)
            sleep(2)
        }
        let first = pageLabel.label.components(separatedBy: " of ").first ?? ""
        tapAt(0.92, 0.5)
        sleep(2)
        tapAt(0.92, 0.5)
        sleep(2)
        let third = element("book.page").label.components(separatedBy: " of ").first ?? ""
        print("book slide: first \(first), after two turns \(third)")
        XCTAssertNotEqual(third, first, "two taps turn the page")
        print("book slide back: tap")
        tapAt(0.5, 0.88)
        sleep(2)
        let second = element("book.page").label.components(separatedBy: " of ").first ?? ""
        print("book slide back: after tap \(second)")
        XCTAssertNotEqual(second, third, "a tap at the bottom middle goes back")
        print("book slide back: drag")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.5)),
                   withVelocity: .slow, thenHoldForDuration: 1.5)
        sleep(2)
        let back = element("book.page").label.components(separatedBy: " of ").first ?? ""
        print("book slide back: after drag \(back)")
        XCTAssertEqual(back, first, "dragging back returns to the first page")
    }

    /// Reopening a book lands on the same page, with the same words at its top: after
    /// closing it, and after leaving the app and having it closed in the background.
    func testBookReopensOnSamePage() {
        // One data folder for both launches, so the relaunch finds what the first one saved.
        let storeSuite = UUID().uuidString
        launch(["-readerTurn", "slide", "-storeSuite", storeSuite])
        // The value goes on after the first words with how often the page was tapped, which starts
        // over with each opening.
        func place() -> (page: String, top: String, shown: Bool) {
            let e = element("book.page")
            let value = (e.value as? String) ?? ""
            let after = value.components(separatedBy: " top=")
            let top = after.count > 1 ? after[after.count - 1].components(separatedBy: " taps=")[0] : ""
            return (e.label, top, value.contains("shown=1"))
        }
        // WebKit can take tens of seconds to start on CI; then fonts load after the first
        // layout, and the place has to survive that reflow.
        func waitForFirstWords() {
            let deadline = Date().addingTimeInterval(45)
            while Date() < deadline {
                if !place().top.isEmpty { break }
                sleep(1)
            }
            sleep(4)
        }
        func openBook() {
            // The relaunch (-keepShelf) opens on the Books shelf, where no novel shows: wait for
            // the shelf picker, then pick Books (already chosen after the relaunch).
            wait("library.shelf", 15)
            app.segmentedControls.buttons["Books"].tap()
            wait("book.b-1").tap()
            wait("bookdetail.read").tap()
            XCTAssertTrue(wait("book.page", 40).exists, "the book should open")
            waitForFirstWords()
        }
        // A reading taken while a page or section is still loading is stale: take one that holds.
        func steadyPlace() -> (page: String, top: String, shown: Bool) {
            var last = place()
            for _ in 0..<10 {
                sleep(2)
                let now = place()
                if now == last { return now }
                last = now
            }
            return last
        }
        openBook()
        // Up to the section's last page without crossing into the next one. In the sample book
        // that page starts with words that also appear earlier in the section.
        let opened = steadyPlace()
        print("book place opened: \(opened)")
        let numbers = opened.page.split(separator: " ").compactMap { Int($0) }
        let turns = numbers.count == 2 ? min(2, numbers[1] - numbers[0]) : 1
        for _ in 0..<turns { tapAt(0.92, 0.5); sleep(2) }
        let left = steadyPlace()
        print("book place left: \(left) | \(element("book.page").value ?? "")")
        XCTAssertFalse(left.top.isEmpty, "the page reports its first words")

        // Close and reopen.
        tapAt(0.5, 0.4)
        wait("book.close").tap()
        wait("bookdetail.read").tap()
        XCTAssertTrue(wait("book.page", 40).exists)
        waitForFirstWords()
        let reopened = steadyPlace()
        print("book place reopened: \(reopened) | \(element("book.page").value ?? "")")
        XCTAssertEqual(reopened.page, left.page, "reopening shows the same page")
        XCTAssertEqual(reopened.top, left.top, "reopening shows the same first words")
        XCTAssertTrue(left.shown && reopened.shown, "the page shows")

        // Turn once more, leave the app straight away, and have it closed in the background.
        tapAt(0.5, 0.88) // back a page (bottom middle)
        sleep(1)
        let leftAgain = place()
        XCUIDevice.shared.press(.home)
        sleep(2)
        app.terminate()
        launch(["-readerTurn", "slide", "-storeSuite", storeSuite, "-keepShelf"])
        XCTAssertTrue(wait("book.page", 40).exists, "the book that was open is open again")
        waitForFirstWords()
        let relaunched = steadyPlace()
        print("book place after relaunch: \(leftAgain) -> \(relaunched) | \(element("book.page").value ?? "")")
        XCTAssertEqual(relaunched.page, leftAgain.page, "after the app is closed in the background, the same page")
        XCTAssertEqual(relaunched.top, leftAgain.top, "after the app is closed in the background, the same first words")
        XCTAssertTrue(relaunched.shown, "the page shows")
    }

    /// The picker moves between Novels and Books, and the Library reopens on the shelf it was left on.
    func testShelfSwipeAndRestore() {
        launch()
        wait("library.novel.n-ember")
        let books = wait("library.shelf").buttons["Books"]
        books.tap()
        XCTAssertTrue(wait("book.b-1").exists, "the picker shows the Books shelf")
        XCTAssertTrue(books.isSelected)
        sleep(1)
        app.terminate()
        launch(["-keepShelf"])
        XCTAssertTrue(wait("book.b-1", 15).exists, "the Library reopens on Books")
        XCTAssertTrue(wait("library.shelf").buttons["Books"].isSelected)
    }

    /// Reopened on Books, the shelf rests at its top (title, search, picker out), as Novels does,
    /// also while the server's answer is still on its way.
    func testBooksShelfOpensAtTop() {
        // With the AI shelves too, which the header grows to fit once they arrive.
        launch(["-aiBooks"])
        wait("library.novel.n-ember")
        wait("library.shelf").buttons["Books"].tap()
        XCTAssertTrue(wait("shelf.continue.b-1").exists, "Continue Reading leads the Books shelf")
        // Back and forth: the header changes height with each switch.
        for name in ["Novels", "Books"] {
            sleep(1)
            print("metrics: before \(name) | \(element("library.metrics").label)")
            wait("library.shelf").buttons[name].tap()
            for i in 0..<3 {
                print("metrics: \(name) +\(i) | \(element("library.metrics").label)")
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
        sleep(3) // the shelf and the books are saved on the device now
        app.terminate()
        launch(["-keepShelf", "-slowNetwork", "-aiBooks", "-pickerTrace"])
        XCTAssertTrue(wait("library.shelf", 15).buttons["Books"].isSelected, "the Library reopens on Books")
        // Continue Reading stays put under the picker while the AI shelves arrive below it.
        let start = Date()
        var gaps: [CGFloat] = []
        while Date().timeIntervalSince(start) < 6 {
            let first = element("shelf.continue.b-1")
            if first.exists { gaps.append(first.frame.minY - element("library.shelf").frame.maxY) }
            print("metrics: books +\(Int(Date().timeIntervalSince(start)))s gap \(gaps.last ?? -1) | \(element("library.metrics").label)")
            Thread.sleep(forTimeInterval: 0.2)
        }
        XCTAssertFalse(gaps.isEmpty, "Continue Reading shows after a relaunch")
        XCTAssertLessThan((gaps.max() ?? 0) - (gaps.min() ?? 0), 3, "Continue Reading moved while the shelves loaded: \(gaps)")
        snap("02c-books-reopened")
        XCTAssertTrue(search.isHittable, "search is out on Books")
        XCTAssertTrue(element("library.shelf").isHittable, "the shelf picker is out on Books")

        // Away to another tab and back, untouched and after a small drag: the search field stays
        // out (on a phone it came back folded).
        for round in ["untouched", "dragged"] {
            if round == "dragged" {
                let grid = app.collectionViews.firstMatch
                grid.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
                    .press(forDuration: 0.1, thenDragTo: grid.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65)))
                sleep(1)
            }
            print("metrics: before tab \(round) | \(element("library.metrics").label)")
            tab("Browse").tap()
            sleep(1)
            tab("Library").tap()
            for i in 0..<3 {
                print("metrics: tab \(round) +\(i) | \(element("library.metrics").label)")
                Thread.sleep(forTimeInterval: 0.4)
            }
            snap("02d-library-tab-return-\(round)")
            XCTAssertTrue(search.isHittable, "search is out after a tab switch (\(round))")
        }
    }

    /// The AI shelves arrive long after the books: Continue Reading stays where it is, and the
    /// row grows with them rather than after the next server call.
    func testBooksShelfStaysPutAsShelvesArrive() {
        launch(["-aiBooks", "-slowShelves"])
        wait("library.shelf", 15).buttons["Books"].tap()
        wait("shelf.continue.b-1", 15)
        XCTAssertFalse(element("shelf.next").exists, "the shelves have not arrived yet")
        var before: [CGFloat] = [], after: [CGFloat] = []
        let start = Date()
        while Date().timeIntervalSince(start) < 45, after.count < 8 {
            let arrived = element("shelf.next").exists
            let first = element("shelf.continue.b-1")
            XCTAssertTrue(first.exists, "Continue Reading stays on screen")
            guard first.exists else { break }
            // Where it stands on the screen: measured from the shelf picker, a title folded away
            // above both of them went unseen.
            let gap = first.frame.minY
            if arrived { after.append(gap) } else { before.append(gap) }
        }
        print("metrics: gap before \(before) after \(after)")
        snap("02f-books-shelves-arrived")
        XCTAssertFalse(before.isEmpty, "seen before the shelves came")
        XCTAssertFalse(after.isEmpty, "seen after the shelves came")
        let all = before + after
        XCTAssertLessThan((all.max() ?? 0) - (all.min() ?? 0), 3, "Continue Reading moved as the shelves arrived")
    }

    func testLibraryBulkAndFilters() {
        launch()
        wait("library.novel.n-ember")
        // Unread filter hides novels with nothing new. Filters keep the menu open, as in Aidoku.
        openLibraryMenu("library.filter", "Filter")
        app.buttons["Has Unread"].tap()
        sleep(1)
        snap("50a-library-filter-menu")
        closeMenu()
        XCTAssertTrue(element("library.novel.n-ember").waitForExistence(timeout: 3))
        XCTAssertFalse(element("library.novel.n-tide").exists, "a novel with no unread chapters should be hidden")
        sleep(1)
        snap("50-library-unread-filter")
        openLibraryMore()
        app.buttons["Clear Filters"].tap()
        XCTAssertTrue(element("library.novel.n-tide").waitForExistence(timeout: 3))

        // Bulk selection with a server-side action.
        startSelecting()
        element("library.novel.n-ember").tap()
        element("library.novel.n-glass").tap()
        XCTAssertEqual(wait("library.bulk.count").label, "2 selected")
        sleep(1)
        snap("51-library-bulk-selection")
        wait("library.bulk.actions").tap()
        snap("52-library-bulk-menu")
        app.buttons["Mark Read"].tap()
        XCTAssertTrue(element("library.done").waitForNonExistence(timeout: 5), "a successful bulk action ends selection")
        XCTAssertTrue(element("library.more").waitForExistence(timeout: 3), "the More button is back")
        XCTAssertFalse(element("library.bulk.count").waitForExistence(timeout: 2), "a successful bulk action ends selection")
    }

    /// A library the size of a real one: 600 novels, 200 books, full-size covers.
    /// Switching shelves and sorting must stay quick; both used to redo all their work on every redraw.
    /// The grid's left edge, whatever order an earlier test left the shelf in.
    private func leftmostCover() -> CGFloat {
        let covers = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'library.novel.'"))
        return covers.allElementsBoundByIndex.map(\.frame.minX).filter { $0 >= 0 }.min() ?? -1
    }

    func testLibraryPullToRefresh() {
        launch()
        wait("library.novel.n-ember")
        sleep(1)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)))
        sleep(3)
        XCTAssertTrue(wait("library.novel.n-ember").isHittable, "the grid is still there after a refresh")
        snap("01r-library-refreshed")
    }

    /// The Filter and Sort menus (in the More menu, as in Aidoku) open promptly with a big library.
    /// The profile run samples the app's threads from "SAMPLE NOW", so what the main thread does
    /// while they open is on record.
    func testLibraryMenusOpenQuickly() {
        launch(["-largeLibrary"])
        XCTAssertTrue(first("library.novel.").waitForExistence(timeout: 15))
        // Where the button is, found once: the taps on it below make no queries, so the sample and
        // the recording show the app's own work, not the test tool's.
        let f = wait("library.more").frame
        let more = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.midX, dy: f.midY))
        sleep(3)
        print("SAMPLE NOW")
        sleep(1)
        for round in 1...2 {
            for (menu, item) in [("Filter", "Categories"), ("Sort By", "Newest First")] {
                more.tap()
                sleep(2)
                let submenu = menuItem(nil, menu)
                XCTAssertTrue(submenu.waitForExistence(timeout: 5), "the More menu opens with \(menu)")
                submenu.tap()
                sleep(2)
                let opened = menuItem(nil, item).waitForExistence(timeout: 5)
                print("menu round \(round) \(menu) > \(item): opened \(opened)")
                XCTAssertTrue(opened, "the menu with \(item) opens")
                closeMenu()
                sleep(1)
            }
        }
    }

    /// Standard behaviour, as in Aidoku and Apple's apps: as the covers scroll, UIKit collapses
    /// the large title and tucks the search field away under the finger, and the shelf picker
    /// scrolls off with the covers. The bar and its buttons stay. Back at the top, all is back.
    /// The Library as a phone opens it: the saved library first, the server's a moment later.
    /// Nothing is touched; the search field and the shelf picker must stay out the whole time.
    func testLibraryHeaderHoldsWhileLoading() {
        launch(["-largeLibrary"])
        XCTAssertTrue(first("library.novel.").waitForExistence(timeout: 15))
        sleep(3) // the library is saved on the device now
        app.terminate()
        launch(["-largeLibrary", "-slowNetwork"])
        XCTAssertTrue(first("library.novel.").waitForExistence(timeout: 15))
        let start = Date()
        while Date().timeIntervalSince(start) < 8 {
            print("metrics: loading +\(Int(Date().timeIntervalSince(start)))s | \(element("library.metrics").label)")
            Thread.sleep(forTimeInterval: 1)
        }
        XCTAssertTrue(search.isHittable, "search is still out after the server's library arrives")
        XCTAssertTrue(element("library.shelf").isHittable, "the shelf picker is still out after the server's library arrives")
        snap("01b-library-after-load")
    }

    /// Away to the Home Screen and back, on each shelf, with a library the size of a real one: the
    /// Library comes back as it was left, at its top (a phone showed the grid at some other offset
    /// for a moment on opening the app).
    func testLibraryResumesInPlace() {
        // One store for both launches, so the second opens on the library the first saved.
        let store = ["-storeSuite", "resume-\(UUID().uuidString.prefix(8))"]
        launch(["-largeLibrary", "-aiBooks"] + store)
        XCTAssertTrue(first("library.novel.").waitForExistence(timeout: 15))
        sleep(3)
        for shelf in ["Novels", "Books"] {
            wait("library.shelf").buttons[shelf].tap()
            sleep(3)
            print("metrics: before home \(shelf) | \(element("library.metrics").label)")
            XCUIDevice.shared.press(.home)
            sleep(4)
            app.activate()
            for i in 0..<5 {
                print("metrics: resumed \(shelf) +\(i) | \(element("library.metrics").label)")
                Thread.sleep(forTimeInterval: 0.3)
            }
            snap("02e-library-resumed-\(shelf)")
            XCTAssertTrue(search.isHittable, "search is out after coming back (\(shelf))")
        }
        // Then a cold start on Books with the saved library, the server slow.
        sleep(2)
        app.terminate()
        launch(["-largeLibrary", "-aiBooks", "-keepShelf", "-slowNetwork"] + store)
        XCTAssertTrue(wait("library.shelf", 15).exists)
        for i in 0..<6 {
            print("metrics: cold books +\(i) | \(element("library.metrics").label)")
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    func testLibraryHeaderLeavesWithTitle() {
        launch(["-largeLibrary"])
        XCTAssertTrue(first("library.novel.").waitForExistence(timeout: 15))
        print("metrics: first covers | \(element("library.metrics").label)")
        sleep(2)
        print("metrics: settled | \(element("library.metrics").label)")
        let picker = element("library.shelf")
        print("metrics: picker \(picker.frame) hittable \(picker.isHittable)")
        let bar = app.navigationBars.firstMatch
        XCTAssertTrue(picker.isHittable, "the shelf picker shows at the top")
        XCTAssertTrue(search.isHittable, "search shows at the top")
        XCTAssertTrue(bar.staticTexts["Library"].exists, "the large title shows at the top")
        let tall = bar.frame.height
        print("header: at top, bar \(bar.frame) search \(search.frame)")
        print("header: drag down the shelf")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)), withVelocity: .slow, thenHoldForDuration: 0.5)
        sleep(2)
        print("metrics: scrolled | \(element("library.metrics").label)")
        print("header: scrolled, bar \(bar.exists ? "\(bar.frame)" : "gone") search \(search.exists ? "\(search.frame) hittable \(search.isHittable)" : "gone")")
        XCTAssertFalse(picker.exists && picker.isHittable, "the shelf picker scrolls away with the covers")
        if pad { XCTAssertTrue(search.isHittable, "the Search button stays in the bar") }
        else { XCTAssertFalse(search.exists && search.isHittable, "the search field tucks away") }
        XCTAssertTrue(bar.exists && bar.frame.height < tall, "the large title collapses and the bar stays, at \(bar.frame)")
        XCTAssertTrue(wait("library.more").isHittable, "the More button stays in the bar")
        print("header: back to the top")
        for _ in 0..<3 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        }
        sleep(2)
        XCTAssertTrue(picker.isHittable, "back at the top, the shelf picker shows")
        XCTAssertTrue(search.isHittable, "back at the top, search shows")
        XCTAssertGreaterThanOrEqual(bar.frame.height, tall - 2, "back at the top, the large title is back, at \(bar.frame)")
        print("metrics: top again | \(element("library.metrics").label)")
        print("header: at top again, bar \(bar.frame)")
    }

    /// Selecting by dragging across covers, as in Photos: a sideways drag selects every cover
    /// it passes, and a drag that starts on a selected cover deselects them again.
    func testLibraryDragSelects() {
        launch(["-largeLibrary"])
        XCTAssertTrue(first("library.novel.").waitForExistence(timeout: 15))
        sleep(2)
        startSelecting()
        sleep(1)
        let covers = app.cells.matching(NSPredicate(format: "identifier BEGINSWITH 'library.novel.'"))
        let top = covers.element(boundBy: 0).frame
        let row = (0..<min(covers.count, 8)).map { covers.element(boundBy: $0).frame }.filter { abs($0.minY - top.minY) < 4 }
        XCTAssertGreaterThanOrEqual(row.count, 2, "a row has at least two covers")
        let start = covers.element(boundBy: 0).coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.4))
        let end = covers.element(boundBy: row.count - 1).coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.4))
        print("drag select: across \(row.count) covers")
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        sleep(1)
        XCTAssertEqual(wait("library.bulk.count").label, "\(row.count) selected", "dragging across a row selects it | \(perf)")
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        sleep(1)
        XCTAssertEqual(wait("library.bulk.count").label, "0 selected", "dragging again from a selected cover deselects | \(perf)")
    }

    /// Selection only covers what is on show: a search drops hidden novels from it, and leaving
    /// the novels shelf ends it (it used to strand the screen with no Done and no tab bar).
    func testLibrarySelectionFollowsSearchAndShelf() {
        launch()
        wait("library.novel.n-ember")
        // The shelf first: an open search hides the bar's buttons on iPhone, as in Apple's apps.
        startSelecting()
        element("library.novel.n-ember").tap()
        XCTAssertEqual(wait("library.bulk.count").label, "1 selected")
        print("selection: switch shelf while selecting")
        wait("library.shelf").buttons["Books"].tap()
        sleep(1)
        XCTAssertFalse(element("library.bulk.count").exists, "leaving the novels shelf ends selection")
        XCTAssertTrue(app.tabBars.firstMatch.exists || app.buttons["Updates"].exists, "the tab bar is back")
        wait("library.shelf").buttons["Novels"].tap()
        XCTAssertTrue(wait("library.more").exists, "the bar is back to its More button")
        XCTAssertFalse(element("library.done").exists, "and no longer offers Done")

        startSelecting()
        element("library.novel.n-ember").tap()
        element("library.novel.n-glass").tap()
        XCTAssertEqual(wait("library.bulk.count").label, "2 selected")
        let search = openSearch()
        search.typeText("Ember")
        sleep(1)
        XCTAssertEqual(wait("library.bulk.count").label, "1 selected", "a novel the search hides is no longer selected")
        snap("56-library-selection-search")
        search.typeText("zzzz")
        let none = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'No Results'")).firstMatch
        XCTAssertTrue(none.waitForExistence(timeout: 3), "a search with no matches says so instead of a blank grid")
        snap("57-library-no-results")
    }

    func testLargeLibrarySwitchesShelvesQuickly() {
        launch(["-largeLibrary"])
        XCTAssertTrue(first("library.novel.").waitForExistence(timeout: 15))
        sleep(3) // let the first screen of covers arrive
        // Timed inside the app, with no test queries during the action: the test tool's own
        // lookups run on the app's main thread and would inflate the result.
        for round in 1...3 {
            for (shelf, key) in [("Books", "shelf.books"), ("Novels", "shelf.novels")] {
                app.segmentedControls.buttons[shelf].tap()
                sleep(2)
                let settled = appTiming(key) ?? 99, stall = appTiming("stall") ?? 99
                print("round \(round) \(shelf): settled \(String(format: "%.3f", settled))s, worst freeze \(String(format: "%.3f", stall))s | \(perf)")
                reportSlow(settled, 0.5, "\(shelf) took \(settled)s to settle")
                reportSlow(stall, 0.5, "the main thread froze for \(stall)s switching to \(shelf)")
            }
        }
        XCTAssertTrue(first("library.novel.").waitForExistence(timeout: 5))
        XCTAssertGreaterThan(element("library.category").frame.width, 60, "the category's whole name, not a slice of it")
        snap("68-large-library")
        // Sorting 600 novels by date.
        openLibraryMenu("library.sort", "Sort By")
        app.buttons["Last Read"].tap()
        sleep(2)
        let update = appTiming("library.update") ?? 99, sortStall = appTiming("stall") ?? 99
        print("sort: update \(String(format: "%.3f", update))s, worst freeze \(String(format: "%.3f", sortStall))s | \(perf)")
        reportSlow(update, 0.5, "re-sorting took \(update)s")
        reportSlow(sortStall, 0.5, "the main thread froze for \(sortStall)s while sorting")
        // Scroll through a few screens; covers decode off the main thread.
        for _ in 0..<6 { app.swipeUp(velocity: .fast) }
        sleep(1)
        print("scroll: worst freeze \(appTiming("stall") ?? 99)s")
        snap("69-large-library-scrolled")
    }
}

final class NovelTours: ScreenshotTests {
    func testNovelSelectionMigrateAndShelves() {
        launch()
        openFirstNovel()
        wait("novel.more").tap()
        // A long menu: on iOS 27 items past its visible part appear only once scrolled to.
        let migrate = app.buttons.matching(NSPredicate(format: "identifier == 'novel.migrate' OR label == 'Migrate Source'")).firstMatch
        for _ in 0..<4 where !(migrate.exists && migrate.isHittable) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.45))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.15)))
        }
        XCTAssertTrue(migrate.waitForExistence(timeout: 3), "the novel menu offers migrating")
        migrate.tap()
        XCTAssertTrue(wait("migrate.n-ember-qp").exists)
        XCTAssertTrue(app.staticTexts["Timed out"].exists, "a failing source shows its error")
        sleep(1)
        snap("54-migrate-sheet")
        app.navigationBars.buttons["Cancel"].tap()

        // Related novels are one row near the top (no scrolling past the chapters), opening a page.
        for _ in 0..<10 where !(element("novel.related").exists && element("novel.related").isHittable) { app.swipeDown() }
        wait("novel.related").tap()
        XCTAssertTrue(app.staticTexts["On Other Sources"].waitForExistence(timeout: 5), "linked novels should show")
        sleep(1)
        snap("55-detail-related")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        // A genre opens that genre filtered to the novel's source.
        let genre = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'novel.genre.'")).firstMatch
        if genre.waitForExistence(timeout: 3) {
            genre.tap()
            XCTAssertTrue(app.navigationBars.element.waitForExistence(timeout: 3))
            sleep(1)
            snap("55b-genre-in-source")
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }
        // More expands the description in place.
        XCTAssertTrue(element("novel.description.more").exists, "a long description offers More")
        if element("novel.description.more").exists {
            // More opens the text below in place: what's above it stays put.
            let buttonBefore = element("novel.read").frame.minY
            element("novel.description.more").tap()
            sleep(1)
            let buttonAfter = element("novel.read").frame.minY
            print("more: Continue at \(buttonBefore) before, \(buttonAfter) after")
            XCTAssertEqual(buttonAfter, buttonBefore, accuracy: 2, "More leaves the page above it where it was")
            print("more expand: \(perf)")
            snap("55c-description-expanded")
            element("novel.description.more").tap()
            sleep(1)
            print("more collapse: \(perf)")
        }

        // Selecting chapters comes last. Measured on the iOS 26 simulator: after selecting, the
        // novel menu opened with the system adding empty animations to the chapter list without
        // end (its frame and our updates unchanged), so the UI tests could never read the menu;
        // on the recording the menu is fine.
        scrollTo("novel.select").tap()
        app.swipeUp()
        // Newest first, as in the old app.
        wait("chapter.n-ember-c18").tap()
        wait("chapter.n-ember-c17").tap()
        XCTAssertTrue(app.staticTexts["2 selected"].waitForExistence(timeout: 3))
        snap("53-chapter-selection")
        wait("novel.selection.download").tap()
        app.buttons["Download"].tap()
        XCTAssertFalse(app.staticTexts["2 selected"].waitForExistence(timeout: 2), "the action ends selection")

        // Downloads screen lists what was just downloaded.
        tab("Settings").tap()
        scrollTo("settings.downloads").tap()
        XCTAssertTrue(wait("downloads.novel.n-ember").exists)
        snap("56-downloads")
    }

    /// Migrating swaps the novel's page for the new copy in place: Back goes to the Library,
    /// not to the old, disabled copy underneath.
    func testMigrateReplacesPage() {
        launch()
        openFirstNovel()
        wait("novel.more").tap()
        let migrate = app.buttons.matching(NSPredicate(format: "identifier == 'novel.migrate' OR label == 'Migrate Source'")).firstMatch
        for _ in 0..<4 where !(migrate.exists && migrate.isHittable) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.45))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.15)))
        }
        XCTAssertTrue(migrate.waitForExistence(timeout: 3))
        migrate.tap()
        wait("migrate.n-ember-qp").tap()
        XCTAssertTrue(app.alerts.buttons["Migrate"].waitForExistence(timeout: 3))
        app.alerts.buttons["Migrate"].tap()
        XCTAssertTrue(element("migrate.n-ember-qp").waitForNonExistence(timeout: 8), "the sheet closes after migrating")
        sleep(2)
        snap("54b-migrated")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(wait("library.shelf").exists, "Back after a migration returns to the Library")
        XCTAssertFalse(element("novel.title").exists, "no old copy is left under the new one")
    }

    /// Filtering a 3,000-chapter list must feel immediate. It used to check the disk once per chapter.
    /// Chapters swipe as Mail's messages do: right marks read or unread, left downloads.
    func testChapterSwipeActions() {
        launch()
        openFirstNovel()
        let row = scrollTo("chapter.n-ember-c18")
        row.swipeRight()
        let mark = app.buttons.matching(NSPredicate(format: "label == 'Read' OR label == 'Unread'")).firstMatch
        XCTAssertTrue(mark.waitForExistence(timeout: 3), "swiping right offers Read or Unread")
        snap("58-chapter-swipe-right")
        let before = mark.label
        mark.tap()
        sleep(1)
        row.swipeRight()
        XCTAssertTrue(mark.waitForExistence(timeout: 3))
        XCTAssertNotEqual(mark.label, before, "the swipe marked the chapter")
        row.swipeLeft() // closes the leading actions
        sleep(1)
        row.swipeLeft()
        let file = app.buttons.matching(NSPredicate(format: "label == 'Download' OR label == 'Delete'")).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 3), "swiping left offers Download or Delete")
        snap("59-chapter-swipe-left")
    }

    func testLongChapterListFiltersQuickly() {
        launch(["-largeLibrary"])
        tab("Browse").tap()
        let search = openSearch()
        search.typeText("quill\n")
        wait("result.n-quill").tap()
        XCTAssertTrue(app.staticTexts["3,000 chapters"].waitForExistence(timeout: 20), "the long novel should open | app: \(perf)")
        print("long novel opened | app: \(perf)")
        app.swipeUp()
        for option in ["Unread", "Downloaded", "Any Download State", "Read", "Any Read State"] {
            wait("novel.filter").tap()
            let button = app.buttons[option]
            XCTAssertTrue(button.waitForExistence(timeout: 3), "\(option) should be in the filter menu")
            button.tap()
            sleep(2)
            let update = appTiming("chapters.update") ?? 99, stall = appTiming("stall") ?? 99
            print("filter \(option): update \(String(format: "%.3f", update))s, worst freeze \(String(format: "%.3f", stall))s | \(perf)")
            reportSlow(update, 0.5, "\(option) took \(update)s to apply")
            reportSlow(stall, 0.5, "the main thread froze for \(stall)s applying \(option)")
        }
        XCTAssertTrue(first("chapter.n-quill-").waitForExistence(timeout: 5), "with the filters cleared, chapters are listed again")
        XCTAssertTrue(element("novel.select").isHittable, "after a filter change the chapter list's top is in view, not the shelves below it")
        snap("61b-long-chapter-list")
    }

    func testDetailAndPagedReader() {
        launch()
        openFirstNovel()
        sleep(1)
        snap("10-detail")
        // The cover opens in a standard sheet and closes with Close or a swipe down.
        wait("novel.cover").tap()
        XCTAssertTrue(wait("cover.image").exists, "the cover opens on its own")
        sleep(1)
        snap("10c-cover-preview")
        wait("cover.close").tap()
        XCTAssertTrue(element("cover.image").waitForNonExistence(timeout: 5), "Close closes the cover")
        wait("novel.cover").tap()
        XCTAssertTrue(wait("cover.image").exists, "the cover opens again")
        sleep(1)
        swipeDownFromUpperScreen()
        XCTAssertTrue(element("cover.image").waitForNonExistence(timeout: 5), "a swipe down closes the cover")
        XCTAssertTrue(waitHittable(wait("novel.title")), "the novel's page shows again")
        app.swipeUp()
        snap("11-detail-chapters")
        // One swipe back: a swipe down with the page already at the top is the zoom's own
        // gesture back to the Library (as in Aidoku), not a scroll.
        app.swipeDown()

        wait("novel.read").tap()
        wait("reader.state")
        waitForState(containing: "n-ember-c3 page")
        sleep(1)
        snap("12-reader-paged")

        let start = readerState
        tapAt(0.9, 0.5)
        waitForState(containing: page(2))
        snap("13-reader-paged-tap-next")
        app.swipeLeft()
        waitForState(containing: page(3))
        // The default "Edges" layout: both edges go forward, the bottom middle goes back.
        tapAt(0.5, 0.88)
        waitForState(containing: page(2))
        XCTAssertNotEqual(start, readerState)

        showControls()
        wait("reader.close", 3)
        snap("14-reader-chrome")

        let settingsButton = wait("reader.settings").frame
        wait("reader.settings").tap()
        XCTAssertTrue(app.navigationBars["Reading"].waitForExistence(timeout: 3), "reader settings should open")
        snap("15-reader-settings")
        // Tours start in Sepia; pick another theme to see it change.
        app.buttons["Dark"].tap()
        let sheetBar = app.navigationBars["Reading"]
        if app.popovers.firstMatch.exists {
            // iPad: a popover from the Aa button, closed by a tap outside it.
            let popover = app.popovers.firstMatch.frame
            XCTAssertTrue(popover.insetBy(dx: 0, dy: -40).contains(CGPoint(x: settingsButton.midX, y: settingsButton.midY)),
                          "the settings popover stands at its button: \(popover), \(settingsButton)")
            dismissPopover()
        } else {
            // iPhone: it opens at half height and drags up to full height, as Apple's sheets do.
            XCTAssertGreaterThan(sheetBar.frame.minY, app.frame.height * 0.35, "the settings open at half height, at \(sheetBar.frame)")
            sheetBar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: -0.3))
                .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)))
            sleep(1)
            XCTAssertLessThan(sheetBar.frame.minY, app.frame.height * 0.2, "the settings drag up to full height, at \(sheetBar.frame)")
            snap("15b-reader-settings-full")
            // Close the sheet from the sheet itself: a drag down on its bar.
            sheetBar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: -0.3))
                .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99)))
        }
        let gone = NSPredicate(format: "exists == false")
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: gone, evaluatedWith: sheetBar)], timeout: 3), .completed, "the settings close")
        XCTAssertTrue(wait("reader.state").exists, "closing the settings sheet keeps the reader open")
        sleep(1)
        snap("16-reader-sepia")

        // Chrome may have been hidden by the sheet; reveal it again.
        if !element("reader.chapters").exists { tapAt(0.5, 0.5) }
        wait("reader.chapters").tap()
        XCTAssertTrue(app.navigationBars["Chapters"].waitForExistence(timeout: 3))
        snap("17-reader-chapter-list")
        wait("reader.chapter.n-ember-c5").tap()
        waitForState(containing: "n-ember-c5 " + page(1))
        snap("18-reader-jumped-chapter-5")

        // Paging back from the first page crosses into the previous chapter's last page.
        // Above the way back to the chapter left, which stands at the foot of the page.
        tapAt(0.5, 0.75)
        waitForState(containing: "n-ember-c4 page")
        let label = readerState
        if let r = label.range(of: "page "), let ofR = label.range(of: " of ") {
            XCTAssertEqual(String(label[r.upperBound..<ofR.lowerBound]), String(label[ofR.upperBound...]), "should land on the last page")
        }
        snap("19-reader-previous-chapter-end")

        showControls()
        wait("reader.close").tap()
        XCTAssertTrue(wait("novel.title").exists, "closing the reader returns to the novel")
    }
}

final class ReaderTours: ScreenshotTests {
    /// A slow source: the reader closes while the chapter is still loading, by the
    /// close button and (iOS 18+) by the system's swipe down, without waiting for the chapter.
    func testCloseWhileLoading() {
        launch(["-slowChapters"])
        openFirstNovel()
        wait("novel.read").tap()
        XCTAssertTrue(wait("reader.loading", 3).exists, "the chapter is still loading")
        wait("reader.close", 3).tap()
        XCTAssertTrue(element("reader.loading").waitForNonExistence(timeout: 3), "the close button closes while loading | app: \(perf)")
        XCTAssertTrue(wait("novel.read").isHittable)

        guard swipeDownCloses else { return }
        // Launched anew: the first chapter went on loading after its reader closed, and is kept, so
        // on a slow machine the second opening found it there and had nothing left to load.
        launch(["-slowChapters"])
        openFirstNovel()
        wait("novel.read").tap()
        XCTAssertTrue(wait("reader.loading", 3).exists, "the chapter is still loading")
        sleep(1) // the zoom in has finished; the swipe closes the reader, not the opening
        swipeDownFromUpperScreen()
        XCTAssertTrue(element("reader.loading").waitForNonExistence(timeout: 3), "a swipe down closes while loading | app: \(perf)")
        XCTAssertTrue(waitHittable(wait("novel.read")), "the novel shows again")
    }

    /// The same from a keyboard. (The simulator doesn't deliver Escape, which is on the same buttons.)
    func testKeyboardClosesWhileLoading() {
        for key in ["[", "w"] {
            launch(["-slowChapters"])
            openFirstNovel()
            wait("novel.read").tap()
            XCTAssertTrue(wait("reader.loading", 3).exists, "the chapter is still loading")
            sleep(1)
            // Pressed again if it came to nothing, as Command-F: the simulator loses a key now and then.
            for _ in 0..<2 where element("reader.loading").exists {
                app.typeKey(key, modifierFlags: .command)
                _ = element("reader.loading").waitForNonExistence(timeout: 2)
            }
            XCTAssertTrue(element("reader.loading").waitForNonExistence(timeout: 3), "Command-\(key) closes while loading | app: \(perf)")
            XCTAssertFalse(element("reader.state").exists, "Command-\(key): closed, not loaded meanwhile")
        }
    }

    /// Paged -> scroll -> paged lands on the same page, and a theme change neither moves
    /// the page nor hides the controls.
    func testModeSwitchKeepsPlace() {
        launch()
        openFirstNovel()
        wait("novel.read").tap()
        waitForState(containing: "n-ember-c3 page")
        tapAt(0.9, 0.5)
        waitForState(containing: page(2))
        tapAt(0.9, 0.5)
        waitForState(containing: page(3))
        let before = readerState
        showControls()
        wait("reader.settings", 3).tap()
        XCTAssertTrue(app.navigationBars["Reading"].waitForExistence(timeout: 3))
        app.buttons["Light"].tap()
        sleep(1)
        XCTAssertEqual(readerState, before, "a theme change keeps the page")
        XCTAssertTrue(element("reader.close").exists, "a theme change keeps the controls")
        snap("24-mode-sepia-same-page")
        app.buttons["Scroll"].tap()
        XCTAssertTrue(wait("reader.scroll").exists, "scroll mode shows")
        sleep(1)
        snap("25-mode-scroll-same-place")
        XCTAssertNotEqual(element("reader.progress").label, "0%", "scroll opens where paged was, not at the top")
        app.buttons["Paged"].tap()
        waitForState(containing: "n-ember-c3 page")
        sleep(1)
        XCTAssertEqual(readerState, before, "back in paged, the same page")
        snap("26-mode-paged-same-page")
    }

    /// Exact places, in characters: reopening a chapter brings back the same line in both
    /// modes, paged -> scroll -> paged -> scroll never creeps, and the page's first line is
    /// scroll's top line. Opening Aa and the mode switch are timed in the app, with the worst
    /// gap between frames.
    /// A chapter left part way opens there again: from the chapter list and from Continue,
    /// in the same session and after the app is closed in the background and relaunched.
    func testChapterReopensAtPlace() {
        for mode in ["paged", "scroll"] {
            let suite = UUID().uuidString
            launch(["-readerMode", mode, "-storeSuite", suite])
            openFirstNovel()
            wait("novel.read").tap()
            if mode == "paged" {
                waitForState(containing: "n-ember-c3 " + page(1))
                // Page 2 only: an iPad spread has as few as three pages, and the last page
                // counts as finished, which opens at the top on purpose.
                tapAt(0.9, 0.5); waitForState(containing: page(2))
            } else {
                XCTAssertTrue(wait("reader.scroll").exists)
                for _ in 0..<3 {
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
                        .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)))
                }
                sleep(2)
            }
            let left = place
            print("restore \(mode): left at \(left.offset) '\(left.text)'")
            XCTAssertGreaterThan(left.offset, 0, "\(mode): reading moved the place")
            closeReader(mode)

            // From the chapter list.
            scrollTo("chapter.n-ember-c3").tap()
            sleep(3)
            print("restore \(mode): from list \(place.offset)")
            XCTAssertEqual(place.offset, left.offset, "\(mode): the chapter list opens the chapter at its place")

            // The app goes to the background with the reader still open and is closed
            // there; Continue opens the place.
            XCUIDevice.shared.press(.home)
            sleep(2)
            app.terminate()
            launch(["-readerMode", mode, "-storeSuite", suite])
            wait("reader.anchor", 15)
            sleep(3)
            print("restore \(mode): after relaunch \(place.offset)")
            XCTAssertEqual(place.offset, left.offset, "\(mode): after a relaunch, the chapter is open again at the place")
            closeReader(mode)
            openFirstNovel()
            wait("novel.read").tap()
            sleep(3)
            XCTAssertEqual(place.offset, left.offset, "\(mode): and Continue opens at it")
            app.terminate()
        }
    }

    private func closeReader(_ mode: String) {
        showControls()
        wait("reader.close", 3).tap()
        // The novel page may be scrolled down to the chapter, with its title out of view.
        XCTAssertTrue(element(mode == "scroll" ? "reader.scroll" : "reader.state").waitForNonExistence(timeout: 8), "the reader closed")
    }

    func testReaderKeepsExactPlace() {
        launch()
        openFirstNovel()
        wait("novel.read").tap()
        waitForState(containing: "n-ember-c3 " + page(1))
        // Not further: on iPad the third page is the last, and closing there finishes the chapter.
        tapAt(0.9, 0.5)
        waitForState(containing: page(2))
        let paged = place
        XCTAssertGreaterThan(paged.offset, 0, "the paged place is reported: \(element("reader.anchor").label)")

        // Reopening in paged: the same place.
        showControls()
        wait("reader.close", 3).tap()
        wait("novel.read").tap()
        waitForState(containing: "n-ember-c3 " + page(2))
        XCTAssertEqual(place.offset, paged.offset, "reopening in paged keeps the place")

        // Aa, timed in the app.
        showControls()
        wait("reader.settings", 3).tap()
        XCTAssertTrue(app.navigationBars["Reading"].waitForExistence(timeout: 3))
        sleep(1)
        let aaOpen = appTiming("aa.open") ?? 99, aaGap = appTiming("aa.hitch") ?? 99
        print("aa: open \(aaOpen)s, worst frame gap \(aaGap)s | app: \(perf)")
        reportSlow(aaGap, 0.1, "opening Aa dropped frames: worst gap \(aaGap)s")
        snap("27-aa-open")

        // To scroll: the page's first line becomes the top line.
        app.buttons["Scroll"].tap()
        XCTAssertTrue(wait("reader.scroll").exists)
        sleep(1)
        let scrolled = place
        print("to scroll: \(appTiming("mode.switch") ?? 99)s, worst frame gap \(appTiming("mode.hitch") ?? 99)s | app: \(perf)")
        XCTAssertEqual(scrolled.offset, paged.offset, "scroll opens at the paged place")
        // Two pages a screen reach near the chapter's end, where the line can't scroll to the top.
        if !twoPages {
            XCTAssertTrue(scrolled.line.contains(paged.text.prefix(10)), "the page's first line tops the scroll: '\(scrolled.line)' vs '\(paged.text)'")
        }
        snap("28-scroll-same-line")

        // Scroll on, close, reopen: the same line. By a slow drag: a flick can reach the chapter's
        // end on iPad, which finishes it.
        closeReaderSettings()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)), withVelocity: .slow, thenHoldForDuration: 0.5)
        sleep(2)
        let moved = place
        // At the chapter's end a swipe moves nothing, and the place stays exactly where it was.
        if twoPages { XCTAssertGreaterThanOrEqual(moved.offset, scrolled.offset, "a swipe never moves the place back") }
        else { XCTAssertGreaterThan(moved.offset, scrolled.offset, "scrolling moves the place") }
        showControls()
        wait("reader.close", 3).tap()
        wait("novel.read").tap()
        XCTAssertTrue(wait("reader.scroll").exists)
        sleep(1)
        XCTAssertEqual(place.offset, moved.offset, "reopening in scroll keeps the place")

        // Back to paged: the page holding that line, the place kept exactly.
        showControls()
        wait("reader.settings", 3).tap()
        XCTAssertTrue(app.navigationBars["Reading"].waitForExistence(timeout: 3))
        app.buttons["Paged"].tap()
        waitForState(containing: "n-ember-c3 page")
        sleep(1)
        print("to paged: \(appTiming("mode.switch") ?? 99)s, worst frame gap \(appTiming("mode.hitch") ?? 99)s | app: \(perf)")
        XCTAssertEqual(place.offset, moved.offset, "paged keeps the scroll place")
        let shown = app.descendants(matching: .any).matching(identifier: "reader.pageText").allElementsBoundByIndex
            .map(\.label).joined(separator: " ").replacingOccurrences(of: "\n", with: " ")
        XCTAssertTrue(shown.contains(moved.text.prefix(16)), "the page shows the scroll's top line: '\(moved.text)'")
        snap("29-paged-same-place")

        // And scroll again: no creeping back.
        app.buttons["Scroll"].tap()
        XCTAssertTrue(wait("reader.scroll").exists)
        sleep(1)
        XCTAssertEqual(place.offset, moved.offset, "back in scroll, the same place")

        // A tap on the page behind the sheet closes it (iPad: outside the popover).
        if app.popovers.firstMatch.exists { dismissPopover() } else { tapAt(0.5, 0.2) }
        XCTAssertTrue(app.navigationBars["Reading"].waitForNonExistence(timeout: 3), "a tap on the page closes the settings")
        XCTAssertEqual(place.offset, moved.offset, "and doesn't move the place")

        // The bars lie over the page: hiding and showing them leaves the text where it is.
        sleep(1)
        let line = place.line
        if element("reader.close").exists { tapAt(0.5, 0.5) }
        XCTAssertTrue(element("reader.close").waitForNonExistence(timeout: 3), "a tap hides the bars")
        sleep(1)
        XCTAssertEqual(place.offset, moved.offset, "hiding the bars leaves the place alone")
        XCTAssertEqual(place.line, line, "hiding the bars leaves the top line alone")
        tapAt(0.5, 0.5)
        XCTAssertTrue(wait("reader.close", 3).exists, "a tap shows the bars")
        sleep(1)
        XCTAssertEqual(place.offset, moved.offset, "showing the bars leaves the place alone")
        XCTAssertEqual(place.line, line, "showing the bars leaves the top line alone")
        wait("reader.close").tap()
        XCTAssertTrue(element("reader.scroll").waitForNonExistence(timeout: 5), "the close button closes the scroll reader | app: \(perf)")
        XCTAssertTrue(wait("novel.title").exists, "the novel shows again")
    }

    /// Slide, going back: the page that slides in is the previous page from its first frame
    /// (it used to show the current page, then switch). Checked on the recording: a slow drag
    /// held halfway, then a tap back.
    /// The reader's last page events, "what:page on the pager".
    var trail: String { element("reader.trail").label }

    /// The trail's page number for the Nth screen: the same page the state names.
    func onPager(_ screen: Int) -> String {
        page(screen).replacingOccurrences(of: "page ", with: "").replacingOccurrences(of: " of", with: "")
    }

    func testSlideBackShowsPreviousPage() {
        launch()
        openFirstNovel()
        wait("novel.read").tap()
        waitForState(containing: "n-ember-c3 " + page(1))
        tapAt(0.9, 0.5)
        waitForState(containing: page(2))
        tapAt(0.9, 0.5)
        waitForState(containing: page(3))
        sleep(1)
        print("slide back: drag starts | app: \(perf)")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.5)),
                   withVelocity: .slow, thenHoldForDuration: 1.5)
        waitForState(containing: page(2))
        sleep(2)
        print("slide back: after drag, trail: \(trail)")
        XCTAssertTrue(trail.hasSuffix(":" + onPager(2)), "the pager still shows screen 2 once the turn is over: \(trail)")
        // The default tap zones go back from the bottom middle (both side edges go forward).
        tapAt(0.5, 0.85)
        waitForState(containing: page(1))
        sleep(2)
        print("slide back: after tap, trail: \(trail)")
        XCTAssertTrue(trail.hasSuffix(":" + onPager(1)), "the pager still shows screen 1 once the turn is over: \(trail)")
        snap("30-slide-back-first-page")
    }

    /// Aa, opened and closed a few times: the times in the app, and (under the Time
    /// Profiler) what the main thread does while the panel opens.
    func testReaderSettingsOpenTimes() {
        launch()
        openFirstNovel()
        wait("novel.read").tap()
        waitForState(containing: "n-ember-c3 " + page(1))
        print("SAMPLE NOW")
        sleep(2)
        for round in 1...4 {
            sleep(1)
            // The controls stay up after the panel closes; show them only when hidden.
            if !element("reader.settings").exists { tapAt(0.5, 0.3) }
            wait("reader.settings", 3).tap()
            XCTAssertTrue(app.navigationBars["Reading"].waitForExistence(timeout: 3))
            sleep(1)
            print("aa round \(round): open \(appTiming("aa.open") ?? 99)s, worst frame gap \(appTiming("aa.hitch") ?? 99)s, frames \(appTiming("aa.frames") ?? 0) | trail: \(trail) | app: \(perf)")
            closeReaderSettings()
        }
    }

    func testPagedRightToLeftWithSideZones() {
        launch(["-readerRTL", "-readerTapZones", "leftRight"])
        openFirstNovel()
        wait("novel.read").tap()
        waitForState(containing: "n-ember-c3 " + page(1))
        // Right-to-left mirrors the layout: the left edge moves forward.
        tapAt(0.08, 0.5)
        waitForState(containing: page(2))
        app.swipeRight()
        waitForState(containing: page(3))
        tapAt(0.92, 0.5)
        waitForState(containing: page(2))
        snap("20-reader-rtl")

        showControls()
        wait("reader.settings").tap()
        XCTAssertTrue(app.navigationBars["Reading"].waitForExistence(timeout: 3))
        XCTAssertTrue(wait("settings.preview").exists, "settings show a live preview")
        snap("21-reader-settings-preview")
        scrollTo("settings.tapGuide")
        sleep(1)
        snap("22-reader-settings-tap-guide")
    }

    /// Justify is on by default; large type on a narrow page is where it can go wrong.
    func testJustifiedLargeType() {
        launch(["-readerTheme", "sepia", "-readerFontSize", "30"])
        openFirstNovel()
        wait("novel.read").tap()
        waitForState(containing: "n-ember-c3 " + page(1))
        app.swipeLeft()
        waitForState(containing: page(2))
        sleep(1)
        snap("23-justified-large-page")
        showControls()
        wait("reader.settings").tap()
        wait("settings.preview")
        sleep(1)
        snap("24-justified-large-reader-settings")
        closeReaderSettings()
        showControls()
        wait("reader.close").tap()
        wait("novel.title")
        app.navigationBars.buttons.firstMatch.tap()
        tab("Settings").tap()
        scrollTo("settings.reader").tap()
        wait("settings.preview")
        sleep(1)
        snap("25-justified-large-settings-reading")
    }

    /// The default slide pager: a swipe down closes the reader (the system's zoom dismissal,
    /// iOS 18+), a swipe sideways still turns the page.
    func testPagedSwipeDownCloses() throws {
        try XCTSkipUnless(swipeDownCloses, "before iOS 18 the reader closes with its close button only")
        launch()
        openFirstNovel()
        wait("novel.read").tap()
        waitForState(containing: "n-ember-c3 " + page(1))
        app.swipeLeft()
        waitForState(containing: page(2))
        XCTAssertTrue(element("reader.state").exists, "a sideways swipe turns the page and leaves the reader open")
        XCTAssertFalse(element("reader.close").exists, "the page is bare")
        swipeDownFromUpperScreen()
        XCTAssertTrue(element("reader.state").waitForNonExistence(timeout: 5), "swiping the page down closes the reader | app: \(perf)")
        XCTAssertTrue(wait("novel.title").exists, "the novel shows again after the reader closes")
        print("slide swipe down | app: \(perf)")
    }

    /// Curl was never exercised: every other tour uses the default slide.
    func testCurlPageTurn() {
        launch()
        openFirstNovel()
        wait("novel.read").tap()
        waitForState(containing: "n-ember-c3 " + page(1))
        // Switch to Curl the way a reader would, from the settings sheet.
        tapAt(0.5, 0.4)
        wait("reader.settings").tap()
        let curl = scrollTo("settings.turn").buttons["Curl"]
        curl.tap()
        XCTAssertTrue(curl.isSelected, "Curl should be selected")
        // Scrolled down to Curl, one drag on the title bar still closes it.
        closeReaderSettings()
        sleep(1)
        if element("reader.close").exists { tapAt(0.5, 0.4) }
        // Tap the right edge: the page should curl over and advance.
        tapAt(0.92, 0.5)
        snap("24-reader-curl-mid-turn")
        waitForState(containing: page(2))
        sleep(1)
        snap("25-reader-curl-turned")
        // Dragging from the right edge curls too.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)))
        waitForState(containing: page(3))
        // And back from the bottom middle.
        tapAt(0.5, 0.88)
        waitForState(containing: page(2))
        // UIKit's curl takes every drag, so in Curl the close button closes the reader.
        showControls()
        wait("reader.close").tap()
        XCTAssertTrue(element("reader.state").waitForNonExistence(timeout: 5), "the close button closes the reader | app: \(perf)")
        XCTAssertTrue(wait("novel.title").exists, "the novel shows again after the reader closes")
    }

    /// Curl follows the finger: a slow drag held halfway keeps the page half curled (checked
    /// on the recording), and letting go past halfway turns it.
    func testCurlFollowsFinger() {
        launch(["-readerTurn", "curl"])
        openFirstNovel()
        wait("novel.read").tap()
        waitForState(containing: "n-ember-c3 " + page(1))
        sleep(2)
        print("curl hold: drag starts | app: \(perf)")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.6))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.55)),
                   withVelocity: .slow, thenHoldForDuration: 2.5)
        sleep(2)
        print("curl hold: after release, state \(readerState) | trail: \(trail)")
        waitForState(containing: page(2))
        sleep(1)
        print("curl hold back: drag starts")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.6))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.55)),
                   withVelocity: .slow, thenHoldForDuration: 2.5)
        sleep(2)
        print("curl hold back: after release, state \(readerState) | trail: \(trail)")
        waitForState(containing: page(1))
    }

    /// The bar's scrubber moves through the chapter, in both modes, and leaves the controls showing.
    /// An iPad keyboard: arrows and space through the pages, ⌘[ or ⌘W to close; tabs by number.
    func testKeyboardTurnsPagesAndCloses() {
        launch(["-readerMode", "paged"])
        openFirstNovel()
        wait("novel.read").tap()
        wait("reader.state")
        sleep(1)
        let first = readerState
        app.typeKey(.rightArrow, modifierFlags: [])
        sleep(1)
        let second = readerState
        XCTAssertNotEqual(second, first, "the right arrow turns the page")
        app.typeKey(.leftArrow, modifierFlags: [])
        sleep(1)
        XCTAssertEqual(readerState, first, "the left arrow turns back")
        app.typeKey(" ", modifierFlags: [])
        sleep(1)
        XCTAssertEqual(readerState, second, "space turns the page")
        app.typeKey("[", modifierFlags: .command)
        XCTAssertTrue(element("reader.state").waitForNonExistence(timeout: 4), "Command-[ closes the reader | \(perf)")
        app.typeKey("3", modifierFlags: .command)
        wait("history.resume.n-ember")
        app.terminate()

        launch(["-readerMode", "scroll"])
        openFirstNovel()
        wait("novel.read").tap()
        wait("reader.scroll")
        sleep(1)
        let top = element("reader.anchor").label
        app.typeKey(" ", modifierFlags: [])
        sleep(1)
        XCTAssertNotEqual(element("reader.anchor").label, top, "space scrolls on")
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(element("reader.scroll").waitForNonExistence(timeout: 4), "Command-W closes the scrolling reader | \(perf)")
    }

    func testScrubberMovesThroughChapter() {
        launch(["-readerMode", "paged", "-readerTheme", "sepia"])
        openFirstNovel()
        wait("novel.read").tap()
        wait("reader.state")
        let before = readerState
        showControls()
        let scrubber = app.sliders["reader.scrubber"]
        XCTAssertTrue(scrubber.waitForExistence(timeout: 3), "the controls have a scrubber")
        sleep(1)
        snap("24-scrubber-paged")
        scrubber.adjust(toNormalizedSliderPosition: 0.9)
        sleep(1)
        XCTAssertNotEqual(readerState, before, "letting go of the scrubber turns to its page")
        XCTAssertTrue(element("reader.close").exists, "the controls stay after scrubbing")
        snap("24b-scrubber-paged-moved")
        wait("reader.close").tap()
        app.terminate()

        launch(["-readerMode", "scroll", "-readerTheme", "dark"])
        openFirstNovel()
        wait("novel.read").tap()
        wait("reader.scroll")
        sleep(1)
        showControls()
        XCTAssertTrue(scrubber.waitForExistence(timeout: 3))
        let place = element("reader.progress").label
        scrubber.adjust(toNormalizedSliderPosition: 0.6)
        sleep(1)
        XCTAssertNotEqual(element("reader.progress").label, place, "scrubbing scrolls the chapter")
        XCTAssertTrue(element("reader.close").exists, "the controls stay after scrubbing")
        snap("24c-scrubber-scroll-moved")
    }

    func testScrollReaderDark() {
        launch(["-readerMode", "scroll", "-readerTheme", "dark"])
        openFirstNovel()
        wait("novel.read").tap()
        let text = wait("reader.scroll")
        sleep(1)
        snap("20-reader-scroll-dark")
        text.swipeUp()
        text.swipeUp()
        sleep(1)
        snap("21-reader-scroll-dark-scrolled")
        showControls()
        wait("reader.close", 3)
        XCTAssertNotEqual(element("reader.progress").label, "0%", "progress should move after scrolling")
        snap("22-reader-scroll-chrome")
        wait("reader.next").tap()
        // A chapter jump hides the controls (as in paged mode), so read the chapter from the text itself.
        let nextLoaded = expectation(for: NSPredicate(format: "value CONTAINS 'Chapter 4'"), evaluatedWith: text)
        XCTAssertEqual(XCTWaiter.wait(for: [nextLoaded], timeout: 5), .completed,
                       "next chapter should load, text starts with \"\(String(((text.value as? String) ?? "").prefix(40)))\"")
        sleep(1)
        snap("23-reader-scroll-next-chapter")
        // At the top of the chapter a swipe down closes the reader, as a sheet closes from its list
        // (the system's zoom dismissal, iOS 18+).
        // The next chapter opens at its start, so the text is already at its top.
        guard swipeDownCloses else { return }
        swipeDownFromUpperScreen()
        XCTAssertTrue(text.waitForNonExistence(timeout: 5), "swiping down at the top closes the reader | app: \(perf)")
        XCTAssertTrue(wait("novel.title").exists, "swiping down at the top closes the reader")
        print("scroll swipe down | app: \(perf)")
    }
}

final class AppTours: ScreenshotTests {
    private var pad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    func testHistoryAndDiscover() {
        launch()
        tab("History").tap()
        wait("history.expand.n-tide").tap()
        XCTAssertTrue(app.staticTexts["Chapter 2"].waitForExistence(timeout: 5), "expanding a day shows its chapters")
        sleep(1)
        snap("57-history-expanded")
        wait("history.clear").tap()
        XCTAssertTrue(app.buttons["Clear History (Keep Library)"].waitForExistence(timeout: 3))
        snap("58-history-clear-menu")
        app.buttons["Clear History (Keep Library)"].tap()
        let confirm = app.buttons["Clear"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 3), "clearing asks first")
        confirm.tap()

        tab("Browse").tap()
        let segment = wait("browse.segment")
        segment.buttons["For You"].tap()
        XCTAssertTrue(wait("feed.n-quill").exists, "recommendations load")
        sleep(1)
        snap("59-for-you")
        segment.buttons["Genres"].tap()
        wait("browse.genre.mystery").tap()
        XCTAssertTrue(wait("feed.n-ember").exists, "a genre lists novels")
        sleep(1)
        snap("60-genre")
    }

    func testWordsAndSettings() {
        launch()
        tab("Settings").tap()
        scrollTo("settings.dictionaries").tap()
        wait("dictionaries.install.sample-en").tap()
        XCTAssertTrue(wait("dictionaries.installed.sample-en", 10).exists, "the dictionary installs")
        snap("61-dictionaries")
        let field = wait("dictionaries.lookup")
        field.tap()
        // A simulator tap now and then lands before the field takes focus: tap again rather than type into nothing.
        if (field.value(forKey: "hasKeyboardFocus") as? Bool) != true { sleep(1); field.tap() }
        field.typeText("burning\n")
        XCTAssertEqual(wait("lookup.word").label, "burn", "Morphy should find the base form")
        XCTAssertTrue(app.staticTexts["/ˈbɝnɪŋ/"].exists, "the pronunciation of the word as read")
        sleep(1)
        snap("62-definition")
        wait("lookup.save").tap()
        app.navigationBars.buttons["Done"].tap()
        backToSettings()

        scrollTo("settings.wordbank").tap()
        XCTAssertTrue(wait("wordbank.entry.burning").exists, "saved words appear in the wordbank")
        snap("63-wordbank")
        backToSettings()

        scrollTo("settings.categories").tap()
        let name = wait("categories.new")
        name.tap()
        name.typeText("Rereads\n")
        XCTAssertTrue(wait("categories.row.Rereads").exists, "a new category is added")
        snap("64-categories")
        backToSettings()

        scrollTo("settings.background").tap()
        wait("background.enabled")
        XCTAssertTrue(wait("background.systemStatus").exists, "background refresh shows the iOS status")
        snap("65-background")
        backToSettings()
        scrollTo("settings.display").tap()
        wait("display.density").buttons["Custom"].tap()
        XCTAssertTrue(wait("display.columns").exists, "custom density offers a column count")
        snap("66-display")
        backToSettings()
        scrollTo("settings.logs").tap()
        snap("67-logs")
        backToSettings()
        scrollTo("settings.storage").tap()
        XCTAssertTrue(wait("storage.clearReadingCache").exists)
        snap("70-storage")
        backToSettings()
        // Back to the top of Settings: scrolling up until the row counts as hittable could leave it
        // under the title bar, where the tap lands on the bar.
        let list = element("settings.list"), rows: XCUIElement = list.exists ? list : app
        for _ in 0..<3 { rows.swipeDown() }
        wait("settings.connection").tap()
        wait("connection.showKey").tap()
        XCTAssertEqual(element("connection.key").value as? String, "sample", "showing the key reveals it")
        XCTAssertTrue(wait("connection.clear").exists)
        snap("71-connection-key-shown")
        backToSettings()

        // A search finds an option by its own name and opens the page it is on.
        openSearch().typeText("justify")
        wait("settings.reader")
        XCTAssertTrue(element("settings.logs").waitForNonExistence(timeout: 3), "other pages are filtered out")
        sleep(1)
        snap("72-settings-search")
        element("settings.reader").tap()
        XCTAssertTrue(app.navigationBars["Reading"].waitForExistence(timeout: 3), "the result opens its page")
    }

    func testOtherTabs() {
        launch()
        tab("Updates").tap()
        wait("updates.n-ember")
        sleep(1)
        snap("30-updates")

        tab("History").tap()
        wait("history.resume.n-ember")
        sleep(1)
        snap("31-history")
        element("history.resume.n-ember").tap()
        wait("reader.state")
        showControls()
        wait("reader.close").tap()
        wait("history.resume.n-ember")
        sleep(2)
        tab("History").tap()
        wait("reader.state")
        showControls()
        wait("reader.close").tap()

        tab("Browse").tap()
        wait("browse.source.lanternhall")
        snap("32-browse")
        let search = openSearch()
        search.typeText("tide\n")
        XCTAssertTrue(element("result.n-tide").waitForExistence(timeout: 5), "search should find the novel")
        XCTAssertFalse(element("result.n-ember").exists, "search should filter")
        sleep(1)
        snap("33-search-results")
        // Clearing the query offers the past searches; closing the search returns to the sources.
        search.buttons.firstMatch.tap()
        // On iPad clearing a submitted search also ends it: tapping the field opens it again.
        if !element("browse.recent.tide").waitForExistence(timeout: 3) { openSearch() }
        wait("browse.recent.tide")
        sleep(1)
        snap("33c-recent-searches")
        element("browse.recent.tide").tap()
        XCTAssertTrue(element("result.n-tide").waitForExistence(timeout: 5), "a past search runs again")
        // An iPad has folded the field away by then: the page says what was searched for, and clears it.
        if pad {
            XCTAssertTrue(wait("browse.results.term").label.contains("tide"), "what was searched for")
            sleep(1)
            snap("33d-past-search")
            wait("browse.results.clear").tap()
        } else {
            let close = [app.buttons["Close"], app.buttons["Cancel"]].first { $0.exists && $0.isHittable }
            (close ?? search.buttons.firstMatch).tap()
        }

        wait("browse.source.lanternhall").tap()
        XCTAssertTrue(app.navigationBars["Lantern Hall"].waitForExistence(timeout: 5))
        sleep(1)
        snap("34-source-listing")
        openSearch().typeText("tide\n")
        XCTAssertTrue(element("listing.n-tide").waitForExistence(timeout: 5))
        XCTAssertTrue(element("listing.n-ember").waitForNonExistence(timeout: 3), "searching a source filters it")
        sleep(1)
        snap("34b-source-search")

        // iPad hides the tab bar while a search is open: end it first.
        if !tab("Settings").exists {
            let field = app.searchFields.firstMatch
            field.buttons.firstMatch.tap()
            if !tab("Settings").waitForExistence(timeout: 3) { app.navigationBars["Lantern Hall"].buttons.firstMatch.tap() }
        }
        tab("Settings").tap()
        wait("settings.connection")
        snap("35-settings")
        wait("settings.reader").tap()
        XCTAssertTrue(app.navigationBars["Reading"].waitForExistence(timeout: 3))
        sleep(1) // let the push finish so the back button is drawn
        snap("36-settings-reader")
        backToSettings()
        wait("settings.connection").tap()
        wait("connection.url")
        // iOS leaves secure fields out of screenshots; the field itself must still hold the key.
        let hiddenKey = (element("connection.key").value as? String) ?? ""
        XCTAssertFalse(hiddenKey.isEmpty || hiddenKey == "API key", "the hidden key field should hold the saved key, got \"\(hiddenKey)\"")
        snap("37-connection")
        wait("connection.save").tap()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 5), "connection test should succeed against the sample server")
    }

    /// A search result opens its page zoomed out of the cover (as Aidoku's grids do), and a swipe
    /// down with the page at the top is the zoom's own way back to the results.
    func testSearchResultZooms() {
        launch()
        tab("Browse").tap()
        let search = openSearch()
        search.typeText("tide\n")
        wait("result.n-tide").tap()
        XCTAssertTrue(waitHittable(wait("novel.title")), "the novel's page opens")
        sleep(1)
        snap("33b-result-zoomed-in")
        // Back; the drag down has tours of its own (ReturnTours).
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(element("novel.title").waitForNonExistence(timeout: 5), "back zooms to the results")
        XCTAssertTrue(waitHittable(wait("result.n-tide")), "the results show again")
    }

    /// The tab bar is UIKit's: tapping the tab on show goes back to its first screen, in the Library
    /// (a UIKit stack) and in a SwiftUI tab alike, and a pushed page's title never replaces the tab's.
    func testTabReselectGoesBack() {
        launch()
        openFirstNovel()
        XCTAssertTrue(wait("novel.more").exists, "the novel page has its bar buttons")
        tab("Library").tap()
        XCTAssertTrue(wait("library.shelf").exists, "tapping Library again goes back to the Library")
        XCTAssertTrue(element("novel.title").waitForNonExistence(timeout: 3), "the novel page is gone")

        tab("Browse").tap()
        wait("browse.source.lanternhall").tap()
        XCTAssertTrue(app.navigationBars["Lantern Hall"].waitForExistence(timeout: 5))
        // By the tab bar's own buttons: the page's back button is also labelled Browse.
        let bar = app.tabBars.firstMatch
        guard bar.exists else { return } // iPad: the tabs are not a tab bar element to query
        XCTAssertTrue(bar.buttons["Browse"].exists, "the tab keeps its own title under a pushed page")
        bar.buttons["Browse"].tap()
        XCTAssertTrue(app.navigationBars["Lantern Hall"].waitForNonExistence(timeout: 3), "tapping Browse again goes back")
        XCTAssertTrue(wait("browse.source.lanternhall").exists)
        for name in ["Library", "Updates", "History", "Browse", "Settings"] {
            XCTAssertTrue(bar.buttons[name].exists, "the \(name) tab keeps its title")
        }
    }

    func testUnconfiguredOnboarding() {
        launch(["-unconfigured"])
        let connect = wait("library.connect")
        snap("40-unconfigured")
        connect.tap()
        let url = wait("connection.url")
        url.tap()
        url.typeText("reader.example.invalid")
        let key = element("connection.key")
        key.tap()
        key.typeText("sample")
        wait("connection.save").tap()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 5))
        snap("41-connected")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(element("library.novel.n-ember").waitForExistence(timeout: 8), "library loads after connecting")
    }
}
