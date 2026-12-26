import Foundation

/// A picture looked at closely on a screen that turns: how large it is then, and what part shows.
struct PictureZoom: Equatable {
    var least: CGFloat, most: CGFloat, scale: CGFloat
    /// The picture's top left corner, seen from the screen's.
    var offset: CGPoint

    /// The room left around a picture smaller than the screen that way.
    static func room(_ picture: CGFloat, in screen: CGFloat) -> CGFloat { max(0, (screen - picture) / 2) }

    /// `looking`: how closely, and at which point of the picture, in its own points. Nil: all of it is on
    /// the screen, as it is on the new one.
    static func on(_ screen: CGSize, picture: CGSize, looking: (scale: CGFloat, at: CGPoint)?) -> PictureZoom {
        let least = min(screen.width / picture.width, screen.height / picture.height), most = max(least * 5, 1)
        let scale = min(max(looking?.scale ?? least, least), most)
        func place(_ at: CGFloat, _ length: CGFloat, _ screen: CGFloat) -> CGFloat {
            let shown = length * scale, room = room(shown, in: screen)
            return min(max(at * scale - screen / 2, -room), max(shown - screen, -room))
        }
        let at = looking?.at ?? CGPoint(x: picture.width / 2, y: picture.height / 2)
        return PictureZoom(least: least, most: most, scale: scale,
                           offset: CGPoint(x: place(at.x, picture.width, screen.width), y: place(at.y, picture.height, screen.height)))
    }
}
