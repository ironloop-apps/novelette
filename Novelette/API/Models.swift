import Foundation

// Wire models for the aggregator API (`/api/v1`). Go marshals nil slices as `null`,
// so every array is optional on the wire and normalised by the accessors below.

enum NsfwCoverMode: String, Codable, Hashable { case auto, blur, show }

struct NovelSummary: Codable, Hashable, Identifiable {
    var id: String
    var source: String
    var alternateSources: [String]?
    var title: String
    var cover: String?
    var tags: [String]?
    var nsfwCover: Bool?
    var nsfwCoverMode: NsfwCoverMode?
    var latestChapter: String?
    var lastUpdated: String?
    var latestChapterAt: String?
    var unreadCount: Int?
    var status: String?
}

struct LibraryNovel: Codable, Hashable, Identifiable {
    var id: String
    var source: String
    var title: String
    var cover: String?
    var tags: [String]?
    var nsfwCover: Bool?
    var nsfwCoverMode: NsfwCoverMode?
    var latestChapter: String?
    var lastUpdated: String?
    var latestChapterAt: String?
    var unreadCount: Int?
    var status: String?
    var addedAt: String?
    var lastReadAt: String?
    var notifyNewChapters: Bool
    var autoDownloadNewChapters: Bool
    var categoryIds: [Int]?

    var summary: NovelSummary {
        NovelSummary(id: id, source: source, title: title, cover: cover, tags: tags, nsfwCover: nsfwCover,
                     nsfwCoverMode: nsfwCoverMode, latestChapter: latestChapter, lastUpdated: lastUpdated,
                     latestChapterAt: latestChapterAt, unreadCount: unreadCount, status: status)
    }
}

struct ReadingProgress: Codable, Hashable {
    var novelId: String
    var source: String?
    var title: String?
    var cover: String?
    var lastReadChapterId: String?
    var lastReadChapter: String?
    var resumeChapterId: String?
    var resumeChapter: String?
    var resumeChapterNumber: Double?
    var lastReadAt: String?
    var unreadCount: Int?
}

struct Category: Codable, Hashable, Identifiable {
    var id: Int
    var name: String
    var position: Int?
    var novelCount: Int?
}

struct NovelDetail: Codable, Hashable {
    var id: String
    var source: String
    var title: String
    var cover: String?
    var tags: [String]?
    var nsfwCover: Bool?
    var nsfwCoverMode: NsfwCoverMode?
    var latestChapter: String?
    var status: String?
    var description: String?
    var author: String?
    var chapterCount: Int?
    var chaptersHydrated: Bool?
    var url: String?
    var imageChapters: Bool?

    var summary: NovelSummary {
        NovelSummary(id: id, source: source, title: title, cover: cover, tags: tags, nsfwCover: nsfwCover,
                     nsfwCoverMode: nsfwCoverMode, latestChapter: latestChapter, status: status)
    }
}

struct ChapterSummary: Codable, Hashable, Identifiable {
    var id: String
    var novelId: String
    var source: String?
    var title: String
    var number: Double
    var publishedAt: String?
    var cached: Bool?
    var lastReadAt: String?
    var chapterIndex: Int?
    var hasImages: Bool?
    var discoveredAt: String?
    var url: String?

    var isRead: Bool { lastReadAt != nil }
}

struct ChapterBlock: Codable, Hashable {
    var tag: String
    var text: String
    var html: String?
}

struct ChapterNav: Codable, Hashable {
    var id: String
    var title: String
    var number: Double?
}

struct ChapterDetail: Codable, Hashable {
    var id: String
    var novelId: String
    var source: String?
    var title: String
    var number: Double
    var contentParagraphs: [String]?
    var contentBlocks: [ChapterBlock]?
    var previousChapter: ChapterNav?
    var nextChapter: ChapterNav?
    var wordCount: Int?
    var estimatedMinutes: Int?
    var lastReadAt: String?
    /// Its page at the source.
    var url: String?
    /// The server's mark for this text, kept with it (it comes as a header).
    var etag: String?
}

struct SearchResponse: Codable {
    var items: [NovelSummary]?
    var hasNextPage: Bool?
    var failedSources: [String]?
    var timedOutSources: [String]?
}

