import Foundation

/// Names for a sort's direction: "Newest First" says nothing about a list of titles.
enum SortDirection {
    static let dates = ("Newest First", "Oldest First")
    static let amounts = ("Most First", "Least First")
    static let names = ("A to Z", "Z to A")
}

/// The Library's two shelves.
enum LibraryShelf: String, CaseIterable { case novels = "Novels", books = "Books" }

/// What the Novels shelf shows: a category, filters, a search and a sort, applied to the library.
/// Free of UI, so it is tested on its own.
struct NovelShelfQuery: Equatable {
    enum Sort: String, CaseIterable {
        case latest = "Latest Chapter", lastRead = "Last Read", added = "Date Added", updated = "Updated",
             unread = "Unread Count", title = "Title", source = "Source"

        /// What the two directions are called, the usual one first.
        var directions: (String, String) {
            switch self {
            case .latest, .lastRead, .added, .updated: return SortDirection.dates
            case .unread: return SortDirection.amounts
            case .title, .source: return SortDirection.names
            }
        }
    }
    enum UpdateFilter: String, CaseIterable { case all = "All", updates = "Has Unread", caughtUp = "Caught Up" }
    enum StatusFilter: String, CaseIterable { case any = "Any", completed = "Completed", ongoing = "Not Completed" }

    /// The category id standing for "in no category".
    static let uncategorized = -1

    /// The category on show; nil is every novel.
    var category: Int?
    var update = UpdateFilter.all
    var status = StatusFilter.any
    var source = ""
    var sourceExclude = false
    /// Only those with chapters on this device.
    var downloadedOnly = false
    /// Category id (or `uncategorized`) to include (+1) or exclude (-1).
    var categoryFilters: [Int: Int] = [:]
    var text = ""
    var sort = Sort.latest
    var oldestFirst = false

    var activeFilters: Int {
        (update == .all ? 0 : 1) + (status == .any ? 0 : 1) + (source.isEmpty ? 0 : 1) + (downloadedOnly ? 1 : 0) + categoryFilters.count
    }

    mutating func clearFilters() {
        update = .all; status = .any; source = ""; sourceExclude = false; downloadedOnly = false; categoryFilters = [:]
    }

    /// A category filter steps through include, exclude, then off.
    mutating func cycleCategoryFilter(_ id: Int) {
        switch categoryFilters[id] {
        case nil: categoryFilters[id] = 1
        case 1: categoryFilters[id] = -1
        default: categoryFilters[id] = nil
        }
    }

    /// `downloaded`: the novels with chapters on this device.
    func apply(to library: [LibraryNovel], sourceNames: [String: String] = [:], downloaded: Set<String> = []) -> [LibraryNovel] {
        var list = downloadedOnly ? library.filter { downloaded.contains($0.id) } : library
        if let category {
            list = list.filter { category == Self.uncategorized ? ($0.categoryIds ?? []).isEmpty : $0.categoryIds?.contains(category) == true }
        }
        switch update {
        case .all: break
        case .updates: list = list.filter { ($0.unreadCount ?? 0) > 0 }
        case .caughtUp: list = list.filter { ($0.unreadCount ?? 0) == 0 }
        }
        if !categoryFilters.isEmpty {
            list = list.filter { novel in
                let ids = Set(novel.categoryIds ?? [])
                for (key, state) in categoryFilters {
                    let matches = key == Self.uncategorized ? ids.isEmpty : ids.contains(key)
                    if (state == 1 && !matches) || (state == -1 && matches) { return false }
                }
                return true
            }
        }
        switch status {
        case .any: break
        case .completed: list = list.filter { $0.status?.lowercased() == "completed" }
        case .ongoing: list = list.filter { $0.status?.lowercased() != "completed" }
        }
        if !source.isEmpty { list = list.filter { ($0.source == source) != sourceExclude } }
        if !text.isEmpty { list = list.filter { $0.title.localizedCaseInsensitiveContains(text) } }
        // Each novel's sort key is computed once, not inside every comparison.
        func stamp(_ s: String?) -> Double { WireDate.parse(s)?.timeIntervalSince1970 ?? -.infinity }
        let keyed: [(novel: LibraryNovel, key: Double)]
        switch sort {
        case .latest: keyed = list.map { ($0, stamp($0.latestChapterAt ?? $0.lastUpdated)) }
        case .lastRead: keyed = list.map { ($0, stamp($0.lastReadAt)) }
        case .added: keyed = list.map { ($0, stamp($0.addedAt)) }
        case .updated: keyed = list.map { ($0, stamp($0.lastUpdated)) }
        case .unread: keyed = list.map { ($0, Double($0.unreadCount ?? 0)) }
        case .title, .source: keyed = list.map { ($0, 0) }
        }
        switch sort {
        case .title:
            list = keyed.map(\.novel).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .source:
            // By the name on show, which its key may not resemble.
            list = keyed.map { (novel: $0.novel, name: sourceNames[$0.novel.source] ?? $0.novel.source) }.sorted {
                let order = $0.name.localizedStandardCompare($1.name)
                return order == .orderedSame ? $0.novel.title.localizedStandardCompare($1.novel.title) == .orderedAscending : order == .orderedAscending
            }.map(\.novel)
        default:
            // Every sort reads "newest first" by default; the direction flips it.
            list = keyed.sorted { $0.key != $1.key ? $0.key > $1.key : $0.novel.title < $1.novel.title }.map(\.novel)
        }
        return oldestFirst ? list.reversed() : list
    }

