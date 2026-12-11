import Foundation
import SQLite3
import AVFoundation
import Observation

// Offline word lookup. A dictionary is one SQLite file downloaded from the server
// (`/api/v1/dictionaries/{id}`), never bundled: it is tens of megabytes and changes on
// its own schedule. Files live in Documents/dictionaries-v1, the same place the React
// Native app kept them, so installed dictionaries survive the switch between apps.

/// WordNet's Morphy: candidate base forms for an inflected word. Irregular forms ship
/// in each dictionary's `exceptions` table; these are the regular suffix rules.
enum Morphy {
    private static let rules: [(pos: String, rules: [(String, String)])] = [
        ("verb", [("s", ""), ("ies", "y"), ("es", "e"), ("es", ""), ("ed", "e"), ("ed", ""), ("ing", "e"), ("ing", "")]),
        ("noun", [("s", ""), ("ses", "s"), ("xes", "x"), ("zes", "z"), ("ches", "ch"), ("shes", "sh"), ("men", "man"), ("ies", "y")]),
        ("adjective", [("er", ""), ("est", ""), ("er", "e"), ("est", "e")]),
    ]

    /// Strips edge punctuation and a possessive, which no dictionary lists.
    static func normalise(_ raw: String) -> String {
        var word = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isWordChar: (Character) -> Bool = { $0.isLetter || $0.isNumber }
        while let first = word.first, !isWordChar(first) { word.removeFirst() }
        while let last = word.last, !isWordChar(last) { word.removeLast() }
        for suffix in ["'s", "’s"] where word.hasSuffix(suffix) { word.removeLast(2) }
        return word
    }

    /// Candidates for one part of speech, longest suffix first so "ies" beats "s".
    static func candidates(_ word: String, pos: String) -> [String] {
        guard let set = rules.first(where: { $0.pos == pos })?.rules else { return [] }
        var found: [String] = []
        for (suffix, replacement) in set.sorted(by: { $0.0.count > $1.0.count }) {
            guard word.hasSuffix(suffix), word.count > suffix.count else { continue }
            let candidate = String(word.dropLast(suffix.count)) + replacement
            if candidate.count > 1, !found.contains(candidate) { found.append(candidate) }
        }
        return found
    }

    /// Every candidate across parts of speech, with the word itself first.
    static func allCandidates(_ word: String) -> [String] {
        var seen = [word]
        for pos in ["verb", "noun", "adjective"] {
            for c in candidates(word, pos: pos) where !seen.contains(c) { seen.append(c) }
        }
        return seen
    }
}

/// A read-only SQLite handle. Dictionaries are opened once and kept open.
final class SQLiteFile {
    private var db: OpaquePointer?

    init?(path: String, readOnly: Bool = true) {
        let flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE
        guard sqlite3_open_v2(path, &db, flags | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
    }

    deinit { sqlite3_close(db) }

    /// Rows as string dictionaries; numbers come back as their text form.
    func rows(_ sql: String, _ args: [String] = []) -> [[String: String]]? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, arg) in args.enumerated() { sqlite3_bind_text(stmt, Int32(i + 1), arg, -1, transient) }
        var out: [[String: String]] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            var row: [String: String] = [:]
            for c in 0..<sqlite3_column_count(stmt) {
                guard let name = sqlite3_column_name(stmt, c), let text = sqlite3_column_text(stmt, c) else { continue }
                row[String(cString: name)] = String(cString: text)
            }
            out.append(row)
        }
        return out
    }

    @discardableResult
    func run(_ sql: String, _ args: [String] = []) -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, arg) in args.enumerated() { sqlite3_bind_text(stmt, Int32(i + 1), arg, -1, transient) }
        return sqlite3_step(stmt) == SQLITE_DONE
    }
}

struct Sense: Hashable {
    var pos: String
    var sense: Int
    var gloss: String
    var synonyms: [String]
}

