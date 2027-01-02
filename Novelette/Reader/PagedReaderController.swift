import SwiftUI
import UIKit

/// The inputs a layout depends on. Any change re-paginates, anchored to the current text offset.
struct ReaderLayoutKey: Equatable {
    var settings: ReaderSettings
    var palette: ReaderPalette
    var renderVersion: Int

    /// True when only the theme changed, which recolours text without moving any line.
    func onlyColoursDiffer(from other: ReaderLayoutKey) -> Bool {
        var mine = settings
        mine.theme = other.settings.theme
        mine.themeColors = other.settings.themeColors
        return mine == other.settings && renderVersion == other.renderVersion && palette != other.palette
    }
}

/// One screen of the paged reader: a single page, or two facing pages on a wide iPad.
final class ReaderPageController: UIViewController {
    let chapterId: String
    /// Page indices left to right; nil is a blank slot (the cover side of a first spread).
    let slots: [Int?]
    let layout: ChapterLayout
    private let palette: ReaderPalette
    private let header: String
    private let insets: UIEdgeInsets
    private let gutter: CGFloat
    private let showProgress: Bool

    /// The first and last pages on screen, in reading order.
    var page: Int { slots.compactMap { $0 }.min() ?? 0 }
    var lastPage: Int { slots.compactMap { $0 }.max() ?? 0 }

    init(layout: ChapterLayout, slots: [Int?], palette: ReaderPalette, header: String, insets: UIEdgeInsets, gutter: CGFloat, showProgress: Bool) {
        self.chapterId = layout.chapterId
        self.slots = slots
        self.layout = layout
        self.palette = palette
        self.header = header
        self.insets = insets
        self.gutter = gutter
        self.showProgress = showProgress
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = palette.background
        view.accessibilityIdentifier = "reader.page"
        let size = layout.pageSize
        for (i, slot) in slots.enumerated() {
            guard let page = slot else { continue }
            let x = insets.left + CGFloat(i) * (size.width + gutter)
            let text = PageTextView(frame: CGRect(origin: CGPoint(x: x, y: insets.top), size: size))
            text.layout = layout
            text.page = page
            text.isAccessibilityElement = true
            text.accessibilityIdentifier = "reader.pageText"
            text.accessibilityLabel = (layout.storage.string as NSString).substring(with: layout.characterRanges[safe: page] ?? NSRange(location: 0, length: 0))
            view.addSubview(text)
        }
        let fullWidth = CGFloat(slots.count) * size.width + CGFloat(slots.count - 1) * gutter

        let top = UILabel()
        top.text = header
        top.font = .systemFont(ofSize: 12, weight: .medium)
        top.textColor = palette.secondary
        top.lineBreakMode = .byTruncatingTail
        top.textAlignment = .center
        top.frame = CGRect(x: insets.left, y: insets.top - 30, width: fullWidth, height: 18)
        view.addSubview(top)

        if showProgress {
            let bottom = UILabel()
            let shown = slots.compactMap { $0 }.map { "\($0 + 1)" }.joined(separator: "–")
            bottom.text = "\(shown) / \(layout.pageCount)"
            bottom.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            bottom.textColor = palette.secondary
            bottom.textAlignment = .center
            bottom.accessibilityIdentifier = "reader.pageNumber"
            bottom.frame = CGRect(x: insets.left, y: insets.top + size.height + 12, width: fullWidth, height: 18)
            view.addSubview(bottom)
        }
    }
}

/// The reading area's top edge, shared by both modes so a mode switch keeps the top
/// line where it was: below the top bar, and never moved by the status bar coming and
/// going (the largest inset seen is kept; 24 covers an iPad's status bar from the start).
enum ReaderGeometry {
    static func stableTop(_ seen: CGFloat, safe: CGFloat) -> CGFloat { max(seen, safe, 24) }
    static func top(stableTop: CGFloat) -> CGFloat { stableTop + 56 }

    /// The screen's own insets (status bar, notch, home indicator), without the reader's bars:
    /// the page sits under the bars, which come and go and must not move the text. Before the
    /// view is in a window there are none; laying out in the window then corrects the page.
    @MainActor
    static func screenInsets(of view: UIView) -> UIEdgeInsets { view.window?.safeAreaInsets ?? .zero }

