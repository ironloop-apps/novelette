import Foundation

/// Where in the app one is on an iPad: an entry of its sidebar. The tab bar and a narrow window have
/// fewer; the place is kept all the same and is there again with the sidebar.
enum AppPlace: String, CaseIterable {
    case novels, books, updates, history, browse, downloads, words, settings

    /// How the app shows its places.
    enum Form {
        /// All of them, down the side.
        case sidebar
        /// The same over the page, upright: gone as soon as one is chosen, and the bar is there again.
        case over
        /// Along the top, always the same five: Books is a part of the Library, as its switch there says,
        /// and Downloads and the words are pages of Settings.
        case bar
        /// A window no wider than a phone: the phone's five tabs.
        case compact
    }

    /// The five every form has.
    static let tabs = ["library", "updates", "history", "browse", "settings"]

    /// The tab it is shown under.
    func tab(in form: Form) -> String {
        switch self {
        case .novels: return "library"
        case .books: return form == .sidebar || form == .over ? "books" : "library"
        case .downloads, .words: return form == .sidebar ? rawValue : "settings"
        default: return rawValue
        }
    }

    /// Its page in Settings, for a form without an entry for it.
    var settingsPage: String? {
        switch self {
        case .downloads: return "downloads"
        case .words: return "wordbank"
        default: return nil
        }
    }

    var shelf: LibraryShelf? {
        switch self {
        case .novels: return .novels
        case .books: return .books
        default: return nil
        }
    }

    static func library(_ shelf: LibraryShelf) -> AppPlace { shelf == .books ? .books : .novels }

    /// The place a tab was tapped for. With the sidebar Library and Books are two; without it Library is
    /// whichever shelf was last open.
    static func chosen(tab: String, in form: Form, shelf: LibraryShelf) -> AppPlace? {
        if tab == "library" { return form == .sidebar || form == .over ? .novels : library(shelf) }
        return AppPlace(rawValue: tab)
    }

    /// Where the app opens: where it was left, on the shelf that was left.
    static func opening(saved: String?, shelf: LibraryShelf) -> AppPlace {
        guard let place = saved.flatMap(AppPlace.init(rawValue:)), place.shelf == nil else { return library(shelf) }
        return place
    }
}
