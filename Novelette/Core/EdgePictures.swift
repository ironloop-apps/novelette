import Foundation

/// Everything the look of a page depends on. A picture taken under another stamp is never shown.
struct EdgeStamp: Equatable {
    var revision: String
    var settings: ReaderSettings
    var dark: Bool
    /// Width and height, then the insets of the bars and the screen's corners.
    var frame: [Double]

    init(revision: String, settings: ReaderSettings, dark: Bool, frame: [Double]) {
        self.revision = revision
        self.settings = settings
        // Not part of the page.
        self.settings.readout = .page
        self.dark = dark
        self.frame = frame
    }
}

/// Pictures of the pages just over a section's edges, so a turn across it slides like any other.
/// Pictures only: whatever happens to them, the reader's place moves nowhere but on a finished turn.
struct EdgePictures<Picture> {
    private struct Page { var section: Int; var image: Picture; var stamp: EdgeStamp }
    /// By direction: the next section's first page at 1, the previous one's last at -1. Two at most.
    private var pages: [Int: Page] = [:]

    mutating func keep(_ image: Picture, of section: Int, direction: Int, stamp: EdgeStamp) {
        pages[direction] = Page(section: section, image: image, stamp: stamp)
    }

    func image(of section: Int, direction: Int, stamp: EdgeStamp) -> Picture? {
        guard let page = pages[direction], page.section == section, page.stamp == stamp else { return nil }
        return page.image
    }

    mutating func clear() { pages = [:] }
}
