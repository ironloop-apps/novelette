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
        textView.accessibilityIdentifier = "reader.scroll"
        textView.frame = view.bounds
        textView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(textView)
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        tap.delegate = self
        textView.addGestureRecognizer(tap)
        // Swipe left for the next chapter, right for the previous one.
        for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipe(_:)))
            swipe.direction = direction
            swipe.delegate = self
            textView.addGestureRecognizer(swipe)
        }
    }

    @objc private func handleSwipe(_ swipe: UISwipeGestureRecognizer) {
        guard key?.settings.swipeChapters ?? true else { return }
        let forward = swipe.direction == .left
        Task { if forward { await model.next() } else { await model.previous() } }
    }

    func update(key newKey: ReaderLayoutKey, jump: ReaderJump?) {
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

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if view.bounds.width != laidOutWidth {
            laidOutWidth = view.bounds.width
            if pendingJump != nil { applyPending() } else { rerender(keepOffset: true) }
        }
    }

    private func applyPending() {
        guard let jump = pendingJump, view.bounds.width > 0, model.details[jump.chapterId] != nil else { return }
        pendingJump = nil
        chapterId = jump.chapterId
        rerender(keepOffset: false)
        scroll(toCharacter: jump.offset)
    }

    private func insets() -> UIEdgeInsets {
        let safe = view.safeAreaInsets
        let margin = CGFloat(key?.settings.margin ?? 22)
        let width = view.bounds.width - safe.left - safe.right
        let column = key?.settings.columnWidth(available: width - 2 * margin, size: view.bounds.size) ?? width
        let side = max(margin, (width - column) / 2)
        return UIEdgeInsets(top: max(safe.top, 20) + 64, left: safe.left + side, bottom: max(safe.bottom, 16) + 80, right: safe.right + side)
    }

    private func rerender(keepOffset: Bool) {
        guard let key, let id = chapterId, let detail = model.details[id], view.bounds.width > 0 else { return }
        let anchor = keepOffset ? topCharacter() : nil
        let inset = insets()
        textView.textContainerInset = inset
        let renderer = ChapterRenderer(settings: key.settings, palette: key.palette,
                                       contentWidth: view.bounds.width - inset.left - inset.right, images: model.images)
        let text = NSMutableAttributedString(attributedString: renderer.render(title: detail.title, blocks: ChapterContent.blocks(for: detail)))
        textView.attributedText = text
        textView.linkTextAttributes = [.foregroundColor: key.palette.text]
        if let anchor { scroll(toCharacter: anchor) }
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
        // Report the offset asked for, not the line start read back: lines wrap differently
        // here than on a page, and the start of this line can belong to the page before.
        reportPosition(offset: clamped)
    }

    /// How far the screen has been pulled down past the top of the chapter.
    private var pull: CGFloat = 0

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !restoring else { return }
        if trackPull(scrollView) { return }
        if model.chromeVisible && scrollView.isDragging { model.chromeVisible = false }
        reportPosition()
    }

    private func reportPosition(offset exact: Int? = nil) {
        guard let id = chapterId else { return }
        let maxY = max(textView.contentSize.height - textView.bounds.height, 1)
        let fraction = min(max(textView.contentOffset.y / maxY, 0), 1)
        model.reportPosition(chapter: id, offset: exact ?? topCharacter() ?? 0, fraction: fraction)
        if fraction > 0.985 || textView.contentSize.height <= textView.bounds.height {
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

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    @objc private func handleTap() {
        if textView.selectedRange.length > 0 { return }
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
