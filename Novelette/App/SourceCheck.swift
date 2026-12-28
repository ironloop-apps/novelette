import Foundation

/// Asking a novel's source for new chapters. The server reads the source in the background and
/// answers before it is done, so its job is followed to the end and the list fetched after it.
enum SourceCheck: Equatable {
    case checking
    case done(new: Int, at: Date)

    var text: String {
        switch self {
        case .checking: return "Checking the source…"
        case .done(let new, _): return new == 0 ? "No new chapters" : new == 1 ? "1 new chapter" : "\(new) new chapters"
        }
    }
}

extension AppModel {
    /// Has the source read again and the list fetched after it; how many chapters are new.
    @discardableResult
    func checkSource(_ id: String) async throws -> Int {
        if sourceChecks[id] == .checking { return 0 }
        sourceChecks[id] = .checking
        do {
            if novelEntry(id).chapters.isEmpty { await loadNovel(id) }
            let before = Set(novelEntry(id).chapters.map(\.id))
            let last = try await api.refreshJob(novel: id)?.id
            try await api.refreshNovel(id)
            try await sourceRead(id, after: last)
            await loadNovel(id, force: true)
            // The page keeps what it had when the list can't be fetched, and says why.
            if let error = novelPages[id]?.error { throw SourceCheckError(errorDescription: error) }
            let new = before.isEmpty ? 0 : novelEntry(id).chapters.filter { !before.contains($0.id) }.count
            sourceChecks[id] = .done(new: new, at: Date())
            if new > 0, inLibrary(id) != nil { Task { await loadLibrary() } }
            return new
        } catch {
            sourceChecks[id] = nil
            throw error
        }
    }

    /// Waits for the server to have read the source: usually a few seconds, a minute at most.
    private func sourceRead(_ id: String, after last: Int?) async throws {
        let started = Date()
        while Date().timeIntervalSince(started) < 60 {
            try await Task.sleep(nanoseconds: isUITesting ? 300_000_000 : 1_500_000_000)
            guard let job = try await api.refreshJob(novel: id), job.id > (last ?? 0) else {
                // Not begun, or a server that doesn't tell: long enough for most sources.
                if Date().timeIntervalSince(started) > 10 { return }
                continue
            }
            switch job.status {
            case "queued", "running": continue
            case "failed": throw SourceCheckError(errorDescription: "The source couldn't be read. \(String((job.error ?? "").prefix(140)))")
            default: return
            }
        }
        throw SourceCheckError(errorDescription: "The source is slow to answer. New chapters will show up here once the server has read it.")
    }
}

struct SourceCheckError: LocalizedError { var errorDescription: String? }
