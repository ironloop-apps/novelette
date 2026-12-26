import UIKit
import XCTest
@testable import Novelette

/// Jumps and new layouts while a page is still turning, on the real paged reader in a window.
@MainActor
final class PageTurnJumpTests: XCTestCase {
    private struct Reader {
        let model: ReaderModel
        let page: PagedReaderController
        let window: UIWindow

        /// What SwiftUI does when the model or the settings change.
        @MainActor func update() {
            page.update(key: ReaderLayoutKey(settings: model.app.reader, palette: .resolve(.light, systemDark: false), renderVersion: model.renderVersion),
                        jump: model.jump)
        }
    }

    private func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    private func settle(until done: () -> Bool) async {
        for _ in 0..<250 where !done() { await pause(0.02) }
    }

    private func reader(turn: ReaderSettings.Turn, _ server: HeldSample = HeldSample()) async throws -> Reader {
        let app = AppModel(arguments: ["-uiTesting"], answers: server)
        app.reader.turn = turn
        await app.loadLibrary()
        await app.loadNovel("n-ember")
        let model = ReaderModel(app: app, request: ReaderRequest(novelId: "n-ember", novelTitle: "", chapterId: "n-ember-c3"))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let made = Reader(model: model, page: PagedReaderController(model: model), window: window)
        window.rootViewController = made.page
        window.isHidden = false
        await model.start()
        made.update()
        await settle { model.pageCount > 1 }
        XCTAssertGreaterThan(model.pageCount, 1)
        return made
    }

    func testAJumpDuringASlideStands() async throws { try await jump(during: .slide) }
    func testAJumpDuringACurlStands() async throws { try await jump(during: .curl) }

    private func jump(during turn: ReaderSettings.Turn) async throws {
        let r = try await reader(turn: turn)
        r.page.turn(forward: true)
        await pause(0.1)
        await r.model.open("n-ember-c9")
        r.update()
        await pause(1.5)
        XCTAssertEqual(r.model.currentId, "n-ember-c9")
        XCTAssertEqual(r.model.pageIndex, 0)
        // And its pages turn.
        r.page.turn(forward: true)
        await settle { r.model.pageIndex > 0 }
        XCTAssertGreaterThan(r.model.pageIndex, 0)
        XCTAssertEqual(r.model.currentId, "n-ember-c9")
    }

    /// Two quick taps without an animation are two pages.
    func testInstantKeepsQuickTaps() async throws {
        let r = try await reader(turn: .none)
        r.page.turn(forward: true)
        r.page.turn(forward: true)
        await settle { r.model.pageIndex > 1 }
        XCTAssertEqual(r.model.pageIndex, 2)
    }

    /// Larger text while a page slides: the turn counts, and the place is the one turned to.
    func testANewLayoutDuringATurnKeepsTheTurn() async throws {
        let still = try await reader(turn: .slide)
        still.page.turn(forward: true)
        await settle { still.model.pageIndex > 0 }
        let there = try XCTUnwrap(still.model.position(of: "n-ember-c3")?.offset)
        XCTAssertGreaterThan(there, 0)

        let r = try await reader(turn: .slide)
        r.page.turn(forward: true)
        await pause(0.1)
        r.model.app.reader.fontSize += 3
        r.update()
        await pause(1)
        XCTAssertEqual(r.model.position(of: "n-ember-c3")?.offset, there)
    }

    /// Gone elsewhere while a turn waits for a slow chapter: the pages there turn at once.
    func testAJumpAwayFromAWaitingTurn() async throws { try await jumpAway(turn: .slide) }
    func testAJumpAwayFromAWaitingCurl() async throws { try await jumpAway(turn: .curl) }

    private func jumpAway(turn: ReaderSettings.Turn) async throws {
        let server = HeldSample(held: ["n-ember-c4"])
        let r = try await reader(turn: turn, server)
        for _ in 0..<20 where r.model.pageIndex < r.model.pageCount - 1 {
            let before = r.model.pageIndex
            r.page.turn(forward: true)
            await settle { r.model.pageIndex > before }
        }
        r.page.turn(forward: true)
        await settle { r.model.waiting != nil }
        XCTAssertNotNil(r.model.waiting)
        await r.model.open("n-ember-c9")
        r.update()
        await pause(0.5)
        // The slow chapter comes as they turn: two taps are still two pages.
        server.release("n-ember-c4")
        r.page.turn(forward: true)
        r.page.turn(forward: true)
        await settle { r.model.pageIndex > 1 }
        XCTAssertEqual(r.model.pageIndex, 2)
        await pause(1)
        XCTAssertNotNil(r.model.details["n-ember-c4"], "it came")
        XCTAssertEqual(r.model.pageIndex, 2)
        XCTAssertEqual(r.model.currentId, "n-ember-c9")
    }
}
