import Foundation

enum APIError: LocalizedError, Equatable {
    case notConfigured
    case unauthorized
    case status(Int)
    case network(String)
    case decode(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Add the server address and API key in Settings."
        case .unauthorized: return "Unauthorized — check the API key in Settings."
        case .status(let code): return "The server returned \(code)."
        case .network(let message): return "Network request failed. \(message)"
        case .decode(let message): return "Could not read the server response. \(message)"
        }
    }

    var isOffline: Bool { if case .network = self { return true }; return false }
}

/// Anything that turns a request into bytes. Production uses URLSession; UI tests use
/// `SampleTransport`, so every screen can be exercised on CI without a server.
protocol Transport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

struct URLSessionTransport: Transport {
    let session: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 25
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: config)
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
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
    private let transport: Transport
    private let lock = NSLock()
    private var _credentials: Credentials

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
        var request = authorizedRequest(try makeURL(path, query: query), method: method)
        if let body {
            request.httpBody = try encoder.encode(AnyEncodable(body))
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch let error as APIError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw APIError.network(error.localizedDescription)
        }
        if response.statusCode == 401 || response.statusCode == 403 { throw APIError.unauthorized }
        guard (200..<300).contains(response.statusCode) else { throw APIError.status(response.statusCode) }
        return data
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

    func library() async throws -> [LibraryNovel] { try await get("/api/v1/admin/library", as: Items<LibraryNovel>.self).items ?? [] }
    func categories() async throws -> [Category] { try await get("/api/v1/admin/categories", as: Items<Category>.self).items ?? [] }
    func readingProgress() async throws -> [ReadingProgress] { try await get("/api/v1/admin/reading-progress", as: Items<ReadingProgress>.self).items ?? [] }
    func readingProgress(novel id: String) async throws -> ReadingProgress { try await get("/api/v1/admin/reading-progress/\(esc(id))") }
    func home() async throws -> HomeResponse { try await get("/api/v1/home") }

    func novel(_ id: String) async throws -> NovelDetail { try await get("/api/v1/novels/\(esc(id))") }
    func chapters(_ novelId: String) async throws -> [ChapterSummary] { try await get("/api/v1/novels/\(esc(novelId))/chapters", as: Items<ChapterSummary>.self).items ?? [] }
    func chapter(_ id: String, prefetch: Int? = nil, fresh: Bool = false, record: Bool = true) async throws -> ChapterDetail {
        try await get("/api/v1/chapters/\(esc(id))", query: [
            "prefetch": prefetch.map { String($0) },
            "record": record ? nil : "0",
            "_": fresh ? String(Int(Date().timeIntervalSince1970 * 1000)) : nil,
        ])
    }
    func youMayLike(_ id: String) async throws -> [NovelSummary] { try await get("/api/v1/novels/\(esc(id))/you-may-like", as: Items<NovelSummary>.self).items ?? [] }

    func addToLibrary(_ id: String) async throws { try await raw("POST", "/api/v1/admin/library/\(esc(id))") }
    func removeFromLibrary(_ id: String) async throws { try await raw("DELETE", "/api/v1/admin/library/\(esc(id))") }
    func setNotify(_ id: String, _ on: Bool) async throws { try await raw("PUT", "/api/v1/admin/library/\(esc(id))/notify", body: ["enabled": on]) }
    func setAutoDownload(_ id: String, _ on: Bool) async throws { try await raw("PUT", "/api/v1/admin/library/\(esc(id))/autodownload", body: ["enabled": on]) }
    func setCategories(_ id: String, _ ids: [Int]) async throws { try await raw("PUT", "/api/v1/admin/library/\(esc(id))/categories", body: ["categoryIds": ids]) }
    func bulk(_ request: LibraryBulkRequest) async throws -> LibraryBulkResponse { try await send("POST", "/api/v1/admin/library/bulk", body: request) }
    func refreshNovel(_ id: String) async throws { try await raw("POST", "/api/v1/admin/refresh/novel/\(esc(id))") }

    func markChapter(_ id: String, read: Bool) async throws {
        try await raw(read ? "POST" : "DELETE", "/api/v1/admin/mark-read/chapter/\(esc(id))")
    }
    func markNovel(_ id: String, read: Bool, through chapterId: String?) async throws {
        try await raw(read ? "POST" : "DELETE", "/api/v1/admin/mark-read/novel/\(esc(id))", query: ["chapter": chapterId])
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

    func registerDevice(token: String) async throws { try await raw("POST", "/api/v1/devices", body: ["token": token, "platform": "ios"]) }
    func unregisterDevice(token: String) async throws { try await raw("DELETE", "/api/v1/devices/\(esc(token))") }

    func publications() async throws -> [Publication] { try await get("/api/v1/publications", as: Items<Publication>.self).items ?? [] }
    func publicationContent(_ id: String, start: Int, limit: Int = 50) async throws -> PublicationContentPage {
        try await get("/api/v1/publications/\(esc(id))/content", query: ["start": String(start), "limit": String(limit), "resolve": "1"])
    }
    func publicationProgress(_ id: String) async throws -> PublicationLocator? {
        try await get("/api/v1/publications/\(esc(id))/progress", as: LocatorEnvelope.self).locator
    }
    func savePublicationProgress(_ id: String, _ locator: PublicationLocator) async throws {
        try await raw("PUT", "/api/v1/publications/\(esc(id))/progress", body: locator)
    }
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
        let (data, response) = try await transport.send(request)
        guard (200..<300).contains(response.statusCode) else { throw APIError.status(response.statusCode) }
        return data
    }
}

struct AnyEncodable: Encodable {
    let value: Encodable
    init(_ value: Encodable) { self.value = value }
    func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
}
