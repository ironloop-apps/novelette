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
    func allow(_ id: String) { lock.withLock { _ = refused.remove(id) } }
    func release(_ id: String) { lock.withLock { _ = held.remove(id) } }
    func wasAsked(for id: String) -> Bool { lock.withLock { asked.contains(id) } }
    /// Told that it was opened, not only asked for it.
    func wasOpened(_ id: String) -> Bool { lock.withLock { opened.contains(id) } }
    private var opened: Set<String> = []
    private func note(_ id: String) { lock.withLock { _ = asked.insert(id) } }
    private func holds(_ id: String) -> Bool { lock.withLock { held.contains(id) } }
    private func refuses(_ id: String) -> Bool { lock.withLock { refused.contains(id) } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if let url = request.url, url.path.hasPrefix("/api/v1/chapters/") {
            let id = url.lastPathComponent
            note(id)
            if url.query?.contains("record=0") != true { lock.withLock { _ = opened.insert(id) } }
            while holds(id) { try await Task.sleep(nanoseconds: 10_000_000) }
            if refuses(id) { throw URLError(.notConnectedToInternet) }
        }
        return try await SampleTransport().send(request)
    }
}

@MainActor
final class ReaderModelTests: XCTestCase {
    private func reader(_ chapter: String, _ server: HeldSample, of novel: String = "n-ember") async -> ReaderModel {
        let app = AppModel(arguments: ["-uiTesting"], answers: server)
        await app.loadLibrary()
        await app.loadNovel(novel)
        return ReaderModel(app: app, request: ReaderRequest(novelId: novel, novelTitle: "", chapterId: chapter))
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

    /// A saved passage opened from the Wordbank, where the novel's list isn't on the device: a look all the
    /// same, with the way back, and the place stays.
    func testAPassageWithoutAListIsOnlyLookedAt() async throws {
        let server = HeldSample()
        let app = AppModel(arguments: ["-uiTesting"], answers: server)
        await app.loadLibrary()
        let place = try XCTUnwrap(app.progress["n-ember"]?.resumeChapterId)
        let model = ReaderModel(app: app, request: ReaderRequest(novelId: "n-ember", novelTitle: "", chapterId: "n-ember-c9", passage: 20))
        await model.start()
        XCTAssertEqual(model.currentId, "n-ember-c9")
        XCTAssertEqual(model.jump?.offset, 20)
        XCTAssertEqual(model.look?.home, place)
        XCTAssertTrue(model.backTitle?.hasPrefix("Back to Ch. ") ?? false, model.backTitle ?? "no way back")
        XCTAssertFalse(server.wasOpened("n-ember-c9"), "the server's place stays")
        XCTAssertEqual(app.progress["n-ember"]?.resumeChapterId, place)
        await model.backToPlace()
        XCTAssertEqual(model.currentId, place)
        XCTAssertNil(model.look)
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

    /// Read on from, also when an end reached marks nothing. A novel of its own: it is read on in.
    func testReadingOnEndsALookWithoutMarksAtTheEnd() async throws {
        let model = await reader("n-glass-c12", HeldSample(), of: "n-glass")
        model.app.reader.markReadOnLastPage = false
        model.app.reader.markReadAtBottom = false
        model.app.reader.markReadOnNext = false
        await model.start()
        let home = try XCTUnwrap(model.look?.home)
        await model.load("n-glass-c13", record: false)

        // Turned to from the middle: still only looking.
        model.reachedEnd(of: "n-glass-c12")
        model.reportPosition(chapter: "n-glass-c12", offset: 10, fraction: 0.4)
        model.crossed(into: "n-glass-c13")
        XCTAssertEqual(model.look?.home, home)
        model.crossed(into: "n-glass-c12")

        model.reachedEnd(of: "n-glass-c12")
        model.crossed(into: "n-glass-c13")
        XCTAssertNil(model.look)
        XCTAssertEqual(model.app.progress["n-glass"]?.resumeChapterId, "n-glass-c13")
        XCTAssertFalse(model.chapters.first { $0.id == "n-glass-c12" }?.isRead ?? true, "the settings say no marks")
    }

    /// The arrows go past chapters that don't come: the place moves once one is there.
    func testAChapterThatNeverCameIsNotThePlace() async throws {
        let server = HeldSample(refused: ["n-tide-c3", "n-tide-c4", "n-tide-c5"])
        let model = await reader("n-tide-c3", server, of: "n-tide")
        let place = try XCTUnwrap(model.app.progress["n-tide"]?.resumeChapterId)
        XCTAssertEqual(place, "n-tide-c3")
        await model.start()
        await model.next()
        await model.next()
        XCTAssertEqual(model.currentId, "n-tide-c5")
        XCTAssertNotNil(model.loadError)
        XCTAssertEqual(model.app.progress["n-tide"]?.resumeChapterId, place)
        XCTAssertEqual(model.app.readingChapter, "n-tide-c3")

        server.allow("n-tide-c5")
        await model.retry()
        XCTAssertNil(model.loadError)
        XCTAssertNil(model.look, "gone on to, not looked at")
        XCTAssertEqual(model.app.progress["n-tide"]?.resumeChapterId, "n-tide-c5")
        XCTAssertEqual(model.app.readingChapter, "n-tide-c5")
    }

    /// The way back fails at the end of what was looked at: going on from there still counts.
    func testReadingOnAfterTheWayBackFailed() async throws {
        let server = HeldSample()
        let model = await reader("n-iron-c12", server, of: "n-iron")
        await model.start()
        let home = try XCTUnwrap(model.look?.home)
        await model.load("n-iron-c13", record: false)
        model.reachedEnd(of: "n-iron-c12")
        server.refuse(home)
        await model.backToPlace()
        XCTAssertEqual(model.look?.home, home)
        model.crossed(into: "n-iron-c13")
        XCTAssertNil(model.look)
        XCTAssertTrue(model.chapters.first { $0.id == "n-iron-c12" }?.isRead ?? false)
    }

    /// Back to the place from the end of the chapter right before it: that one was only looked at.
    func testBackToThePlaceFromTheChapterBeforeIt() async throws {
        let model = await reader("n-moss-c3", HeldSample(), of: "n-moss")
        await model.start()
        await model.open("n-moss-c12", reading: true)
        XCTAssertNil(model.look)
        await model.open("n-moss-c6")
        XCTAssertEqual(model.look?.home, "n-moss-c12")
        await model.open("n-moss-c11")
        model.reachedEnd(of: "n-moss-c11")
        await model.backToPlace()
        XCTAssertEqual(model.currentId, "n-moss-c12")
        XCTAssertNil(model.look)
        XCTAssertFalse(model.chapters.first { $0.id == "n-moss-c11" }?.isRead ?? true)
    }

    // MARK: Read on after Find

    /// Something looked up further down, with the place at 40, then read to the chapter's end.
    private func findAndReadToTheEnd(_ model: ReaderModel, _ id: String) {
        model.reportPosition(chapter: id, offset: 40, fraction: 0.1)
        model.lookHere()
        model.reportPosition(chapter: id, offset: 900, fraction: 1)
        model.reachedEnd(of: id)
        XCTAssertEqual(model.position(of: id)?.offset, 40, "only looked at")
    }

    /// Closed in the middle of the next chapter it reopens there, here and on another device.
    func testReadingOnAfterFindIsThePlace() async throws {
        let server = HeldSample()
        let model = await reader("n-lamp-c3", server, of: "n-lamp")
        await model.start()
        await model.load("n-lamp-c4", record: false)
        findAndReadToTheEnd(model, "n-lamp-c3")
        XCTAssertFalse(server.wasOpened("n-lamp-c4"))
        model.crossed(into: "n-lamp-c4")
        XCTAssertNil(model.look)
        XCTAssertEqual(model.backTitle, "Back to Ch. 3")

        model.reportPosition(chapter: "n-lamp-c4", offset: 300, fraction: 0.4)
        model.close()
        XCTAssertEqual(model.app.progress["n-lamp"]?.resumeChapterId, "n-lamp-c4", "the way back doesn't decide")
        XCTAssertEqual(model.position(of: "n-lamp-c4")?.offset, 300)
        XCTAssertEqual(model.position(of: "n-lamp-c3")?.offset, 40)

        await settle { server.wasOpened("n-lamp-c4") && SampleReads.isRead("n-lamp", 3) }
        XCTAssertTrue(server.wasOpened("n-lamp-c4"))
        let other = await reader("n-lamp-c4", HeldSample(), of: "n-lamp")
        XCTAssertEqual(other.app.progress["n-lamp"]?.resumeChapterId, "n-lamp-c4")
        await other.start()
        XCTAssertNil(other.look, "read there, not looked at")
    }

    /// Back to the page before the Find, in both modes: also once turned back by hand, onto another page.
    func testBackAfterReadingOnFromFind() async throws {
        let model = await reader("n-salt-c3", HeldSample(), of: "n-salt")
        await model.start()
        await model.load("n-salt-c4", record: false)
        for mode in [ReaderSettings.Mode.paged, .scroll] {
            model.app.reader.mode = mode
            findAndReadToTheEnd(model, "n-salt-c3")
            if mode == .scroll { await model.next() } else { model.crossed(into: "n-salt-c4") }
            XCTAssertEqual(model.currentId, "n-salt-c4")
            XCTAssertEqual(model.app.progress["n-salt"]?.resumeChapterId, "n-salt-c4", "\(mode)")
            XCTAssertTrue(model.chapters.first { $0.id == "n-salt-c3" }?.isRead ?? false)
            if mode == .paged {
                model.crossed(into: "n-salt-c3")
                model.reportPosition(chapter: "n-salt-c3", offset: 880, fraction: 1)
                XCTAssertEqual(model.backTitle, "Back to Your Page")
            }
            await model.backToPlace()
            XCTAssertEqual(model.currentId, "n-salt-c3")
            XCTAssertEqual(model.jump?.offset, 40, "\(mode)")
            XCTAssertNil(model.backTitle)
            XCTAssertEqual(model.app.progress["n-salt"]?.resumeChapterId, "n-salt-c3")
            XCTAssertFalse(model.chapters.first { $0.id == "n-salt-c3" }?.isRead ?? true, "it isn't read any more")
        }
    }

    /// Offline, the way past a missing chapter is one that opens.
    func testTheWayPastAMissingChapterOpens() async throws {
        let server = HeldSample(refused: ["n-salt-c8", "n-salt-c9", "n-salt-c10"])
        let model = await reader("n-salt-c7", server, of: "n-salt")
        await model.start()
        await model.load("n-salt-c11", record: false)
        await model.open("n-salt-c8", reading: true)
        await settle { model.held != nil }
        XCTAssertEqual(model.held?.past, "n-salt-c8")
        XCTAssertEqual(model.held?.chapter.id, "n-salt-c11")
    }
}
