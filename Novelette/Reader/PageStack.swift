import UIKit
import UIKit.UIGestureRecognizerSubclass

/// The page's own look at a drag down, beside everybody else's. UIKit's page curl waits for it to fail and is
/// out of the way once it begins, as the curl's drag asks no direction that can be relied on. The system's
/// drag closes the reader, taking the page along; where it was kept from beginning (the curl, or a text
/// that already gives under a quick finger) this one closes it as the finger lifts.
final class DownDrag: UIPanGestureRecognizer, UIGestureRecognizerDelegate {
    private let curls = NSHashTable<UIGestureRecognizer>.weakObjects()
    private var drag: UntakenDrag?
    private weak var reader: ReaderHostingController?
    private var touchedAt: TimeInterval = 0
    private var movedAt: TimeInterval = 0

    static func make() -> DownDrag {
        let made = DownDrag(target: nil, action: nil)
        made.addTarget(made, action: #selector(DownDrag.moved))
        made.delegate = made
        made.cancelsTouchesInView = false
        made.maximumNumberOfTouches = 1
        return made
    }

    /// `curl`: a drag of UIKit's page curl.
    func goesBefore(_ curl: UIGestureRecognizer) {
        curl.require(toFail: self)
        curls.add(curl)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if numberOfTouches == 0 { touchedAt = event.timestamp; movedAt = event.timestamp }
        super.touchesBegan(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        movedAt = event.timestamp
        super.touchesMoved(touches, with: event)
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        let v = velocity(in: view)
        guard PageClose.isDown(dx: v.x, dy: v.y) else { return false }
        reader = ReaderHostingController.around(view)
        drag = UntakenDrag(begins: reader?.closes(by: self) ?? false, rested: movedAt - touchedAt)
        return true
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    @objc private func moved() {
        if state == .began {
            // Off and on again is a failure for the touch under way: nothing goes on waiting for the curl.
            for curl in curls.allObjects where curl.isEnabled { curl.isEnabled = false; curl.isEnabled = true }
        }
        if reader?.isLeaving == true { drag?.taken() }
        guard state == .ended, let drag, let reader else { return }
        self.drag = nil
        let way = translation(in: view?.window), speed = velocity(in: view?.window)
        let closes = drag.closes(dx: way.x, dy: way.y, velocity: speed.y) && ReaderSwipeClose.owner() != .words
        PerfProbe.shared.record("close.byPage", closes ? 1 : 0)
        if closes { reader.close?() }
    }
}

/// The Slide page turn, as in Apple Books: pages lie in a stack. Turning forward, the
/// page on top slides off and uncovers the next one, which stays still and brightens as
/// it is uncovered. Turning back, the previous page slides in over this one. A drag
/// follows the finger and settles either way; a tap plays the same motion.
///
/// Shared by the chapter reader and the book reader. Each supplies `begin`, which sets
/// up the two layers for a turn (usually a snapshot of the page on screen plus the live
/// view moved to the neighbouring page) and says how to finish or undo it.
@MainActor
final class PageStack: NSObject, UIGestureRecognizerDelegate {
    struct Turn {
        /// The layer that moves: the page sliding off (forward) or sliding in (back).
        var moving: UIView
        /// True when `moving` leaves (forward); false when it arrives over the page (back).
        var outgoing: Bool
        /// Nothing lies beyond (the ends of a book): the page gives a little and comes back,
        /// whether the turn counts or not. `outgoing` says which way it was going.
        var stops = false
        /// Called once the motion has settled: true if the turn happened, false if undone.
        var done: (Bool) -> Void
    }

    weak var host: UIView?
    var rightToLeft = false
    /// Lets the drag run alongside the host's own recognisers (a web view's touch handling).
    var simultaneous = false
    /// Sets up a turn; nil at an end, where nothing moves.
    var begin: ((_ forward: Bool) async -> Turn?)?
    /// Waits until the page can turn again, before a turn that was asked for during the last one.
    var ready: (() async -> Void)?
    let pan = UIPanGestureRecognizer()

    private var turn: Turn?
    private var preparing = false
    private var waiting = PendingTurns()
    /// Ends the motion under way at once, at the place it is going to.
    private var land: (() -> Void)?
    private var dx: CGFloat = 0
    private var endedVelocity: CGFloat?
    private let dim = UIView()
    private static let dimAlpha: CGFloat = 0.18

    init(host: UIView) {
        self.host = host
        super.init()
        pan.addTarget(self, action: #selector(handle(_:)))
        pan.delegate = self
        // Two fingers on a trackpad turn the page as one on the glass does.
        pan.allowedScrollTypesMask = .continuous
        host.addGestureRecognizer(pan)
        dim.backgroundColor = .black
        dim.isUserInteractionEnabled = false
    }

    var isBusy: Bool { preparing || turn != nil }

    // MARK: Gesture

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === pan else { return true }
        let v = pan.velocity(in: host)
        guard abs(v.x) > abs(v.y) else { return false }
        land?()
        return !isBusy
    }

    /// Only alongside the page's own gestures (WebKit's, for a book): never alongside the
    /// system's swipe-down that closes the reader, or a page drag would close it too.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        guard simultaneous, let host, let view = other.view else { return false }
        return view.isDescendant(of: host)
    }

    @objc private func handle(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began:
            let forward = (g.velocity(in: host).x < 0) != rightToLeft
            dx = g.translation(in: host).x
            endedVelocity = nil
            start(forward: forward) { [weak self] in
                guard let self else { return }
                self.apply()
                if let v = self.endedVelocity { self.settle(velocity: v) }
            }
        case .changed:
            dx = g.translation(in: host).x
            if turn != nil { apply() }
        case .ended, .cancelled, .failed:
            let v = g.state == .ended ? g.velocity(in: host).x : 0
            // Taken over by the system: not the reader's turn, however far it had come.
            if g.state != .ended { dx = 0 }
            if turn != nil { settle(velocity: v) } else if preparing { endedVelocity = v }
        default: break
        }
    }

    /// A tap turn: the same motion, played through. A tap during a turn ends that one at once and
    /// turns the next page.
    func animateTurn(forward: Bool) {
        guard !isBusy else {
            waiting.add(forward: forward)
            land?()
            return
        }
        play(forward: forward)
    }

    private func play(forward: Bool) {
        start(forward: forward) { [weak self] in
            guard let self, let turn = self.turn, let host = self.host else { return }
            let w = host.bounds.width
            // A full drag's worth in the turning direction, then let it settle as a flick.
            let sign: CGFloat = (turn.outgoing != self.rightToLeft) ? -1 : 1
            self.dx = 0
            self.apply()
            self.settle(velocity: sign * w * 3, forceCommit: true)
            // More are waiting: no time to watch this one.
            if !self.waiting.isEmpty { self.land?() }
        }
    }

    /// The page kept them waiting, for a chapter to load perhaps: the taps made out of impatience
    /// are not pages to turn once it is there.
    func forgetWaiting() { waiting.clear() }

    /// The page goes somewhere else by itself: a turn under way or being prepared doesn't count any
    /// more, nor do those that wait.
    func drop() {
        round += 1
        waiting.clear()
        preparing = false
        endedVelocity = nil
        guard let turn else { return }
        landing += 1
        land = nil
        turn.moving.layer.removeAllAnimations()
        dim.layer.removeAllAnimations()
        dim.removeFromSuperview()
        self.turn = nil
        turn.done(false)
    }
    /// Tells a turn whose preparation was overtaken by `drop`.
    private var round = 0

    /// The page is about to be laid out anew: a turn that is settling is there at once, one still
    /// under the finger falls back.
    func finish() {
        guard turn != nil else { return }
        if let land { land() } else { drop() }
    }

    private func playWaiting() {
        guard !isBusy, !waiting.isEmpty else { return }
        preparing = true
        Task { @MainActor in
            await ready?()
            preparing = false
            if let forward = waiting.next() { play(forward: forward) }
        }
    }

    private func start(forward: Bool, ready: @escaping () -> Void) {
        guard let begin else { return }
        preparing = true
        let mine = round
        Task { @MainActor in
            let prepared = await begin(forward)
            guard mine == round else { prepared?.done(false); return }
            preparing = false
            guard let prepared, let host else { playWaiting(); return }
            turn = prepared
            let moving = prepared.moving
            moving.layer.shadowColor = UIColor.black.cgColor
            moving.layer.shadowOpacity = 0.22
            moving.layer.shadowRadius = 10
            moving.layer.shadowOffset = .zero
            moving.layer.shadowPath = UIBezierPath(rect: moving.bounds).cgPath
            // The moving page may sit beside the host rather than inside it (the book's pictures).
            dim.frame = moving.superview.map { host.convert(host.bounds, to: $0) } ?? host.bounds
            moving.superview?.insertSubview(dim, belowSubview: moving)
            ready()
        }
    }

    // MARK: Motion

    /// Where the moving layer sits for the current drag, and how far through the turn that is.
    private func offset(for dx: CGFloat) -> (x: CGFloat, progress: CGFloat) {
        guard let turn, let host else { return (0, 0) }
        let w = max(host.bounds.width, 1)
        // In left-to-right reading the leaving page goes left and the arriving one comes from the left.
        let s: CGFloat = rightToLeft ? -1 : 1
        if turn.stops {
            let x = turn.outgoing ? s * min(0, s * dx) / 3 : s * max(0, s * dx) / 3
            return (x, abs(x) / w)
        }
        if turn.outgoing {
            let x = s * min(0, s * dx)
            return (x, abs(x) / w)
        }
        let x = s * (-w + max(0, s * dx))
        return (x, 1 - abs(x) / w)
    }

    private func apply() {
        guard let turn else { return }
        let (x, progress) = offset(for: dx)
        turn.moving.transform = CGAffineTransform(translationX: x, y: 0)
        // The page underneath is shaded where the moving page still covers it.
        dim.alpha = turn.stops ? 0 : turn.outgoing ? Self.dimAlpha * (1 - progress) : Self.dimAlpha * progress
    }

    private func settle(velocity: CGFloat, forceCommit: Bool = false) {
        guard let turn, let host else { return }
        let w = max(host.bounds.width, 1)
        let s: CGFloat = rightToLeft ? -1 : 1
        // Velocity along the turn: positive means toward completing it.
        let along = turn.outgoing ? -s * velocity : s * velocity
        let commit = forceCommit || PageTurn.commits(dx: dx, velocity: velocity, width: w, toLeft: turn.outgoing != rightToLeft)
        let target: CGFloat = turn.stops ? 0 : turn.outgoing ? (commit ? -s * w : 0) : (commit ? 0 : -s * w)
        let remaining = max(abs(target - turn.moving.transform.tx), 1)
        let spring = min(max(abs(along) / remaining, 0), 8)
        let finish = { [weak self] in
            guard let self else { return }
            self.land = nil
            turn.moving.layer.removeAllAnimations()
            self.dim.layer.removeAllAnimations()
            turn.moving.layer.shadowOpacity = 0
            self.dim.removeFromSuperview()
            self.turn = nil
            // At the ends of a book there is nothing more to turn to.
            if turn.stops { self.waiting.clear() }
            turn.done(commit)
            self.playWaiting()
        }
        landing += 1
        let mine = landing
        land = finish
        UIView.animate(withDuration: 0.32, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: spring,
                       options: [.beginFromCurrentState, .allowUserInteraction]) {
            turn.moving.transform = CGAffineTransform(translationX: target, y: 0)
            self.dim.alpha = turn.stops ? 0 : (turn.outgoing == commit) ? 0 : Self.dimAlpha
        } completion: { _ in
            if self.landing == mine { self.land?() }
        }
    }
    private var landing = 0
}
