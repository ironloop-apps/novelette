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

    /// The app's own. A background refresh uses the same one, as it keeps the downloads index in memory.
    static let main = OfflineStore()

    init(root: URL? = nil) {
        let base = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Novelette", isDirectory: true)
        self.root = base
        for dir in ["cache", "chapters", "positions", "books", "recent", "pictures"] {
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
        // Encoded there too: a long chapter list takes a while, and most writes come from the main thread.
        queue.async { [encoder] in
            // A file that is there and can't be opened (the device has not been unlocked since it started)
            // holds what was read as nothing: writing over it would lose it.
            guard !Self.isLocked(target), let data = try? encoder.encode(value) else { return }
            try? data.write(to: target, options: .atomic)
        }
    }

    /// The file exists but can't be opened for reading: protected, as before the first unlock after a start.
    private static func isLocked(_ file: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: file.path) else { return false }
        guard let handle = try? FileHandle(forReadingFrom: file) else { return true }
        try? handle.close()
        return false
    }

    /// What reading a file found: its value, nothing there, or a file that can't be opened yet.
    enum Stored<T> {
        case value(T), missing, locked
        var value: T? { if case .value(let v) = self { return v } else { return nil } }
        var isLocked: Bool { if case .locked = self { return true } else { return false } }
    }

    /// Like `read`, but a file that can't be opened is told apart from one that isn't there, so what is
    /// kept in memory can be read again once it can.
    func load<T: Decodable>(_ type: T.Type, folder: String = "cache", key: String) -> Stored<T> {
        queue.sync {
            let file = url(folder, key)
            guard FileManager.default.fileExists(atPath: file.path) else { return .missing }
            guard let data = try? Data(contentsOf: file) else { return .locked }
            guard let value = try? decoder.decode(T.self, from: data) else { return .missing }
            return .value(value)
        }
    }

    func read<T: Decodable>(_ type: T.Type, folder: String = "cache", key: String) -> T? {
        queue.sync {
            guard let data = try? Data(contentsOf: url(folder, key)) else { return nil }
            return try? decoder.decode(T.self, from: data)
        }
    }

    /// Copies one that is there but can't be read, before it is written over. An earlier copy stays.
    func setAside(key: String) {
        let from = url("cache", key), to = url("cache", key + "-unread")
        queue.sync { try? FileManager.default.copyItem(at: from, to: to) }
    }

    func remove(folder: String, key: String) {
        let target = url(folder, key)
        queue.async { try? FileManager.default.removeItem(at: target) }
    }

    /// Everything written so far is on disk when this returns.
    func flush() { queue.sync { writeIndex() } }

    // MARK: Downloads

    func saveChapter(_ chapter: ChapterDetail) { write(chapter, folder: "chapters", key: chapter.id) }

    /// Written before it returns, and whether it was: a download counts as downloaded only if it is
    /// on the disk (a full one refuses).
    /// The caller isn't held up by what else is waiting to be written, or by the write itself.
    func trySaveChapter(_ chapter: ChapterDetail) async -> Bool {
        let target = url("chapters", chapter.id)
        return await withCheckedContinuation { continuation in
            queue.async { [encoder] in
                guard let data = try? encoder.encode(chapter) else { return continuation.resume(returning: false) }
                do { try data.write(to: target, options: .atomic); continuation.resume(returning: true) } catch { continuation.resume(returning: false) }
            }
        }
    }

    /// What is downloaded, per novel, without decoding every chapter file.
    struct DownloadEntry: Codable, Hashable {
        var chapterId: String
        var novelId: String
        var novelTitle: String
        var chapterTitle: String
        var number: Double
        /// The list's title when this copy was last found to be of the chapter it names.
        var listedAs: String?
    }

    private var indexCache: [String: DownloadEntry]?
    private let indexLock = NSLock()

    func downloadIndex() -> [String: DownloadEntry] {
        indexLock.lock(); defer { indexLock.unlock() }
        if let indexCache { return indexCache }
        let stored = load([String: DownloadEntry].self, key: "downloads-index")
        var loaded = stored.value ?? [:]
        // Saved a moment after the chapters: one downloaded just before the app was stopped is
        // told by its own file.
        for id in downloadedChapterIDs() where loaded[id] == nil {
            guard let c = read(ChapterDetail.self, folder: "chapters", key: id) else { continue }
            loaded[id] = DownloadEntry(chapterId: id, novelId: c.novelId, novelTitle: "", chapterTitle: c.title, number: c.number)
        }
        // Not kept when the file can't be opened yet (before the first unlock): read again once it can.
        if !stored.isLocked { indexCache = loaded }
        return loaded
    }

    private var indexChanged = false

    private func editIndex(_ change: (inout [String: DownloadEntry]) -> Void) {
        _ = downloadIndex()
        indexLock.lock()
        // The index can't be read yet: nothing is changed in what would be written over it.
        guard indexCache != nil else { indexLock.unlock(); return }
        change(&indexCache!)
        let waiting = indexChanged
        indexChanged = true
        indexLock.unlock()
        // The whole index is one file: during a long download it is written now and then, not
        // once a chapter, and never on the main thread.
        if !waiting { queue.asyncAfter(deadline: .now() + 2) { [weak self] in self?.writeIndex() } }
    }

    /// On `queue`.
    private func writeIndex() {
        indexLock.lock()
        let index = indexChanged ? indexCache : nil
        indexChanged = false
        indexLock.unlock()
        let file = url("cache", "downloads-index")
        guard let index, !Self.isLocked(file), let data = try? JSONEncoder().encode(index) else { return }
        try? data.write(to: file, options: .atomic)
    }

    func recordDownload(_ entry: DownloadEntry) { editIndex { $0[entry.chapterId] = entry } }

    private func forgetDownloads(_ ids: [String]) { editIndex { index in for id in ids { index[id] = nil } } }
    func chapter(_ id: String) -> ChapterDetail? { read(ChapterDetail.self, folder: "chapters", key: id) }
    func hasChapter(_ id: String) -> Bool {
        FileManager.default.fileExists(atPath: url("chapters", id).path)
    }

    // MARK: Read lately

    /// Chapters opened lately and the next few, kept without being asked for: enough to go on
    /// reading in a tunnel, or after iOS closed the app. Not downloads; the oldest give way.
    static let recentLimit = 80
    func keepRecent(_ chapter: ChapterDetail) {
        write(chapter, folder: "recent", key: chapter.id)
        let dir = root.appendingPathComponent("recent")
        queue.async {
            let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            guard files.count > Self.recentLimit else { return }
            func age(_ file: URL) -> Date { (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
            for old in files.map({ ($0, age($0)) }).sorted(by: { $0.1 > $1.1 }).dropFirst(Self.recentLimit) {
                try? FileManager.default.removeItem(at: old.0)
            }
        }
    }

    /// `listed`: the title the list has for it. Under another one the id is another chapter's by now.
    func recent(_ id: String, listed: String?) -> ChapterDetail? {
        guard let kept = read(ChapterDetail.self, folder: "recent", key: id) else { return nil }
        return listed == nil || listed == kept.title ? kept : nil
    }
    /// Those of a list that open without a connection though they aren't downloaded. Looks into each
    /// copy, so not on the main thread.
    func recentOnes(in list: [ChapterSummary]) -> Set<String> {
        let files = Set(recentFiles().map(\.lastPathComponent))
        guard !files.isEmpty else { return [] }
        return Set(list.filter { files.contains(url("recent", $0.id).lastPathComponent) && recent($0.id, listed: $0.title) != nil }.map(\.id))
    }

    /// Whether it can be opened without a connection, and is the chapter the list means.
    func opensOffline(_ id: String, listed: String?) -> Bool { hasChapter(id) || (hasRecent(id) && recent(id, listed: listed) != nil) }

    func hasRecent(_ id: String) -> Bool { FileManager.default.fileExists(atPath: url("recent", id).path) }

    /// Cached novel pages, chapter lists and chapters read lately (what the reader re-fetches anyway),
    /// never downloads, positions, the wordbank or the saved Library.
    private func readingCacheFiles() -> [URL] {
        let dir = root.appendingPathComponent("cache")
        return keys(in: "cache").filter { $0.key.hasPrefix("novel:") || $0.key.hasPrefix("chapters:") || $0.key.hasPrefix("shelves:") }
            .map { dir.appendingPathComponent($0.file) } + recentFiles()
    }

    private func recentFiles() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("recent"), includingPropertiesForKeys: nil)) ?? []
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
        let pictures = pictureFolder(id)
        queue.async { try? FileManager.default.removeItem(at: pictures) }
    }

    // MARK: Their pictures

    private func pictureFolder(_ novel: String) -> URL { root.appendingPathComponent("pictures").appendingPathComponent(safe(novel)) }
    private func pictureFile(_ src: String, _ novel: String) -> URL { pictureFolder(novel).appendingPathComponent(ChapterPictures.file(src)) }

    func hasPicture(_ src: String, novel: String) -> Bool { FileManager.default.fileExists(atPath: pictureFile(src, novel).path) }
    func picture(_ src: String, novel: String) -> Data? { try? Data(contentsOf: pictureFile(src, novel)) }
    func savePicture(_ data: Data, src: String, novel: String) {
        let folder = pictureFolder(novel), file = pictureFile(src, novel)
        queue.async {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }

    /// After some of a novel's chapters were deleted: the pictures no other one shows go too.
    func prunePictures(novel: String) {
        let folder = pictureFolder(novel)
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        let left = downloadIndex().values.filter { $0.novelId == novel }.map { url("chapters", $0.chapterId) }
        queue.async { [decoder] in
            var used = Set<String>()
            for file in left {
                guard let data = try? Data(contentsOf: file), let chapter = try? decoder.decode(ChapterDetail.self, from: data) else { continue }
                used.formUnion(ChapterPictures.sources(of: chapter).map(ChapterPictures.file))
            }
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !used.contains(name) {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
        }
    }

    func downloadedChapterCount() -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("chapters").path).count) ?? 0
    }

    func downloadsSize() -> Int64 {
        func list(_ dir: URL) -> [URL] { (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? [] }
        let files = list(root.appendingPathComponent("chapters")) + list(root.appendingPathComponent("pictures")).flatMap(list)
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    func deleteAllDownloads() {
        queue.sync {
            for name in ["chapters", "pictures"] {
                let dir = root.appendingPathComponent(name)
                try? FileManager.default.removeItem(at: dir)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }
        }
        editIndex { $0 = [:] }
    }

    func wipe() {
        indexLock.lock(); indexCache = [:]; indexChanged = false; indexLock.unlock()
        queue.sync {
            // Words and highlights are the reader's own: they outlive a server change and go up to the new one.
            let keep = [url("cache", "wordbank").lastPathComponent, url("cache", "wordbank-unread").lastPathComponent]
            let cache = root.appendingPathComponent("cache")
            for name in (try? FileManager.default.contentsOfDirectory(atPath: cache.path)) ?? [] where !keep.contains(name) {
                try? FileManager.default.removeItem(at: cache.appendingPathComponent(name))
            }
            for dir in ["chapters", "positions", "books", "recent", "pictures"] {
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
        /// The chapter it is in: its title, and the server's mark for its text.
        var title: String?
        var etag: String?

        /// An id can be another chapter's by now. Under another title it is the same one only if
        /// the text is.
        func isIn(_ chapter: ChapterDetail) -> Bool {
            title == nil || title == chapter.title || (etag != nil && etag == chapter.etag)
        }
    }

    /// Every chapter with a saved position, from one directory listing.
    /// After what is still being written, as a read would be.
    func savedPositionIDs() -> Set<String> { queue.sync { Set(keys(in: "positions").map(\.key)) } }

    func position(chapter id: String) -> Position? { read(Position.self, folder: "positions", key: id) }
    func setPosition(_ position: Position, chapter id: String) { write(position, folder: "positions", key: id) }
}

/// Read marks are kept here until the server has them, and sent one at a time in the order they
/// were made, so none is lost offline or to an error, and a later one always has the last word.
@MainActor
final class ReadOutbox {
    private let store: OfflineStore
    private(set) var pending: [ReadMark]
    private var running: Task<Bool, Never>?

    init(store: OfflineStore) {
        self.store = store
        let marks = store.load([ReadMark].self, key: "outbox"), seen = store.load([Opened].self, key: "outbox-opened")
        pending = marks.value ?? []
        opened = seen.value ?? []
        unread = marks.isLocked || seen.isLocked
        journal = pending
    }

    /// Started before the device was first unlocked: the files couldn't be read, and nothing is
    /// written over them (see OfflineStore.write) until `reload` has them.
    private var unread = false

    /// Called when protected files can be read: what was waiting on the disk comes in, before what was
    /// made meanwhile.
    func reload() {
        guard unread else { return }
        let marks = store.load([ReadMark].self, key: "outbox"), seen = store.load([Opened].self, key: "outbox-opened")
        guard !marks.isLocked, !seen.isLocked else { return }
        unread = false
        let madeSince = pending, openedSince = opened
        pending = marks.value ?? []
        opened = seen.value ?? []
        journal += pending
        if madeSince.isEmpty { save() } else { enqueue(madeSince) }
        for chapter in openedSince {
            opened.removeAll { $0.novelId == chapter.novelId }
            opened.append(chapter)
        }
        saveOpened()
    }

    private static var shared: [String: ReadOutbox] = [:]
    /// The one outbox for a store's folder. A background refresh and the app each with their own
    /// would write over what the other still has to send.
    static func shared(for store: OfflineStore) -> ReadOutbox {
        if let made = shared[store.root.path] { return made }
        let made = ReadOutbox(store: store)
        shared[store.root.path] = made
        return made
    }

    func enqueue(chapterId: String, read: Bool) { enqueue([.chapter(chapterId, novel: nil, read: read)]) }

    func enqueue(_ marks: [ReadMark]) {
        guard !marks.isEmpty else { return }
        // Only the latest word on a chapter matters. By id, as a selection can be a thousand of them.
        let chapters = Dictionary(marks.compactMap { mark in mark.chapterId.map { ($0, mark) } }, uniquingKeysWith: { _, b in b })
        let novels = marks.filter { $0.chapterId == nil }
        pending.removeAll { old in
            old.chapterId.flatMap { chapters[$0] }?.replaces(old) == true || novels.contains { $0.replaces(old) }
        }
        pending += marks
        journal += marks
        save()
    }

    /// The server was changed: its chapters aren't these.
    func reset() {
        pending = []
        journal = []
        opened = []
        save()
        saveOpened()
    }

    private func save() { store.write(pending, key: "outbox") }

    // MARK: Chapters opened offline

    /// What the server needs to count a novel as read lately, as it does when it sends the chapter.
    struct Opened: Codable, Equatable {
        var novelId: String; var chapterId: String; var etag: String?
        var title: String?
        var at: String?
        /// How often the server gave no answer in time.
        var tried: Int?
    }
    /// The last one of each novel, the latest novel at the end. Apart from the marks, which must
    /// never wait for a chapter its source is slow to give.
    private(set) var opened: [Opened]

    func opened(_ chapter: String, novel: String, etag: String?, title: String? = nil) {
        opened.removeAll { $0.novelId == novel }
        opened.append(Opened(novelId: novel, chapterId: chapter, etag: etag, title: title, at: ReadMark.stamp()))
        saveOpened()
    }

    private func saveOpened() { store.write(opened, key: "outbox-opened") }

    // MARK: Answers on their way

    /// Every mark since the app started, in order.
    private var journal: [ReadMark]

    /// Taken as something is asked of the server. Its answer may have been put together before
    /// the marks still waiting now, or made while it was on its way.
    struct Ticket { fileprivate var waiting: [ReadMark]; fileprivate var from: Int }
    func ticket() -> Ticket { Ticket(waiting: pending, from: journal.count) }

    /// The marks the answer to a request may not know of, in order: they go on top of it.
    func marks(since ticket: Ticket) -> [ReadMark] {
        // Shorter only after a reset, and then the answer isn't used.
        ticket.waiting + journal.dropFirst(ticket.from)
    }

    // MARK: Sending

    /// The server has something it hadn't: its feeds have changed.
    var onSent: (() -> Void)?
    /// The server refused marks for good: they were shown here, but it will never have them.
    var onRefused: ((Int) -> Void)?
    /// The server couldn't tell which chapters of these novels some marks were for: what is shown
    /// here as marked isn't.
    var onUnplaced: (([String]) -> Void)?

    /// Sends what is waiting; a second caller waits for the same run. True if the server took any.
    @discardableResult
    func drain(using api: APIClient) async -> Bool {
        if let running { return await running.value }
        guard !pending.isEmpty || !opened.isEmpty else { return false }
        let task = Task { await self.send(using: api) }
        running = task
        return await task.value
    }

    /// Sends the phone's timestamp only for marks made offline (delayed past a failed send, or
    /// aged more than a minute), so a skewed clock doesn't misdate online marks.
    static func lateTime(_ mark: ReadMark, now: Date = Date()) -> String? {
        guard let at = mark.at else { return nil }
        if mark.delayed == true { return at }
        guard let made = WireDate.parse(at) else { return at }
        return now.timeIntervalSince(made) > 60 ? at : nil
    }

    private func sendMark(_ mark: ReadMark, using api: APIClient) async throws -> Bool {
        let sentAt = Self.lateTime(mark)
        if let chapter = mark.chapterId {
            return try await api.markChapter(chapter, read: mark.read, at: sentAt, title: mark.title)
        } else if let novel = mark.novelId {
            return try await api.markNovel(novel, read: mark.read, through: mark.throughId, at: sentAt, title: mark.title)
        }
        return true
    }

    private func send(using api: APIClient) async -> Bool {
        var sent = false
        var refused = 0
        var unplaced: [String] = []
        // With the last look at what is waiting, so a mark made after it starts a run of its own.
        defer {
            running = nil
            if sent { onSent?() }
            if refused > 0 { onRefused?(refused) }
            if !unplaced.isEmpty { onUnplaced?(unplaced) }
        }
        while true {
            while var next = pending.first {
                do {
                    var applied = try await sendMark(next, using: api)
                    if !applied {
                        if next.retried != true, let novel = next.novelId {
                            let list = try await api.chapters(novel)
                            if var retargeted = ReadMarks.retarget(next, in: list) {
                                retargeted.delayed = next.delayed
                                if let i = pending.firstIndex(of: next) { pending[i] = retargeted; save() }
                                next = retargeted
                                applied = try await sendMark(next, using: api)
                            }
                        }
                        if !applied, let novel = next.novelId, !unplaced.contains(novel) { unplaced.append(novel) }
                    }
                    if applied { sent = true }
                } catch {
                    // The server will never take it (the chapter is gone): it must not hold up the rest.
                    // Anything else can pass, so it waits, and so does everything after it.
                    guard case .status(let code)? = error as? APIError,
                          (400..<500).contains(code), ![401, 403, 408, 425, 429].contains(code) else {
                        if let i = pending.firstIndex(of: next) {
                            pending[i].delayed = true
                            save()
                        }
                        return sent
                    }
                    refused += 1
                }
                // It may have been replaced by a newer mark meanwhile, which is still to be sent.
                if pending.first == next { pending.removeFirst() } else { pending.removeAll { $0 == next } }
                save()
            }
            // One at a time, and marks made while it is asked for go before the next.
            guard var next = opened.first else { return sent }
            do {
                try await api.openedChapter(next.chapterId, etag: next.etag, title: next.title, at: next.at)
                sent = true
            } catch let error as APIError {
                // A server that is down says nothing about the chapter.
                if DownloadRetry.isUnclear(error), !(await api.isThere()) { return sent }
                // Out of reach still. Any other answer is the last word on it: a chapter opened is
                // not worth asking for again and again.
                if error == .timedOut {
                    // Its source may be slow: behind the others, and not for ever.
                    guard let i = opened.firstIndex(of: next) else { return sent }
                    opened.remove(at: i)
                    next.tried = (next.tried ?? 0) + 1
                    if next.tried! < 3 { opened.append(next) }
                    saveOpened()
                    if pending.isEmpty { return sent }
                    continue
                }
                if DownloadRetry.after(error, tried: 1) == .wait { return sent }
            } catch { return sent }
            opened.removeAll { $0 == next }
            saveOpened()
        }
    }
}
