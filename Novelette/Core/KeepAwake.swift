import Foundation

/// When the screen is held on for "Keep screen awake": while a reader is open and wants it, and
/// the app is in front and not locked. No time limit, and a sheet over the page changes nothing.
struct KeepAwakeRule: Equatable {
    /// A reader is open and the switch is on.
    var wanted = false
    /// The app is the one in front.
    var inFront = true
    /// The lock screen is over it: the device may sleep, whatever is open underneath.
    var locked = false

    var holds: Bool { wanted && inFront && !locked }
}
