import XCTest
@testable import Novelette

/// The sample server, with chapters held back until told, or refused.
final class HeldSample: Transport, @unchecked Sendable {
    private let lock = NSLock()
    private var held: Set<String>
    private var refused: Set<String>
    private var asked: Set<String> = []
    init(held: Set<String> = [], refused: Set<String> = []) { self.held = held; self.refused = refused }

    func refuse(_ id: String) { lock.withLock { _ = refused.insert(id) } }
    func release(_ id: String) { lock.withLock { _ = held.remove(id) } }
    func wasAsked(for id: String) -> Bool { lock.withLock { asked.contains(id) } }
    private func note(_ id: String) { lock.withLock { _ = asked.insert(id) } }
    private func holds(_ id: String) -> Bool { lock.withLock { held.contains(id) } }
    private func refuses(_ id: String) -> Bool { lock.withLock { refused.contains(id) } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if let url = request.url, url.path.hasPrefix("/api/v1/chapters/") {
            let id = url.lastPathComponent
            note(id)
            while holds(id) { try await Task.sleep(nanoseconds: 10_000_000) }
            if refuses(id) { throw URLError(.notConnectedToInternet) }
        }
        return try await SampleTransport().send(request)
    }
}

@MainActor
final class ReaderModelTests: XCTestCase {
    private func reader(_ chapter: String, _ server: HeldSample) async -> ReaderModel {
        let app = AppModel(arguments: ["-uiTesting"], answers: server)
        await app.loadLibrary()
        await app.loadNovel("n-ember")
        return ReaderModel(app: app, request: ReaderRequest(novelId: "n-ember", novelTitle: "", chapterId: chapter))
    }

    private func settle(until done: () -> Bool) async {
        for _ in 0..<250 where !done() { try? await Task.sleep(nanoseconds: 20_000_000) }
    }

    /// On to another chapter while the first is slow: when that one comes, it stays away.
    func testASlowFirstChapterDoesNotPullTheReaderBack() async {
        let server = HeldSample(held: ["n-ember-c3"])
        let model = await reader("n-ember-c3", server)
        let start = Task { await model.start() }
        await settle { server.wasAsked(for: "n-ember-c3") }
        await model.open("n-ember-c4")
        XCTAssertEqual(model.currentId, "n-ember-c4")
        XCTAssertEqual(model.jump?.chapterId, "n-ember-c4")
        server.release("n-ember-c3")
        await start.value
        XCTAssertNotNil(model.details["n-ember-c3"], "it came")
        XCTAssertEqual(model.currentId, "n-ember-c4")
        XCTAssertEqual(model.jump?.chapterId, "n-ember-c4")
        XCTAssertFalse(model.isLoading)
    }

    /// Back to where one reads, without a connection: still only looking, with the way back.
    /// Where that is comes from the app: other tests read on in the same sample.
    func testALookLastsUntilThePlaceIsBack() async throws {
        let server = HeldSample()
        let model = await reader("n-ember-c9", server)
        await model.start()
        let home = try XCTUnwrap(model.look?.home)
        server.refuse(home)
        await model.backToPlace()
        XCTAssertEqual(model.trouble?.chapter, home)
        XCTAssertEqual(model.currentId, "n-ember-c9")
        XCTAssertEqual(model.look?.home, home)
        model.reachedEnd(of: "n-ember-c9")
        model.close()
        XCTAssertFalse(model.chapters.first { $0.id == "n-ember-c9" }?.isRead ?? true, "looked at, not read")
    }

    func testBackToThePlaceEndsTheLook() async throws {
        let model = await reader("n-ember-c9", HeldSample())
        await model.start()
        let home = try XCTUnwrap(model.look?.home)
        await model.backToPlace()
        XCTAssertEqual(model.currentId, home)
        XCTAssertNil(model.look)
        XCTAssertFalse(model.chapters.first { $0.id == "n-ember-c9" }?.isRead ?? true)
    }
}