struct LookupResult: Hashable {
    /// The word as selected.
    var query: String
    /// The form that matched: the lemma when the surface form missed.
    var matched: String
    var dictionaryId: String
    var ipa: String?
    var senses: [Sense]
}

struct InstalledDictionary: Identifiable, Hashable {
    var id: String
    var name: String
    var publisher: String?
    var license: String?
    var schemaVersion: Int
    var bytes: Int64
    var sha256: String?
}

@MainActor
@Observable
final class DictionaryStore {
    static let supportedSchema = 1
    let root: URL
    private(set) var installed: [InstalledDictionary] = []
    /// Download progress per dictionary id, 0...1 (or -1 when the size is unknown).
    private(set) var progress: [String: Double] = [:]
    @ObservationIgnored private var open: [String: SQLiteFile] = [:]

    init(root: URL? = nil) {
        self.root = root ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("dictionaries-v1", isDirectory: true)
        refresh()
    }

    static func safe(_ id: String) -> Bool { id.range(of: "^[a-z0-9][a-z0-9._-]{0,63}$", options: .regularExpression) != nil }

    private func file(_ id: String) -> URL { root.appendingPathComponent("\(id).sqlite") }

    func refresh() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        installed = names.filter { $0.hasSuffix(".sqlite") && !$0.hasPrefix(".") }
            .map { String($0.dropLast(".sqlite".count)) }
            .sorted()
            .compactMap(describe)
    }

    private func database(_ id: String) -> SQLiteFile? {
        if let db = open[id] { return db }
        guard Self.safe(id), let db = SQLiteFile(path: file(id).path) else { return nil }
        open[id] = db
        return db
    }

    private func describe(_ id: String) -> InstalledDictionary? {
        guard let db = database(id), let rows = db.rows("SELECT key, value FROM meta") else { return nil }
        var meta: [String: String] = [:]
        for row in rows { if let k = row["key"] { meta[k] = row["value"] } }
        let size = (try? FileManager.default.attributesOfItem(atPath: file(id).path)[.size] as? Int64) ?? 0
        return InstalledDictionary(id: id, name: meta["name"] ?? id, publisher: meta["publisher"], license: meta["license"],
                                   schemaVersion: Int(meta["schemaVersion"] ?? "0") ?? 0, bytes: size,
                                   sha256: meta["catalogSha256"])
    }

    var hasDictionary: Bool { !installed.isEmpty }

    func isOutdated(_ entry: DictionaryCatalogEntry) -> Bool {
        guard let local = installed.first(where: { $0.id == entry.id }) else { return false }
        if let a = local.sha256, let b = entry.sha256 { return a != b }
        return entry.bytes > 0 && local.bytes != Int64(entry.bytes)
    }

    /// Downloads to a temp file and swaps it in only after the size checks out, so an
    /// interrupted download never replaces a working dictionary.
    func install(_ entry: DictionaryCatalogEntry, api: APIClient) async throws {
        guard Self.safe(entry.id) else { throw APIError.network("That dictionary has an unusable id.") }
        guard entry.schemaVersion <= Self.supportedSchema else { throw APIError.network("\(entry.name) needs a newer app version.") }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        progress[entry.id] = 0
        defer { progress[entry.id] = nil }
        let request = try api.dictionaryRequest(entry.id)
        let delegate = ProgressDelegate { [weak self] fraction in
            Task { @MainActor in self?.progress[entry.id] = fraction }
        }
        let temp: URL
        if api.transport is URLSessionTransport {
            let (file, response) = try await URLSession.shared.download(for: request, delegate: delegate)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw APIError.status((response as? HTTPURLResponse)?.statusCode ?? 0)
            }
            temp = file
        } else {
            // The sample server in UI tests answers in memory.
            temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try await api.imageData(request).write(to: temp)
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: temp.path)[.size] as? Int) ?? 0
        if entry.bytes > 0, size != entry.bytes { throw APIError.network("The download was incomplete. Try again.") }
        open[entry.id] = nil
        let target = file(entry.id)
        _ = try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: temp, to: target)
        if let sha = entry.sha256, let rw = SQLiteFile(path: target.path, readOnly: false) {
            rw.run("INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)", ["catalogSha256", sha])
        }
        refresh()
        guard installed.contains(where: { $0.id == entry.id }) else {
            remove(entry.id)
            throw APIError.network("That file is not a readable dictionary.")
        }
    }

    func remove(_ id: String) {
        guard Self.safe(id) else { return }
        open[id] = nil
        try? FileManager.default.removeItem(at: file(id))
        refresh()
    }

    // MARK: Lookup

    /// The first dictionary with an entry wins; within one, the surface form beats a lemma.
    func lookup(_ raw: String) -> LookupResult? {
        let query = Morphy.normalise(raw)
        guard !query.isEmpty, !query.contains(" ") else { return nil }
        for dict in installed {
            guard let db = database(dict.id) else { continue }
            var forms = Morphy.allCandidates(query)
            let exceptions = (db.rows("SELECT DISTINCT base FROM exceptions WHERE inflected = ?", [query]) ?? []).compactMap { $0["base"] }
            for base in exceptions where !forms.contains(base) { forms.insert(base, at: 1) }
            for form in forms {
                guard let rows = db.rows("SELECT display, pos, sense, gloss, synonyms FROM senses WHERE word = ? ORDER BY sense, pos LIMIT 12", [form]),
                      let first = rows.first else { continue }
                let senses = rows.map { row in
                    Sense(pos: row["pos"] ?? "", sense: Int(row["sense"] ?? "0") ?? 0, gloss: row["gloss"] ?? "",
                          synonyms: (row["synonyms"] ?? "").components(separatedBy: ", ").filter { !$0.isEmpty })
                }
                let matched = first["display"] ?? form
                var ipa: String?
                for candidate in [query, form, matched.lowercased()] {
                    if let hit = db.rows("SELECT ipa FROM pronunciations WHERE word = ? LIMIT 1", [candidate])?.first?["ipa"], !hit.isEmpty {
                        ipa = hit; break
                    }
                }
                return LookupResult(query: query, matched: matched, dictionaryId: dict.id, ipa: ipa, senses: senses)
            }
        }
        return nil
    }
}

