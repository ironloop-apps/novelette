import XCTest
@testable import Novelette
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@MainActor
final class ReadMarksTests: XCTestCase {
    private func list(_ count: Int, read: Set<Int> = []) -> [ChapterSummary] {
        (1...count).map {
            ChapterSummary(id: "c\($0)", novelId: "n", title: "Chapter \($0)", number: Double($0),
                           lastReadAt: read.contains($0) ? "then" : nil, chapterIndex: $0 - 1)
        }
    }
    private func readIds(_ list: [ChapterSummary]) -> [String] { list.filter(\.isRead).map(\.id) }

    /// Answers when told to, so that marks can be made while a request is on its way.
    private final class HeldTransport: Transport, @unchecked Sendable {
        var calls: [String] = []
        var asked: [URL] = []
        var status = 204
        var body = Data()
        var during: (@MainActor () -> Void)?
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            asked.append(request.url!)
            // Every mark has its time and title; those are looked at where they matter.
            let query = (request.url?.query ?? "").split(separator: "&").filter { !$0.hasPrefix("at=") && !$0.hasPrefix("title=") }
                .joined(separator: "&")
            calls.append("\(request.httpMethod ?? "") \(request.url?.path.replacingOccurrences(of: "/api/v1/admin/mark-read", with: "") ?? "")\(query.isEmpty ? "" : "?" + query)")
            let work = during
            during = nil
            if let work { await work() }
            return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }
    private func outbox() -> (ReadOutbox, OfflineStore) {
        let store = OfflineStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        return (ReadOutbox(store: store), store)
    }
    private func client(_ transport: Transport) -> APIClient {
        APIClient(transport: transport, credentials: Credentials(baseURL: "https://x.example.invalid", apiKey: "k"))
    }

    func testMarksApplyInOrder() {
        var l = list(6, read: [1])
        ReadMarks.apply([.novel("n", through: "c4", read: true), .chapter("c2", novel: "n", read: false)], to: &l)
        XCTAssertEqual(readIds(l), ["c1", "c3", "c4"])
        XCTAssertEqual(l[0].lastReadAt, "then", "read before stays read when it was")
        ReadMarks.apply([.novel("n", through: nil, read: false), .chapter("c5", novel: "n", read: true)], to: &l)
        XCTAssertEqual(readIds(l), ["c5"])
    }

    func testUnreadAndResumeAreCountedAsTheServerDoes() {
        XCTAssertEqual(ReadMarks.unread(in: list(6)), 6)
        XCTAssertNil(ReadMarks.resume(in: list(6)))
        // A chapter skipped behind the furthest one read isn't counted.
        let some = list(6, read: [1, 4])
        XCTAssertEqual(ReadMarks.unread(in: some), 2)
        XCTAssertEqual(ReadMarks.resume(in: some)?.id, "c5")
        let all = list(6, read: [6])
        XCTAssertEqual(ReadMarks.unread(in: all), 0)
        XCTAssertEqual(ReadMarks.resume(in: all)?.id, "c6")
    }

    func testNeighboursGoByTheServersOrder() {
        var l = list(4)
        XCTAssertEqual(ReadMarks.neighbour(of: "c2", forward: true, in: l)?.id, "c3")
        XCTAssertEqual(ReadMarks.neighbour(of: "c2", forward: false, in: l)?.id, "c1")
        XCTAssertNil(ReadMarks.neighbour(of: "c4", forward: true, in: l))
        XCTAssertNil(ReadMarks.neighbour(of: "gone", forward: true, in: l))
        l[2].chapterIndex = 9
        XCTAssertEqual(ReadMarks.neighbour(of: "c4", forward: true, in: l)?.id, "c3")
    }

    func testNextOnesToDownload() {
        let l = list(30, read: [1, 4])
        XCTAssertEqual(ReadMarks.ahead(3, in: l.reversed(), held: { $0 == "c6" }).map(\.id), ["c5", "c7", "c8"])
        XCTAssertEqual(ReadMarks.ahead(50, in: l, held: { _ in false }).count, 26)
    }

