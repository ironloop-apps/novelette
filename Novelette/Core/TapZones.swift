import Foundation

/// Where a tap lands decides what it does. Layouts follow established readers; an
/// inversion or right-to-left reading mirrors the whole layout rather than swapping
/// the meaning of a zone in place.
enum TapZones {
    enum Action: String { case previous, chrome, next }
    struct Zone { var action: Action; var rect: CGRect }

    private static func base(_ preset: ReaderSettings.TapZonePreset) -> [Zone] {
        func z(_ a: Action, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> Zone { Zone(action: a, rect: CGRect(x: x, y: y, width: w, height: h)) }
        switch preset {
        case .edge:
            return [z(.next, 0, 0, 0.25, 1), z(.chrome, 0.25, 0, 0.5, 2.0 / 3), z(.previous, 0.25, 2.0 / 3, 0.5, 1.0 / 3), z(.next, 0.75, 0, 0.25, 1)]
        case .kindle:
            return [z(.chrome, 0, 0, 1, 1.0 / 3), z(.previous, 0, 1.0 / 3, 1.0 / 3, 2.0 / 3), z(.next, 1.0 / 3, 1.0 / 3, 2.0 / 3, 2.0 / 3)]
        case .lShape:
            return [z(.previous, 0, 0, 1, 1.0 / 3), z(.previous, 0, 1.0 / 3, 1.0 / 3, 1.0 / 3), z(.chrome, 1.0 / 3, 1.0 / 3, 1.0 / 3, 1.0 / 3),
                    z(.next, 2.0 / 3, 1.0 / 3, 1.0 / 3, 1.0 / 3), z(.next, 0, 2.0 / 3, 1, 1.0 / 3)]
        case .leftRight:
            return [z(.previous, 0, 0, 0.25, 1), z(.chrome, 0.25, 0, 0.5, 1), z(.next, 0.75, 0, 0.25, 1)]
        case .disabled:
            return []
        }
    }

    static func zones(_ settings: ReaderSettings) -> [Zone] {
        let inversion = settings.tapInversion
        let horizontal = (inversion == .horizontal || inversion == .both) != settings.rightToLeft
        let vertical = inversion == .vertical || inversion == .both
        return base(settings.tapZones).map { zone in
            var r = zone.rect
            if horizontal { r.origin.x = 1 - r.minX - r.width }
            if vertical { r.origin.y = 1 - r.minY - r.height }
            return Zone(action: zone.action, rect: r)
        }
    }

    /// The action for a normalised point; with zones off every tap shows the controls.
    static func action(at point: CGPoint, _ settings: ReaderSettings) -> Action {
        zones(settings).first { $0.rect.insetBy(dx: -0.0001, dy: -0.0001).contains(point) }?.action ?? .chrome
    }
}