private final class ProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let report: (Double) -> Void
    init(report: @escaping (Double) -> Void) { self.report = report }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        report(totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : -1)
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}

// MARK: Speech

/// Speaks a looked-up word with the chosen voice. English voices only: the dictionary is English.
final class WordSpeaker: @unchecked Sendable {
    static let shared = WordSpeaker()
    private let synth = AVSpeechSynthesizer()
    static let rates: [(value: Float, label: String)] = [(0.28, "Slower"), (0.42, "Slow"), (0.55, "Normal")]

    var voice: String? {
        get { UserDefaults.standard.string(forKey: "speech.voice") }
        set { UserDefaults.standard.set(newValue, forKey: "speech.voice") }
    }
    var rate: Float {
        get { UserDefaults.standard.object(forKey: "speech.rate") as? Float ?? 0.42 }
        set { UserDefaults.standard.set(newValue, forKey: "speech.rate") }
    }

    static var voices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.lowercased().hasPrefix("en") }
            .sorted { ($0.language, $0.name) < ($1.language, $1.name) }
    }

    func speak(_ text: String, voice override: String? = nil, rate overrideRate: Float? = nil) {
        synth.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: text)
        // AVSpeech rates run 0...1 with 0.5 as default; the stored scale matches expo-speech's.
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * ((overrideRate ?? rate) / 0.5)
        if let id = override ?? voice, let v = AVSpeechSynthesisVoice(identifier: id) { utterance.voice = v }
        else { utterance.voice = AVSpeechSynthesisVoice(language: "en-US") }
        synth.speak(utterance)
    }

    func stop() { synth.stopSpeaking(at: .immediate) }
}