struct HomeResponse: Codable {
    var updates: [NovelSummary]?
}

/// How a move to another source went: of the chapters read, how many were found again there. An
/// older server doesn't say.
struct MigrateResult: Codable, Equatable {
    var read: Int?
    var matched: Int?

    /// What didn't come along; nil when all did.
    var loss: String? {
        guard let read, let matched, matched < read else { return nil }
        let lost = read - matched
        return "\(lost) of the \(read) chapters you've read \(lost == 1 ? "wasn't" : "weren't") found on the new source."
    }
}

struct HistoryGroup: Codable, Hashable, Identifiable {
    var day: String
    var novelId: String
    var novelTitle: String
    var novelCover: String?
    var source: String
    var nsfwCover: Bool?
    var nsfwCoverMode: NsfwCoverMode?
    var chapterCount: Int
    var lastChapterNumber: Double?
    var lastChapterId: String?
    var lastChapterTitle: String?
    var lastReadAt: String

    var id: String { "\(novelId)|\(day)" }
}

struct HistoryResponse: Codable {
    var items: [HistoryGroup]?
    var hasMore: Bool?
}

struct ListingDescriptor: Codable, Hashable { var key: String; var label: String }

struct SourceInfo: Codable, Hashable, Identifiable {
    var key: String
    var name: String
    var enabled: Bool
    var supportedListings: [ListingDescriptor]?
    var siteUrl: String?
    var id: String { key }
}

/// Work the server does in the background.
struct ServerJob: Codable, Hashable {
    var id: Int
    var target: String
    /// queued, running, done or failed.
    var status: String
    var error: String?
}

struct Items<T: Codable>: Codable { var items: [T]? }

struct LibraryBulkRequest: Codable {
    var action: String
    var novelIds: [String]
    var enabled: Bool?
    /// For `download`: next | next_N | unread | all_unread | all.
    var mode: String?
    var count: Int?
    var addCategoryIds: [Int]?
    var removeCategoryIds: [Int]?
}

struct LibraryBulkFailure: Codable, Hashable { var novelId: String; var error: String }

struct LibraryBulkResponse: Codable {
    var requested: Int?
    var applied: Int?
    var failed: [LibraryBulkFailure]?
}

struct GenreGroup: Codable, Hashable { var source: String; var genres: [String]? }

/// The same novel mirrored on another source.
struct LinkedNovel: Codable, Hashable, Identifiable {
    var id: String
    var source: String
    var title: String
    var cover: String?
    var chapterCount: Int?
    var confirmed: Bool?
    var disabled: Bool?
    var sourceEnabled: Bool?
}

struct ScannedItems<T: Codable>: Codable { var items: [T]?; var lastScannedAt: String? }

struct MigrateCandidate: Codable, Hashable, Identifiable {
    var id: String
    var targetId: String
    var source: String
    var title: String
    var cover: String?
    var latestChapter: String?
    var nsfwCover: Bool?
    var nsfwCoverMode: NsfwCoverMode?
}

struct MigrateGroup: Codable, Hashable, Identifiable {
    var source: String
    var items: [MigrateCandidate]?
    var error: String?
    var id: String { source }
}

struct MigrateSearchResponse: Codable { var from: String?; var groups: [MigrateGroup]? }

struct HistoryEntry: Codable, Hashable, Identifiable {
    var chapterId: String
    var novelId: String
    var novelTitle: String
    var chapterTitle: String
    var chapterNumber: Double
    var readAt: String
    var id: String { chapterId }
}

struct ClearHistoryResponse: Codable { var removed: Int? }

struct DictionaryCatalogEntry: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var publisher: String?
    var license: String?
    var schemaVersion: Int
    var words: Int?
    var bytes: Int
    var sha256: String?
    var updatedAt: String?
}

struct DictionaryCatalog: Codable { var dictionaries: [DictionaryCatalogEntry]? }

// MARK: Publications (Books)

struct Publication: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var author: String?
    var seriesTitle: String?
    var seriesIndex: Double?
    var description: String?
    var format: String?
    var language: String?
    var activeRevisionId: String
    var cover: String?
    var totalProgression: Double?
    var lastReadAt: String?
    var finished: Bool?
    var source: String?
    var seriesKey: String?
    var createdAt: String?
    var updatedAt: String?
    /// AI-written from the description (detail endpoint only, once the server's AI has run).
    var tags: [String]?
    var contentNotes: [String]?
    /// Who wrote them; missing from older servers.
    var tagsModel: String?
}

