import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Answers the server writes arrive over its WebSocket, and as pushes. Whoever waits for one is
// woken when it does; asking now and then is left for when neither gets through.

/// The news that something asked for has settled.
struct LiveEvent: Equatable {
    var type: String
    var id: String
    var publicationId: String?
    var status: String

    var settled: Bool { ["done", "failed"].contains(status.lowercased()) }

    /// A WebSocket message, `{"type", "data": {"id", "status", …}}`; nil for the server's others
    /// (its log, its jobs).
    static func message(_ data: Data) -> LiveEvent? {
        struct Envelope: Decodable {
            struct Body: Decodable { var id: String?; var publicationId: String?; var status: String? }
            var type: String
            var data: Body
        }
        guard let message = try? JSONDecoder().decode(Envelope.self, from: data),
              let id = message.data.id, let status = message.data.status else { return nil }
        return LiveEvent(type: message.type, id: id, publicationId: message.data.publicationId, status: status)
    }

    /// A push's data. Expo nests it under "body"; it is accepted at the top level as well.
    static func push(_ info: [AnyHashable: Any]) -> LiveEvent? {
        let data = info["body"] as? [String: Any] ?? info as? [String: Any] ?? [:]
        guard let type = data["type"] as? String, let id = data["id"] as? String else { return nil }
        let book = data["publicationId"] as? String ?? ""
        return LiveEvent(type: type, id: id, publicationId: book.isEmpty ? nil : book, status: data["status"] as? String ?? "done")
    }
}

/// One open connection.
protocol LiveSocket: Sendable {
    func receive() async throws -> Data
    func close()
}

/// The connection is open only while something is waited for: the server also sends its whole log
/// over it, which is no use to a phone.
actor LiveUpdates {
    private let open: (@Sendable () -> LiveSocket?)?
    /// How long to rest after a connection failed or broke, and to keep one nobody waits on.
    private let rest: TimeInterval
    private let linger: TimeInterval

    private var socket: LiveSocket?
    private var opening = 0
    private(set) var connected = false
    private var brokeAt = Date.distantPast
    private var waiters: [UUID: (id: String, wake: CheckedContinuation<Void, Never>)] = [:]
    /// Settled while nobody was waiting: between one look at the server and the next wait.
    private var missed: [String] = []

    /// `open` nil: no live connection at all (tests, background work).
    init(rest: TimeInterval = 15, linger: TimeInterval = 30, open: (@Sendable () -> LiveSocket?)? = nil) {
        self.rest = rest
        self.linger = linger
        self.open = open
    }

    /// Returns once `id` has settled, or when it is time to ask the server: after `polling`
    /// seconds without a connection, and `connected` with one.
    func wait(for id: String, polling: TimeInterval, connected slow: TimeInterval = 20) async {
        if let i = missed.firstIndex(of: id) { missed.remove(at: i); return }
        connect()
        let key = UUID()
        let seconds = connected ? max(slow, polling) : polling
        await withTaskCancellationHandler {
            await withCheckedContinuation { wake in
                waiters[key] = (id, wake)
                Task {
                    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    self.finish(key)
                }
            }
        } onCancel: {
            Task { await self.finish(key) }
        }
        if waiters.isEmpty { closeSoon() }
    }

    /// From the socket or a push.
    func received(_ event: LiveEvent) {
        guard event.settled else { return }
        let waiting = waiters.filter { $0.value.id == event.id }.map(\.key)
        if waiting.isEmpty {
            missed.append(event.id)
            missed = Array(missed.suffix(20))
        }
        waiting.forEach(finish)
    }

    /// Another server: nothing heard from this one counts there.
    func reset() {
        opening += 1
        socket?.close()
        socket = nil
        connected = false
        brokeAt = .distantPast
        missed = []
        Array(waiters.keys).forEach(finish)
    }

    private func finish(_ key: UUID) { waiters.removeValue(forKey: key)?.wake.resume() }

    private func connect() {
        guard socket == nil, let open, Date().timeIntervalSince(brokeAt) >= rest, let new = open() else { return }
        socket = new
        opening += 1
        let mine = opening
        Task {
            while true {
                guard let data = try? await new.receive() else { break }
                guard mine == self.opening else { return }
                // The server greets with its recent log: from then on the line is known to work.
                self.connected = true
                if let event = LiveEvent.message(data) { self.received(event) }
            }
            self.broke(mine)
        }
    }

    private func broke(_ number: Int) {
        guard number == opening, socket != nil else { return }
        socket = nil
        connected = false
        brokeAt = Date()
        // Whatever arrived meanwhile was missed: everyone asks the server now.
        Array(waiters.keys).forEach(finish)
    }

    private func closeSoon() {
        guard socket != nil else { return }
        let mine = opening
        Task {
            try? await Task.sleep(nanoseconds: UInt64(self.linger * 1_000_000_000))
            guard mine == self.opening, self.waiters.isEmpty, let socket = self.socket else { return }
            self.opening += 1
            self.socket = nil
            self.connected = false
            socket.close()
        }
    }
}

/// The server's own WebSocket, with the key in the header like any other request.
final class ServerSocket: LiveSocket, @unchecked Sendable {
    private let task: URLSessionWebSocketTask

    /// Quiet for minutes is normal here: the usual minute's limit would break the line each time.
    /// Whoever waits asks the server now and then anyway, should it have died.
    private static let patient: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 900
        return URLSession(configuration: config)
    }()

    init?(api: APIClient, session: URLSession = ServerSocket.patient) {
        guard let url = try? api.makeURL("/api/v1/ws"), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = parts.scheme == "http" ? "ws" : "wss"
        guard let address = parts.url else { return nil }
        task = session.webSocketTask(with: api.authorizedRequest(address))
        // Its greeting is the last 200 lines of the log.
        task.maximumMessageSize = 4 << 20
        task.resume()
    }

    func receive() async throws -> Data {
        switch try await task.receive() {
        case .data(let data): return data
        case .string(let text): return Data(text.utf8)
        @unknown default: return Data()
        }
    }

    func close() { task.cancel(with: .goingAway, reason: nil) }
}