    /// Category filters are stored as JSON, as they were under @AppStorage.
    static func decodeFilters(_ json: String) -> [Int: Int] {
        (try? JSONDecoder().decode([Int: Int].self, from: Data(json.utf8))) ?? [:]
    }

    static func encodeFilters(_ filters: [Int: Int]) -> String {
        String(decoding: (try? JSONEncoder().encode(filters)) ?? Data("{}".utf8), as: UTF8.self)
    }
}

/// What the Books shelf shows: a search, a source, a sort, and one shelf or one per author or series.
struct BookShelfQuery: Equatable {
    enum Sort: String, CaseIterable {
        case lastRead = "Last Read", progress = "Progress", series = "Series", updated = "Updated", added = "Date Added",
             title = "Title", author = "Author", source = "Source"

        /// What the two directions are called, the usual one first.
        var directions: (String, String) {
            switch self {
            case .lastRead, .updated, .added: return SortDirection.dates
            case .progress: return SortDirection.amounts
            case .series, .title, .author, .source: return SortDirection.names
            }
        }
    }
    enum ViewAs: String, CaseIterable { case books = "All Books", authors = "By Author", series = "By Series" }

    var text = ""
    var sort = Sort.lastRead
    var view = ViewAs.books
    var reversed = false
    var source = ""
    /// Only those on this device.
    var downloadedOnly = false

    var activeFilters: Int { (source.isEmpty ? 0 : 1) + (downloadedOnly ? 1 : 0) }

    mutating func clearFilters() { source = ""; downloadedOnly = false }

    /// A titled shelf; the All Books view has one, untitled.
    struct Group: Equatable { let title: String; let books: [Publication] }

    /// `downloaded`: the books on this device.
    func shown(_ books: [Publication], downloaded: Set<String> = []) -> [Publication] {
        var list = text.isEmpty ? books : books.filter {
            $0.title.localizedCaseInsensitiveContains(text) || ($0.author ?? "").localizedCaseInsensitiveContains(text)
                || ($0.seriesTitle ?? "").localizedCaseInsensitiveContains(text)
        }
        if !source.isEmpty { list = list.filter { $0.source == source } }
        if downloadedOnly { list = list.filter { downloaded.contains($0.id) } }
        func stamp(_ s: String?) -> Date { WireDate.parse(s) ?? .distantPast }
        func progress(_ b: Publication) -> Double { b.finished == true ? 1 : (b.totalProgression ?? 0) }
        let sorted: [Publication]
        switch sort {
        case .lastRead: sorted = list.sorted { (stamp($0.lastReadAt), $1.title) > (stamp($1.lastReadAt), $0.title) }
        case .progress: sorted = list.sorted { (progress($0), $1.title) > (progress($1), $0.title) }
        case .series: sorted = list.sorted { ($0.seriesTitle ?? "~", $0.seriesIndex ?? .infinity, $0.title) < ($1.seriesTitle ?? "~", $1.seriesIndex ?? .infinity, $1.title) }
        case .updated: sorted = list.sorted { stamp($0.updatedAt) > stamp($1.updatedAt) }
        case .added: sorted = list.sorted { stamp($0.createdAt) > stamp($1.createdAt) }
        case .title: sorted = list.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .author: sorted = list.sorted { ($0.author ?? "~", $0.title) < ($1.author ?? "~", $1.title) }
        case .source: sorted = list.sorted { ($0.source ?? "", $0.title) < ($1.source ?? "", $1.title) }
        }
        return reversed ? sorted.reversed() : sorted
    }

    /// The shelves to show, and (in the series view) how many books are left out for being in none.
    func groups(_ books: [Publication], downloaded: Set<String> = []) -> (groups: [Group], loose: Int) {
        let list = shown(books, downloaded: downloaded)
        switch view {
        case .books:
            return ([Group(title: "", books: list)], 0)
        case .authors:
            let grouped = Dictionary(grouping: list) { $0.author?.isEmpty == false ? $0.author! : "Unknown Author" }
            let keys = grouped.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            return (keys.map { Group(title: $0, books: grouped[$0]!) }, 0)
        case .series:
            let inSeries = list.filter { $0.seriesTitle?.isEmpty == false }
            let grouped = Dictionary(grouping: inSeries) { $0.seriesTitle! }
            let keys = grouped.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            let groups = keys.map { key in
                Group(title: key, books: grouped[key]!.sorted { ($0.seriesIndex ?? .infinity) < ($1.seriesIndex ?? .infinity) })
            }
            return (groups, list.count - inSeries.count)
        }
    }

    static func sources(_ books: [Publication]) -> [String] {
        Array(Set(books.compactMap(\.source))).sorted()
    }
}
