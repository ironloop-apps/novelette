import Foundation

/// A novel's other copies and what is like it, as last heard: kept, so that their row comes up with
/// the page.
struct NovelShelves: Codable, Hashable {
    var linked: [LinkedNovel] = []
    var related: [NovelSummary] = []
    var similar: [NovelSummary] = []

    var isEmpty: Bool { count == 0 }
    var count: Int { linked.count + related.count + similar.count }

    /// Where the row is, for as long as the page is open.
    enum Place: Hashable {
        /// Over the chapters: it was known as they came up.
        case top
        /// Under them, and in the ••• menu: it came later, and would have pushed them down.
        case foot
    }

    static func place(known: NovelShelves?) -> Place { known?.isEmpty == false ? .top : .foot }

    /// An answer without a part (nil: not heard) keeps what was there.
    func heard(linked: [LinkedNovel]?, related: [NovelSummary]?, similar: [NovelSummary]?, of novel: String) -> NovelShelves {
        NovelShelves(linked: linked?.filter { $0.id != novel && $0.disabled != true } ?? self.linked,
                     related: related?.filter { $0.id != novel } ?? self.related,
                     similar: similar?.filter { $0.id != novel } ?? self.similar)
    }

    /// What the page shows after an answer: a row over the chapters isn't taken from there.
    func shown(after fresh: NovelShelves, at place: Place?) -> NovelShelves { place == .top && fresh.isEmpty ? self : fresh }
}
