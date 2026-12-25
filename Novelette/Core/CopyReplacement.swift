import Foundation

/// After a move to another source: downloaded copies of the old one, each kept until its chapter has
/// arrived from the new one. What is awaited outlives the app, as the download queue does; one that
/// never comes leaves the old copy where it is.
enum CopyReplacement {
    /// Which new chapter takes the place of which downloaded one, new id to old: by a title only one
    /// has on either side, else by such a number. One that can't be told stays out, and so stays.
    static func pairs(old: [OfflineStore.DownloadEntry], new: [ChapterSummary]) -> [String: String] {
        var pairs: [String: String] = [:]
        var left = old
        func match<K: Hashable>(_ oldKey: (OfflineStore.DownloadEntry) -> K?, _ newKey: (ChapterSummary) -> K?) {
            var mine: [K: [String]] = [:], theirs: [K: [String]] = [:]
            for c in left { if let k = oldKey(c) { mine[k, default: []].append(c.chapterId) } }
            for c in new { if let k = newKey(c) { theirs[k, default: []].append(c.id) } }
            for (k, ids) in mine where ids.count == 1 {
                guard let there = theirs[k], there.count == 1, pairs[there[0]] == nil else { continue }
                pairs[there[0]] = ids[0]
            }
            let done = Set(pairs.values)
            left.removeAll { done.contains($0.chapterId) }
        }
        func title(_ s: String) -> String? {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return t.isEmpty ? nil : t
        }
        match({ title($0.chapterTitle) }, { title($0.title) })
        match({ $0.number > 0 ? $0.number : nil }, { $0.number > 0 ? $0.number : nil })
        return pairs
    }
}

extension OfflineStore {
    private static let awaited = "download-replacing"

    /// New chapter ids and the old copies they are to take the place of.
    func awaitedCopies() -> [String: String] { read([String: String].self, key: Self.awaited) ?? [:] }
    func awaitCopies(_ pairs: [String: String]) {
        guard !pairs.isEmpty else { return }
        write(awaitedCopies().merging(pairs) { $1 }, key: Self.awaited)
    }

    /// The old copy goes if the new one is on the disk and whole: it can be read back, has something
    /// in it, and its pictures are here. The entry of the one deleted, nil while there is none.
    func replaceCopy(arrived id: String) -> DownloadEntry? {
        var awaited = awaitedCopies()
        guard let old = awaited[id] else { return nil }
        flush()
        guard let new = chapter(id), !ChapterContent.blocks(for: new).isEmpty,
              ChapterPictures.sources(of: new).allSatisfy({ hasPicture($0, novel: new.novelId) }) else { return nil }
        let entry = downloadIndex()[old]
        deleteChapter(old)
        awaited[id] = nil
        write(awaited, key: Self.awaited)
        return entry
    }
}
