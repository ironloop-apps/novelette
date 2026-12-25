import Foundation

// "My Theories": guesses written down while reading. Nothing looks at them before the book is
// finished; then each is compared with what the book did. A guess written offline waits here.

/// GET/POST /publications/{id}/theories, PUT /theories/{id}.
struct BookTheory: Codable, Hashable, Identifiable {
    enum Verdict: String { case right, partly, wrong, open }

    var id: String
    var publicationId: String?
    var text: String
    var place: BookPlaceMark?
    /// saved, queued, running, done or failed.
    var status: String
    var verdict: String?
    var why: String?
    var citations: [BookAnswer.Citation]?
    var model: String?
    var error: String?
    var createdAt: String?
    var updatedAt: String?
    var judgedAt: String?

    var isChecking: Bool { ["queued", "running"].contains(status.lowercased()) }
    var failed: Bool { status.lowercased() == "failed" }
    var ruling: Verdict? { status.lowercased() == "done" ? Verdict(rawValue: verdict ?? "") : nil }
    /// Written here and not on the server yet.
    var isLocal: Bool { id.hasPrefix(BookTheory.localPrefix) }
    static let localPrefix = "local-"
}

struct TheoryList: Codable, Hashable {
    var publicationId: String?
    var finished: Bool?
    var items: [BookTheory]?
    var maxTheories: Int?
}

extension BookTheory.Verdict {
    var title: String {
        switch self {
        case .right: return "You were right"
        case .partly: return "Partly right"
        case .wrong: return "Not this time"
        case .open: return "Never settled"
        }
    }
    var symbol: String {
        switch self {
        case .right: return "checkmark.circle.fill"
        case .partly: return "circle.lefthalf.filled"
        case .wrong: return "xmark.circle"
        case .open: return "questionmark.circle"
        }
    }
}

enum TheoryLogic {
    static let maxLength = 1000

    static func validate(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed.count > maxLength ? nil : trimmed
    }

    /// Cleans a message from Talk or Ask so it fits in the theory field for editing.
    static func prefill(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > maxLength ? String(trimmed.prefix(maxLength)) : trimmed
    }

    /// True when the same theory (after trimming) is already saved or queued on this device.
    static func contains(_ text: String, in list: [BookTheory]) -> Bool {
        let target = prefill(text)
        guard !target.isEmpty else { return false }
        return list.contains { prefill($0.text) == target }
    }

    /// The promise under the field.
    static let promise = "Only you see these until you finish the book. Then After the Last Page tells you how they turned out."

    /// The server's list, with what was written here since (not yet sent) after it.
    static func merge(server: [BookTheory], here: [BookTheory]) -> [BookTheory] {
        server + here.filter(\.isLocal)
    }

    /// Saved guesses of a finished book nobody has compared yet. Failed ones wait for the reader.
    static func needsCheck(_ list: [BookTheory], finished: Bool) -> Bool {
        finished && list.contains { !$0.isLocal && $0.status.lowercased() == "saved" }
    }

    /// "2 right, 1 partly right, 1 never settled", once all are in.
    static func score(_ list: [BookTheory]) -> String? {
        let rulings = list.compactMap(\.ruling)
        guard !rulings.isEmpty, !list.contains(where: \.isChecking) else { return nil }
        let names: [(BookTheory.Verdict, String)] = [(.right, "right"), (.partly, "partly right"), (.wrong, "wrong"), (.open, "never settled")]
        return names.compactMap { verdict, name in
            let n = rulings.filter { $0 == verdict }.count
            return n > 0 ? "\(n) \(name)" : nil
        }.joined(separator: ", ")
    }

    static func message(for error: APIError) -> String {
        switch error {
        case .network: return "Can't connect right now."
        case .unauthorized: return "Unauthorized — check the API key in Settings."
        case .status(400): return "That theory is too long."
        case .status(403): return "My Theories is turned off in Settings, under Book AI."
        case .status(404): return "My Theories isn't available yet."
        case .status(409): return "A finished book takes no new theories, and one book holds at most 50."
        case .status(429): return "Too many theories checked this hour. Try again later."
        case .status(501): return "Book AI isn't set up yet."
        default: return "Couldn't do that right now."
        }
    }
}
