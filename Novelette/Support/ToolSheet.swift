import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

// How everything that opens over a page looks and closes. On iPhone nothing changes: half height or
// full, as each asks. On iPad there are two sheets, both real ones in the middle of the window, so
// that all of them close alike: dragged down, by a tap beside them, with their button or with Escape.
//   toolSheet   anything with a list or a text to read: wide enough for its lines, nearly as tall as the window
//   smallSheet  a word, a highlight, a few choices: the system's form
// Popovers are for what hangs from a spot (a name, a margin note, the Aa button), and a drag down
// from their top closes them too (`closesByDrag`).

/// The width and height of a tool's sheet on iPad; the system keeps it inside a smaller window.
/// Upright, an 11-inch iPad is 820 points wide: 50 are left on either side, enough for a finger to
/// tap beside the sheet (at 760 there were 30).
enum ToolSheetSize {
    static let width: CGFloat = 720
    static let height: CGFloat = 1120
}

@available(iOS 18, *)
private struct ToolSizing: PresentationSizing {
    func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
        ProposedViewSize(width: ToolSheetSize.width, height: ToolSheetSize.height)
    }
}

private struct ToolSheet: ViewModifier {
    let detents: Set<PresentationDetent>
    let small: Bool

    func body(content: Content) -> some View {
        Group {
            if UIDevice.current.userInterfaceIdiom != .pad {
                content.presentationDetents(detents)
            } else if #available(iOS 18, *) {
                if small {
                    content.presentationDetents([.large]).presentationSizing(.form).presentationDragIndicator(.visible)
                } else {
                    content.presentationDetents([.large]).presentationSizing(ToolSizing()).presentationDragIndicator(.visible)
                        .background { SheetFill(size: CGSize(width: ToolSheetSize.width, height: ToolSheetSize.height)).accessibilityHidden(true) }
                }
            } else {
                content.presentationDetents([.large]).presentationDragIndicator(.visible)
            }
        }
        .closesByEscape()
    }
}

/// The size again, said to the sheet itself. A sheet that comes after a popover from the same page (Ask,
/// Mentions and the map from the card of a name) is given the system's small form instead of the size
/// asked for with `presentationSizing`.
struct SheetFill: UIViewRepresentable {
    let size: CGSize

    func makeUIView(context: Context) -> Filler { Filler() }
    func updateUIView(_ view: Filler, context: Context) {
        view.wanted = size
        view.setNeedsLayout()
    }

    final class Filler: UIView {
        var wanted = CGSize.zero

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // Not while the sheet is itself being laid out.
            DispatchQueue.main.async { [weak self] in self?.fill() }
        }

        private func fill() {
            guard let window, wanted.width > 0 else { return }
            var next: UIResponder? = self
            while let responder = next, !(responder is UIViewController) { next = responder.next }
            guard var sheet = next as? UIViewController else { return }
            while let parent = sheet.parent { sheet = parent }
            guard sheet.presentingViewController != nil, sheet.modalPresentationStyle != .popover, !sheet.isBeingDismissed else { return }
            // In a narrow window a sheet is as wide as that, and the size is right already where it was listened to.
            let room = min(wanted.width, window.bounds.width - 60), width = sheet.view.bounds.width
            guard width < room - 20, width < window.bounds.width - 1, sheet.preferredContentSize != wanted else { return }
            sheet.preferredContentSize = wanted
        }
    }
}

/// Escape on a hardware keyboard, as the sheet's own button.
private struct EscapeCloses: ViewModifier {
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content.background {
            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .frame(width: 0, height: 0)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

extension View {
    /// The sheet of a tool. `half`: on iPhone it opens at half height.
    func toolSheet(half: Bool = true) -> some View {
        modifier(ToolSheet(detents: half ? [.medium, .large] : [.large], small: false))
    }

    /// The sheet of a small thing; `detents` are for iPhone.
    func smallSheet(_ detents: Set<PresentationDetent> = [.medium, .large]) -> some View {
        modifier(ToolSheet(detents: detents, small: true))
    }

    func closesByEscape() -> some View { modifier(EscapeCloses()) }

    /// In a popover: a drag down from the top of what it shows closes it, as it closes a sheet.
    /// `fromBar`: it comes out of a button in a bar.
    func closesByDrag(_ on: Bool = true, fromBar: Bool = false) -> some View { modifier(DragCloses(on: on, fromBar: fromBar)) }
}

private struct DragCloses: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    let on: Bool
    let fromBar: Bool

    /// From iPadOS 26 on, one out of a bar's button follows the finger and closes by itself.
    private var bySystem: Bool {
        if fromBar, #available(iOS 26, *) { return true }
        return false
    }

    func body(content: Content) -> some View {
        if on {
            content.background { if !bySystem { PopoverDrag(close: { dismiss() }).accessibilityHidden(true) } }.closesByEscape()
        } else {
            content
        }
    }
}

/// The drag itself. The system has none for a popover that hangs from a word. It is followed from its touch,
/// on the window: a recogniser on the popover's own view was never asked to begin, and that view is
/// SwiftUI's to arrange.
private struct PopoverDrag: UIViewRepresentable {
    let close: () -> Void