struct PublicationResource: Codable, Hashable {
    var id: String
    var href: String?
    var mediaType: String?
    var contentHtml: String?
    var textLength: Int?
}

struct PublicationReadingOrderItem: Codable, Hashable {
    var position: Int
    var resource: PublicationResource
    var linear: Bool?
    var readable: Bool?
    var textOffset: Int?
    var navigationTitle: String?
    /// Only on sections the reader has finished, once the server's AI has summarised them.
    var recap: PublicationRecap?
    /// The same in one short sentence, for the contents.
    var line: String? = nil
}

struct PublicationContentPage: Codable {
    var publicationId: String
    var revisionId: String
    var start: Int
    var items: [PublicationReadingOrderItem]?
    var total: Int
    var next: Int?
    var totalTextLength: Int?
}

struct PublicationLocator: Codable, Hashable {
    var revisionId: String
    var resourceId: String
    var href: String?
    var fragment: String?
    var progression: Double?
    var totalProgression: Double?
    var before: String?
    var highlight: String?
    var after: String?
    var updatedAt: String?
}

struct PublicationNavigationItem: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var resourceId: String?
    var href: String?
    var fragment: String?
    var children: [PublicationNavigationItem]?
}

struct PublicationManifest: Codable {
    var publication: Publication
    var resources: [PublicationResource]?
    var readingOrder: [PublicationReadingOrderItem]?
    var navigation: [PublicationNavigationItem]?
    var totalTextLength: Int?
}

struct LocatorEnvelope: Codable { var locator: PublicationLocator? }

// MARK: Dates

enum WireDate {
    /// A day as a list header: Today, Yesterday, then the date (with its year once that differs).
    static func dayLabel(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        let f = DateFormatter()
        let thisYear = calendar.isDate(date, equalTo: Date(), toGranularity: .year)
        f.setLocalizedDateFormatFromTemplate(thisYear ? "EEEEdMMM" : "EEEdMMMy")
        return f.string(from: date)
    }

    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private static let plain = ISO8601DateFormatter()

    // ISO8601DateFormatter is slow, and the same timestamps are parsed on every sort and row.
    private static var memo: [String: Date] = [:]
    private static let memoLock = NSLock()

    static func parse(_ string: String?) -> Date? {
        guard let string, !string.isEmpty else { return nil }
        memoLock.lock()
        if let hit = memo[string] { memoLock.unlock(); return hit }
        memoLock.unlock()
        guard let date = fractional.date(from: string) ?? plain.date(from: string) else { return nil }
        memoLock.lock()
        if memo.count > 20_000 { memo.removeAll(keepingCapacity: true) }
        memo[string] = date
        memoLock.unlock()
        return date
    }

    static func relative(_ string: String?) -> String? {
        guard let date = parse(string) else { return nil }
        #if canImport(Darwin)
        let f = RelativeDateTimeFormatter(); f.unitsStyle = .short
        return f.localizedString(for: date, relativeTo: Date())
        #else
        return ISO8601DateFormatter().string(from: date) // Linux test builds only
        #endif
    }
}

extension Double {
    /// Chapter numbers are whole for almost every source; show "12.5" only when needed.
    var chapterLabel: String {
        self == rounded() ? String(Int(self)) : String(format: "%g", self)
    }
}

extension ChapterSummary {
    /// True when the title already opens with this chapter's number ("Chapter 12: …",
    /// "Ch. 12", "12 - …"), so showing the number again would only repeat it.
    var titleShowsNumber: Bool {
        let label = number.chapterLabel
        let t = title.lowercased().trimmingCharacters(in: .whitespaces)
        for prefix in ["chapter ", "chapter", "ch. ", "ch.", "ch ", "c", "#", "episode ", "ep. ", ""] where t.hasPrefix(prefix + label) {
            let rest = t.dropFirst(prefix.count + label.count)
            if let next = rest.first, next.isNumber { continue }
            return true
        }
        return false
    }
}
