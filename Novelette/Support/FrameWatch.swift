import UIKit

/// For the tours: the longest gap between drawn frames while something runs, in seconds.
/// Anything much over 1/60 s is a visible hitch.
@MainActor
final class FrameWatch: NSObject {
    static let shared = FrameWatch()
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var worst: CFTimeInterval = 0
    private var frames = 0

    func start() {
        guard link == nil else { return }
        last = 0; worst = 0; frames = 0
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        if last > 0 { worst = max(worst, link.timestamp - last) }
        last = link.timestamp
        frames += 1
    }

    func stop(as name: String) {
        link?.invalidate()
        link = nil
        PerfProbe.shared.record(name + ".hitch", worst)
        PerfProbe.shared.record(name + ".frames", Double(frames))
    }

    /// Watches frames for a short while after an action (opening a panel, switching modes).
    func watch(_ name: String, for seconds: Double = 0.8) {
        guard PerfProbe.shared.enabled else { return }
        link?.invalidate()
        link = nil
        start()
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.stop(as: name) }
    }
}