    /// "chapter offset | text" for the UI tests' place checks.
    static func describe(chapter: String, offset: Int, in text: NSString) -> String {
        let start = max(0, min(offset, text.length))
        let snippet = text.substring(with: NSRange(location: start, length: min(60, text.length - start)))
        return "\(chapter) \(offset) | " + snippet.replacingOccurrences(of: "\n", with: " ")
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

final class PagedReaderController: ReaderKeyController, UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
    private var pager: UIPageViewController?
    /// The settings the current pager was built for; any change rebuilds it.
    private var pagerStyle: String?
    private var layouts: [String: ChapterLayout] = [:]
    private var key: ReaderLayoutKey?
    private var laidOutSize: CGSize = .zero
    private var laidOutTop: CGFloat = 0
    private var appliedJump: UUID?
    /// Largest top inset seen for this size. Hiding the status bar shrinks the safe area
    /// on some devices; ignoring that keeps the pagination from jumping on every chrome toggle.
    private var stableTop: CGFloat = 0

    /// A 1-pt accessibility element carrying "<chapter> page N of M" for UI tests.
    private let probe = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    /// And one carrying the exact place kept ("<chapter> <offset> | text"), for the place checks.
    private let anchorProbe = UIView(frame: CGRect(x: 1, y: 0, width: 1, height: 1))
    /// And one carrying the last few page events ("what: page on the pager"), for UI tests only.
    private let trailProbe = UIView(frame: CGRect(x: 2, y: 0, width: 1, height: 1))
    private var trail: [String] = []

    private func note(_ what: String) {
        guard PerfProbe.shared.enabled else { return }
        let shown = visible.map { "\($0.lastPage + 1)" } ?? "-"
        trail = Array((trail + ["\(what):\(shown)"]).suffix(16))
        trailProbe.accessibilityLabel = trail.joined(separator: " ")
        view.bringSubviewToFront(trailProbe)
    }

    /// The text offset kept in place: the one asked for (a reopening, a mode switch), held
    /// through relayouts so repeated settings changes and reopenings never creep backwards
    /// to page starts. A page turn replaces it with the new screen's first character.
    private var anchor: (chapter: String, offset: Int)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "reader.paged"
        model.scrub = { [weak self] in self?.scrub(to: $0) }
        probe.isAccessibilityElement = true
        probe.accessibilityIdentifier = "reader.state"
        probe.isUserInteractionEnabled = false
        view.addSubview(probe)
        anchorProbe.isAccessibilityElement = true
        anchorProbe.accessibilityIdentifier = "reader.anchor"
        anchorProbe.isUserInteractionEnabled = false
        view.addSubview(anchorProbe)
        trailProbe.isAccessibilityElement = true
        trailProbe.accessibilityIdentifier = "reader.trail"
        trailProbe.isUserInteractionEnabled = false
        view.addSubview(trailProbe)
        // Closing is the system's: a swipe down on the zoomed reader (iOS 18), or the close button.
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.delegate = self
        view.addGestureRecognizer(tap)
        hold.addTarget(self, action: #selector(handleHold(_:)))
        hold.delegate = self
        view.addGestureRecognizer(hold)
        ReaderSwipeClose.pages.add(view)
        model.lookupClosed = { [weak self] in self?.letGoOfWords() }
        model.findInChapter = { [weak self] in self?.find() }
    }

    func update(key newKey: ReaderLayoutKey, jump: ReaderJump?) {
        // Switched to scroll: this view is fading out, so it isn't laid out again.
        guard newKey.settings.mode == .paged else { return }
        view.backgroundColor = newKey.palette.background
        let keyChanged = key != newKey
        let oldKey = key
        key = newKey
        if let jump, jump.token != appliedJump {
            appliedJump = jump.token
            pendingJump = jump
            // Defer out of SwiftUI's update pass: showing a page reports back into the model.
            DispatchQueue.main.async { [weak self] in self?.applyPendingJump() }
            return
        }
        guard keyChanged else { return }
        if let old = oldKey, old.onlyColoursDiffer(from: newKey) {
            // A theme change moves no line: recolour the laid-out pages instead of paginating again.
            DispatchQueue.main.async { [weak self] in self?.recolour() }
        } else {
            DispatchQueue.main.async { [weak self] in self?.relayoutKeepingPosition() }
        }
    }

    private var pendingJump: ReaderJump?

    private func applyPendingJump() {
        guard let jump = pendingJump, view.bounds.width > 0, model.details[jump.chapterId] != nil else { return }
        pendingJump = nil
        // A page still sliding would take the reader back as it lands.
        stack?.drop()
        layouts = [:]
        show(chapter: jump.chapterId, offset: jump.offset, animated: false, hidesControls: jump.hidesControls)
        PerfProbe.shared.end("mode.switch")
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if view.bounds.size != laidOutSize {
            stableTop = 0
            laidOutSize = view.bounds.size
            laidOutTop = contentInsets.top
            if pendingJump != nil { applyPendingJump() } else { relayoutKeepingPosition() }
        } else if contentInsets.top != laidOutTop, visible != nil {
            // The safe area arrived (or grew) after the first layout: lay out again, in place.
            laidOutTop = contentInsets.top
            relayoutKeepingPosition()
        }
    }

    private var contentInsets: UIEdgeInsets {
        let safe = ReaderGeometry.screenInsets(of: view)
        stableTop = ReaderGeometry.stableTop(stableTop, safe: safe.top)
        let margin = CGFloat(key?.settings.margin ?? 22)
        // The text column is a fraction of the screen (narrower in landscape by default).
        let width = view.bounds.width - safe.left - safe.right
        let column = key?.settings.columnWidth(available: width - 2 * margin, size: view.bounds.size) ?? width
        let side = spread ? margin * 2 : max(margin, (width - column) / 2)
        // Text starts below where the top bar sits, so showing the controls covers only
        // the running header, never a line of text.
        return UIEdgeInsets(top: ReaderGeometry.top(stableTop: stableTop), left: safe.left + side, bottom: max(safe.bottom, 12) + 40, right: safe.right + side)
    }

    /// Two facing pages: opted in, and the screen is wide enough to hold two readable columns.
    private var spread: Bool {
        // iPad only: a Plus or Pro Max phone on its side is over 900 points wide, but too short
        // for two pages, and it has no setting to turn them off.
        guard key?.settings.twoPages == true, traitCollection.userInterfaceIdiom == .pad else { return false }
        return view.bounds.width > view.bounds.height && view.bounds.width >= 900
    }

    private var gutter: CGFloat { spread ? CGFloat(key?.settings.margin ?? 22) * 2 : 0 }

    private var pageSize: CGSize {
        let i = contentInsets
        let column = max(view.bounds.width - i.left - i.right, 0)
        let width = spread ? (column - gutter) / 2 : column
        return CGSize(width: max(width, 0), height: max(view.bounds.height - i.top - i.bottom, 0))
    }

    /// The pages on the screen that shows `page`, left to right.
    private func slots(for page: Int, in layout: ChapterLayout) -> [Int?] {
        let valid: (Int) -> Int? = { $0 >= 0 && $0 < layout.pageCount ? $0 : nil }
        guard spread else { return [page] }
        let coverAlone = key?.settings.twoPagesCoverAlone ?? false
        let first = coverAlone ? ((page + 1) / 2) * 2 - 1 : (page / 2) * 2
        let pair = [valid(first), valid(first + 1)]
        return (key?.settings.rightToLeft ?? false) ? pair.reversed() : pair
    }

    private func layout(for id: String) -> ChapterLayout? {
        if let cached = layouts[id] { return cached }
        guard let key, let detail = model.details[id], pageSize.width > 0 else { return nil }
        let renderer = ChapterRenderer(settings: key.settings, palette: key.palette, contentWidth: pageSize.width, images: model.images)
        let text = renderer.render(title: detail.title, blocks: ChapterContent.blocks(for: detail))
        let built = ChapterLayout(chapterId: id, text: text, pageSize: pageSize, pageBreak: key.settings.pageBreak)
        layouts[id] = built
        // Keep at most the current chapter and its neighbours in memory.
        if layouts.count > 4 {
            let keep = Set([model.currentId, model.next(after: model.currentId), model.previous(before: model.currentId)].compactMap { $0 })
            layouts = layouts.filter { keep.contains($0.key) }
        }
        return built
    }

    private func pageController(_ id: String, page: Int) -> ReaderPageController? {
        guard let key, let layout = layout(for: id), layout.pageCount > 0 else { return nil }
        let clamped = max(0, min(page, layout.pageCount - 1))
        return ReaderPageController(layout: layout, slots: slots(for: clamped, in: layout), palette: key.palette, header: model.novelTitle,
                                    insets: contentInsets, gutter: gutter, showProgress: key.settings.showProgress)
    }

    private func ensurePager() -> UIPageViewController {
        let settings = key?.settings ?? ReaderSettings()
        let turn = settings.turn
        let style = "\(turn)|\(settings.swipe)|\(settings.rightToLeft)"
        if let pager, pagerStyle == style { return pager }
        if let old = pager {
            old.willMove(toParent: nil); old.view.removeFromSuperview(); old.removeFromParent()
        }
        let created = UIPageViewController(transitionStyle: turn == .curl ? .pageCurl : .scroll,
                                           navigationOrientation: .horizontal,
                                           options: turn == .curl ? nil : [.interPageSpacing: 0])
        // Without a data source the pager cannot be swiped; taps still turn pages.
        // Slide is the page stack instead, as in Books, so the pager itself never moves pages.
        created.dataSource = settings.swipe && turn != .slide ? self : nil
        created.delegate = self
        created.isDoubleSided = false
        addChild(created)
        created.view.frame = view.bounds
        created.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(created.view)
        created.didMove(toParent: self)
        // Curl adds its own tap recognisers that turn pages on edge taps; ours own taps.
        for g in created.gestureRecognizers where g is UITapGestureRecognizer { g.isEnabled = false }
        // A curl doesn't start under a finger that goes down: that one closes the reader.
        curlGates = created.gestureRecognizers.compactMap { ($0 as? UIPanGestureRecognizer).map { CurlGate(before: $0) } }
        // In Slide the page stack does the moving; the pager's scroll view stays put.
        // Its insets stay fixed too: the toolbars coming and going change the safe area, and the page must not move.
        for case let scroll as UIScrollView in created.view.subviews {
            scroll.isScrollEnabled = turn != .slide
            scroll.contentInsetAdjustmentBehavior = .never
        }
        pager = created
        pagerStyle = style
        setUpStack(enabled: turn == .slide && settings.swipe)
        return created
    }

    // MARK: Slide

    private var stack: PageStack?

    private func setUpStack(enabled: Bool) {
        if stack == nil {
            let made = PageStack(host: view)
            made.begin = { [weak self] forward in await self?.beginStackTurn(forward: forward) }
            stack = made
        }
        stack?.rightToLeft = rtl
        stack?.pan.isEnabled = enabled
    }

    /// Both pages of a turn are drawn as views of their own, over the pager: forward, a copy
    /// of this page slides off and uncovers the next; back, the previous page slides in over
    /// a copy of this one. The pager isn't touched until the turn is over, because a pager
    /// told to show another page keeps drawing the old one for a frame or two, which showed
    /// the current page sliding in before it switched to the previous one.
    private func beginStackTurn(forward: Bool) async -> PageStack.Turn? {
        guard let current = visible else { return nil }
        // At a chapter's edge the next chapter may still be loading: wait for it instead of dropping the turn.
        if neighbour(of: current, forward: forward) == nil, let missing = unloadedNeighbour(of: current, forward: forward) {
            let mine = moves
            await loadNeighbour(missing, forward: forward)
            // Unless a jump came between: those waiting now were made on the page it went to.
            if mine == moves { stack?.forgetWaiting() }
            // If the screen changed while waiting, this turn is stale.
            guard visible === current else { return nil }
        }
        guard let target = neighbour(of: current, forward: forward) else {
            if forward, model.next(after: model.currentId) == nil { model.notice = ReaderModel.atLatest }
            stack?.forgetWaiting()
            return nil
        }
        guard let here = pageController(current.chapterId, page: current.page) else { return nil }
        clearTurnOverlays()
        note("begin.\(forward ? "fwd" : "back")")
        // Forward: the next page underneath, this page on top. Back: this page underneath, the previous one arriving on top.
        let (under, over) = forward ? (target, here) : (here, target)
        for page in [under, over] { addOverlay(page) }
        if !forward {
            let width = view.bounds.width
            over.view.transform = CGAffineTransform(translationX: rtl ? width : -width, y: 0)
        }
        return PageStack.Turn(moving: over.view, outgoing: forward) { [weak self] turned in
            // A page that ended off screen (forward and turned, or back and undone) stays out of
            // sight: put back in place it covered the screen again until the overlays went,
            // which flashed this page once after a forward turn.
            if turned == forward { over.view.isHidden = true }
            over.view.transform = .identity
            over.view.layer.shadowOpacity = 0
            guard let self else { return }
            if turned { self.finishTurn(on: target, forward: forward) } else { self.note("undone"); self.clearTurnOverlays() }
        }
    }

    /// Page views laid over the pager for a turn, removed once the pager shows the page.
    private var turnOverlays: [ReaderPageController] = []

    private func addOverlay(_ page: ReaderPageController) {
        addChild(page)
        page.view.frame = pager?.view.frame ?? view.bounds
        if let pager { view.insertSubview(page.view, aboveSubview: turnOverlays.last?.view ?? pager.view) } else { view.addSubview(page.view) }
        page.didMove(toParent: self)
        turnOverlays.append(page)
    }

    private func clearTurnOverlays() {
        overlayWait = nil
        for page in turnOverlays {
            page.willMove(toParent: nil)
            page.view.removeFromSuperview()
            page.removeFromParent()
        }
        turnOverlays = []
        view.bringSubviewToFront(probe)
        view.bringSubviewToFront(anchorProbe)
        view.bringSubviewToFront(trailProbe)
    }

    /// The turn landed on `target`: the pager moves there under the overlays, which go one
    /// frame after the pager's new page is on screen, so no frame shows the old page.
    private func finishTurn(on target: ReaderPageController, forward: Bool) {
        guard let pager, let page = pageController(target.chapterId, page: target.page) else { return clearTurnOverlays() }
        pager.setViewControllers([page], direction: forward != rtl ? .forward : .reverse, animated: false)
        note("turned.\(forward ? "fwd" : "back")")
        report(page)
        overlayWait = (page, 0, false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self] in self?.removeOverlaysWhenShown() }
    }