    func testClosingMarksTheChapterReadToItsEnd() {
        XCTAssertEqual(ReadMarks.closing(readToEnd: "c3", open: "c3", looking: false)?.mark, "c3")
        XCTAssertEqual(ReadMarks.closing(readToEnd: "c3", open: "c3", looking: false)?.keepPlace, false)
        // A look read to its end: that one chapter counts, the place stays.
        let look = ReadMarks.closing(readToEnd: "c40", open: "c40", looking: true)
        XCTAssertEqual(look?.mark, "c40")
        XCTAssertEqual(look?.keepPlace, true)
        // Not read to its end, or another chapter by now: nothing.
        XCTAssertNil(ReadMarks.closing(readToEnd: nil, open: "c40", looking: true))
        XCTAssertNil(ReadMarks.closing(readToEnd: "c39", open: "c40", looking: true))
    }

    func testFewestMarks() {
        let l = list(5)
        XCTAssertEqual(ReadMarks.marks(for: Array(l[0...2]), of: l, novel: "n", read: true).map(\.throughId), ["c3"])
        XCTAssertEqual(ReadMarks.marks(for: l, of: l, novel: "n", read: true).map(\.throughId), ["c5"], "not chapters out since")
        XCTAssertEqual(ReadMarks.marks(for: [l[1], l[2]], of: l, novel: "n", read: true).map(\.chapterId), ["c2", "c3"])
        let none = ReadMarks.marks(for: l, of: l, novel: "n", read: false)
        XCTAssertEqual(none.count, 1)
        XCTAssertNil(none.first?.throughId)
        XCTAssertEqual(ReadMarks.marks(for: Array(l[0...2]), of: l, novel: "n", read: false).count, 3)
        // A side story numbered low but last on the server isn't swept in, nor sweeps others in.
        var odd = l
        odd[1].chapterIndex = 9
        XCTAssertEqual(ReadMarks.marks(for: Array(odd[0...2]), of: odd, novel: "n", read: true).count, 3)
    }

    func testNovelMarksWaitAndKeepTheirPlace() async {
        let (box, store) = outbox()
        let transport = FlakyTransport()
        let api = client(transport)
        box.enqueue([.chapter("c1", novel: "n", read: true)])
        box.enqueue([.chapter("x1", novel: "other", read: true)])
        box.enqueue([.novel("n", through: nil, read: false)])
        box.enqueue([.chapter("c2", novel: "n", read: true)])
        await box.drain(using: api)
        XCTAssertEqual(box.pending.map { $0.chapterId ?? "novel" }, ["x1", "novel", "c2"], "what all unread takes back needn't be sent")
        store.flush()
        XCTAssertEqual(ReadOutbox(store: store).pending, box.pending)
        transport.online = true
        transport.calls = []
        let sent = await box.drain(using: api)
        XCTAssertTrue(sent)
        XCTAssertEqual(transport.calls, ["POST /api/v1/admin/mark-read/chapter/x1", "DELETE /api/v1/admin/mark-read/novel/n",
                                         "POST /api/v1/admin/mark-read/chapter/c2"])
    }

    func testMarksStoredByEarlierVersionsAreKept() {
        let (_, store) = outbox()
        struct Old: Codable { var chapterId: String; var read: Bool }
        store.write([Old(chapterId: "c1", read: true), Old(chapterId: "c2", read: false)], key: "outbox")
        store.flush()
        XCTAssertEqual(ReadOutbox(store: store).pending.map(\.chapterId), ["c1", "c2"])
    }

    func testAMarkMadeWhileOneIsSentIsSentAfterIt() async {
        let (box, _) = outbox()
        let transport = HeldTransport()
        box.enqueue([.chapter("c1", novel: "n", read: true), .chapter("c2", novel: "n", read: true)])
        // Taken back while its request is on the way: the list has changed under it.
        transport.during = { box.enqueue([.chapter("c1", novel: "n", read: false)]) }
        await box.drain(using: client(transport))
        XCTAssertEqual(transport.calls, ["POST /chapter/c1", "POST /chapter/c2", "DELETE /chapter/c1"])
        XCTAssertTrue(box.pending.isEmpty)
    }

    func testOnlyARealRefusalDropsAMark() async {
        for (status, left) in [(404, 0), (429, 1), (408, 1), (401, 1), (502, 1)] {
            let (box, _) = outbox()
            let transport = HeldTransport()
            transport.status = status
            box.enqueue([.novel("n", through: "c3", read: true)])
            let sent = await box.drain(using: client(transport))
            XCTAssertFalse(sent)
            XCTAssertEqual(box.pending.count, left, "\(status)")
        }
    }

