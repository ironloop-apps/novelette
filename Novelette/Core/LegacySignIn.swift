import Foundation

/// The React Native app's saved sign-in: one JSON value holding the address and the key.
enum LegacySignIn {
    static func decode(_ data: Data) -> (baseURL: String, apiKey: String)? {
        struct Stored: Decodable { let version: Int; let baseUrl: String?; let apiKey: String? }
        guard let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.version == 2,
              let url = stored.baseUrl, !url.isEmpty, let key = stored.apiKey, !key.isEmpty else { return nil }
        return (url, key)
    }

    /// What the old app left in Documents that nothing opens any more: its downloads. Its
    /// database stays, since saved words are read from it, and so does "dictionaries-v1":
    /// this app keeps its own dictionaries there in the same format, so they carry over.
    static let leftovers = ["downloads", "publication-packages-v1"]

    static func removeLeftovers(in documents: URL) {
        for name in leftovers { try? FileManager.default.removeItem(at: documents.appendingPathComponent(name)) }
    }
}
