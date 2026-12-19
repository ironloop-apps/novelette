import SwiftUI
import UIKit

/// One cover in a grid. Value type, so the grid can tell exactly which cells changed.
struct CoverGridItem: Hashable {
    let id: String
    var title: String
    /// Under the title, Books-style: "42%", "Finished", "3 unread", an author.
    var status: String?
    var cover: String?
    var blurred = false
    /// A count badge on the cover (unread chapters), as Apple apps badge counts.
    var badge: Int?
    /// Downloaded for offline: a small symbol after the status.
    var offline = false
    /// Reading progress, 0...1, drawn as a bar along the foot of the cover. Nil for unstarted.
    var progress: Double?
    /// Finished: a check mark on the cover instead of the bar.
    var finished = false
    var selecting = false
    var selected = false
    var accessibilityId: String
}

struct CoverGridSection: Hashable {
    var title: String
    var items: [CoverGridItem]
}

/// A cover grid the way Apple's apps build them: a UICollectionView with a diffable data
/// source, reused cells, and covers drawn from an in-memory cache synchronously when present.
/// SwiftUI owns the screen around it; this owns only the scrolling grid.
struct CoverGrid: UIViewRepresentable {
    var sections: [CoverGridSection]
    var columns: Int
    var api: APIClient
    var onTap: (String) -> Void
    var menu: (String) -> UIMenu?
    var onRefresh: () async -> Void
    var titleColor: UIColor?
    /// While selecting: a sideways drag across covers selects (or deselects) them, as in Photos.
    var onSetSelected: ((String, Bool) -> Void)? = nil
    /// A row above the covers that scrolls with them (the Library's shelf picker), as Aidoku
    /// and Apple's apps put such controls in the list rather than pinned over it.
    var header: AnyView? = nil
    /// The grid on show: the navigation bar's large title and search collapse as it scrolls.
    var isTop = true

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UICollectionView {
        let view = UICollectionView(frame: .zero, collectionViewLayout: Coordinator.layout(columns: columns, header: header != nil))
        view.backgroundColor = .clear
        view.alwaysBounceVertical = true
        // Dragging the grid puts the keyboard away, as it does in Apple's lists.
        view.keyboardDismissMode = .onDrag
        view.delegate = context.coordinator
        view.prefetchDataSource = context.coordinator
        let refresh = UIRefreshControl()
        refresh.addTarget(context.coordinator, action: #selector(Coordinator.refresh(_:)), for: .valueChanged)
        view.refreshControl = refresh
        context.coordinator.attach(view)
        let sweep = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.swept(_:)))
        sweep.delegate = context.coordinator
        view.addGestureRecognizer(sweep)
        // Scrolling waits only as long as it takes to see the drag isn't sideways over a cover.
        view.panGestureRecognizer.require(toFail: sweep)
        context.coordinator.apply(sections, animated: false)
        return view
    }

    func updateUIView(_ view: UICollectionView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        if coordinator.columns != columns {
            coordinator.columns = columns
            view.setCollectionViewLayout(Coordinator.layout(columns: columns, header: header != nil), animated: false)
        }
        coordinator.apply(sections, animated: false)
        coordinator.refreshHeader(in: view)
        if isTop { coordinator.claimTop(view) }
    }

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching, UIGestureRecognizerDelegate {
        var parent: CoverGrid
        var columns: Int
        private var dataSource: UICollectionViewDiffableDataSource<String, String>?
        private var items: [String: CoverGridItem] = [:]
        private var lastSections: [CoverGridSection] = []

        /// Tells the navigation controller this grid is the screen's scroll view, so the large
        /// title and the search field collapse with it as UIKit does for its own lists.
        func claimTop(_ view: UICollectionView) {
            DispatchQueue.main.async { [weak view] in
                guard let view, let page = Self.page(of: view), page.contentScrollView(for: .top) !== view else { return }
                page.setContentScrollView(view, for: .top)
            }
        }

        /// The view controller a navigation controller holds for the screen this view is in.
        private static func page(of view: UIView) -> UIViewController? {
            var responder: UIResponder? = view
            while let next = responder?.next {
                if let vc = next as? UIViewController {
                    var page = vc
                    while let parent = page.parent, !(parent is UINavigationController) { page = parent }
                    return page.parent is UINavigationController ? page : nil
                }
                responder = next
            }
            return nil
        }

        static let topKind = "grid.top"

        /// The header row is SwiftUI; it is set again on each update so it shows current state.
        func refreshHeader(in view: UICollectionView) {
            for case let cell as UICollectionViewCell in view.visibleSupplementaryViews(ofKind: Self.topKind) {
                configureHeader(cell)
            }
        }

        private func configureHeader(_ cell: UICollectionViewCell) {
            guard let header = parent.header else { return }
            cell.contentConfiguration = UIHostingConfiguration { header }.margins(.all, 0)
        }

        init(_ parent: CoverGrid) {
            self.parent = parent
            columns = parent.columns
        }

        static func layout(columns: Int, header: Bool) -> UICollectionViewLayout {
            let configuration = UICollectionViewCompositionalLayoutConfiguration()
            if header {
                configuration.boundarySupplementaryItems = [NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(44)),
                    elementKind: topKind, alignment: .top)]
            }
            return UICollectionViewCompositionalLayout(sectionProvider: { _, environment in
                let spacing: CGFloat = 14
                let inset = ShelfMetrics.margin
                let width = (environment.container.effectiveContentSize.width - inset * 2 - spacing * CGFloat(columns - 1)) / CGFloat(columns)
                // Cover at 2:3 plus two lines of title and a status line.
                let height = width * 1.5 + 64
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .absolute(width), heightDimension: .absolute(height)))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(height)),
                                                               repeatingSubitem: item, count: columns)
                group.interItemSpacing = .fixed(spacing)
                let section = NSCollectionLayoutSection(group: group)
                section.interGroupSpacing = 18
                section.contentInsets = .init(top: 10, leading: inset, bottom: 24, trailing: inset)
                let header = NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(36)),
                    elementKind: UICollectionView.elementKindSectionHeader, alignment: .top)
                section.boundarySupplementaryItems = [header]
                return section
            }, configuration: configuration)
        }

        func attach(_ view: UICollectionView) {
            let cell = UICollectionView.CellRegistration<CoverCell, String> { [weak self] cell, _, id in
                guard let self, let item = self.items[id] else { return }
                cell.configure(item, api: self.parent.api, titleColor: self.parent.titleColor)
            }
            let header = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(elementKind: UICollectionView.elementKindSectionHeader) { [weak self] view, _, index in
                guard let self else { return }
                let title = self.lastSections.indices.contains(index.section) ? self.lastSections[index.section].title : ""
                var content = UIListContentConfiguration.groupedHeader()
                content.text = title
                content.textProperties.font = .preferredFont(forTextStyle: .headline)
                content.textProperties.color = .label
                view.contentConfiguration = content
                view.isHidden = title.isEmpty
                view.accessibilityIdentifier = title.isEmpty ? nil : "books.group.\(title)"
            }
            let source = UICollectionViewDiffableDataSource<String, String>(collectionView: view) { collectionView, indexPath, id in
                collectionView.dequeueConfiguredReusableCell(using: cell, for: indexPath, item: id)
            }
            let top = UICollectionView.SupplementaryRegistration<UICollectionViewCell>(elementKind: Self.topKind) { [weak self] cell, _, _ in
                self?.configureHeader(cell)
            }
            source.supplementaryViewProvider = { collectionView, kind, indexPath in
                kind == Self.topKind
                    ? collectionView.dequeueConfiguredReusableSupplementary(using: top, for: indexPath)
                    : collectionView.dequeueConfiguredReusableSupplementary(using: header, for: indexPath)
            }
            dataSource = source
        }

        /// Applies only what changed: new order as a snapshot, changed contents as reconfigures.
        func apply(_ sections: [CoverGridSection], animated: Bool) {
            guard let dataSource, sections != lastSections else { return }
            let started = CFAbsoluteTimeGetCurrent()
            var changed: [String] = []
            var next: [String: CoverGridItem] = [:]
            for section in sections {
                for item in section.items {
                    if let old = items[item.id], old != item { changed.append(item.id) }
                    next[item.id] = item
                }
            }
            items = next
            let structureChanged = sections.map { [$0.title] + $0.items.map(\.id) } != lastSections.map { [$0.title] + $0.items.map(\.id) }
            lastSections = sections
            var snapshot = dataSource.snapshot()
            if structureChanged {
                snapshot = NSDiffableDataSourceSnapshot<String, String>()
                for (index, section) in sections.enumerated() {
                    let key = "\(index)|\(section.title)"
                    snapshot.appendSections([key])
                    snapshot.appendItems(section.items.map(\.id), toSection: key)
                }
            }
            let existing = Set(snapshot.itemIdentifiers)
            let toReconfigure = changed.filter(existing.contains)
            if !toReconfigure.isEmpty { snapshot.reconfigureItems(toReconfigure) }
            if structureChanged || !toReconfigure.isEmpty {
                dataSource.apply(snapshot, animatingDifferences: animated)
            }
            PerfProbe.shared.record("grid.apply", CFAbsoluteTimeGetCurrent() - started)
        }

        @objc func refresh(_ control: UIRefreshControl) {
            Task {
                await parent.onRefresh()
                control.endRefreshing()
            }
        }

        // MARK: Drag to select

        /// Where the drag started in `order`, whether it selects or deselects, and how each
        /// cover it has passed over was before, so leaving the range puts them back.
        private var sweep: (start: Int, selects: Bool, before: [String: Bool])?
        private var order: [String] = []
        private var position: [String: Int] = [:]
        private var point: CGPoint = .zero
        private weak var sweepView: UICollectionView?
        private var autoScroll: CADisplayLink?

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer, let view = pan.view as? UICollectionView,
                  parent.onSetSelected != nil else { return false }
            let v = pan.velocity(in: view)
            guard abs(v.x) > abs(v.y) else { return false }
            return view.indexPathForItem(at: pan.location(in: view)) != nil
        }

        @objc func swept(_ pan: UIPanGestureRecognizer) {
            guard let view = pan.view as? UICollectionView else { return }
            point = pan.location(in: view)
            switch pan.state {
            case .began:
                guard let path = view.indexPathForItem(at: point), let id = dataSource?.itemIdentifier(for: path) else { return }
                order = dataSource?.snapshot().itemIdentifiers ?? []
                position = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
                guard let start = position[id] else { return }
                sweep = (start, !(items[id]?.selected ?? false), [:])
                extendSweep(in: view)
                sweepView = view
                autoScroll?.invalidate()
                let link = CADisplayLink(target: self, selector: #selector(autoScrollTick))
                link.add(to: .main, forMode: .common)
                autoScroll = link
            case .changed:
                extendSweep(in: view)
            default:
                sweep = nil; order = []; position = [:]
                autoScroll?.invalidate(); autoScroll = nil
            }
        }

        /// Everything from the first cover to the one under the finger takes the drag's state.
        private func extendSweep(in view: UICollectionView) {
            guard var s = sweep, let set = parent.onSetSelected,
                  let path = view.indexPathForItem(at: point), let id = dataSource?.itemIdentifier(for: path),
                  let current = position[id] else { return }
            let range = min(s.start, current)...max(s.start, current)
            for (other, was) in s.before where !range.contains(position[other] ?? -1) {
                if was != s.selects { set(other, was) }
                s.before[other] = nil
            }
            for i in range where s.before[order[i]] == nil {
                let was = items[order[i]]?.selected ?? false
                s.before[order[i]] = was
                if was != s.selects { set(order[i], s.selects) }
            }
            sweep = s
        }

        /// Holding near the top or bottom edge scrolls on, faster the closer the finger is.
        @objc private func autoScrollTick() {
            guard let view = sweepView, sweep != nil else { return }
            let inset = view.adjustedContentInset, edge: CGFloat = 70
            let y = point.y - view.contentOffset.y
            var dy: CGFloat = 0
            if y < inset.top + edge { dy = -(inset.top + edge - y) / 4 }
            else if y > view.bounds.height - inset.bottom - edge { dy = (y - (view.bounds.height - inset.bottom - edge)) / 4 }
            dy = max(-24, min(24, dy))
            guard dy != 0 else { return }
            let lowest = -inset.top, highest = max(lowest, view.contentSize.height + inset.bottom - view.bounds.height)
            let next = min(max(view.contentOffset.y + dy, lowest), highest)
            guard next != view.contentOffset.y else { return }
            point.y += next - view.contentOffset.y
            view.contentOffset.y = next
            extendSweep(in: view)
        }

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            collectionView.deselectItem(at: indexPath, animated: false)
            if let id = dataSource?.itemIdentifier(for: indexPath) { parent.onTap(id) }
        }

        func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
            guard indexPaths.count == 1, let id = dataSource?.itemIdentifier(for: indexPaths[0]),
                  let item = items[id], !item.selecting, let menu = parent.menu(id) else { return nil }
            return UIContextMenuConfiguration(identifier: id as NSString, previewProvider: nil) { _ in menu }
        }

        /// Warm the cover cache for rows about to scroll in, as Photos and Books do.
        func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
            let api = parent.api
            for indexPath in indexPaths {
                guard let id = dataSource?.itemIdentifier(for: indexPath), let url = items[id]?.cover,
                      CoverCache.shared.cached(url) == nil else { continue }
                Task { _ = await CoverCache.shared.cover(for: url, api: api) }
            }
        }
    }
}

