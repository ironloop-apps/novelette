import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum APIError: LocalizedError, Equatable {
    case notConfigured
    case unauthorized
    case status(Int)
    /// A chapter the server couldn't get, with what it says of the source (see ChapterTrouble).
    case explained(Int, String)
    case network(String)
    case decode(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Add the server address and API key in Settings."
        case .unauthorized: return "Unauthorized — check the API key in Settings."
        case .status(let code), .explained(let code, _): return "The server returned \(code)."
        case .network(let message): return "Network request failed. \(message)"
        case .decode(let message): return "Could not read the server response. \(message)"
        }
    }

    var isOffline: Bool { if case .network = self { return true }; return false }
    /// No connection, or no server at the end of it: not merely slow to answer.
    var isUnreachable: Bool { isOffline && self != .timedOut }

    /// No answer in time. It counts as offline, but may be about this one request: a chapter its
    /// source is slow to give keeps the server that long too.
    static let timedOut = APIError.network("The request timed out.")
}

/// Anything that turns a request into bytes. Production uses URLSession; UI tests use
/// `SampleTransport`, so every screen can be exercised on CI without a server.
protocol Transport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

struct URLSessionTransport: Transport {
    let session: URLSession
    /// For what the server may take long over and nobody looks at a spinner for.
    private let patient: URLSession

    init() {
        func make(_ wait: TimeInterval) -> URLSession {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = wait
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            // Nothing from the server is kept in the system's cache: the app keeps what it needs itself.
            config.urlCache = nil
            return URLSession(configuration: config)
        }
        session = make(25)
        patient = make(APIClient.patience)
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let session = request.timeoutInterval >= APIClient.patience ? patient : session
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.network("No HTTP response.") }
        return (data, http)
    }
}

struct Credentials: Equatable, Sendable {
    var baseURL: String
    var apiKey: String

    var isComplete: Bool { !baseURL.isEmpty && !apiKey.isEmpty }

    /// Scheme + host, no trailing slash, no `/api/v1` — the client appends paths.
    static func normalise(_ raw: String) -> String {
        var url = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !url.isEmpty, !url.lowercased().hasPrefix("http") { url = "https://" + url }
        while url.hasSuffix("/") { url.removeLast() }
        if url.lowercased().hasSuffix("/api/v1") { url.removeLast(7) }
        return url
    }
}

/// The single place the API key is attached. Screens never build requests themselves.
final class APIClient: @unchecked Sendable {
    let transport: Transport
    private let lock = NSLock()
    private var _credentials: Credentials

    /// Settled answers, as the server tells of them. Polling alone until the app sets it up.
    private(set) var live = LiveUpdates()

    /// Before anything waits: the app's own client, talking to a real server.
    func goLive() {
        live = LiveUpdates { [weak self] in self.flatMap { ServerSocket(api: $0) } }
    }

    init(transport: Transport, credentials: Credentials) {
        self.transport = transport
        self._credentials = credentials
    }

    var credentials: Credentials {
        get { lock.withLock { _credentials } }
        set { lock.withLock { _credentials = newValue } }
    }

    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    func makeURL(_ path: String, query: [String: String?] = [:]) throws -> URL {
        let creds = credentials
        guard creds.isComplete else { throw APIError.notConfigured }
        guard var components = URLComponents(string: creds.baseURL + path) else { throw APIError.notConfigured }
        let items = query.compactMap { key, value in value.map { URLQueryItem(name: key, value: $0) } }
            .sorted { $0.name < $1.name }
        if !items.isEmpty { components.queryItems = items }
        // URLComponents leaves "+" alone, which servers read as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw APIError.notConfigured }
        return url
    }

