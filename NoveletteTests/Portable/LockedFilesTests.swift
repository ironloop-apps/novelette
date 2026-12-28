import XCTest
@testable import Novelette

/// Files that exist but can't be opened (before the device's first unlock) are never written over.
@MainActor
final class LockedFilesTests: XCTestCase {
    private func store() -> OfflineStore { OfflineStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)) }

    private func file(_ store: OfflineStore, _ key: String) -> URL {
        let name = key.utf8.map { String(format: "%02x", $0) }.joined() + ".json"
        return store.root.appendingPathComponent("cache").appendingPathComponent(name)
    }

    private func lock(_ url: URL) { try? FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path) }
    private func unlock(_ url: URL) { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }

    func testALockedFileIsToldApartAndNotWrittenOver() async throws {
        try XCTSkipIf(getuid() == 0, "root opens any file")
        let store = store()
        store.write(["real"], key: "list")
        store.flush()
        let url = file(store, "list")
        lock(url)
        defer { unlock(url) }
        guard case .locked = store.load([String].self, key: "list") else { return XCTFail("a file that can't be opened is locked, not empty") }
        guard case .missing = store.load([String].self, key: "nothing") else { return XCTFail("no file is missing") }
        store.write(["empty"], key: "list")
        store.flush()
        unlock(url)
        XCTAssertEqual(store.read([String].self, key: "list"), ["real"], "what was there is still there")
        store.write(["new"], key: "list")
        store.flush()
        XCTAssertEqual(store.read([String].self, key: "list"), ["new"], "written once it can be read")
    }

    func testTheOutboxTakesInWhatWasWaitingOnceItCanBeRead() async throws {
        try XCTSkipIf(getuid() == 0, "root opens any file")
        let store = store()
        let first = ReadMark.chapter("c1", novel: "n", read: true)
        store.write([first], key: "outbox")
        store.flush()
        let url = file(store, "outbox")
        lock(url)
        defer { unlock(url) }
        let box = ReadOutbox(store: store)
        XCTAssertTrue(box.pending.isEmpty, "read as empty while locked")
        box.enqueue([ReadMark.chapter("c2", novel: "n", read: true)])
        store.flush()
        box.reload()
        XCTAssertEqual(box.pending.map(\.chapterId), ["c2"], "still locked: nothing changes")
        unlock(url)
        XCTAssertEqual(store.read([ReadMark].self, key: "outbox")?.map(\.chapterId), ["c1"], "the real file was not written over")
        box.reload()
        XCTAssertEqual(box.pending.map(\.chapterId), ["c1", "c2"], "the waiting marks first, then the new one")
        store.flush()
        XCTAssertEqual(ReadOutbox(store: store).pending.map(\.chapterId), ["c1", "c2"])
    }
}
