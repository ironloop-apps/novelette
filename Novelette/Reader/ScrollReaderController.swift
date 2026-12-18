import SwiftUI
import UIKit

/// Continuous-scroll reading: one selectable TextKit 1 text view per chapter.
final class ScrollReaderController: UIViewController, UITextViewDelegate, UIGestureRecognizerDelegate {
    let model: ReaderModel
    private var textView: UITextView!
    private var key: ReaderLayoutKey?
    private var appliedJump: UUID?
    private var pendingJump: ReaderJump?
    private var chapterId: String?
    private var laidOutWidth: CGFloat = 0
    private var restoring = false
    /// Largest top inset seen for this width, as in paged mode (see ReaderGeometry).
    private var stableTop: CGFloat = 0
    /// The exact offset asked for (a reopening, a mode switch). Lines start elsewhere here
    /// than on a page, so it is kept, not the top line's start, until the reader scrolls;
    /// otherwise every switch would creep back to an earlier line start.
    private var kept: Int?
    /// A left-edge drag slides the reader away to close it, as going back does elsewhere.
    private let edgePan = UIScreenEdgePanGestureRecognizer()
    /// For the UI tests: "<chapter> <offset> | text" of the top line's place, plus the line itself.
    private let anchorProbe = UIView(frame: CGRect(x: 1, y: 0, width: 1, height: 1))