    func authorizedRequest(_ url: URL, method: String = "GET") -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(credentials.apiKey, forHTTPHeaderField: "X-API-Key")
        return request
    }

    @discardableResult
    func raw(_ method: String, _ path: String, query: [String: String?] = [:], body: Encodable? = nil) async throws -> Data {
        try await answer(method, path, query: query, body: body).data
    }

    /// `etag`: the copy held here. A server that has the same answers without sending it again
    /// (304), which is no failure: `data` is then empty.
    private func answer(_ method: String, _ path: String, query: [String: String?] = [:], body: Encodable? = nil,
                        etag: String? = nil, patient: Bool = false, explain: Bool = false) async throws -> (data: Data, etag: String?, same: Bool) {
        var request = authorizedRequest(try makeURL(path, query: query), method: method)
        if patient { request.timeoutInterval = Self.patience }
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if let body {
            request.httpBody = try encoder.encode(AnyEncodable(body))
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch {
            let told = Self.failure(error)
            if !(error is APIError), !(told is CancellationError) {
                DiagnosticLog.shared.record("\(method) \(path) failed: \(error.localizedDescription)", level: "error")
            }
            throw told
        }
        if etag != nil, response.statusCode == 304 { return (Data(), etag, true) }
        guard (200..<300).contains(response.statusCode) else {
            DiagnosticLog.shared.record("\(method) \(path) → \(response.statusCode)", level: "warn")
            // A wrong key is a 401; a 403 is a tool the reader has switched off.
            if response.statusCode == 401 { throw APIError.unauthorized }
            if explain, let said = (try? decoder.decode([String: String].self, from: data))?["error"], !said.isEmpty {
                throw APIError.explained(response.statusCode, said)
            }
            throw APIError.status(response.statusCode)
        }
        return (data, response.value(forHTTPHeaderField: "ETag"), false)
    }

    /// What no answer at all means: stopped, too slow, or no connection.
    private static func failure(_ error: Error) -> Error {
        if error is APIError || error is CancellationError { return error }
        switch (error as? URLError)?.code {
        case .cancelled?: return CancellationError()
        case .timedOut?: return APIError.timedOut
        default: return APIError.network(error.localizedDescription)
        }
    }

    func get<T: Decodable>(_ path: String, query: [String: String?] = [:], as: T.Type = T.self) async throws -> T {
        try decode(try await raw("GET", path, query: query))
    }

    func send<T: Decodable>(_ method: String, _ path: String, body: Encodable? = nil, as: T.Type = T.self) async throws -> T {
        try decode(try await raw(method, path, body: body))
    }

    func decode<T: Decodable>(_ data: Data) throws -> T {
        do { return try decoder.decode(T.self, from: data) } catch {
            throw APIError.decode(String(describing: error).prefix(200).description)
        }
    }

    private func esc(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? s
    }

    // MARK: Endpoints

    func testConnection() async throws { _ = try await raw("GET", "/api/v1/genres") }

    /// Whether the server itself is there, asked when one chapter got no answer or an error of the
    /// server's: only then is it the chapter's own fault. A tunnel in front of a server that is
    /// down answers for it, with a 502 or the like.
    func isThere() async -> Bool {
        do { try await testConnection() } catch let error as APIError {
            if case .status(let code) = error { return code < 500 }
            return !error.isOffline
        } catch { return false }
        return true
    }

    /// A source behind a check for robots can take the server a minute. It gives the fetch up when
    /// the app hangs up, so a download that never waited longer would never come.
    static let patience: TimeInterval = 90

    func library() async throws -> [LibraryNovel] { try await get("/api/v1/admin/library", as: Items<LibraryNovel>.self).items ?? [] }
    func categories() async throws -> [Category] { try await get("/api/v1/admin/categories", as: Items<Category>.self).items ?? [] }
    func readingProgress() async throws -> [ReadingProgress] { try await get("/api/v1/admin/reading-progress", as: Items<ReadingProgress>.self).items ?? [] }
    func readingProgress(novel id: String) async throws -> ReadingProgress { try await get("/api/v1/admin/reading-progress/\(esc(id))") }
    func home() async throws -> HomeResponse { try await get("/api/v1/home") }

    func novel(_ id: String) async throws -> NovelDetail { try await get("/api/v1/novels/\(esc(id))") }
    func chapters(_ novelId: String) async throws -> [ChapterSummary] { try await get("/api/v1/novels/\(esc(novelId))/chapters", as: Items<ChapterSummary>.self).items ?? [] }
    /// `prefetch`: how many chapters after it the server fetches from the source too; nil is its own
    /// setting, right for reading on, and 0 for a chapter fetched for any other reason.
    /// `patient`: waits as long as the server may take with the source; hung up on, it gives up too,
    /// and the next try would start over. `explain`: for a reader, with the server's reason.
    func chapter(_ id: String, prefetch: Int? = nil, record: Bool = true, patient: Bool = false, explain: Bool = false) async throws -> ChapterDetail {
        let reply = try await answer("GET", "/api/v1/chapters/\(esc(id))", query: [
            "prefetch": prefetch.map { String($0) }, "record": record ? nil : "0",
        ], patient: patient, explain: explain)
        var chapter: ChapterDetail = try decode(reply.data)
        chapter.etag = reply.etag
        return chapter
    }

    /// Tells the server a chapter held here was opened, without having it sent again. The chapter
    /// comes back only if the server's is another one. `record` false: only asks whether it is.
    @discardableResult
    func openedChapter(_ id: String, etag: String?, record: Bool = true, title: String? = nil, at: String? = nil) async throws -> ChapterDetail? {
        let reply = try await answer("GET", "/api/v1/chapters/\(esc(id))",
                                     query: ["prefetch": "0", "record": record ? nil : "0", "title": title, "at": at], etag: etag)
        guard !reply.same else { return nil }
        var chapter: ChapterDetail = try decode(reply.data)
        chapter.etag = reply.etag
        return chapter
    }
    func youMayLike(_ id: String) async throws -> [NovelSummary] { try await get("/api/v1/novels/\(esc(id))/you-may-like", as: Items<NovelSummary>.self).items ?? [] }

    func addToLibrary(_ id: String) async throws { try await raw("POST", "/api/v1/admin/library/\(esc(id))") }
    func removeFromLibrary(_ id: String) async throws { try await raw("DELETE", "/api/v1/admin/library/\(esc(id))") }
    func setNotify(_ id: String, _ on: Bool) async throws { try await raw("PUT", "/api/v1/admin/library/\(esc(id))/notify", body: ["enabled": on]) }
    func setAutoDownload(_ id: String, _ on: Bool) async throws { try await raw("PUT", "/api/v1/admin/library/\(esc(id))/autodownload", body: ["enabled": on]) }
    func setCategories(_ id: String, _ ids: [Int]) async throws { try await raw("PUT", "/api/v1/admin/library/\(esc(id))/categories", body: ["categoryIds": ids]) }
    func bulk(_ request: LibraryBulkRequest) async throws -> LibraryBulkResponse { try await send("POST", "/api/v1/admin/library/bulk", body: request) }
    func refreshNovel(_ id: String) async throws { try await raw("POST", "/api/v1/admin/refresh/novel/\(esc(id))") }

    /// The latest time the server read a novel's source, done or not.
    func refreshJob(novel id: String) async throws -> ServerJob? {
        try await get("/api/v1/admin/jobs", query: ["type": "refresh_novel", "limit": "50"], as: Items<ServerJob>.self).items?
            .filter { $0.target == id }.max { $0.id < $1.id }
    }

    /// `at`: when the mark was made; `title`: the chapter's as the reader saw it. An id can be a place
    /// in the source's list and name another chapter by now, so these say which one is meant. False:
    /// the server can't tell which any more. It is done with all the same, and nothing was marked.
    func markChapter(_ id: String, read: Bool, at: String? = nil, title: String? = nil) async throws -> Bool {
        applied(try await raw(read ? "POST" : "DELETE", "/api/v1/admin/mark-read/chapter/\(esc(id))", query: ["at": at, "title": title]))
    }
    func markNovel(_ id: String, read: Bool, through chapterId: String?, at: String? = nil, title: String? = nil) async throws -> Bool {
        applied(try await raw(read ? "POST" : "DELETE", "/api/v1/admin/mark-read/novel/\(esc(id))",
                              query: ["chapter": chapterId, "at": at, "title": title]))
    }
    /// An older server doesn't say, and has marked it.
    private func applied(_ answer: Data) -> Bool {
        struct Answer: Decodable { var applied: Bool? }
        return (try? JSONDecoder().decode(Answer.self, from: answer))?.applied ?? true
    }

    func search(_ q: String, source: String? = nil, page: Int = 1) async throws -> SearchResponse {
        try await get("/api/v1/search", query: ["q": q, "source": source, "page": page > 1 ? String(page) : nil])
    }
    func sources() async throws -> [SourceInfo] { try await get("/api/v1/admin/sources", as: Items<SourceInfo>.self).items ?? [] }
    func listing(source: String, listing: String, page: Int) async throws -> SearchResponse {
        try await get("/api/v1/live/listing", query: ["source": source, "kind": listing, "page": String(page)])
    }

    func history(page: Int) async throws -> HistoryResponse { try await get("/api/v1/admin/history", query: ["page": String(page)]) }
    func deleteHistoryDay(novel: String, day: String) async throws {
        try await raw("DELETE", "/api/v1/admin/history/day", query: ["novel": novel, "day": day])
    }

    func historyDay(novel: String, day: String) async throws -> [HistoryEntry] {
        try await get("/api/v1/admin/history", query: ["novel": novel, "day": day], as: Items<HistoryEntry>.self).items ?? []
    }
    func deleteHistoryEntry(chapter id: String) async throws { try await raw("DELETE", "/api/v1/admin/history/\(esc(id))") }
    /// `keep`: "library" keeps history for Library novels, "none" clears everything.
    @discardableResult
    func clearHistory(keep: String) async throws -> Int {
        let data = try await raw("DELETE", "/api/v1/admin/history", query: ["keep": keep])
        let result: ClearHistoryResponse = try decode(data)
        return result.removed ?? 0
    }

    // Discover
    func genres() async throws -> [GenreGroup] {
        let data = try await raw("GET", "/api/v1/genres")
        let groups: [GenreGroup]? = try? decode(data)
        return groups ?? []
    }
    func genre(_ genre: String, source: String?, page: Int) async throws -> SearchResponse {
        try await get("/api/v1/genres/\(esc(genre))", query: ["source": source, "page": String(page)])
    }
    func recommendations(page: Int, tags: [String] = []) async throws -> SearchResponse {
        try await get("/api/v1/listings/recommended", query: ["page": String(page), "tags": tags.isEmpty ? nil : tags.joined(separator: ",")])
    }
    func related(_ id: String) async throws -> [NovelSummary] { try await get("/api/v1/novels/\(esc(id))/related", as: Items<NovelSummary>.self).items ?? [] }
    func linked(_ id: String) async throws -> ScannedItems<LinkedNovel> { try await get("/api/v1/novels/\(esc(id))/linked") }
    func scanYouMayLike(_ id: String) async throws { try await raw("POST", "/api/v1/admin/scan-you-may-like/novel/\(esc(id))") }
    func scanLinked(_ id: String) async throws { try await raw("POST", "/api/v1/admin/scan-links/novel/\(esc(id))") }

    // Categories
    @discardableResult
    func createCategory(_ name: String) async throws -> Category { try await send("POST", "/api/v1/admin/categories", body: ["name": name]) }
    func renameCategory(_ id: Int, _ name: String) async throws { try await raw("PUT", "/api/v1/admin/categories/\(id)", body: ["name": name]) }
    func deleteCategory(_ id: Int) async throws { try await raw("DELETE", "/api/v1/admin/categories/\(id)") }
    func setCategoryOrder(_ ids: [Int]) async throws { try await raw("PUT", "/api/v1/admin/categories/order", body: ["ids": ids]) }

    // Server-side chapter cache and migration
    /// The chapter fetched from its source again, whatever the server has of it.
    @discardableResult
    func refreshChapter(_ id: String) async throws -> ChapterDetail {
        try decode(try await answer("POST", "/api/v1/admin/refresh/chapter/\(esc(id))", patient: true, explain: true).data)
    }
    func cacheChaptersOnServer(novel: String, chapters: [String]) async throws {
        try await raw("POST", "/api/v1/admin/download/novel/\(esc(novel))", body: ServerDownload(mode: "chapters", chapterIds: chapters))
    }
    func deleteServerCache(chapters: [String]) async throws { try await raw("DELETE", "/api/v1/admin/cache/chapters", body: ["ids": chapters]) }
    func migrateSearch(from id: String, query: String) async throws -> [MigrateGroup] {
        try await get("/api/v1/admin/migrate/search", query: ["from": id, "q": query], as: MigrateSearchResponse.self).groups ?? []
    }
    /// The server reads the new source's whole chapter list first, which can take it a while.
    func migrate(from: String, to: String) async throws -> MigrateResult {
        try decode(try await answer("POST", "/api/v1/admin/migrate/execute", body: ["from": from, "to": to], patient: true, explain: true).data)
    }

    // Dictionaries
    func dictionaries() async throws -> [DictionaryCatalogEntry] { try await get("/api/v1/dictionaries", as: DictionaryCatalog.self).dictionaries ?? [] }
    func dictionaryRequest(_ id: String) throws -> URLRequest { authorizedRequest(try makeURL("/api/v1/dictionaries/\(esc(id))")) }

    /// The push project the server's alerts go through, or nil when it doesn't say.
    func pushProjectId() async throws -> String? {
        struct Reply: Decodable { let expoProjectId: String? }
        let id = try await get("/api/v1/devices", as: Reply.self).expoProjectId ?? ""
        return id.isEmpty ? nil : id
    }
    func registerDevice(token: String) async throws { try await raw("POST", "/api/v1/devices", body: ["token": token, "platform": "ios"]) }
    func unregisterDevice(token: String) async throws { try await raw("DELETE", "/api/v1/devices/\(esc(token))") }

    func publications() async throws -> [Publication] { try await get("/api/v1/publications", as: Items<Publication>.self).items ?? [] }
    func publicationContent(_ id: String, start: Int, limit: Int = 50) async throws -> PublicationContentPage {
        try await get("/api/v1/publications/\(esc(id))/content", query: ["start": String(start), "limit": String(limit), "resolve": "1"])
    }
    /// Every reading-order item. The server caps a page at 32, so this walks `next`.
    func allPublicationContent(_ id: String) async throws -> PublicationContentPage {
        var page = try await publicationContent(id, start: 0, limit: 32)
        var items = page.items ?? []
        // The rest are asked for a few at a time: a long book is several pages, and one after the
        // other each cost a trip to the server before the first page could show.
        let step = items.count
        if step > 0, step < page.total {
            let starts = Array(stride(from: step, to: page.total, by: step))
            let rest = try await withThrowingTaskGroup(of: PublicationContentPage.self) { group in
                var index = 0
                for _ in 0..<min(4, starts.count) {
                    let start = starts[index]; index += 1
                    group.addTask { try await self.publicationContent(id, start: start, limit: 32) }
                }
                var found: [PublicationContentPage] = []
                for try await one in group {
                    found.append(one)
                    if index < starts.count {
                        let start = starts[index]; index += 1
                        group.addTask { try await self.publicationContent(id, start: start, limit: 32) }
                    }
                }
                return found.sorted { $0.start < $1.start }
            }
            for next in rest {
                guard next.start == items.count, next.revisionId == page.revisionId, let more = next.items else { break }
                items += more
            }
        }
        // A page that came back shorter than the first leaves a gap: from there on, one by one.
        while items.count < page.total {
            let next = try await publicationContent(id, start: items.count, limit: 32)
            guard next.revisionId == page.revisionId, let more = next.items, !more.isEmpty else {
                throw APIError.network("The book changed while it was loading.")
            }
            items += more
        }
        page.items = items
        return page
    }
    func publication(_ id: String) async throws -> Publication { try await get("/api/v1/publications/\(esc(id))") }
    func publicationManifest(_ id: String) async throws -> PublicationManifest { try await get("/api/v1/publications/\(esc(id))/manifest") }
    func deletePublicationProgress(_ id: String) async throws { try await raw("DELETE", "/api/v1/publications/\(esc(id))/progress") }
    func setPublicationFinished(_ id: String, _ finished: Bool) async throws {
        do { try await raw(finished ? "PUT" : "DELETE", "/api/v1/publications/\(esc(id))/finish") }
        catch APIError.status(409) where !finished { /* already not finished */ }
    }
    func publicationProgress(_ id: String) async throws -> PublicationLocator? {
        try await get("/api/v1/publications/\(esc(id))/progress", as: LocatorEnvelope.self).locator
    }
    /// The place as the server saved it, with its time. A sign-in page answering instead is an error.
    @discardableResult
    func savePublicationProgress(_ id: String, _ locator: PublicationLocator) async throws -> PublicationLocator? {
        try await send("PUT", "/api/v1/publications/\(esc(id))/progress", body: locator, as: LocatorEnvelope.self).locator
    }
    /// AI "previously on" for the section at `before` (the server clamps it to the saved place).
    func publicationPreviously(_ id: String, before: Int?) async throws -> PublicationPreviously {
        try await get("/api/v1/publications/\(esc(id))/previously", query: ["before": before.map { String($0) }])
    }
    /// AI "who is this" list up to and including section `upto` (clamped to the last finished one).
    func publicationWho(_ id: String, upto: Int?) async throws -> PublicationWho {
        try await get("/api/v1/publications/\(esc(id))/who", query: ["upto": upto.map { String($0) }])
    }
    /// Who is what to whom up to a section, and never past the last one finished.
    func publicationRelations(_ id: String, upto: Int?) async throws -> PublicationRelations {
        try await get("/api/v1/publications/\(esc(id))/relations", query: ["upto": upto.map { String($0) }])
    }
    /// Margin notes up to the saved place and one page on; with `position`, one section's.
    func marginNotes(_ id: String, position: Int? = nil) async throws -> [MarginNote] {
        let list: MarginNoteList = try await get("/api/v1/publications/\(esc(id))/notes", query: ["position": position.map { String($0) }])
        return list.notes ?? []
    }
    /// Where scenes end in the section being read and the one after it.
    func stops(_ id: String) async throws -> [SceneStop] {
        let list: SceneStopList = try await get("/api/v1/publications/\(esc(id))/stops")
        return list.stops ?? []
    }
    /// What the book has explained of its world, and what it has left open, as far as it has been read.
    func world(_ id: String) async throws -> BookWorld { try await get("/api/v1/publications/\(esc(id))/world") }
    func questions(_ id: String) async throws -> BookQuestions { try await get("/api/v1/publications/\(esc(id))/questions") }
    /// Whether the server writes AI recaps, and with which model. 404 on servers without them.
    func aiStatus() async throws -> AIStatus { try await get("/api/v1/admin/llm/status") }
    /// The earlier volumes' recaps and the combined story so far (never this book's own).
    func seriesRecap(_ id: String) async throws -> SeriesRecap { try await get("/api/v1/publications/\(esc(id))/series-recap") }

    // Find, Mood, Wrapped
    func find(publicationId: String, query: String, limit: Int = 20) async throws -> BookFindResponse {
        try await get("/api/v1/publications/\(esc(publicationId))/find", query: ["q": query, "limit": String(limit)])
    }
    func findAll(query: String, limit: Int = 30) async throws -> BookFindResponse {
        try await get("/api/v1/find", query: ["q": query, "limit": String(limit)])
    }
    func pickByMood(mood: String, limit: Int = 8) async throws -> MoodPickResponse {
        try await get("/api/v1/pick", query: ["mood": mood, "limit": String(limit)])
    }
    func wrapped(year: Int, month: String? = nil) async throws -> WrappedResponse {
        try await get("/api/v1/wrapped", query: ["year": String(year), "month": month, "scope": "books"])
    }

    // Ask and Explain
    func ask(publicationId: String, question: String) async throws -> BookAnswer {
        try await send("POST", "/api/v1/publications/\(esc(publicationId))/ask", body: ["question": question])
    }
    func answer(id: String) async throws -> BookAnswer { try await get("/api/v1/asks/\(esc(id))") }
    func answers(publicationId: String) async throws -> [BookAnswer] {
        try await get("/api/v1/publications/\(esc(publicationId))/asks", query: ["limit": "200"], as: Items<BookAnswer>.self).items ?? []
    }
    func explain(publicationId: String, text: String, resourceId: String, progression: Double) async throws -> BookExplanation {
        let body = ExplainRequestBody(selectedText: text, locator: .init(resourceId: resourceId, progression: progression))
        return try await send("POST", "/api/v1/publications/\(esc(publicationId))/explain", body: body)
    }
    func explanation(id: String) async throws -> BookExplanation { try await get("/api/v1/explains/\(esc(id))") }

    // Catch Up's scene, After the Last Page, What to Read Next
    func lost(publicationId: String, resourceId: String, progression: Double) async throws -> BookBrief {
        try await send("POST", "/api/v1/publications/\(esc(publicationId))/lost",
                       body: LostRequestBody(locator: .init(resourceId: resourceId, progression: progression)))
    }
    func afterword(publicationId: String) async throws -> BookBrief {
        try await send("POST", "/api/v1/publications/\(esc(publicationId))/afterword", body: [String: String]())
    }
    /// `write`: have them looked for now.
    func clues(publicationId: String, write: Bool) async throws -> BookClues {
        let path = "/api/v1/publications/\(esc(publicationId))/clues"
        return write ? try await send("POST", path, body: [String: String]()) : try await get(path)
    }
    /// `again`: other suggestions than the last ones.
    func nextRead(again: Bool) async throws -> BookBrief {
        try await send("POST", "/api/v1/recommendations/next", body: ["again": again])
    }
    func brief(id: String) async throws -> BookBrief { try await get("/api/v1/briefs/\(esc(id))") }

    // What an unopened book is like, and Timeline
    /// `write`: have it written now if it isn't yet.
    func before(publicationId: String, write: Bool) async throws -> BookBefore {
        let path = "/api/v1/publications/\(esc(publicationId))/before"
        return write ? try await send("POST", path, body: [String: String]()) : try await get(path)
    }
    func timeline(publicationId: String) async throws -> BookTimeline { try await get("/api/v1/publications/\(esc(publicationId))/timeline") }

    // The conversation in Ask
    func talk(publicationId: String) async throws -> TalkThread { try await get("/api/v1/publications/\(esc(publicationId))/talk") }
    func say(publicationId: String, question: String) async throws -> TalkTurn {
        try await send("POST", "/api/v1/publications/\(esc(publicationId))/talk", body: ["question": question])
    }
    func deleteTalk(publicationId: String) async throws { try await raw("DELETE", "/api/v1/publications/\(esc(publicationId))/talk") }
    func talkTurn(id: String) async throws -> TalkTurn { try await get("/api/v1/talk/\(esc(id))") }
    func retryTalk(id: String) async throws -> TalkTurn { try await send("POST", "/api/v1/talk/\(esc(id))/retry", body: [String: String]()) }
    func deleteTalkTurn(id: String) async throws { try await raw("DELETE", "/api/v1/talk/\(esc(id))") }

    // My Theories
    func theories(publicationId: String) async throws -> TheoryList { try await get("/api/v1/publications/\(esc(publicationId))/theories") }
    func addTheory(publicationId: String, text: String) async throws -> BookTheory {
        try await send("POST", "/api/v1/publications/\(esc(publicationId))/theories", body: ["text": text])
    }
    func editTheory(id: String, text: String) async throws -> BookTheory { try await send("PUT", "/api/v1/theories/\(esc(id))", body: ["text": text]) }
    func deleteTheory(id: String) async throws { try await raw("DELETE", "/api/v1/theories/\(esc(id))") }
    /// Asks how the guesses turned out; `id` asks for that one again.
    func checkTheories(publicationId: String, id: String? = nil) async throws -> TheoryList {
        try await send("POST", "/api/v1/publications/\(esc(publicationId))/theories/check", body: id.map { ["id": $0] } ?? [:])
    }

    // Word practice
    func practice(limit: Int = 100) async throws -> PracticeDeck { try await get("/api/v1/wordbank/practice", query: ["limit": String(limit)]) }
    func answerWord(id: String, answer: String, answerId: String, answeredAt: String?) async throws -> PracticeCard {
        try await send("POST", "/api/v1/wordbank/words/\(esc(id))/answer", body: ["answer": answer, "answerId": answerId, "answeredAt": answeredAt].compactMapValues { $0 })
    }
    func undoWordAnswer() async throws -> PracticeCard { try await send("POST", "/api/v1/wordbank/practice/undo", body: [String: String]()) }

    // Written answers over the library
    func askLibrary(question: String) async throws -> LibraryAnswer { try await send("POST", "/api/v1/ask", body: ["question": question]) }
    func libraryAnswer(id: String) async throws -> LibraryAnswer { try await get("/api/v1/asks/\(esc(id))") }
    func libraryAnswers() async throws -> [LibraryAnswer] { try await get("/api/v1/ask", query: ["limit": "30"], as: Items<LibraryAnswer>.self).items ?? [] }

    // Which AI tools are on, kept by the server for every device.
    func aiSwitches() async throws -> AISwitches { try await get("/api/v1/ai/switches") }
    func setAISwitches(_ change: AISwitchChange) async throws -> AISwitches { try await send("PUT", "/api/v1/ai/switches", body: change) }

    // Saved words, highlights and notes, in step between devices
    func sendSaved(_ push: SavedPush) async throws -> SavedPushReply { try await send("POST", "/api/v1/saved", body: push) }
    func saved(since: Int) async throws -> SavedPage { try await get("/api/v1/saved", query: ["since": String(since)]) }

    // Word bank sync and AI enrichment
    func syncWords(_ words: [SyncWord]) async throws { try await raw("POST", "/api/v1/wordbank/words", body: ["words": words]) }
    func syncedWords(since: String?, limit: Int = 500) async throws -> [RemoteWord] {
        try await get("/api/v1/wordbank/words", query: ["since": since, "limit": String(limit)], as: RecommendationList<RemoteWord>.self).items ?? []
    }
    /// The answers for these words, whatever their age (the server takes the ids as a list).
    func syncedWords(ids: [String]) async throws -> [RemoteWord] {
        try await get("/api/v1/wordbank/words", query: ["ids": ids.joined(separator: ","), "limit": "500"], as: RecommendationList<RemoteWord>.self).items ?? []
    }
    func deleteSyncedWord(_ id: String) async throws { try await raw("DELETE", "/api/v1/wordbank/words/\(esc(id))") }

    // Shelves
    func nextBooks() async throws -> [BookRecommendation] {
        try await get("/api/v1/recommendations/books", as: RecommendationList<BookRecommendation>.self).items ?? []
    }
    func discoverBooks() async throws -> [DiscoverBook] {
        try await get("/api/v1/recommendations/discover", as: RecommendationList<DiscoverBook>.self).items ?? []
    }
    /// The whole You Might Like pool (not only the AI's picks), for its See All page.
    func catalogBooks(limit: Int = 200, offset: Int = 0) async throws -> [DiscoverBook] {
        try await get("/api/v1/catalog/books", query: ["limit": String(limit), "offset": offset > 0 ? String(offset) : nil], as: RecommendationList<DiscoverBook>.self).items ?? []
    }
    /// Among all the novels the server knows of: a title, an author, or what it is about.
    func searchBooks(_ words: String) async throws -> PoolSearch { try await get("/api/v1/books/search", query: ["q": words, "limit": "20"]) }
    /// One of them, looked up on Hardcover.
    func poolBook(_ id: String) async throws -> PoolBook { try await get("/api/v1/books/pool/\(esc(id))") }
    /// The ones like a book of the library; the first time, why each fits is written after it is asked for.
    func similarBooks(_ publication: String) async throws -> SimilarBooks { try await get("/api/v1/publications/\(esc(publication))/similar") }
    /// Hardcover's books by words: a title, or a series and its author.
    func hardcoverBooks(_ words: String) async throws -> [HardcoverHit] {
        struct Found: Codable { var results: [HardcoverHit]? }
        return try await get("/api/v1/admin/hardcover/search", query: ["q": words], as: Found.self).results ?? []
    }
    /// Both recommendation lists ranked again now; joins a request already under way.
    func refreshRecommendations() async throws -> RecommendationsRefresh {
        try await send("POST", "/api/v1/recommendations/refresh", body: [String: String]())
    }
    func recommendationsRefresh() async throws -> RecommendationsRefresh { try await get("/api/v1/recommendations/refresh") }
    func dismissRecommendation(publicationId: String) async throws {
        try await raw("POST", "/api/v1/recommendations/dismiss", body: ["publicationId": publicationId])
    }
    func dismissRecommendation(hardcoverId: Int) async throws {
        try await raw("POST", "/api/v1/recommendations/dismiss", body: ["hardcoverId": hardcoverId])
    }
    func undismissRecommendation(hardcoverId: Int) async throws {
        try await raw("DELETE", "/api/v1/recommendations/dismiss", query: ["hardcoverId": String(hardcoverId)])
    }
    /// A suggested book was looked at: it is of interest, and stays on the list.
    func openedRecommendation(hardcoverId: Int) async throws {
        try await raw("POST", "/api/v1/recommendations/opened", body: ["hardcoverId": hardcoverId])
    }

    // Get it: search, then the reader picks one copy; nothing is fetched without a pick.
    func getSearch(title: String, author: String?, hardcoverId: Int?) async throws -> GetRequest {
        try await send("POST", "/api/v1/get/search", body: GetSearchBody(title: title, author: author, hardcoverId: hardcoverId))
    }
    func getRequests(activeOnly: Bool) async throws -> [GetRequest] {
        try await get("/api/v1/get", query: ["active": activeOnly ? "1" : nil], as: Items<GetRequest>.self).items ?? []
    }
    func getRequest(_ id: String) async throws -> GetRequest { try await get("/api/v1/get/\(esc(id))") }
    func getPick(_ id: String, candidate: String) async throws -> GetRequest {
        try await send("POST", "/api/v1/get/\(esc(id))/pick", body: ["candidateId": candidate])
    }
    func getCancel(_ id: String) async throws { try await raw("DELETE", "/api/v1/get/\(esc(id))") }

    func publicationStyles(_ id: String) async throws -> String {
        String(decoding: try await raw("GET", "/api/v1/publications/\(esc(id))/styles"), as: UTF8.self)
    }

    /// Covers are proxied through the server with the key in a header, never the query,
    /// so the key never lands in a cache key or a request log.
    func coverRequest(for coverURL: String) -> URLRequest? {
        guard !coverURL.isEmpty, let url = try? makeURL("/api/v1/covers", query: ["url": coverURL]) else { return nil }
        return authorizedRequest(url)
    }

    func imageData(_ request: URLRequest) async throws -> Data {
        let data: Data, response: HTTPURLResponse
        do { (data, response) = try await transport.send(request) } catch { throw Self.failure(error) }
        guard (200..<300).contains(response.statusCode) else { throw APIError.status(response.statusCode) }
        return data
    }
}

struct ServerDownload: Encodable { var mode: String; var chapterIds: [String] }

struct GetSearchBody: Encodable { var title: String; var author: String?; var hardcoverId: Int? }

struct ExplainRequestBody: Encodable {
    struct Locator: Encodable { var resourceId: String; var progression: Double }
    var selectedText: String
    var locator: Locator
}

struct LostRequestBody: Encodable { var locator: ExplainRequestBody.Locator }

struct AnyEncodable: Encodable {
    let value: Encodable
    init(_ value: Encodable) { self.value = value }
    func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
}
