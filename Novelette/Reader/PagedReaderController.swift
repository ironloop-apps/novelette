import SwiftUI
import UIKit

/// The inputs a layout depends on. Any change re-paginates, anchored to the current text offset.
struct ReaderLayoutKey: Equatable {
    var settings: ReaderSettings
    var palette: ReaderPalette
    var renderVersion: Int
}

final class ReaderPageController: UIViewController {
    let chapterId: String
    let page: Int
    let layout: ChapterLayout
    private let palette: ReaderPalette
    private let header: String
    private let insets: UIEdgeInsets
    private let showProgress: Bool

    init(layout: ChapterLayout, page: Int, palette: ReaderPalette, header: String, insets: UIEdgeInsets, showProgress: Bool) {
        self.chapterId = layout.chapterId
        self.page = page
        self.layout = layout
        self.palette = palette
        self.header = header
        self.insets = insets
        self.showProgress = showProgress
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = palette.background
        view.accessibilityIdentifier = "reader.page"

        let text = PageTextView(frame: CGRect(origin: CGPoint(x: insets.left, y: insets.top), size: layout.pageSize))
        text.layout = layout
        text.page = page
        text.isAccessibilityElement = true
        text.accessibilityIdentifier = "reader.pageText"
        text.accessibilityLabel = (layout.storage.string as NSString).substring(with: layout.characterRanges[safe: page] ?? NSRange(location: 0, length: 0))
        view.addSubview(text)

        let top = UILabel()
        top.text = header
        top.font = .systemFont(ofSize: 12, weight: .medium)
        top.textColor = palette.secondary
        top.lineBreakMode = .byTruncatingTail
        top.textAlignment = .center
        top.frame = CGRect(x: insets.left, y: insets.top - 30, width: layout.pageSize.width, height: 18)
        view.addSubview(top)

        if showProgress {
            let bottom = UILabel()
            bottom.text = "\(page + 1) / \(layout.pageCount)"
            bottom.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            bottom.textColor = palette.secondary
            bottom.textAlignment = .center
            bottom.accessibilityIdentifier = "reader.pageNumber"
            bottom.frame = CGRect(x: insets.left, y: insets.top + layout.pageSize.height + 12, width: layout.pageSize.width, height: 18)
            view.addSubview(bottom)
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

final class PagedReaderController: UIViewController, UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
    let model: ReaderModel
    private var pager: UIPageViewController?
    private var pagerTurn: ReaderSettings.Turn?
    private var layouts: [String: ChapterLayout] = [:]
    private var key: ReaderLayoutKey?
    private var laidOutSize: CGSize = .zero
    private var appliedJump: UUID?
    /// Largest top inset seen for this size. Hiding the status bar shrinks the safe area
    /// on some devices; ignoring that keeps the pagination from jumping on every chrome toggle.
    private var stableTop: CGFloat = 0

    init(model: ReaderModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// A 1-pt accessibility element carrying "<chapter> page N of M" for UI tests.
    private let probe = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "reader.paged"
        probe.isAccessibilityElement = true
        probe.accessibilityIdentifier = "reader.state"
        probe.isUserInteractionEnabled = false
        view.addSubview(probe)
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.delegate = self
        view.addGestureRecognizer(tap)
    }

    func update(key newKey: ReaderLayoutKey, jump: ReaderJump?) {
        view.backgroundColor = newKey.palette.background
        let keyChanged = key != newKey
        key = newKey
        if let jump, jump.token != appliedJump {
            appliedJump = jump.token
            pendingJump = jump
            // Defer out of SwiftUI's update pass: showing a page reports back into the model.
            DispatchQueue.main.async { [weak self] in self?.applyPendingJump() }
            return
        }
        if keyChanged { DispatchQueue.main.async { [weak self] in self?.relayoutKeepingPosition() } }
    }

    private var pendingJump: ReaderJump?

    private func applyPendingJump() {
        guard let jump = pendingJump, view.bounds.width > 0, model.details[jump.chapterId] != nil else { return }
        pendingJump = nil
        layouts = [:]
        show(chapter: jump.chapterId, offset: jump.offset, animated: false)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if view.bounds.size != laidOutSize {
            if view.bounds.size.width != laidOutSize.width || view.bounds.size.height != laidOutSize.height { stableTop = 0 }
            laidOutSize = view.bounds.size
            if pendingJump != nil { applyPendingJump() } else { relayoutKeepingPosition() }
        }
    }

    private var contentInsets: UIEdgeInsets {
        let safe = view.safeAreaInsets
        stableTop = max(stableTop, safe.top, 20)
        let margin = CGFloat(key?.settings.margin ?? 22)
        // On wide screens keep a readable measure instead of stretching lines edge to edge.
        let maxMeasure: CGFloat = 640
        let width = view.bounds.width - safe.left - safe.right
        let side = max(margin, (width - maxMeasure) / 2)
        return UIEdgeInsets(top: stableTop + 34, left: safe.left + side, bottom: max(safe.bottom, 12) + 40, right: safe.right + side)
    }

    private var pageSize: CGSize {
        let i = contentInsets
        return CGSize(width: max(view.bounds.width - i.left - i.right, 0), height: max(view.bounds.height - i.top - i.bottom, 0))
    }

    private func layout(for id: String) -> ChapterLayout? {
        if let cached = layouts[id] { return cached }
        guard let key, let detail = model.details[id], pageSize.width > 0 else { return nil }
        let renderer = ChapterRenderer(settings: key.settings, palette: key.palette, contentWidth: pageSize.width, images: model.images)
        let text = renderer.render(title: detail.title, blocks: ChapterContent.blocks(for: detail))
        let built = ChapterLayout(chapterId: id, text: text, pageSize: pageSize)
        layouts[id] = built
        // Keep at most the current chapter and its neighbours in memory.
        if layouts.count > 4 {
            let keep = Set([model.currentId, model.current?.nextChapter?.id, model.current?.previousChapter?.id].compactMap { $0 })
            layouts = layouts.filter { keep.contains($0.key) }
        }
        return built
    }

    private func pageController(_ id: String, page: Int) -> ReaderPageController? {
        guard let key, let layout = layout(for: id), layout.pageCount > 0 else { return nil }
        let clamped = max(0, min(page, layout.pageCount - 1))
        let title = model.details[id]?.title ?? ""
        return ReaderPageController(layout: layout, page: clamped, palette: key.palette, header: title,
                                    insets: contentInsets, showProgress: key.settings.showProgress)
    }

    private func ensurePager() -> UIPageViewController {
        let turn = key?.settings.turn ?? .slide
        if let pager, pagerTurn == turn { return pager }
        if let old = pager {
            old.willMove(toParent: nil); old.view.removeFromSuperview(); old.removeFromParent()
        }
        let created = UIPageViewController(transitionStyle: turn == .curl ? .pageCurl : .scroll,
                                           navigationOrientation: .horizontal,
                                           options: turn == .curl ? nil : [.interPageSpacing: 0])
        created.dataSource = self
        created.delegate = self
        created.isDoubleSided = false
        addChild(created)
        created.view.frame = view.bounds
        created.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(created.view)
        created.didMove(toParent: self)
        // Curl adds its own tap recognisers that turn pages on edge taps; ours own taps.
        for g in created.gestureRecognizers where g is UITapGestureRecognizer { g.isEnabled = false }
        pager = created
        pagerTurn = turn
        return created
    }

    private var visible: ReaderPageController? { pager?.viewControllers?.first as? ReaderPageController }

    private func relayoutKeepingPosition() {
        guard model.details[model.currentId] != nil else { return }
        let offset: Int
        if let v = visible { offset = v.layout.startOffset(ofPage: v.page) } else { offset = model.app.store.position(chapter: model.currentId)?.offset ?? 0 }
        let id = visible?.chapterId ?? model.currentId
        layouts = [:]
        show(chapter: id, offset: offset, animated: false)
    }

    private func show(chapter id: String, offset: Int, animated: Bool) {
        guard view.bounds.width > 0, let layout = layout(for: id) else { return }
        let page = offset == Int.max ? layout.pageCount - 1 : layout.page(containing: offset)
        guard let vc = pageController(id, page: page) else { return }
        ensurePager().setViewControllers([vc], direction: .forward, animated: animated)
        report(vc)
    }

    // MARK: Data source

    func pageViewController(_ pvc: UIPageViewController, viewControllerAfter vc: UIViewController) -> UIViewController? {
        guard let current = vc as? ReaderPageController else { return nil }
        if current.page + 1 < current.layout.pageCount { return pageController(current.chapterId, page: current.page + 1) }
        guard let next = model.details[current.chapterId]?.nextChapter?.id else { return nil }
        if model.details[next] == nil { Task { await model.load(next, record: false) }; return nil }
        return pageController(next, page: 0)
    }

    func pageViewController(_ pvc: UIPageViewController, viewControllerBefore vc: UIViewController) -> UIViewController? {
        guard let current = vc as? ReaderPageController else { return nil }
        if current.page > 0 { return pageController(current.chapterId, page: current.page - 1) }
        guard let prev = model.details[current.chapterId]?.previousChapter?.id else { return nil }
        if model.details[prev] == nil { Task { await model.load(prev, record: false) }; return nil }
        guard let layout = layout(for: prev) else { return nil }
        return pageController(prev, page: layout.pageCount - 1)
    }

    func pageViewController(_ pvc: UIPageViewController, didFinishAnimating finished: Bool,
                            previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
        guard completed, let v = visible else { return }
        report(v)
    }

    private func report(_ vc: ReaderPageController) {
        if vc.chapterId != model.currentId { model.crossed(into: vc.chapterId) }
        model.pageIndex = vc.page
        model.pageCount = vc.layout.pageCount
        // Exposed for UI tests, which assert real page turns rather than just taking pictures.
        probe.accessibilityLabel = "\(vc.chapterId) page \(vc.page + 1) of \(vc.layout.pageCount)"
        view.bringSubviewToFront(probe)
        let start = vc.layout.startOffset(ofPage: vc.page)
        let fraction = vc.layout.pageCount > 1 ? Double(vc.page) / Double(vc.layout.pageCount - 1) : 1
        model.reportPosition(chapter: vc.chapterId, offset: start, fraction: fraction)
        if vc.page == vc.layout.pageCount - 1 { model.reachedEnd(of: vc.chapterId) }
        if model.chromeVisible { model.chromeVisible = false }
    }

    // MARK: Taps

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        let x = g.location(in: view).x / max(view.bounds.width, 1)
        let tapToTurn = key?.settings.tapToTurn ?? true
        if model.chromeVisible { model.chromeVisible = false; return }
        if tapToTurn && x < 0.3 { turn(forward: false) }
        else if tapToTurn && x > 0.7 { turn(forward: true) }
        else { model.chromeVisible = true }
    }

    func turn(forward: Bool) {
        guard let pager, let current = visible else { return }
        let target = forward ? pageViewController(pager, viewControllerAfter: current) : pageViewController(pager, viewControllerBefore: current)
        guard let target = target as? ReaderPageController else {
            if forward, model.current?.nextChapter == nil { model.notice = "You're on the latest chapter." }
            return
        }
        pager.setViewControllers([target], direction: forward ? .forward : .reverse, animated: true) { [weak self] _ in
            self?.report(target)
        }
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