    init(model: ReaderModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        textView = UITextView(usingTextLayoutManager: false)
        textView.isEditable = false
        textView.isSelectable = true
        textView.alwaysBounceVertical = true
        textView.delegate = self
        textView.textContainer.lineFragmentPadding = 0
        textView.contentInsetAdjustmentBehavior = .never
        // A tap on the clock while the controls show would jump to the chapter's start.
        textView.scrollsToTop = false
        textView.accessibilityIdentifier = "reader.scroll"
        textView.frame = view.bounds
        textView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(textView)
        tap.addTarget(self, action: #selector(handleTap))
        tap.delegate = self
        textView.addGestureRecognizer(tap)
        edgePan.edges = .left
        edgePan.delegate = self
        edgePan.addTarget(self, action: #selector(handleEdgePan(_:)))
        view.addGestureRecognizer(edgePan)
        // The text doesn't scroll under a back drag; touches away from the edge are unaffected.
        textView.panGestureRecognizer.require(toFail: edgePan)
        // Swipe left for the next chapter, right for the previous one (not from the edge: that closes).
        for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipe(_:)))
            swipe.direction = direction
            swipe.delegate = self
            swipe.require(toFail: edgePan)
            textView.addGestureRecognizer(swipe)
        }
        anchorProbe.isAccessibilityElement = true
        anchorProbe.accessibilityIdentifier = "reader.anchor"
        anchorProbe.isUserInteractionEnabled = false
        view.addSubview(anchorProbe)
    }

    @objc private func handleEdgePan(_ g: UIScreenEdgePanGestureRecognizer) {
        switch g.state {
        case .changed:
            PullToClose.track(view, by: g.translation(in: view).x, axis: .horizontal)
        case .ended, .cancelled, .failed:
            PullToClose.release(view, velocity: g.state == .ended ? g.velocity(in: view).x : 0, axis: .horizontal) { [weak self] in
                self?.model.closeRequested = true
            }
        default: break
        }
    }

    @objc private func handleSwipe(_ swipe: UISwipeGestureRecognizer) {
        guard key?.settings.swipeChapters ?? true, textView.selectedRange.length == 0 else { return }
        let forward = swipe.direction == .left
        Task { if forward { await model.next() } else { await model.previous() } }
    }

    func update(key newKey: ReaderLayoutKey, jump: ReaderJump?) {
        // Switched to paged: this view is fading out, so it isn't laid out again.
        guard newKey.settings.mode == .scroll else { return }
        let changed = key != newKey
        let colourOnly = key.map { $0.onlyColoursDiffer(from: newKey) } ?? false
        key = newKey
        view.backgroundColor = newKey.palette.background
        textView.backgroundColor = newKey.palette.background
        textView.indicatorStyle = newKey.palette.isDark ? .white : .black
        if let jump, jump.token != appliedJump {
            appliedJump = jump.token
            pendingJump = jump
            DispatchQueue.main.async { [weak self] in self?.applyPending() }
        } else if colourOnly {
            DispatchQueue.main.async { [weak self] in self?.recolour() }
        } else if changed {
            DispatchQueue.main.async { [weak self] in self?.rerender(keepOffset: true) }
        }
    }

    /// The top line before a rotation or resize: by the time the new width is laid out the
    /// text has already reflowed, and reading the top line then lands somewhere else.
    private var sizeAnchor: Int?
    /// The text's laid-out height, measured when it is set: contentSize can still be zero or
    /// the last chapter's right after a jump.
    private var measuredHeight: CGFloat = 0
    private let tap = UITapGestureRecognizer()

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        if size.width != view.bounds.width, chapterId != nil { sizeAnchor = keptOnTopLine() ?? topCharacter() }
        super.viewWillTransition(to: size, with: coordinator)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if view.bounds.width != laidOutWidth {
            laidOutWidth = view.bounds.width
            stableTop = 0
            if pendingJump != nil { applyPending() } else { rerender(keepOffset: true) }
        } else if chapterId != nil, insets().top != textView.textContainerInset.top {
            // The safe area arrived (or grew) after the first layout: move the text, keeping the top line.
            rerender(keepOffset: true)
        }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        view.setNeedsLayout()
    }

    private func applyPending() {
        guard let jump = pendingJump, view.bounds.width > 0, model.details[jump.chapterId] != nil else { return }
        pendingJump = nil
        chapterId = jump.chapterId
        kept = jump.offset == Int.max ? nil : jump.offset
        rerender(keepOffset: false)
        scroll(toCharacter: jump.offset)
        if jump.hidesControls { model.chromeVisible = false }
        PerfProbe.shared.end("mode.switch")
    }

    private func insets() -> UIEdgeInsets {
        let safe = view.safeAreaInsets
        stableTop = ReaderGeometry.stableTop(stableTop, safe: safe.top)
        let margin = CGFloat(key?.settings.margin ?? 22)
        let width = view.bounds.width - safe.left - safe.right
        let column = key?.settings.columnWidth(available: width - 2 * margin, size: view.bounds.size) ?? width
        let side = max(margin, (width - column) / 2)
        return UIEdgeInsets(top: ReaderGeometry.top(stableTop: stableTop), left: safe.left + side, bottom: max(safe.bottom, 16) + 80, right: safe.right + side)
    }

    private func rerender(keepOffset: Bool) {
        guard let key, let id = chapterId, let detail = model.details[id], view.bounds.width > 0 else { return }
        let anchor = keepOffset ? (sizeAnchor ?? keptOnTopLine() ?? topCharacter()) : nil
        sizeAnchor = nil
        let inset = insets()
        textView.textContainerInset = inset
        let renderer = ChapterRenderer(settings: key.settings, palette: key.palette,
                                       contentWidth: view.bounds.width - inset.left - inset.right, images: model.images)
        let text = NSMutableAttributedString(attributedString: renderer.render(title: detail.title, blocks: ChapterContent.blocks(for: detail)))
        textView.attributedText = text
        textView.linkTextAttributes = [.foregroundColor: key.palette.text]
        textView.layoutManager.ensureLayout(for: textView.textContainer)
        measuredHeight = textView.layoutManager.usedRect(for: textView.textContainer).height + inset.top + inset.bottom
        // Held, so repeated size steps don't each slip back to the start of the top line.
        if let anchor { scroll(toCharacter: anchor); kept = anchor }
    }

    /// A theme change: new colours on the same text, so nothing reflows or scrolls.
    private func recolour() {
        guard let key, let id = chapterId, let detail = model.details[id], view.bounds.width > 0 else { return }
        let inset = textView.textContainerInset
        let renderer = ChapterRenderer(settings: key.settings, palette: key.palette,
                                       contentWidth: view.bounds.width - inset.left - inset.right, images: model.images)
        let text = renderer.render(title: detail.title, blocks: ChapterContent.blocks(for: detail))
        guard text.length == textView.textStorage.length else { return rerender(keepOffset: true) }
        textView.textStorage.takeColours(from: text)
        textView.linkTextAttributes = [.foregroundColor: key.palette.text]
    }

    private func topCharacter() -> Int? {
        guard textView.textStorage.length > 0 else { return nil }
        // The first line in the reading area: content offset y puts container y at the top inset.
        let inContainer = CGPoint(x: 1, y: max(textView.contentOffset.y + 2, 0))
        return textView.layoutManager.characterIndex(for: inContainer, in: textView.textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
    }

    /// The kept offset, while it is still on the top line.
    private func keptOnTopLine() -> Int? {
        guard let kept, let range = topLineRange() else { return nil }
        if NSLocationInRange(kept, range) { return kept }
        // Near the chapter's end its line can't reach the top: it stands while the view rests at the end.
        if atEnd, kept >= range.location { return kept }
        return nil
    }

    /// The characters of the line at the top of the reading area.
    private func topLineRange() -> NSRange? {
        guard let top = topCharacter() else { return nil }
        let glyph = textView.layoutManager.glyphIndexForCharacter(at: min(top, textView.textStorage.length - 1))
        var glyphs = NSRange()
        textView.layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &glyphs)
        return textView.layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    }

    /// Scrolled as far as the text goes.
    private var atEnd: Bool {
        textView.contentOffset.y >= textView.contentSize.height - textView.bounds.height - 1
    }

    /// Where the kept offset was scrolled to; a touch that doesn't move the text keeps it.
    private var keptY: CGFloat = 0

    /// The text has really moved from the kept place (a bounce at the end isn't a move).
    private func forgetKeptIfMoved() {
        guard kept != nil else { return }
        let y = textView.contentOffset.y
        let keptAtEnd = keptY >= textView.contentSize.height - textView.bounds.height - 1
        if y < keptY - 1 || (y > keptY + 1 && !keptAtEnd) { kept = nil }
    }

    private func scroll(toCharacter offset: Int) {
        let length = textView.textStorage.length
        guard length > 0 else { return }
        restoring = true
        defer { restoring = false }
        textView.layoutIfNeeded()
        if offset == Int.max {
            let bottom = max(textView.contentSize.height - textView.bounds.height, 0)
            textView.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
            return
        }
        let clamped = max(0, min(offset, length - 1))
        let glyph = textView.layoutManager.glyphIndexForCharacter(at: clamped)
        textView.layoutManager.ensureLayout(forGlyphRange: NSRange(location: 0, length: glyph + 1))
        let rect = textView.layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let y = clamped == 0 ? 0 : rect.minY
        // A text view that was just filled hasn't measured itself yet (its content size can
        // still be zero), so the end is taken from the laid-out text rather than contentSize.
        textView.layoutManager.ensureLayout(for: textView.textContainer)
        let used = textView.layoutManager.usedRect(for: textView.textContainer).height
        let inset = textView.textContainerInset
        let maxY = max(used + inset.top + inset.bottom - textView.bounds.height, 0)
        textView.setContentOffset(CGPoint(x: 0, y: min(max(y, 0), maxY)), animated: false)
        keptY = textView.contentOffset.y
        // Report the offset asked for, not the line start read back: lines wrap differently
        // here than on a page, and the start of this line can belong to the page before.
        reportPosition(offset: clamped)
    }

    /// How far the screen has been pulled down past the top of the chapter.
    private var pull: CGFloat = 0

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !restoring else { return }
        if trackPull(scrollView) { return }
        if scrollView.isTracking || scrollView.isDecelerating { forgetKeptIfMoved() }
        if model.chromeVisible && scrollView.isDragging { model.chromeVisible = false }
        reportPosition()
    }

    private func reportPosition(offset exact: Int? = nil) {
        guard let id = chapterId else { return }
        let height = measuredHeight > 0 ? measuredHeight : textView.contentSize.height
        let maxY = max(height - textView.bounds.height, 1)
        let fraction = min(max(textView.contentOffset.y / maxY, 0), 1)
        let offset = exact ?? keptOnTopLine() ?? topCharacter() ?? 0
        model.reportPosition(chapter: id, offset: offset, fraction: fraction)
        if PerfProbe.shared.enabled { describePlace(chapter: id, offset: offset) }
        if height > 0, fraction > 0.985 || height <= textView.bounds.height {
            model.reachedEnd(of: id)
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        // Pulling well past the end reveals the chrome with the Next button.
        let overscroll = scrollView.contentOffset.y - (scrollView.contentSize.height - scrollView.bounds.height)
        if overscroll > 60 { model.chromeVisible = true }
        // Pulling down past the top moves the whole reader, which closes past a point, as in paged mode.
        if pull > 0 {
            let velocity = scrollView.panGestureRecognizer.velocity(in: view).y
            pull = 0
            PullToClose.release(view, velocity: velocity) { [weak self] in self?.model.closeRequested = true }
        }
    }

    /// While dragging, motion past the top moves the screen instead of the text. True when it did.
    private func trackPull(_ scrollView: UIScrollView) -> Bool {
        let top = -scrollView.adjustedContentInset.top
        let past = top - scrollView.contentOffset.y
        guard scrollView.isTracking, past > 0 || pull > 0, !model.showSettings, !model.showChapters else { return false }
        pull = max(0, pull + past)
        if scrollView.contentOffset.y != top { scrollView.contentOffset.y = top }
        PullToClose.track(view, by: pull)
        return true
    }

    /// For the place checks: the kept offset, and the whole line shown at the top of the reading area.
    private func describePlace(chapter id: String, offset: Int) {
        let text = textView.textStorage.string as NSString
        let line = topLineRange().map { text.substring(with: $0) } ?? ""
        anchorProbe.accessibilityLabel = ReaderGeometry.describe(chapter: id, offset: offset, in: text)
            + " || line: " + line.replacingOccurrences(of: "\n", with: " ")
        view.bringSubviewToFront(anchorProbe)
    }

    /// A tap that stops a fling only stops it; it doesn't also show or hide the controls.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !(g === tap && textView.isDecelerating)
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if let swipe = g as? UISwipeGestureRecognizer { return swipeIsIntentional(swipe) }
        guard g === edgePan else { return true }
        return !model.showSettings && !model.showChapters
    }

    /// The chapter swipes run alongside the text view's pan, so they must be told apart from
    /// scrolling and selecting: a flick that is mostly vertical, a drag while the text is still
    /// coasting, or a drag of a selection handle must not change chapter and lose the place.
    private func swipeIsIntentional(_ swipe: UISwipeGestureRecognizer) -> Bool {
        if model.showSettings || model.showChapters { return false }
        if textView.selectedRange.length > 0 { return false }
        if textView.isDecelerating { return false }
        let pan = textView.panGestureRecognizer
        // A pan that never started (a purely sideways flick) has nothing to contradict the swipe.
        guard pan.state == .began || pan.state == .changed else { return true }
        let move = pan.translation(in: textView)
        let speed = pan.velocity(in: textView)
        // Clearly horizontal in both the distance moved and the current direction.
        return abs(move.x) > abs(move.y) * 2 && abs(speed.x) > abs(speed.y) * 2
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        g !== edgePan && other !== edgePan
    }

    @objc private func handleTap() {
        if textView.selectedRange.length > 0 { return }
        // A tap on the page behind an open panel closes the panel, and does nothing else.
        if model.showSettings || model.showChapters { model.showSettings = false; model.showChapters = false; return }
        model.chromeVisible.toggle()
    }
}

struct ScrollReaderView: UIViewControllerRepresentable {
    let model: ReaderModel
    let key: ReaderLayoutKey
    let jump: ReaderJump?

    func makeUIViewController(context: Context) -> ScrollReaderController { ScrollReaderController(model: model) }
    func updateUIViewController(_ controller: ScrollReaderController, context: Context) { controller.update(key: key, jump: jump) }
}