    /// The page the pager was just given, and how long it has been waited for.
    private var overlayWait: (page: ReaderPageController, frames: Int, seen: Bool)?

    private func removeOverlaysWhenShown() {
        guard var wait = overlayWait else { return }
        wait.frames += 1
        if wait.seen || wait.frames > 20 {
            overlayWait = nil
            // The pager must still hold the page it was given before the overlays uncover it.
            if visible !== wait.page {
                note("pager.lost")
                pager?.setViewControllers([wait.page], direction: .forward, animated: false)
            }
            clearTurnOverlays()
            note("uncovered")
            return
        }
        wait.seen = wait.page.view.window != nil
        overlayWait = wait
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self] in self?.removeOverlaysWhenShown() }
    }

    private var visible: ReaderPageController? { pager?.viewControllers?.first as? ReaderPageController }

    private func recolour() {
        guard let key, let v = visible else { return relayoutKeepingPosition() }
        for (id, layout) in layouts {
            guard let detail = model.details[id] else { layouts[id] = nil; continue }
            let renderer = ChapterRenderer(settings: key.settings, palette: key.palette, contentWidth: pageSize.width, images: model.images)
            layout.recolour(from: renderer.render(title: detail.title, blocks: ChapterContent.blocks(for: detail)))
        }
        // Page views carry their palette, so the visible screen is rebuilt from the same layout.
        guard let vc = pageController(v.chapterId, page: v.page) else { return }
        ensurePager().setViewControllers([vc], direction: .forward, animated: false)
    }

    private func relayoutKeepingPosition() {
        guard model.details[model.currentId] != nil else { return }
        // Its page was counted in the layout that goes now.
        stack?.finish()
        let id = visible?.chapterId ?? model.currentId
        let offset: Int
        if let a = anchor, a.chapter == id { offset = a.offset }
        else if let v = visible { offset = v.layout.startOffset(ofPage: v.page) }
        else { offset = model.position(of: model.currentId)?.offset ?? 0 }
        layouts = [:]
        show(chapter: id, offset: offset, animated: false)
    }

    private func show(chapter id: String, offset: Int, animated: Bool, hidesControls: Bool = false) {
        guard view.bounds.width > 0, let layout = layout(for: id) else { return }
        let page = offset == Int.max ? layout.pageCount - 1 : layout.page(containing: offset)
        guard let vc = pageController(id, page: page) else { return }
        clearTurnOverlays()
        anchor = offset == Int.max ? nil : (id, offset)
        moves += 1
        isTurning = false
        waitingTurns.clear()
        ensurePager().setViewControllers([vc], direction: .forward, animated: animated)
        note("show")
        // Re-showing for a settings change isn't a page turn: the controls stay as they are.
        report(vc, turned: hidesControls)
        followWords()
        if found != nil { markFound() }
    }

    /// The scrubber was let go at a fraction of the chapter: its page, the controls left showing.
    private func scrub(to fraction: Double) {
        guard let visible, !isTurning else { return }
        stack?.drop()
        let page = Int((fraction * Double(visible.layout.pageCount - 1)).rounded())
        guard page != visible.page else { return }
        show(chapter: visible.chapterId, offset: visible.layout.startOffset(ofPage: page), animated: false)
    }

    private var rtl: Bool { key?.settings.rightToLeft ?? false }

    /// The screen after or before this one in reading order, crossing chapters.
    private func neighbour(of current: ReaderPageController, forward: Bool) -> ReaderPageController? {
        if forward {
            if current.lastPage + 1 < current.layout.pageCount { return pageController(current.chapterId, page: current.lastPage + 1) }
            guard let next = model.next(after: current.chapterId) else { return nil }
            if model.details[next] == nil { Task { await model.load(next, record: false) }; return nil }
            return pageController(next, page: 0)
        }
        if current.page > 0 { return pageController(current.chapterId, page: current.page - 1) }
        guard let prev = model.previous(before: current.chapterId) else { return nil }
        if model.details[prev] == nil { Task { await model.load(prev, record: false) }; return nil }
        guard let layout = layout(for: prev) else { return nil }
        return pageController(prev, page: layout.pageCount - 1)
    }

    /// The id of the adjacent chapter when it exists but its text hasn't arrived yet.
    /// Loads the chapter a turn is waiting for; the model says that it waits, and why it failed.
    private func loadNeighbour(_ id: String, forward: Bool) async {
        _ = await model.loadForTurn(id, forward: forward)
    }

    private func unloadedNeighbour(of current: ReaderPageController, forward: Bool) -> String? {
        if forward {
            guard current.lastPage + 1 >= current.layout.pageCount, let id = model.next(after: current.chapterId) else { return nil }
            return model.details[id] == nil ? id : nil
        }
        guard current.page == 0, let id = model.previous(before: current.chapterId) else { return nil }
        return model.details[id] == nil ? id : nil
    }

    // MARK: Data source

    // Right-to-left reading swaps which swipe direction moves forward.
    func pageViewController(_ pvc: UIPageViewController, viewControllerAfter vc: UIViewController) -> UIViewController? {
        (vc as? ReaderPageController).flatMap { offered(after: $0, forward: !rtl) }
    }

    func pageViewController(_ pvc: UIPageViewController, viewControllerBefore vc: UIViewController) -> UIViewController? {
        (vc as? ReaderPageController).flatMap { offered(after: $0, forward: rtl) }
    }

    /// The pager remembers that there was no page on a side, and refuses the swipe there from then
    /// on. Where the page only hadn't loaded yet, it is made to ask again once it has.
    private func offered(after current: ReaderPageController, forward: Bool) -> ReaderPageController? {
        if let missing = unloadedNeighbour(of: current, forward: forward) {
            // A curl asks as the finger pulls at the page: that it loads, or why it didn't, is said as
            // for a tap. Without an animation the pager asks for every page on show, before any swipe.
            let pulled = key?.settings.turn == .curl && model.waiting == nil
            Task { [weak self] in
                guard let model = self?.model else { return }
                let came = pulled ? await model.loadForTurn(missing, forward: forward) : await model.load(missing, record: false) != nil
                guard came, let self,
                      self.visible === current, !self.isTurning, let pager = self.pager, pager.dataSource != nil else { return }
                pager.dataSource = nil
                pager.dataSource = self
            }
            return nil
        }
        return neighbour(of: current, forward: forward)
    }

    /// A finger curl or slide has started: taps are ignored until it settles.
    func pageViewController(_ pvc: UIPageViewController, willTransitionTo pendingViewControllers: [UIViewController]) {
        moves += 1
        // Tapped while the chapter was slow, then the finger went elsewhere: those pages aren't wanted.
        if model.waiting != nil { waitingTurns.clear() }
        isTurning = true
    }

    func pageViewController(_ pvc: UIPageViewController, didFinishAnimating finished: Bool,
                            previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
        isTurning = false
        if completed, let v = visible {
            note("pager.finished")
            report(v)
        }
        turnWaiting()
    }

    private func report(_ vc: ReaderPageController, turned: Bool = true) {
        if vc.chapterId != model.currentId { model.crossed(into: vc.chapterId) }
        if model.pageIndex != vc.page { model.pageIndex = vc.page }
        if model.pageCount != vc.layout.pageCount { model.pageCount = vc.layout.pageCount }
        // Exposed for UI tests, which assert real page turns rather than just taking pictures.
        probe.accessibilityLabel = "\(vc.chapterId) page \(vc.lastPage + 1) of \(vc.layout.pageCount)"
        view.bringSubviewToFront(probe)
        // The kept place while it is on screen; otherwise this screen's first character.
        let first = vc.layout.startOffset(ofPage: vc.page)
        let end = vc.layout.characterRanges[safe: vc.lastPage].map { NSMaxRange($0) } ?? first
        let start: Int
        if let a = anchor, a.chapter == vc.chapterId, a.offset >= first, a.offset < max(end, first + 1) { start = a.offset }
        else { start = first; anchor = nil }
        if PerfProbe.shared.enabled {
            anchorProbe.accessibilityLabel = ReaderGeometry.describe(chapter: vc.chapterId, offset: start, in: vc.layout.storage.string as NSString)
            view.bringSubviewToFront(anchorProbe)
        }
        // Of two facing pages the right one tells the end: by the left, a chapter was never finished.
        let atEnd = vc.lastPage >= vc.layout.pageCount - 1
        let fraction = atEnd ? 1 : Double(vc.page) / Double(vc.layout.pageCount - 1)
        model.reportPosition(chapter: vc.chapterId, offset: start, fraction: fraction)
        if atEnd { model.reachedEnd(of: vc.chapterId) }
        if turned { model.settled() }
        if turned, model.chromeVisible { model.chromeVisible = false }
    }

    // MARK: Taps

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // Once a word is held, dragging goes on over the words: it turns no page.
        g !== hold && other !== hold
    }

    // MARK: Looking a word up

    private let hold = UILongPressGestureRecognizer()
    /// The word first held, and what is marked by now.
    private var picked: (view: PageTextView, held: NSRange, range: NSRange)?

    /// Hold a word for its definition, as in Apple Books; drag on for the words after it.
    @objc private func handleHold(_ g: UILongPressGestureRecognizer) {
        switch g.state {
        case .began:
            letGoOfWords()
            guard !model.showSettings, !model.showChapters, !isTurning, stack?.isBusy != true,
                  let page = visible?.view.subviews.compactMap({ $0 as? PageTextView }).first(where: { $0.bounds.contains(g.location(in: $0)) }),
                  let layout = page.layout, let at = layout.character(at: g.location(in: page), page: page.page),
                  let word = WordPick.range(in: layout.storage.string as NSString, at: at) else { return }
            picked = (page, word, word)
            page.marked = word
        case .changed:
            guard let picked, let layout = picked.view.layout,
                  let at = layout.character(at: g.location(in: picked.view), page: picked.view.page) else { return }
            let range = WordPick.range(in: layout.storage.string as NSString, from: picked.held, marked: picked.range, to: at)
            self.picked?.range = range
            picked.view.marked = range
        case .ended:
            guard let picked, let layout = picked.view.layout else { return }
            model.lookUp(picked.range, in: layout.storage.string as NSString, chapter: layout.chapterId, at: box(of: picked.range, on: picked.view))
        default:
            letGoOfWords()
        }
    }

    /// Where words of a page stand on the screen.
    private func box(of range: NSRange, on page: PageTextView) -> CGRect? {
        page.layout?.box(of: range, page: page.page).map { page.convert($0, to: view) }
    }

    /// Laid out anew under an open definition (the iPad was turned): it goes with its words, or closes
    /// where they are on another page now.
    private func followWords() {
        guard definesBeside, let picked, model.lookup?.rect != nil else { return }
        let id = picked.view.layout?.chapterId
        let page = visible?.view.subviews.compactMap { $0 as? PageTextView }
            .first { $0.layout?.chapterId == id && $0.layout?.box(of: picked.range, page: $0.page) != nil }
        guard let page, let box = box(of: picked.range, on: page) else { model.lookup = nil; return }
        page.marked = picked.range
        self.picked?.view = page
        model.lookup?.rect = box
    }

    // MARK: Find in Chapter

    /// The words found that are being shown.
    private var found: NSRange?
    /// The chapter they are in: turned on to another with the Find bar open, its text may be shorter.
    private var foundIn: String?

    override var findable: (chapter: String, text: NSString)? { visible.map { ($0.chapterId, $0.layout.storage.string as NSString) } }
    override var firstShown: Int { visible.map { $0.layout.startOffset(ofPage: $0.page) } ?? 0 }

    override func show(found range: NSRange?) {
        (found, foundIn) = (range, visible?.chapterId)
        if let range, let visible, !isTurning {
            let page = visible.layout.page(containing: range.location)
            if page < visible.page || page > visible.lastPage {
                stack?.drop()
                model.lookHere()
                show(chapter: visible.chapterId, offset: range.location, animated: false, hidesControls: true)
            }
        }
        markFound()
    }

    private func markFound() {
        guard picked == nil else { return }
        for case let page as PageTextView in visible?.view.subviews ?? [] { page.marked = foundIn == visible?.chapterId ? found : nil }
    }

    override var dragOwner: ReaderSwipeClose.Owner { picked == nil ? .nobody : .words }

    override func letGoOfWords() {
        picked?.view.marked = nil
        picked = nil
    }

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        if endFind() { return }
        let p = g.location(in: view)
        let point = CGPoint(x: p.x / max(view.bounds.width, 1), y: p.y / max(view.bounds.height, 1))
        // A tap on the page behind an open panel closes the panel, and does nothing else.
        if model.showSettings || model.showChapters { model.showSettings = false; model.showChapters = false; return }
        if model.chromeVisible { model.chromeVisible = false; return }
        switch TapZones.action(at: point, key?.settings ?? ReaderSettings()) {
        case .previous: turn(forward: false)
        case .next: turn(forward: true)
        case .chrome: model.chromeVisible = true
        }
    }

    override var readsRightToLeft: Bool { rtl }
    override func keyPage(forward: Bool) { turn(forward: forward) }

    /// True from the start of a pager turn (tap or finger) until it has settled, or while
    /// a missing chapter is being fetched for one. Taps in that time wait: a second
    /// setViewControllers during a curl breaks the pager's appearance transitions.
    private var isTurning = false
    private var waitingTurns = PendingTurns()
    private var curlGates: [CurlGate] = []
    /// Bumped by a jump and by a finger's turn: a tap's turn that was waiting for a chapter meanwhile is
    /// over, and `isTurning` and the waiting taps are the new one's.
    private var moves = 0

    /// Each tap is a page, however quick. A curl can't be hurried, so those made during one turn
    /// without one after it, as in Books.
    private func turnWaiting() {
        guard !waitingTurns.isEmpty else { return }
        // Not within the pager's own completion.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            while !self.isTurning, let pager = self.pager, let current = self.visible, let forward = self.waitingTurns.next() {
                guard let target = self.neighbour(of: current, forward: forward) else {
                    self.waitingTurns.clear()
                    // At a chapter's edge: waits for the next one, or says that there is none.
                    return self.turn(forward: forward)
                }
                pager.setViewControllers([target], direction: forward != self.rtl ? .forward : .reverse, animated: false)
                self.report(target)
            }
        }
    }

    func turn(forward: Bool) {
        if key?.settings.turn == .slide, let stack {
            stack.animateTurn(forward: forward)
            return
        }
        guard pager != nil, let current = visible else { return }
        if isTurning { waitingTurns.add(forward: forward); return }
        if let target = neighbour(of: current, forward: forward) {
            perform(turnTo: target, forward: forward)
            return
        }
        if let missing = unloadedNeighbour(of: current, forward: forward) {
            // The adjacent chapter is still loading: wait for it, then turn once.
            isTurning = true
            let mine = moves
            Task { [weak self] in
                guard let self else { return }
                await self.loadNeighbour(missing, forward: forward)
                guard mine == self.moves else { return }
                // Tapped again because nothing happened: that was this turn.
                self.waitingTurns.clear()
                guard let now = self.visible, now === current, let target = self.neighbour(of: now, forward: forward) else {
                    self.isTurning = false
                    return
                }
                self.perform(turnTo: target, forward: forward)
            }
            return
        }
        if forward, model.next(after: model.currentId) == nil { model.notice = ReaderModel.atLatest }
    }

    private func perform(turnTo target: ReaderPageController, forward: Bool) {
        guard let pager else { isTurning = false; return }
        let animated = key?.settings.turn != ReaderSettings.Turn.none
        // In right-to-left reading the next page comes in from the left.
        let direction: UIPageViewController.NavigationDirection = forward != rtl ? .forward : .reverse
        isTurning = true
        pager.setViewControllers([target], direction: direction, animated: animated) { [weak self] _ in
            guard let self else { return }
            self.isTurning = false
            // What is on show counts: a jump during a curl has taken the page elsewhere.
            if animated { self.report(self.visible ?? target, turned: self.visible === target) }
            self.turnWaiting()
        }
        if !animated { report(target) }
    }
}

struct PagedReaderView: UIViewControllerRepresentable {
    let model: ReaderModel
    let key: ReaderLayoutKey
    let jump: ReaderJump?

    func makeUIViewController(context: Context) -> PagedReaderController { PagedReaderController(model: model) }

    func updateUIViewController(_ controller: PagedReaderController, context: Context) {
        controller.update(key: key, jump: jump)
    }
}
