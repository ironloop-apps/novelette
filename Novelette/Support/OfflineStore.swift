import Foundation

/// File-backed JSON store for everything the app needs with no network:
/// last-known library, novel details, chapter lists, downloaded chapters,
/// per-chapter reading positions, and the pending read-state outbox.
///
/// Everything lives under Application Support (not Caches), so iOS never purges
/// downloads the user explicitly asked for.
final class OfflineStore: @unchecked Sendable {
    let root: URL
    private let queue = DispatchQueue(label: "offline-store")
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(root: URL? = nil) {
        let base = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Novelette", isDirectory: true)
        self.root = base
        for dir in ["cache", "chapters", "positions", "books"] {
            try? FileManager.default.createDirectory(at: base.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
    }

    private func safe(_ key: String) -> String {
        // Ids are opaque server strings; hex-encode so any character is a valid file name.
        key.utf8.map { String(format: "%02x", $0) }.joined()
    }

    private func url(_ folder: String, _ key: String) -> URL {
        root.appendingPathComponent(folder).appendingPathComponent(safe(key) + ".json")
    }

    func write<T: Encodable>(_ value: T, folder: String = "cache", key: String) {
        let target = url(folder, key)
        guard let data = try? encoder.encode(value) else { return }
        queue.async { try? data.write(to: target, options: .atomic) }
    }

    func read<T: Decodable>(_ type: T.Type, folder: String = "cache", key: String) -> T? {
        queue.sync {
            guard let data = try? Data(contentsOf: url(folder, key)) else { return nil }
            return try? decoder.decode(T.self, from: data)
        }
    }

    func remove(folder: String, key: String) {
        let target = url(folder, key)
        queue.async { try? FileManager.default.removeItem(at: target) }
    }

    func flush() { queue.sync {} }

    // MARK: Downloads

    func saveChapter(_ chapter: ChapterDetail) { write(chapter, folder: "chapters", key: chapter.id) }

    /// What is downloaded, per novel, without decoding every chapter file.
    struct DownloadEntry: Codable, Hashable {
        var chapterId: String
        var novelId: String
        var novelTitle: String
        var chapterTitle: String
        var number: Double
    }

    private var indexCache: [String: DownloadEntry]?
    private let indexLock = NSLock()

    func downloadIndex() -> [String: DownloadEntry] {
        indexLock.lock(); defer { indexLock.unlock() }
        if let indexCache { return indexCache }
        let loaded = read([String: DownloadEntry].self, key: "downloads-index") ?? [:]
        indexCache = loaded
        return loaded
    }

    private func editIndex(_ change: (inout [String: DownloadEntry]) -> Void) {
        var index = downloadIndex()
        indexLock.lock()
        change(&index)
        indexCache = index
        indexLock.unlock()
        write(index, key: "downloads-index")
    }

    func recordDownload(_ entry: DownloadEntry) { editIndex { $0[entry.chapterId] = entry } }

    private func forgetDownloads(_ ids: [String]) { editIndex { index in for id in ids { index[id] = nil } } }
    func chapter(_ id: String) -> ChapterDetail? { read(ChapterDetail.self, folder: "chapters", key: id) }
    func hasChapter(_ id: String) -> Bool {
        FileManager.default.fileExists(atPath: url("chapters", id).path)
    }
    /// Cached novel pages and chapter lists (what the reader re-fetches anyway), never
    /// downloads, positions, the wordbank or the saved Library.
    private func readingCacheFiles() -> [URL] {
        let dir = root.appendingPathComponent("cache")
        return keys(in: "cache").filter { $0.key.hasPrefix("novel:") || $0.key.hasPrefix("chapters:") }
            .map { dir.appendingPathComponent($0.file) }
    }

    func readingCacheSize() -> Int64 {
        readingCacheFiles().reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    func clearReadingCache() {
        let files = readingCacheFiles()
        queue.sync { for f in files { try? FileManager.default.removeItem(at: f) } }
    }

    /// Decoded keys of a folder's files, with their file names.
    private func keys(in folder: String) -> [(key: String, file: String)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(folder).path)) ?? []
        return names.compactMap { name in decode(name).map { ($0, name) } }
    }

    private func decode(_ name: String) -> String? {
        guard name.hasSuffix(".json") else { return nil }
        let hex = Array(name.dropLast(5).utf8)
        guard hex.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var i = 0
        while i < hex.count {
            guard let b = UInt8(String(decoding: hex[i..<i + 2], as: UTF8.self), radix: 16) else { return nil }
            bytes.append(b)
            i += 2
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Every downloaded chapter id, from one directory listing (file names are hex-encoded ids).
    func downloadedChapterIDs() -> Set<String> {
        Set(keys(in: "chapters").map(\.key))
    }

    func deleteChapter(_ id: String) { remove(folder: "chapters", key: id); forgetDownloads([id]) }

    func deleteDownloads(novel id: String) {
        let ids = downloadIndex().values.filter { $0.novelId == id }.map(\.chapterId)
        for chapter in ids { remove(folder: "chapters", key: chapter) }
        forgetDownloads(ids)
    }

    func downloadedChapterCount() -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("chapters").path).count) ?? 0
    }

