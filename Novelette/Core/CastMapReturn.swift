import Foundation

// Where the reader left the Cast Map to visit a passage in the book, so coming back with the way
// back opens the map as they left it (and reading on instead forgets it). Foundation-only, unit
// tested in NoveletteTests/Portable.

/// Everything needed to reopen the Cast Map as the reader left it.
struct CastMapReturn: Codable, Hashable, Sendable {
    /// Zoom and screen origin of the whole map, together with the viewport size when captured.
    struct Spot: Codable, Hashable, Sendable {
        var scale: Double
        var originX: Double
        var originY: Double
        var viewWidth: Double
        var viewHeight: Double

        /// The visible area of the whole map in map coordinates, for restoring zoom and place.
        var visibleRect: MapShape.Rect? {
            guard scale > 0, scale.isFinite,
                  originX.isFinite, originY.isFinite,
                  viewWidth > 0, viewWidth.isFinite,
                  viewHeight > 0, viewHeight.isFinite else { return nil }
            return MapShape.Rect(x: -originX / scale, y: -originY / scale,
                                 width: viewWidth / scale, height: viewHeight / scale)
        }
    }

    enum Choice: Codable, Hashable, Sendable {
        case person(String)
        case tie(String, String)
    }

    enum Step: Codable, Hashable, Sendable {
        case closeUp(String)
        case list
        case group(String)
        case card(String)
    }

    var spot: Spot?
    var chosen: Choice?
    var path: [Step] = []
    var closeUpChosen: String?
    var kinds: Set<RelationKind> = []

    func personIndex(named name: String, in cast: Cast) -> Int? {
        let target = TieLogic.key(name)
        return cast.people.firstIndex { TieLogic.key($0.name) == target }
    }

    func tieIndex(between a: String, and b: String, in cast: Cast) -> Int? {
        let keyA = TieLogic.key(a), keyB = TieLogic.key(b)
        return cast.ties.firstIndex { tie in
            let x = TieLogic.key(cast.people[tie.a].name), y = TieLogic.key(cast.people[tie.b].name)
            return (x == keyA && y == keyB) || (x == keyB && y == keyA)
        }
    }

    func resolvedCloseUpChosen(in cast: Cast) -> String? {
        guard let closeUpChosen, let index = personIndex(named: closeUpChosen, in: cast) else { return nil }
        return cast.people[index].name
    }
}

/// Follows a look-up visit that started on the Cast Map, and forgets the map if the reader reads
/// on instead of coming back.
struct CastMapVisit: Equatable, Sendable {
    private var armed: CastMapReturn?
    private(set) var active: CastMapReturn?

    var hasPendingReturn: Bool { active != nil }

    mutating func arm(_ map: CastMapReturn) {
        armed = map
    }

    mutating func jumpStarted(alreadyVisiting: Bool) {
        if let map = armed {
            active = map
            armed = nil
        } else if !alreadyVisiting {
            active = nil
        }
    }

    mutating func readOn() {
        armed = nil
        active = nil
    }

    mutating func returnToReadingPage() -> CastMapReturn? {
        armed = nil
        defer { active = nil }
        return active
    }
}
