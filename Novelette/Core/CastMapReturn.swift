import Foundation

// Where the reader left the Cast Map to visit a passage in the book, so coming back with the way
// back opens the map as they left it. The visit keeps it (PlaceVisit.map), so whatever ends the visit
// forgets the map as well. Foundation-only, unit tested in NoveletteTests/Portable.

/// Everything needed to reopen the Cast Map as the reader left it.
struct CastMapReturn: Codable, Hashable, Sendable {
    /// Zoom and place of the whole map, and the size it was seen at.
    struct Spot: Codable, Hashable, Sendable {
        var scale: Double
        var originX: Double
        var originY: Double
        var viewWidth: Double
        var viewHeight: Double
        /// How the map was drawn out for that size.
        var fit: WholeMap.Fit? = nil

        /// What was in the middle, on the map as it is laid out: for a window of another size, where the
        /// very same picture can't be had.
        var middle: MapShape.Point? {
            guard scale > 0, scale.isFinite, originX.isFinite, originY.isFinite, viewWidth > 0, viewHeight > 0 else { return nil }
            return (fit ?? WholeMap.Fit()).undo(MapShape.Point(x: (viewWidth / 2 - originX) / scale, y: (viewHeight / 2 - originY) / scale))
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
    /// Where it was before somebody was chosen: closing their card leads there.
    var before: Spot? = nil
    var chosen: Choice?
    var path: [Step] = []
    /// Who was chosen in each close-up on the way, by whose close-up it is.
    var closeUps: [String: String] = [:]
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

    /// Whoever is still on the map, by the names it has them under.
    func chosenCloseUps(in cast: Cast) -> [String: String] {
        closeUps.compactMapValues { name in personIndex(named: name, in: cast).map { cast.people[$0].name } }
    }
}

/// What Escape puts away on the Cast Map, one thing at a time: the map itself only from its first page
/// with nothing else open on it.
enum CastMapEscape: Equatable {
    case search, closeUpChoice(String), page, choice, close

    /// `closeUps`: who is chosen in each close-up.
    static func next(searching: Bool, path: [CastMapReturn.Step], closeUps: [String: String], chosen: Bool) -> CastMapEscape {
        if let last = path.last {
            if case .closeUp(let name) = last, closeUps[name] != nil { return .closeUpChoice(name) }
            return .page
        }
        return searching ? .search : chosen ? .choice : .close
    }
}