    func downloadsSize() -> Int64 {
        let dir = root.appendingPathComponent("chapters")
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    func deleteAllDownloads() {
        queue.sync {
            let dir = root.appendingPathComponent("chapters")
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        editIndex { $0 = [:] }
    }

    func wipe() {
        indexLock.lock(); indexCache = [:]; indexLock.unlock()
        queue.sync {
            // The wordbank is local-only (words and highlights), so it outlives a server change.
            let keep = url("cache", "wordbank").lastPathComponent
            let cache = root.appendingPathComponent("cache")
            for name in (try? FileManager.default.contentsOfDirectory(atPath: cache.path)) ?? [] where name != keep {
                try? FileManager.default.removeItem(at: cache.appendingPathComponent(name))
            }
            for dir in ["chapters", "positions", "books"] {
                let d = root.appendingPathComponent(dir)
                try? FileManager.default.removeItem(at: d)
                try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            }
        }
    }

    // MARK: Positions

    /// A reading position is a fraction through the chapter's text plus the
    /// character offset it came from. The offset is exact for the same layout;
    /// the fraction survives font and size changes.
    struct Position: Codable, Equatable {
        var offset: Int
        var fraction: Double
    }

    func position(chapter id: String) -> Position? { read(Position.self, folder: "positions", key: id) }
    func setPosition(_ position: Position, chapter id: String) { write(position, folder: "positions", key: id) }
}

/// Chapter read marks made while offline (or while the request failed) are queued
/// and replayed in order, so marking a chapter read never silently gets lost.
@MainActor
final class ReadOutbox {
    struct Entry: Codable, Equatable { var chapterId: String; var read: Bool }

    private let store: OfflineStore
    private(set) var pending: [Entry]
    private var draining = false

    init(store: OfflineStore) {
        self.store = store
        pending = store.read([Entry].self, key: "outbox") ?? []
    }

    func enqueue(chapterId: String, read: Bool) {
        // Only the latest intent for a chapter matters.
        pending.removeAll { $0.chapterId == chapterId }
        pending.append(Entry(chapterId: chapterId, read: read))
        store.write(pending, key: "outbox")
    }

    func drain(using api: APIClient) async {
        guard !draining else { return }
        draining = true
        defer { draining = false }
        while let next = pending.first {
            do {
                try await api.markChapter(next.chapterId, read: next.read)
            } catch let error as APIError where error.isOffline || error == .notConfigured {
                return
            } catch let error as APIError {
                // 4xx other than auth means the server will never accept it (e.g. the
                // chapter was deleted); drop it rather than block the queue forever.
                if case .status(let code) = error, (400..<500).contains(code) {} else { return }
            } catch { return }
            pending.removeFirst()
            store.write(pending, key: "outbox")
        }
    }
}
