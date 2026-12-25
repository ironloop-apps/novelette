import Foundation

/// Keeps a reused book web view from taking a stale page's messages or an unplaced layout's
/// position for the section now loading.
struct BookWebGate: Equatable {
    private(set) var round = 0
    private(set) var placing = 0
    private(set) var committed = false
    private(set) var loaded = false
    private(set) var placed = false
    private(set) var expectedResource: String?
    private(set) var expectedToken = 0

    /// Begins loading a document (or reloading it after the web process dies).
    mutating func start(resource: String?, token: Int) {
        round += 1
        committed = false
        loaded = false
        placed = false
        needsRetry = false
        expectedResource = resource
        expectedToken = token
    }

    /// The requested navigation has taken over the web view.
    mutating func commit() { committed = true }

    /// Returns `true` if placement should start for this round. A late `ready` from another
    /// section or an earlier render is ignored.
    mutating func beginPlacing(fromReady: Bool, resource: String?, token: Int?) -> Bool {
        guard committed, placing != round else { return false }
        if fromReady {
            if expectedToken != 0, token != expectedToken { return false }
            if let expectedResource, resource != expectedResource { return false }
        }
        placing = round
        return true
    }

    private(set) var needsRetry = false

    /// Placement ran before the web view had a window or a usable width; retry once it has both.
    mutating func markNeedsRetry() {
        guard committed, placing == round else { return }
        needsRetry = true
    }

    /// Returns `true` if a deferred placement should re-run now that the web view has a window and size.
    mutating func beginRetryPlacement() -> Bool {
        guard committed, needsRetry, placing == round else { return false }
        needsRetry = false
        return true
    }

    /// The layout has settled and initial target placement is starting.
    mutating func markLoaded() { loaded = true }

    /// Initial target placement has run; user turns and boundary crossings may proceed.
    mutating func markPlaced() { placed = true }

    /// Whether a `position` report belongs to the active, loaded document. Before `loaded`,
    /// reflow callbacks would overwrite the target locator and report a pre-final page count.
    func acceptsPosition(resource: String, token: Int?) -> Bool {
        guard committed, loaded else { return false }
        if expectedToken != 0, token != expectedToken { return false }
        if let expectedResource, resource != expectedResource { return false }
        return true
    }

    /// Whether the page lays itself out with the screen's insets yet. A page that can't be asked is not waited for.
    static func knows(_ insets: [Double]?, top: Double, bottom: Double) -> Bool {
        guard let insets, insets.count == 2 else { return true }
        return abs(insets[0] - top) < 1 && abs(insets[1] - bottom) < 1
    }

    /// Drops any in-flight work for the current round when the web view is dismantled.
    mutating func invalidate() {
        round += 1
        committed = false
        loaded = false
        placed = false
        needsRetry = false
    }
}
