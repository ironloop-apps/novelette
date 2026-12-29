import UIKit

/// For the tours. An iPad lays an app that was left out turned, and narrow, for the app switcher's pictures; the
/// simulator may not. With `-switcherPictures` the window goes through the same sizes while the app is away.
/// Not on an iPhone: an app that stands only upright there is never turned for its picture.
@MainActor
enum SwitcherPictures {
    private static let on = ProcessInfo.processInfo.arguments.contains("-uiTesting") && ProcessInfo.processInfo.arguments.contains("-switcherPictures")

    static func take(_ window: UIWindow?) {
        guard on, let window, UIDevice.current.userInterfaceIdiom == .pad else { return }
        let own = window.frame.size
        let sizes: [(size: CGSize, narrow: Bool)] = [
            (CGSize(width: own.height, height: own.width), false),
            (CGSize(width: min(own.width, own.height) / 2, height: own.height), true),
            (own, false),
        ]
        for (i, step) in sizes.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4 * Double(i + 1)) {
                MainActor.assumeIsolated {
                    if step.narrow { window.traitOverrides.horizontalSizeClass = .compact }
                    else if window.traitOverrides.contains(UITraitHorizontalSizeClass.self) { window.traitOverrides.remove(UITraitHorizontalSizeClass.self) }
                    window.frame.size = step.size
                    window.layoutIfNeeded()
                }
            }
        }
    }

    /// The sizes the app was laid out in while it was away, the system's own among them.
    static func laidOut(_ size: CGSize) { PerfProbe.shared.count("away.\(Int(size.width))x\(Int(size.height))") }
}