    func makeUIView(context: Context) -> Finder { Finder(close: close) }
    func updateUIView(_ view: Finder, context: Context) { view.finger.close = close }
    static func dismantleUIView(_ view: Finder, coordinator: ()) { view.letGo() }

    /// Lies behind what the popover shows, as large as that.
    final class Finder: UIView {
        let finger: PopoverFinger

        init(close: @escaping () -> Void) {
            finger = PopoverFinger(close: close)
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            finger.card = self
        }

        required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            letGo()
            guard let window else { return }
            window.addGestureRecognizer(finger)
            PerfProbe.shared.record("popover.on.\(type(of: window))", 1)
        }

        func letGo() { finger.view?.removeGestureRecognizer(finger) }
    }
}

/// Whatever scrolls under the finger has to be at its top as it comes down, so that further down a drag
/// only scrolls.
private final class PopoverFinger: UIGestureRecognizer {
    var close: () -> Void
    weak var card: UIView?
    private var finger: UITouch?
    private var start = CGPoint.zero
    private var drag: CloseDrag?

    init(close: @escaping () -> Void) {
        self.close = close
        super.init(target: nil, action: nil)
    }

    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    override func reset() {
        super.reset()
        finger = nil
        drag = nil
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard finger == nil, touches.count == 1, let touch = touches.first else { drag?.taken(); return }
        finger = touch
        start = touch.location(in: nil)
        let closes = self.closes(from: touch)
        // For the tours: what was touched, and whether a drag from there closes.
        PerfProbe.shared.record("popover.touch.\(touch.view.map { String(describing: type(of: $0)) } ?? "nothing")", closes ? 1 : 0)
        drag = closes ? CloseDrag(at: touch.timestamp) : nil
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let finger, touches.contains(finger), var drag else { return }
        let now = CACurrentMediaTime(), counted = drag.counts
        // Each with its own time: a busy app is told of many at once.
        for touch in event.coalescedTouches(for: finger) ?? [finger] {
            let at = touch.location(in: nil)
            drag.moved(dx: at.x - start.x, dy: at.y - start.y, at: touch.timestamp, now: now) { _, _ in true }
        }
        if drag.counts, !counted { PerfProbe.shared.record("popover.drag", 1) }
        self.drag = drag
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let finger, touches.contains(finger) else { return }
        let closes = drag?.closes(at: finger.timestamp) == true
        if drag?.counts == true { PerfProbe.shared.record("popover.close", closes ? 1 : 0) }
        // Recognised, it keeps the button it was let go over from being pressed.
        state = closes ? .recognized : .failed
        if closes { close() }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }

    private func closes(from touch: UITouch) -> Bool {
        guard let card, card.bounds.contains(touch.location(in: card)) else { return false }
        // Something that came up over the popover stands in the window beside it.
        var top: UIView = card
        while let next = top.superview, !(next is UIWindow) { top = next }
        guard let touched = touch.view, touched.isDescendant(of: top) else { return false }
        var under: UIView? = touched
        while let view = under, view !== top {
            // A slider or a wheel has the finger to itself.
            if view is UISlider || view is UIPickerView { return false }
            if let scroll = view as? UIScrollView, scroll.isScrollEnabled,
               scroll.contentOffset.y > 1 - scroll.adjustedContentInset.top { return false }
            under = view.superview
        }
        return true
    }
}

/// A popover doesn't say when it has gone, and another one shown while it is still going never comes: nothing
/// is on the screen, and whoever asked for it believes it open.
@MainActor
enum PopoverGone {
    static func wait() async {
        // The one in front is the one that goes; another under it may stay.
        weak var going = shown.last { $0.modalPresentationStyle == .popover }
        // Until it has begun to go.
        try? await Task.sleep(nanoseconds: 400_000_000)
        let start = CACurrentMediaTime()
        while shown.contains(where: { $0.isBeingDismissed || $0 === going }), CACurrentMediaTime() - start < 2 { try? await Task.sleep(nanoseconds: 50_000_000) }
        PerfProbe.shared.record("popover.gone", CACurrentMediaTime() - start)
        // The controller it hung from hears of it a moment later.
        try? await Task.sleep(nanoseconds: 100_000_000)
    }

    /// Everything over the app's window, the one in front last.
    private static var shown: [UIViewController] {
        var all: [UIViewController] = [], next = RootTabBarController.current?.presentedViewController
        while let one = next {
            all.append(one)
            next = one.presentedViewController
        }
        return all
    }
}