    func testAnOlderAnswerIsPutRight() async {
        let (box, _) = outbox()
        box.enqueue([.chapter("c1", novel: "n", read: true)])
        let ticket = box.ticket()
        await box.drain(using: client(HeldTransport()))
        box.enqueue([.chapter("c2", novel: "n", read: true)])
        var answer = list(3) // from before both
        ReadMarks.apply(box.marks(since: ticket), to: &answer)
        XCTAssertEqual(readIds(answer), ["c1", "c2"])
        XCTAssertEqual(box.marks(since: box.ticket()).map(\.chapterId), ["c2"], "what the server took is in its next answer")
    }

    func testChaptersOpenedOfflineAreToldAfterTheMarks() async {
        let (box, store) = outbox()
        let transport = FlakyTransport()
        let api = client(transport)
        box.opened("a1", novel: "a", etag: nil)
        box.opened("b1", novel: "b", etag: nil)
        box.opened("a2", novel: "a", etag: "x")
        box.enqueue([.chapter("a1", novel: "a", read: true)])
        await box.drain(using: api)
        XCTAssertEqual(box.opened.map(\.chapterId), ["b1", "a2"], "the last of each novel")
        store.flush()
        XCTAssertEqual(ReadOutbox(store: store).opened, box.opened)
        transport.online = true
        transport.calls = []
        await box.drain(using: api)
        XCTAssertEqual(transport.calls, ["POST /api/v1/admin/mark-read/chapter/a1", "GET /api/v1/chapters/b1", "GET /api/v1/chapters/a2"])
        XCTAssertTrue(box.opened.isEmpty)
    }

    func testAMarkMadeWhileAnOpenedChapterIsToldIsSentToo() async {
        let (box, _) = outbox()
        let transport = HeldTransport()
        box.opened("a1", novel: "a", etag: nil)
        box.opened("b1", novel: "b", etag: "x")
        transport.during = { box.enqueue([.chapter("c1", novel: "n", read: true)]) }
        await box.drain(using: client(transport))
        XCTAssertEqual(transport.calls, ["GET /api/v1/chapters/a1?prefetch=0", "POST /chapter/c1", "GET /api/v1/chapters/b1?prefetch=0"])
        XCTAssertTrue(box.pending.isEmpty)
    }