/// A cover with its title and a status line underneath, like Apple Books.
final class CoverCell: UICollectionViewCell {
    private let coverFrame = UIView()
    private let imageView = UIImageView()
    private let placeholder = UILabel()
    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .regular))
    private let badge = PaddedLabel()
    private let check = UIImageView()
    private let finishedMark = UIImageView()
    private let progressTrack = UIView()
    private let progressFill = UIView()
    private var fillWidth: NSLayoutConstraint?
    private let titleLabel = UILabel()
    private let statusLabel = UILabel()
    private var representedURL: String?
    private var imageTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        coverFrame.layer.cornerRadius = 6
        coverFrame.layer.cornerCurve = .continuous
        coverFrame.clipsToBounds = true
        coverFrame.backgroundColor = .tertiarySystemFill

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        placeholder.font = .systemFont(ofSize: 22, weight: .semibold)
        placeholder.textColor = .secondaryLabel
        placeholder.textAlignment = .center
        placeholder.adjustsFontSizeToFitWidth = true

        badge.font = .monospacedDigitSystemFont(ofSize: 11, weight: .bold)
        badge.textColor = .white
        badge.backgroundColor = .tintColor
        badge.layer.cornerRadius = 9
        badge.clipsToBounds = true
        badge.textAlignment = .center

        check.preferredSymbolConfiguration = .init(pointSize: 22, weight: .regular)

        // Finished: a filled check on the cover, white ring so it reads on any art.
        finishedMark.image = UIImage(systemName: "checkmark.circle.fill",
                                     withConfiguration: UIImage.SymbolConfiguration(paletteColors: [.white, .systemGreen]))
        finishedMark.preferredSymbolConfiguration = .init(pointSize: 20, weight: .semibold)
        finishedMark.layer.shadowColor = UIColor.black.cgColor
        finishedMark.layer.shadowOpacity = 0.3
        finishedMark.layer.shadowRadius = 2
        finishedMark.layer.shadowOffset = .zero
        // In progress: a bar along the foot of the cover, heavy enough to read over art.
        progressTrack.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        progressFill.backgroundColor = .tintColor
        progressTrack.addSubview(progressFill)
        progressFill.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            progressFill.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            progressFill.topAnchor.constraint(equalTo: progressTrack.topAnchor),
            progressFill.bottomAnchor.constraint(equalTo: progressTrack.bottomAnchor),
        ])

        titleLabel.font = .preferredFont(forTextStyle: .footnote)
        titleLabel.numberOfLines = 2
        statusLabel.font = .preferredFont(forTextStyle: .caption2)
        statusLabel.textColor = .secondaryLabel

        let shadow = UIView()
        shadow.layer.shadowColor = UIColor.black.cgColor
        shadow.layer.shadowOpacity = 0.15
        shadow.layer.shadowRadius = 3
        shadow.layer.shadowOffset = CGSize(width: 0, height: 2)

        for v in [shadow, coverFrame, imageView, placeholder, blur, progressTrack, badge, check, finishedMark, titleLabel, statusLabel] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        contentView.addSubview(shadow)
        shadow.addSubview(coverFrame)
        coverFrame.addSubview(placeholder)
        coverFrame.addSubview(imageView)
        coverFrame.addSubview(blur)
        coverFrame.addSubview(progressTrack)
        contentView.addSubview(badge)
        contentView.addSubview(check)
        contentView.addSubview(finishedMark)
        contentView.addSubview(titleLabel)
        contentView.addSubview(statusLabel)

        NSLayoutConstraint.activate([
            shadow.topAnchor.constraint(equalTo: contentView.topAnchor),
            shadow.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            shadow.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            shadow.heightAnchor.constraint(equalTo: shadow.widthAnchor, multiplier: 1.5),
            coverFrame.topAnchor.constraint(equalTo: shadow.topAnchor),
            coverFrame.bottomAnchor.constraint(equalTo: shadow.bottomAnchor),
            coverFrame.leadingAnchor.constraint(equalTo: shadow.leadingAnchor),
            coverFrame.trailingAnchor.constraint(equalTo: shadow.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: coverFrame.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: coverFrame.bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: coverFrame.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: coverFrame.trailingAnchor),
            blur.topAnchor.constraint(equalTo: coverFrame.topAnchor),
            blur.bottomAnchor.constraint(equalTo: coverFrame.bottomAnchor),
            blur.leadingAnchor.constraint(equalTo: coverFrame.leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: coverFrame.trailingAnchor),
            placeholder.centerYAnchor.constraint(equalTo: coverFrame.centerYAnchor),
            placeholder.leadingAnchor.constraint(equalTo: coverFrame.leadingAnchor, constant: 8),
            placeholder.trailingAnchor.constraint(equalTo: coverFrame.trailingAnchor, constant: -8),
            badge.topAnchor.constraint(equalTo: coverFrame.topAnchor, constant: 5),
            badge.trailingAnchor.constraint(equalTo: coverFrame.trailingAnchor, constant: -5),
            badge.heightAnchor.constraint(equalToConstant: 18),
            badge.widthAnchor.constraint(greaterThanOrEqualToConstant: 18),
            progressTrack.leadingAnchor.constraint(equalTo: coverFrame.leadingAnchor),
            progressTrack.trailingAnchor.constraint(equalTo: coverFrame.trailingAnchor),
            progressTrack.bottomAnchor.constraint(equalTo: coverFrame.bottomAnchor),
            progressTrack.heightAnchor.constraint(equalToConstant: 4),
            finishedMark.topAnchor.constraint(equalTo: coverFrame.topAnchor, constant: 5),
            finishedMark.trailingAnchor.constraint(equalTo: coverFrame.trailingAnchor, constant: -5),
            check.bottomAnchor.constraint(equalTo: coverFrame.bottomAnchor, constant: -6),
            check.trailingAnchor.constraint(equalTo: coverFrame.trailingAnchor, constant: -6),
            titleLabel.topAnchor.constraint(equalTo: shadow.bottomAnchor, constant: 6),
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            statusLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            statusLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            statusLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageTask?.cancel()
        imageTask = nil
        representedURL = nil
        imageView.image = nil
    }

    func configure(_ item: CoverGridItem, api: APIClient, titleColor: UIColor?) {
        titleLabel.text = item.title
        titleLabel.textColor = titleColor ?? .label
        let status = [item.status].compactMap { $0 }.joined()
        if item.offline {
            let text = NSMutableAttributedString(string: status.isEmpty ? "" : status + "  ")
            let icon = NSTextAttachment(image: UIImage(systemName: "arrow.down.circle.fill")!.withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal))
            text.append(NSAttributedString(attachment: icon))
            statusLabel.attributedText = text
        } else {
            statusLabel.attributedText = nil
            statusLabel.text = status
        }
        placeholder.text = item.title.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined().uppercased()
        blur.isHidden = !item.blurred
        if let count = item.badge, count > 0 {
            badge.isHidden = false
            badge.text = count > 99 ? "99+" : "\(count)"
        } else {
            badge.isHidden = true
        }
        finishedMark.isHidden = !item.finished || item.selecting
        progressTrack.isHidden = item.finished || item.progress == nil
        // A width constraint, so the fill sizes with the cover whenever that is laid out.
        fillWidth?.isActive = false
        fillWidth = progressFill.widthAnchor.constraint(equalTo: progressTrack.widthAnchor,
                                                         multiplier: max(0.03, min(1, item.progress ?? 0)))
        fillWidth?.isActive = true
        check.isHidden = !item.selecting
        check.image = UIImage(systemName: item.selected ? "checkmark.circle.fill" : "circle")
        check.tintColor = item.selected ? .tintColor : .white
        coverFrame.alpha = item.selecting && !item.selected ? 0.75 : 1
        accessibilityIdentifier = item.accessibilityId
        accessibilityLabel = [item.title, item.status, item.badge.map { "\($0) unread" }, item.offline ? "downloaded" : nil,
                              item.selecting ? (item.selected ? "selected" : "not selected") : nil].compactMap { $0 }.joined(separator: ", ")
        accessibilityTraits = item.selected ? [.button, .selected] : .button
        loadCover(item.cover, api: api)
    }

    /// The memory cache is checked synchronously so covers already seen appear in the same
    /// frame as the cell; only misses load asynchronously, and reuse cancels them.
    private func loadCover(_ url: String?, api: APIClient) {
        guard let url, !url.isEmpty else { imageView.image = nil; representedURL = nil; return }
        if url == representedURL, imageView.image != nil { return }
        representedURL = url
        if let hit = CoverCache.shared.cached(url) { imageView.image = hit; return }
        imageView.image = nil
        imageTask?.cancel()
        imageTask = Task { [weak self] in
            let image = await CoverCache.shared.cover(for: url, api: api)
            guard let self, !Task.isCancelled, self.representedURL == url else { return }
            UIView.transition(with: self.imageView, duration: 0.2, options: .transitionCrossDissolve) { self.imageView.image = image }
        }
    }
}

final class PaddedLabel: UILabel {
    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + 10, height: size.height)
    }
}
