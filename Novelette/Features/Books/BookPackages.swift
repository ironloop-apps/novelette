import Foundation
import CryptoKit
import Observation

/// A book stored on the device: its whole reading order (with asset references already
/// rewritten by the server), its stylesheet, its table of contents and every asset the
/// content refers to. The reader prefers a package whose revision matches the server's,
/// and falls back to it when the server cannot be reached.
struct BookPackage: Codable {
    var publicationId: String
    var title: String
    var revisionId: String
    var savedAt: Date
    var bytes: Int64
    var content: PublicationContentPage
    var styles: String
    var navigation: [PublicationNavigationItem]
}

@MainActor
@Observable
final class BookPackages {
    struct Job: Equatable { var done: Int; var total: Int; var failed: String? }
    struct Summary: Codable, Hashable { var title: String; var revisionId: String; var bytes: Int64 }

    private let root: URL
    @ObservationIgnored var api: APIClient?
    /// Which of the AI tools are on: only what those say is kept with a book.
    @ObservationIgnored var wants: @MainActor (AIFeature) -> Bool = { _ in true }
    /// Installed packages by publication id. Small: the package bodies stay on disk.
    private(set) var installed: [String: Summary] = [:]
    private(set) var jobs: [String: Job] = [:] {
        didSet {
            let now = jobs.values.reduce(0) { $0 + ($1.failed == nil ? 1 : 0) }
            if now != coming { coming = now }
        }
    }
    /// How many are on their way. Kept apart from `jobs`, which change with every file of a book: the
    /// Library was drawn again for each.
    private(set) var coming = 0
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]

    /// Books whose copy the person removed, or stopped: not fetched again unless asked for.
    @ObservationIgnored private(set) var declined: Set<String> = []
    private func decline(_ id: String, _ on: Bool) {
        guard on != declined.contains(id) else { return }
        if on { declined.insert(id) } else { declined.remove(id) }
        if let data = try? JSONEncoder().encode(declined) { try? data.write(to: root.appendingPathComponent("declined.json"), options: .atomic) }
    }

    private let store: OfflineStore

    init(store: OfflineStore) {
        self.store = store
        root = store.root.appendingPathComponent("books", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: root.appendingPathComponent("index.json")),
           let index = try? JSONDecoder().decode([String: Summary].self, from: data) {
            installed = index
        }
        if let data = try? Data(contentsOf: root.appendingPathComponent("declined.json")),
           let ids = try? JSONDecoder().decode(Set<String>.self, from: data) { declined = ids }
    }

    private func folder(_ id: String) -> URL {
        root.appendingPathComponent(id.utf8.map { String(format: "%02x", $0) }.joined(), isDirectory: true)
    }

    private func saveIndex() {
        if let data = try? JSONEncoder().encode(installed) { try? data.write(to: root.appendingPathComponent("index.json"), options: .atomic) }
    }

    nonisolated static func assetKey(_ path: String) -> String {
        SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The same, read and decoded off the main thread: a whole book is several megabytes, and the
    /// reader is sliding open meanwhile.
    func open(_ id: String) async -> BookPackage? {
        guard installed[id] != nil else { return nil }
        let file = folder(id).appendingPathComponent("package.json")
        return await Task.detached(priority: .userInitiated) {
            (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(BookPackage.self, from: $0) }
        }.value
    }

    func package(_ id: String) -> BookPackage? {
        guard installed[id] != nil, let data = try? Data(contentsOf: folder(id).appendingPathComponent("package.json")) else { return nil }
        return try? JSONDecoder().decode(BookPackage.self, from: data)
    }

    /// The stored bytes for an asset path such as `/api/v1/publications/{id}/assets/{rid}`.
    nonisolated static func asset(root: URL, path: String) -> Data? {
        guard let id = path.split(separator: "/").dropFirst(3).first else { return nil }
        let dir = root.appendingPathComponent(String(id).utf8.map { String(format: "%02x", $0) }.joined(), isDirectory: true)
        return try? Data(contentsOf: dir.appendingPathComponent("assets").appendingPathComponent(assetKey(path)))
    }

    var assetRoot: URL { root }

    var totalBytes: Int64 { installed.values.reduce(0) { $0 + $1.bytes } }

    /// `unasked`: the book being read is kept by itself. One that fails is tried again another time,
    /// without a word.
    /// The person asked for a book's download, which has just begun.
    @ObservationIgnored var onAsked: ((Publication) -> Void)?

    func download(_ book: Publication, unasked: Bool = false) {
        if !unasked { decline(book.id, false) }
        guard tasks[book.id] == nil, let api else { return }
        if !unasked { onAsked?(book) }
        jobs[book.id] = Job(done: 0, total: 1)
        runs[book.id, default: 0] += 1
        let number = runs[book.id] ?? 0
        tasks[book.id] = Task { [weak self] in
            await self?.run(book, api: api, number: number)
            // A run that was stopped, and may have been overtaken by a new one, leaves that one's handle alone.
            guard self?.runs[book.id] == number else { return }
            if unasked, self?.jobs[book.id]?.failed != nil { self?.jobs[book.id] = nil }
            self?.tasks[book.id] = nil
        }
    }

    func cancel(_ id: String) {
        decline(id, true)
        stop(id)
    }

    /// The number of the latest run of each book's download: only that run may write its state.
    @ObservationIgnored private var runs: [String: Int] = [:]

    private func stop(_ id: String) {
        runs[id, default: 0] += 1
        tasks[id]?.cancel()
        tasks[id] = nil
        jobs[id] = nil
    }

    func remove(_ id: String) {
        cancel(id)
        try? FileManager.default.removeItem(at: folder(id))
        installed[id] = nil
        saveIndex()
    }

    func removeAll() {
        for id in Array(installed.keys) + Array(jobs.keys) { remove(id) }
    }

    /// Another server's books have nothing to do with these.
    func reset() {
        removeAll()
        for id in declined { decline(id, false) }
    }

    private func run(_ book: Publication, api: APIClient, number: Int) async {
        func current() -> Bool { runs[book.id] == number }
        let dir = folder(book.id)
        let assets = dir.appendingPathComponent("assets", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
            let content = try await api.allPublicationContent(book.id)
            let styles = (try? await api.publicationStyles(book.id)) ?? ""
            let navigation = (try? await api.publicationManifest(book.id))?.navigation ?? []
            // The text of a whole book is joined and searched, and its pictures and the package written,
            // off the main actor: this runs while the book may be being read.
            let id = book.id
            let paths = await Task.detached(priority: .utility) {
                Self.assetPaths(in: (content.items ?? []).map { $0.resource.contentHtml ?? "" }.joined() + styles, publication: id)
            }.value
            guard current() else { return }
            jobs[book.id] = Job(done: 0, total: paths.count + 1)
            var bytes: Int64 = 0
            for (i, path) in paths.enumerated() {
                try Task.checkCancellation()
                let target = assets.appendingPathComponent(Self.assetKey(path))
                if let have = await Task.detached(priority: .utility, operation: { Self.sizeOfFile(at: target) }).value {
                    bytes += have
                } else {
                    let data = try await api.imageData(api.authorizedRequest(try api.makeURL(path)))
                    try await Task.detached(priority: .utility) { try data.write(to: target, options: .atomic) }.value
                    bytes += Int64(data.count)
                }
                if current() { jobs[book.id]?.done = i + 1 }
            }
            let package = BookPackage(publicationId: book.id, title: book.title, revisionId: content.revisionId, savedAt: Date(),
                                      bytes: 0, content: content, styles: styles, navigation: navigation)
            let file = dir.appendingPathComponent("package.json")
            bytes += try await Task.detached(priority: .utility) {
                let data = try JSONEncoder().encode(package)
                try data.write(to: file, options: .atomic)
                return Int64(data.count)
            }.value
            try Task.checkCancellation()
            // The notes in its margins, as far as they may be told.
            if wants(.marginNotes) { await MarginNotesSession.keep(book.id, api: api, store: store) }
            await NotebookSession.keep(NotebookSession.Part.allCases.filter { wants($0.feature) }, of: book.id, revision: content.revisionId, api: api, store: store)
            if wants(.stops) { await StopsSession.keep(book.id, api: api, store: store) }
            // Cancelled or removed meanwhile: it isn't entered as installed.
            try Task.checkCancellation()
            guard current() else { return }
            installed[book.id] = Summary(title: book.title, revisionId: content.revisionId, bytes: bytes)
            saveIndex()
            jobs[book.id] = nil
        } catch is CancellationError {
            if current() { jobs[book.id] = nil }
        } catch {
            guard current() else { return }
            // A write that failed because the book was removed under it is a cancellation, not a failure.
            if Task.isCancelled { jobs[book.id] = nil } else { jobs[book.id] = Job(done: 0, total: 1, failed: error.localizedDescription) }
        }
    }

    /// The size of a file that is there; nil when it isn't.
    nonisolated static func sizeOfFile(at url: URL) -> Int64? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return Int64((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0)
    }

    /// Every server asset path the content or stylesheet refers to.
    nonisolated static func assetPaths(in html: String, publication: String) -> [String] {
        let pattern = "/api/v1/publications/[^\"'()\\s<>?#]+"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(html.startIndex..., in: html)
        // In the order they come; a set tells which have been seen.
        var seen: [String] = [], have = Set<String>()
        for match in regex.matches(in: html, range: range) {
            guard let r = Range(match.range, in: html) else { continue }
            let path = String(html[r]).replacingOccurrences(of: "&amp;", with: "&")
            if have.insert(path).inserted { seen.append(path) }
        }
        return seen
    }
}