    /// Chapters fail; whether the server itself is there is asked at its list of genres.
    private final class SlowSource: Transport, @unchecked Sendable {
        var there = true
        var status: Int?
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let ok = request.url!.lastPathComponent == "genres" && there
            if !ok, status == nil { throw URLError(.timedOut) }
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: ok ? 200 : status!, httpVersion: nil, headerFields: nil)!)
        }
    }

    func testASlowOpenedChapterStopsNothingAndIsLetGo() async {
        let (box, _) = outbox()
        let transport = SlowSource()
        box.opened("a1", novel: "a", etag: nil)
        box.opened("b1", novel: "b", etag: nil)
        await box.drain(using: client(transport))
        XCTAssertEqual(box.opened.map(\.chapterId), ["b1", "a1"])
        for _ in 0..<5 { await box.drain(using: client(transport)) }
        XCTAssertTrue(box.opened.isEmpty)
        // A mark waits as long as it takes.
        box.enqueue([.chapter("c1", novel: "n", read: true)])
        for _ in 0..<8 { await box.drain(using: client(transport)) }
        XCTAssertEqual(box.pending.count, 1)
    }

    func testAServerThatIsDownLosesNoOpenedChapter() async {
        let (box, _) = outbox()
        let transport = SlowSource()
        transport.there = false
        box.opened("a1", novel: "a", etag: nil)
        box.opened("b1", novel: "b", etag: nil)
        for status in [nil, 502, 530, 403] {
            transport.status = status
            for _ in 0..<5 { await box.drain(using: client(transport)) }
            XCTAssertEqual(box.opened.map(\.chapterId), ["a1", "b1"], "\(status ?? 0)")
            XCTAssertEqual(box.opened.compactMap(\.tried), [])
        }
    }

    func testOnlyADownloadIsWaitedForLong() async throws {
        final class Waits: Transport, @unchecked Sendable {
            var seen: [TimeInterval] = []
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                seen.append(request.timeoutInterval)
                throw URLError(.timedOut)
            }
        }
        let transport = Waits()
        _ = try? await client(transport).chapter("c1", prefetch: 0, record: false)
        _ = try? await client(transport).chapter("c1", prefetch: 0, record: false, patient: true)
        XCTAssertLessThan(transport.seen[0], APIClient.patience)
        XCTAssertEqual(transport.seen[1], APIClient.patience)
    }

    private func query(_ url: URL) -> [String: String] {
        Dictionary((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
    }

    func testEveryMarkSaysWhichChapterAndWhen() async {
        let (box, _) = outbox()
        let transport = HeldTransport()
        let one = ReadMark.chapter("c1", novel: "n", read: true, title: "C++ & \u{201C}One\u{201D}")
        let oldStamp = ISO8601DateFormatter().string(from: Date(timeIntervalSinceNow: -120))
        let through = ReadMark(read: true, novelId: "n", throughId: "c3", at: oldStamp, id: UUID().uuidString, title: "Chapter 3")
        // Stored by earlier versions.
        let old = ReadMark(chapterId: "c9", read: false)
        box.enqueue([one, through, old])
        await box.drain(using: client(transport))
        XCTAssertEqual(transport.asked.map(query), [["title": "C++ & \u{201C}One\u{201D}"],
                                                    ["at": oldStamp, "title": "Chapter 3", "chapter": "c3"], [:]])
        XCTAssertFalse(transport.asked[0].absoluteString.contains("+"), "a server reads it as a space")
        XCTAssertEqual(ReadMarks.marks(for: list(3), of: list(5), novel: "n", read: true).map(\.title), ["Chapter 3"])
        XCTAssertEqual(ReadMarks.marks(for: [list(3)[1]], of: list(5), novel: "n", read: false).map(\.title), ["Chapter 2"])

        // A mark that failed while offline keeps its clock time even if sent within a minute.
        let delayed = ReadMark.chapter("c4", novel: "n", read: true, title: "Chapter 4")
        box.enqueue([delayed])
        transport.status = 503
        await box.drain(using: client(transport))
        XCTAssertEqual(box.pending.first?.delayed, true)
        transport.asked = []
        transport.status = 204
        await box.drain(using: client(transport))
        XCTAssertEqual(transport.asked.map(query), [["at": delayed.at!, "title": "Chapter 4"]])
    }

    func testAMarkNobodyCanPlaceIsDoneAndTold() async {
        let (box, _) = outbox()
        let transport = HeldTransport()
        transport.status = 200
        var told: [[String]] = []
        box.onUnplaced = { told.append($0) }
        box.enqueue([.chapter("c1", novel: "n", read: true, title: "One")])
        transport.body = Data(#"{"ok":true,"applied":true}"#.utf8)
        await box.drain(using: client(transport))
        XCTAssertEqual(told, [])
        transport.body = Data(#"{"ok":true,"applied":false}"#.utf8)
        box.enqueue([.chapter("c1", novel: "n", read: true, title: "One"), .chapter("c2", novel: "n", read: true, title: "Two")])
        await box.drain(using: client(transport))
        XCTAssertEqual(told, [["n"]])
        XCTAssertTrue(box.pending.isEmpty)
    }

    func testAPrologueInFrontMovesNoMark() {
        // The ids are places: what was c2 is c3 now.
        var now = list(4)
        for (i, title) in ["Prologue", "Chapter 1", "Chapter 2", "Chapter 3"].enumerated() { now[i].title = title }
        XCTAssertTrue(ReadMarks.apply([.chapter("c2", novel: "n", read: true, title: "Chapter 2")], to: &now))
        XCTAssertEqual(readIds(now), ["c3"])
        XCTAssertFalse(ReadMarks.apply([.chapter("c1", novel: "n", read: true, title: "Gone")], to: &now))
        XCTAssertEqual(readIds(now), ["c3"], "not shown on another one")
        let (box, _) = outbox()
        box.enqueue([.chapter("c2", novel: "n", read: true, title: "Chapter 2")])
        box.enqueue([.chapter("c2", novel: "n", read: false, title: "Chapter 1")])
        XCTAssertEqual(box.pending.count, 2, "two chapters")
        box.enqueue([.chapter("c2", novel: "n", read: true, title: "Chapter 1")])
        XCTAssertEqual(box.pending.map(\.read), [true, true])
    }

    func testRefusedMarksAreToldOnceARun() async {
        let (box, _) = outbox()
        var told: [Int] = []
        box.onRefused = { told.append($0) }
        let transport = HeldTransport()
        transport.status = 502
        box.enqueue([.chapter("c1", novel: "n", read: true), .chapter("c2", novel: "n", read: true)])
        await box.drain(using: client(transport))
        XCTAssertEqual(told, [])
        transport.status = 404
        await box.drain(using: client(transport))
        XCTAssertEqual(told, [2])
    }

    func testUnreadChaptersAreEveryOneNotReadSkippedOnesToo() {
        let l = list(6, read: [1, 4])
        XCTAssertEqual(ReadMarks.wanted(ahead: .max, in: l, held: { _ in false }).map(\.id), ["c2", "c3", "c5", "c6"])
        XCTAssertEqual(ReadMarks.wanted(ahead: .max, in: l.reversed(), held: { $0 == "c3" }).map(\.id), ["c2", "c5", "c6"])
        // Next N still goes forward only.
        XCTAssertEqual(ReadMarks.wanted(ahead: 2, in: l, held: { _ in false }).map(\.id), ["c5", "c6"])
        XCTAssertEqual(ReadMarks.wanted(ahead: 10, in: l, held: { _ in false }).map(\.id), ["c5", "c6"])
    }

    func testAWriteKeepsTheValueItWasGiven() {
        let (_, store) = outbox()
        var values = Array(0..<2000)
        store.write(values, key: "k")
        values.removeAll()
        XCTAssertEqual(store.read([Int].self, key: "k")?.count, 2000)
        store.write(values, key: "k")
        XCTAssertEqual(store.read([Int].self, key: "k"), [])
    }

    func testOneOutboxForAFolder() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertTrue(ReadOutbox.shared(for: OfflineStore(root: root)) === ReadOutbox.shared(for: OfflineStore(root: root)))
    }

    func testUnplacedMarkRefreshesListAndRetriesOnce() async {
        final class ShiftServer: Transport, @unchecked Sendable {
            var calls: [String] = []
            var retryApplies = true
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let path = request.url?.path ?? ""
                calls.append("\(request.httpMethod ?? "") \(path)")
                let body: Data
                if path.hasSuffix("/chapters") {
                    body = Data(#"{"items":[{"id":"c1","novelId":"n","title":"Prologue","number":0},{"id":"c3","novelId":"n","title":"Chapter 2","number":2}]}"#.utf8)
                } else if path.hasSuffix("/c3") {
                    body = Data((retryApplies ? #"{"applied":true}"# : #"{"applied":false}"#).utf8)
                } else {
                    body = Data(#"{"applied":false}"#.utf8)
                }
                return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }

        let (box, _) = outbox()
        let server = ShiftServer()
        var unplaced: [[String]] = []
        box.onUnplaced = { unplaced.append($0) }
        box.enqueue([.chapter("c2", novel: "n", read: true, title: "Chapter 2")])
        let sent = await box.drain(using: client(server))
        XCTAssertTrue(sent)
        XCTAssertEqual(server.calls, [
            "POST /api/v1/admin/mark-read/chapter/c2",
            "GET /api/v1/novels/n/chapters",
            "POST /api/v1/admin/mark-read/chapter/c3",
        ])
        XCTAssertEqual(unplaced, [])
        XCTAssertTrue(box.pending.isEmpty)

        // When the retried mark still cannot be placed, it stops after one retry and reports unplaced.
        server.calls = []
        server.retryApplies = false
        box.enqueue([.chapter("c2", novel: "n", read: true, title: "Chapter 2")])
        let retried = await box.drain(using: client(server))
        XCTAssertFalse(retried)
        XCTAssertEqual(server.calls.count, 3)
        XCTAssertEqual(unplaced, [["n"]])
        XCTAssertTrue(box.pending.isEmpty)
    }

    func testChaptersOpenedOfflineSendTitleAndTime() async {
        let (box, _) = outbox()
        let transport = HeldTransport()
        box.opened("c2", novel: "n", etag: "\"2\"", title: "Chapter 2")
        let stamp = box.opened.first?.at
        XCTAssertEqual(box.opened.first?.title, "Chapter 2")
        XCTAssertNotNil(stamp)
        await box.drain(using: client(transport))
        XCTAssertEqual(transport.asked.map(query), [["at": stamp!, "prefetch": "0", "title": "Chapter 2"]])
        XCTAssertTrue(box.opened.isEmpty)
    }

    func testTheNextFiveAreKeptNotFiveMore() {
        let list = (1...12).map { n in
            ChapterSummary(id: "c\(n)", novelId: "n", title: "Chapter \(n)", number: Double(n), lastReadAt: n <= 3 ? "2026-12-01T10:00:00Z" : nil, chapterIndex: n)
        }
        XCTAssertEqual(ReadMarks.missing(ofNext: 5, in: list) { _ in false }.map(\.id), ["c4", "c5", "c6", "c7", "c8"])
        XCTAssertEqual(ReadMarks.missing(ofNext: 5, in: list) { ["c4", "c5", "c6"].contains($0) }.map(\.id), ["c7", "c8"], "what is here isn't fetched, nor more after it")
        XCTAssertEqual(ReadMarks.missing(ofNext: 5, in: list) { _ in true }, [])
    }

    func testHowFarApartChaptersAre() {
        // The server's order, not the numbers: a side story sits between two of them.
        let list = [("a", 1.0, 0), ("side", 100, 1), ("b", 2, 2), ("c", 3, 3)].map { id, number, index in
            ChapterSummary(id: id, novelId: "n", title: id, number: number, chapterIndex: index)
        }
        XCTAssertEqual(ReadMarks.distance(from: "a", to: "b", in: list), 2)
        XCTAssertEqual(ReadMarks.distance(from: "c", to: "side", in: list), -2)
        XCTAssertEqual(ReadMarks.distance(from: "a", to: "a", in: list), 0)
        XCTAssertNil(ReadMarks.distance(from: "a", to: "gone", in: list))
    }

    func testAChapterIsAwayFromEveryPlaceKnown() {
        let list = (1...60).map { n in ChapterSummary(id: "c\(n)", novelId: "n", title: "c\(n)", number: Double(n), chapterIndex: n) }
        func home(_ places: String..., opening id: String) -> String? { ReadMarks.home(of: places, opening: id, in: list) }
        XCTAssertNil(home("c41", "c10", opening: "c41"), "Continue on the novel's page, the Library's place still the old one")
        XCTAssertNil(home("c10", "c41", opening: "c42"), "and the other way round")
        XCTAssertEqual(home("c41", "c10", opening: "c55"), "c41")
        XCTAssertEqual(home("c10", "c41", opening: "c3"), "c41")
        XCTAssertEqual(home("c10", "gone", opening: "c3"), "c10")
        XCTAssertNil(home(opening: "c3"))
        XCTAssertNil(home("c10", opening: "gone"))
    }

    func testUpToHereGoesByTheServersOrder() {
        // Numbering starts over with the second volume.
        let list = [("a", 1.0), ("b", 2), ("c", 1), ("d", 2)].enumerated().map { i, c in
            ChapterSummary(id: c.0, novelId: "n", title: c.0, number: c.1, chapterIndex: i)
        }
        XCTAssertEqual(ReadMarks.upTo("c", in: list).map(\.id), ["a", "b", "c"], "by number it was a and c")
        XCTAssertEqual(ReadMarks.from("b", in: list).map(\.id), ["b", "c", "d"])
        XCTAssertEqual(ReadMarks.upTo("gone", in: list), [])
    }

    /// Chapters 6 to 20 read on another device: the next five are not the ones this list says.
    func testAListIsBehindWhatWasReadElsewhere() {
        let l = list(30, read: Set(1...5))
        XCTAssertFalse(ReadMarks.isBehind(l, unread: 25, place: "c6"))
        XCTAssertTrue(ReadMarks.isBehind(l, unread: 10, place: "c21"), "read elsewhere")
        XCTAssertTrue(ReadMarks.isBehind(l, unread: 27, place: "c6"), "two came out")
        XCTAssertTrue(ReadMarks.isBehind(l, unread: 25, place: "c8"), "two read elsewhere, and two came out")
        XCTAssertTrue(ReadMarks.isBehind(l, unread: 25, place: "c31"), "not listed yet")
        XCTAssertFalse(ReadMarks.isBehind(l, unread: 25, place: "c2"), "an old chapter opened again")
        XCTAssertFalse(ReadMarks.isBehind(l, unread: nil, place: nil))
        XCTAssertTrue(ReadMarks.isBehind([], unread: 0, place: nil))
        XCTAssertFalse(ReadMarks.isBehind(list(3), unread: 3, place: "c1"), "nothing read yet")
        XCTAssertFalse(ReadMarks.isBehind(list(3, read: [3]), unread: 0, place: "c3"), "all read")
    }
}
