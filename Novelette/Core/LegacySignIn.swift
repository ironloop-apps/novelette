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

    /// How much room they take; 0 when there are none.
    static func leftoverBytes(in documents: URL) -> Int64 {
        leftovers.reduce(0) { sum, name in
            let files = FileManager.default.enumerator(at: documents.appendingPathComponent(name), includingPropertiesForKeys: [.fileSizeKey])
            return sum + (files?.reduce(Int64(0)) { $0 + Int64((try? ($1 as? URL)?.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) } ?? 0)
        }
    }

    /// Only when asked to, in Settings > Storage: they were somebody's downloads.
    static func removeLeftovers(in documents: URL) {
        for name in leftovers { try? FileManager.default.removeItem(at: documents.appendingPathComponent(name)) }
    }
}
