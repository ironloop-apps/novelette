import SwiftUI
import UIKit

/// Continuous-scroll reading: one selectable TextKit 1 text view per chapter.
final class ScrollReaderController: ReaderKeyController, UITextViewDelegate, UIGestureRecognizerDelegate {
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
    /// For the UI tests: "<chapter> <offset> | text" of the top line's place, plus the line itself.
    private let anchorProbe = UIView(frame: CGRect(x: 1, y: 0, width: 1, height: 1))

    override func viewDidLoad() {
        super.viewDidLoad()
        model.scrub = { [weak self] in self?.scrub(to: $0) }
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
        // Beside the words, on iPad, they stay marked until it goes.
        if EditMenu.onlyOurs { model.lookupClosed = { [weak self] in self?.letGoOfWords() } }
        model.findInChapter = { [weak self] in self?.find() }
        foundMark.zPosition = 1
        textView.layer.addSublayer(foundMark)
        ReaderSwipeClose.pages.add(textView)
        nextButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            Task { await self.model.next() }
        }, for: .touchUpInside)
        nextButton.accessibilityIdentifier = "reader.nextAtEnd"
        nextButton.isHidden = true
        textView.addSubview(nextButton)
        // Closing is the system's: at the top of the chapter a swipe down closes the zoomed
        // reader (iOS 18), as a sheet closes from its scroll view; or the close button.
        anchorProbe.isAccessibilityElement = true
        anchorProbe.accessibilityIdentifier = "reader.anchor"
        anchorProbe.isUserInteractionEnabled = false
        view.addSubview(anchorProbe)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardMoves), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardMoves), name: UIResponder.keyboardWillHideNotification, object: nil)
    }

    /// With the Find bar open the keyboard lies over the page: the chapter's last lines and
    /// the way on to the next one scroll up above it.
    @objc private func keyboardMoves(_ note: Notification) {
        var covered: CGFloat = 0
        if note.name != UIResponder.keyboardWillHideNotification, let window = view.window,
           let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect {
            let keyboard = view.convert(window.convert(frame, from: window.screen.coordinateSpace), from: window)
            // Only one that sits at the bottom; a floating one can be moved out of the way.
            if keyboard.maxY >= view.bounds.maxY - 1, keyboard.width >= view.bounds.width - 1 { covered = max(view.bounds.maxY - keyboard.minY, 0) }
        }
        guard covered != textView.contentInset.bottom else { return }
        textView.contentInset.bottom = covered
        textView.verticalScrollIndicatorInsets.bottom = covered
        let furthest = max(textView.contentSize.height - textView.bounds.height + covered, 0)
        if textView.contentOffset.y > furthest { textView.setContentOffset(CGPoint(x: 0, y: furthest), animated: false) }
    }

    // MARK: On to the next chapter

    /// Under the text, where reading ends, so it goes on without calling up the controls.
    private let nextButton = UIButton(type: .system)
    private var nextTitle: String?
    private static let nextRoom: CGFloat = 76

    private func placeNext() {
        guard let key, let nextTitle, chapterId != nil, measuredHeight > 0 else { nextButton.isHidden = true; return }
        // The page's own colours: the system's fills are white or grey over sepia.
        var look = UIButton.Configuration.filled()
        look.baseBackgroundColor = key.palette.element
        look.baseForegroundColor = key.palette.text
        look.cornerStyle = .capsule
        look.title = "Next: " + nextTitle
        look.titleLineBreakMode = .byTruncatingTail
        look.image = UIImage(systemName: "chevron.right")
        look.imagePlacement = .trailing
        look.imagePadding = 8
        look.preferredSymbolConfigurationForImage = .init(textStyle: .footnote, scale: .default)
        look.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 22, bottom: 12, trailing: 18)
        nextButton.configuration = look
        let inset = textView.textContainerInset
        let room = view.bounds.width - inset.left - inset.right
        let size = nextButton.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let width = min(max(size.width, 180), room)
        nextButton.frame = CGRect(x: inset.left + (room - width) / 2, y: measuredHeight - inset.bottom + 20, width: width, height: max(size.height, 44))
        nextButton.isHidden = false
    }

    func update(key newKey: ReaderLayoutKey, jump: ReaderJump?, next: String?) {
        // Switched to paged: this view is fading out, so it isn't laid out again.
        guard newKey.settings.mode == .scroll else { return }
        if nextTitle != next {
            nextTitle = next
            // After a jump to another chapter, once that one is laid out.
            DispatchQueue.main.async { [weak self] in self?.placeNext() }
        }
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
    private let tap = PageTapRecognizer()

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
        keyTarget = nil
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
        let safe = ReaderGeometry.screenInsets(of: view)
        stableTop = ReaderGeometry.stableTop(stableTop, safe: safe.top)
        let margin = CGFloat(key?.settings.margin ?? 22)
        let width = view.bounds.width - safe.left - safe.right
        let column = key?.settings.columnWidth(available: width - 2 * margin, size: view.bounds.size) ?? width
        let side = max(margin, (width - column) / 2)
        return UIEdgeInsets(top: ReaderGeometry.top(stableTop: stableTop), left: safe.left + side, bottom: max(safe.bottom, 16) + 80 + Self.nextRoom, right: safe.right + side)
    }

    private func rerender(keepOffset: Bool) {
        guard let key, let id = chapterId, let detail = model.details[id], view.bounds.width > 0 else { return }
        let anchor = keepOffset ? (sizeAnchor ?? keptOnTopLine() ?? topCharacter()) : nil
        sizeAnchor = nil
        let inset = insets()
        textView.textContainerInset = inset
        let renderer = ChapterRenderer(settings: key.settings, palette: key.palette,
                                       contentWidth: view.bounds.width - inset.left - inset.right, images: model.images)
        let text = NSTextStorage(attributedString: renderer.render(title: detail.title, blocks: ChapterContent.blocks(for: detail)))
        WordGaps.fill(text, width: renderer.contentWidth)
        textView.attributedText = text
        textView.linkTextAttributes = [.foregroundColor: key.palette.text]
        textView.layoutManager.ensureLayout(for: textView.textContainer)
        measuredHeight = textView.layoutManager.usedRect(for: textView.textContainer).height + inset.top + inset.bottom
        placeNext()
        // Held, so repeated size steps don't each slip back to the start of the top line.
        if let anchor { scroll(toCharacter: anchor); kept = anchor }
        followWords()
        if found != nil { markFound() }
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
        placeNext()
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

    /// The scrubber moves the text along with it.
    private func scrub(to fraction: Double) {
        guard chapterId != nil else { return }
        let height = measuredHeight > 0 ? measuredHeight : textView.contentSize.height
        kept = nil
        textView.setContentOffset(CGPoint(x: 0, y: fraction * max(height - textView.bounds.height, 0)), animated: false)
    }

    /// Where a key press is scrolling to, so quick presses add up instead of restarting.
    private var keyTarget: CGFloat?

    /// Nearly a screenful: the last lines stay in view to read on from.
    override func keyPage(forward: Bool) { scrollByKey(textView.bounds.height * 0.85, forward: forward) }
    override func keyLine(forward: Bool) { scrollByKey(120, forward: forward) }

    private func scrollByKey(_ distance: CGFloat, forward: Bool) {
        guard chapterId != nil else { return }
        let height = measuredHeight > 0 ? measuredHeight : textView.contentSize.height
        let from = keyTarget ?? textView.contentOffset.y
        let y = min(max(from + (forward ? distance : -distance), 0), max(height - textView.bounds.height + textView.contentInset.bottom, 0))
        // At the end: the controls, with Next, as pulling past it shows them.
        guard abs(y - textView.contentOffset.y) > 0.5 else { if forward { model.chromeVisible = true }; return }
        kept = nil
        keyTarget = y
        textView.setContentOffset(CGPoint(x: 0, y: y), animated: true)
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { keyTarget = nil }
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { keyTarget = nil }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !restoring else { return }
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
        let overscroll = scrollView.contentOffset.y - (scrollView.contentSize.height - scrollView.bounds.height + scrollView.contentInset.bottom)
        if overscroll > 60 { model.chromeVisible = true }
    }

    /// For the place checks: the kept offset, and the whole line shown at the top of the reading area.
    private func describePlace(chapter id: String, offset: Int) {
        let text = textView.textStorage.string as NSString
        let line = topLineRange().map { text.substring(with: $0) } ?? ""
        anchorProbe.accessibilityLabel = ReaderGeometry.describe(chapter: id, offset: offset, in: text)
            + " || line: " + line.replacingOccurrences(of: "\n", with: " ")
        view.bringSubviewToFront(anchorProbe)
    }

    /// Define leads the system's own menu for selected words, as on a book's page.
    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard range.length > 0, let id = chapterId else { return nil }
        let define = UIAction(title: "Define", image: UIImage(systemName: "character.book.closed")) { [weak self] _ in
            guard let self else { return }
            self.lookedUp = range
            self.model.lookUp(range, in: self.textView.textStorage.string as NSString, chapter: id, at: self.box(of: range))
        }
        return UIMenu(children: [define] + (EditMenu.onlyOurs ? EditMenu.withoutLookUp(suggestedActions) : suggestedActions))
    }

    /// The words whose definition is open.
    private var lookedUp: NSRange?

    /// Where words stand on the screen.
    private func box(of range: NSRange) -> CGRect? {
        let glyphs = textView.layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let inset = textView.textContainerInset
        return textView.layoutManager.box(of: glyphs, in: textView.textContainer)?
            .offsetBy(dx: inset.left, dy: inset.top - textView.contentOffset.y)
    }

    /// Set anew under an open definition (the iPad was turned): it goes with its words, or closes where
    /// they have left the screen.
    private func followWords() {
        guard definesBeside, let lookedUp, model.lookup?.rect != nil else { return }
        guard let box = box(of: lookedUp), view.bounds.intersects(box) else { model.lookup = nil; return }
        textView.selectedRange = lookedUp
        model.lookup?.rect = box
    }

    /// A tap that stops a fling only stops it; it doesn't also show or hide the controls.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard g === tap else { return true }
        // The button has its own.
        return !textView.isDecelerating && !(touch.view?.isDescendant(of: nextButton) ?? false)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    override var dragOwner: ReaderSwipeClose.Owner { textView.selectedRange.length > 0 ? .words : .nobody }

    override func letGoOfWords() { textView.selectedRange = NSRange(location: textView.selectedRange.location, length: 0) }

    // MARK: Find in Chapter

    /// The words found that are being shown, and the mark over them, which scrolls with the text.
    private var found: NSRange?
    /// The chapter they are in: gone on to another with the Find bar open, its text may be shorter.
    private var foundIn: String?
    private let foundMark = CAShapeLayer()

    override var findable: (chapter: String, text: NSString)? { chapterId.map { ($0, textView.textStorage.string as NSString) } }
    override var firstShown: Int { topCharacter() ?? 0 }

    override func show(found range: NSRange?) {
        (found, foundIn) = (range, chapterId)
        markFound()
        guard let range, let box = box(of: range),
              box.minY < textView.textContainerInset.top || box.maxY > view.bounds.height - 120 else { return }
        model.lookHere()
        let height = measuredHeight > 0 ? measuredHeight : textView.contentSize.height
        let y = box.minY + textView.contentOffset.y - view.bounds.height * 0.3
        (kept, keyTarget) = (nil, nil)
        restoring = true
        textView.setContentOffset(CGPoint(x: 0, y: min(max(y, 0), max(height - textView.bounds.height, 0))), animated: false)
        restoring = false
        reportPosition()
    }

    private func markFound() {
        let path = UIBezierPath()
        if let found, foundIn == chapterId, NSMaxRange(found) <= textView.textStorage.length {
            let layout = textView.layoutManager
            let inset = textView.textContainerInset
            layout.enumerateEnclosingRects(forGlyphRange: layout.glyphRange(forCharacterRange: found, actualCharacterRange: nil),
                                           withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: textView.textContainer) { rect, _ in
                path.append(UIBezierPath(roundedRect: rect.offsetBy(dx: inset.left, dy: inset.top).insetBy(dx: -1, dy: 0), cornerRadius: 3))
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        foundMark.fillColor = view.tintColor.withAlphaComponent(0.28).cgColor
        foundMark.path = path.cgPath
        CATransaction.commit()
    }

    @objc private func handleTap() {
        switch PageTap.press(heldFor: tap.heldFor) {
        case .tap: tapped()
        // Whether it marked a word is known a moment later.
        case .slow: DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in self?.tapped() }
        case .hold: break
        }
    }

    private func tapped() {
        if endFind() { return }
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
    let next: String?

    func makeUIViewController(context: Context) -> ScrollReaderController { ScrollReaderController(model: model) }
    func updateUIViewController(_ controller: ScrollReaderController, context: Context) { controller.update(key: key, jump: jump, next: next) }
}
