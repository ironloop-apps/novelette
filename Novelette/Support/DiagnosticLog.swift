import Foundation

/// Private diagnostic events kept on this device only: failed requests, background
/// runs, download failures. Never sent anywhere; the Logs screen can copy or share them.
/// Entries hold a method, a path and a status, never the server address or the key.
final class DiagnosticLog: @unchecked Sendable {
    /// UI test launches keep their own log, so nothing from another run shows up on screen.
    static let shared = DiagnosticLog(file: ProcessInfo.processInfo.arguments.contains("-uiTesting")
        ? FileManager.default.temporaryDirectory.appendingPathComponent("diagnostics-\(UUID().uuidString).json") : nil)

    struct Event: Codable, Hashable, Identifiable {
        var id = UUID()
        var date: Date
        var level: String
        var message: String
    }

    private let lock = NSLock()
    private let file: URL
    private var events: [Event]
    private let limit = 500

    init(file: URL? = nil) {
        self.file = file ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Novelette/diagnostics.json")
        events = (try? JSONDecoder().decode([Event].self, from: Data(contentsOf: self.file))) ?? []
    }

    func record(_ message: String, level: String = "info") {
        lock.lock()
        events.append(Event(date: Date(), level: level, message: message))
        if events.count > limit { events.removeFirst(events.count - limit) }
        let snapshot = events
        lock.unlock()
        DispatchQueue.global(qos: .utility).async { [file] in
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(snapshot).write(to: file, options: .atomic)
        }
    }

    var all: [Event] { lock.lock(); defer { lock.unlock() }; return events.reversed() }

    func clear() {
        lock.lock(); events = []; lock.unlock()
        try? FileManager.default.removeItem(at: file)
    }

    func formatted() -> String {
        let f = ISO8601DateFormatter()
        return all.map { "\(f.string(from: $0.date)) [\($0.level)] \($0.message)" }.joined(separator: "\n")
    }
}
