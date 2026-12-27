import UIKit

/// One cover in the Library. Value type, so the grid can tell exactly which cells changed.
struct CoverGridItem: Hashable {
    /// The snapshot's identifier, unique across both shelves.
    let key: String
    /// The novel's or book's own id.
    let id: String
    var title: String
    /// The List layout's line under the title: a source, an author, progress.
    var detail: String?
    /// Read out with the cover: "42%", "Finished".
    var status: String?
    var cover: String?
    var blurred = false
    /// A count badge on the cover (unread chapters).
    var badge: Int?
    /// Downloaded for offline.
    var offline = false
    /// Reading progress, 0...1, drawn as a bar along the foot of the cover. Nil for unstarted.
    var progress: Double?
    /// Finished: a check mark on the cover instead of the bar.
    var finished = false
    var accessibilityId: String

    /// What VoiceOver and the UI tests read for the cover.
    func accessibilityLabel(selected: Bool?) -> String {
        [title, status, badge.flatMap { $0 > 0 ? "\($0) unread" : nil }, offline ? "downloaded" : nil,
         selected.map { $0 ? "selected" : "not selected" }].compactMap { $0 }.joined(separator: ", ")
    }
}

struct CoverGridSection: Hashable {
    var title: String
    var items: [CoverGridItem]
}

/// The Library's grid and list sections, sized the way Aidoku sizes its own: as many columns as
/// fit at an ideal cover width, so a wider screen (iPad, landscape) gets more of them.
enum CoverLayout {
    static let spacing: CGFloat = 12

    static func columns(width: CGFloat, density: AppModel.GridDensity, pad: Bool, custom: Int, large: Bool) -> Int {
        switch density {
        case .standard: return CoverRules.columns(width: width, ideal: 180, large: large)
        case .compact: return CoverRules.columns(width: width, ideal: pad ? 150 : 120, large: large)
        case .custom:
            // Chosen for the whole screen: beside another app, only as many as still make covers
            // worth looking at.
            return max(1, min(custom, max(2, Int(floor(width / 70)))))
        }
    }

    static func grid(_ environment: NSCollectionLayoutEnvironment, columns: Int, header: Bool) -> NSCollectionLayoutSection {
        let inset = ShelfMetrics.margin
        let width = floor((environment.container.effectiveContentSize.width - inset * 2 - spacing * CGFloat(columns - 1)) / CGFloat(columns))
        let height = (width * 1.5).rounded()
        let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .absolute(width), heightDimension: .absolute(height)))
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(height)),
                                                       repeatingSubitem: item, count: columns)
        group.interItemSpacing = .fixed(spacing)
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = spacing
        section.contentInsets = .init(top: 6, leading: inset, bottom: 18, trailing: inset)
        if header { section.boundarySupplementaryItems = [sectionHeader()] }
        return section
    }

    static func list(_ environment: NSCollectionLayoutEnvironment, header: Bool) -> NSCollectionLayoutSection {
        // The same for every row, and known ahead: rows that found their height only as they appeared
        // would move the grid under the finger. Not with the largest text, where a title takes one line or
        // three: each is as high as its own, or there is an empty band under most.
        let traits = environment.traitCollection
        let large = traits.preferredContentSizeCategory.isAccessibilityCategory
        let most = CoverRules.rowHeight(title: UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).lineHeight,
                                        detail: UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits).lineHeight,
                                        large: large)
        let height: NSCollectionLayoutDimension = large ? .estimated(most) : .absolute(most)
        let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: height)
        let group = NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [NSCollectionLayoutItem(layoutSize: size)])
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = 10
        section.contentInsets = .init(top: 6, leading: ShelfMetrics.margin, bottom: 18, trailing: ShelfMetrics.margin)
        if header { section.boundarySupplementaryItems = [sectionHeader()] }
        return section
    }

    /// A shelf's title (a series, an author) above its covers.
    private static func sectionHeader() -> NSCollectionLayoutBoundarySupplementaryItem {
        NSCollectionLayoutBoundarySupplementaryItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(36)),
                                                    elementKind: UICollectionView.elementKindSectionHeader, alignment: .top)
    }
}

/// The cover art: the image, the title's initials until it arrives, and a blur for covers
/// marked not safe for work. Shared by the grid and list cells.
final class CoverArtView: UIView {
    let imageView = UIImageView()
    private let placeholder = UILabel()
    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .regular))
    private var representedURL: String?
    private var imageTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .tertiarySystemFill
        clipsToBounds = true
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        placeholder.font = .systemFont(ofSize: 22, weight: .semibold)
        placeholder.textColor = .secondaryLabel
        placeholder.textAlignment = .center
        placeholder.adjustsFontSizeToFitWidth = true
        for v in [placeholder, imageView, blur] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            blur.topAnchor.constraint(equalTo: topAnchor),
            blur.bottomAnchor.constraint(equalTo: bottomAnchor),
            blur.leadingAnchor.constraint(equalTo: leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: trailingAnchor),
            placeholder.centerYAnchor.constraint(equalTo: centerYAnchor),
            placeholder.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            placeholder.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func reset() {
        imageTask?.cancel()
        imageTask = nil
        representedURL = nil
        imageView.image = nil
    }

    func show(_ item: CoverGridItem, api: APIClient) {
        placeholder.text = item.title.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined().uppercased()
        blur.isHidden = !item.blurred
        load(item.cover, api: api)
    }

    /// The memory cache is checked synchronously so covers already seen appear in the same
    /// frame as the cell; only misses load asynchronously, and reuse cancels them.
    private func load(_ url: String?, api: APIClient) {
        guard let url, !url.isEmpty else { reset(); return }
        if url == representedURL, imageView.image != nil { return }
        representedURL = url
        if let hit = CoverCache.shared.cached(url) { imageView.image = hit; return }
        imageView.image = nil
        imageTask?.cancel()
        imageTask = Task { [weak self] in
            let image = await CoverCache.shared.cover(for: url, api: api)
            guard let self, !Task.isCancelled, self.representedURL == url else { return }
            UIView.transition(with: self.imageView, duration: 0.25, options: .transitionCrossDissolve) { self.imageView.image = image }
        }
    }
}

/// A view whose own layer is a gradient, so it resizes with the view.
private final class GradientView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    var gradient: CAGradientLayer { layer as! CAGradientLayer }
}

/// The round check a cover shows while selecting, as Photos marks a selected photo.
private final class SelectionCheck: UIImageView {
    var selected = false { didSet { update() } }
    /// The empty ring: white over cover art, grey on the page.
    var ring: UIColor = .white { didSet { update() } }

    init() {
        super.init(frame: .zero)
        preferredSymbolConfiguration = .init(pointSize: 22, weight: .regular)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.3
        layer.shadowRadius = 2
        layer.shadowOffset = .zero
        update()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        update()
    }

    private func update() {
        image = selected
            ? UIImage(systemName: "checkmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(paletteColors: [.white, tintColor]))
            : UIImage(systemName: "circle", withConfiguration: UIImage.SymbolConfiguration(paletteColors: [ring]))
    }
}

/// The pointer over a cover: the cover lifts and the pointer becomes it, as apps do on the Home Screen.
private final class CoverPointer: NSObject, UIPointerInteractionDelegate {
    static let shared = CoverPointer()

    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        guard let view = interaction.view, view.window != nil else { return nil }
        return UIPointerStyle(effect: .lift(UITargetedPreview(view: view)))
    }
}

/// A cover in the grid, as Aidoku draws one: the art fills the cell, the title sits over its foot
/// on a dark gradient, the unread count is a badge in the corner, and reading progress is a bar
/// along the bottom edge.
final class CoverCell: UICollectionViewCell {
    private let art = CoverArtView()
    private let shade = GradientView()
    private let titleLabel = UILabel()
    private let badge = CountBadge()
    private let finishedMark = UIImageView()
    private let offlineMark = UIImageView()
    private let progressTrack = UIView()
    private let progressFill = UIView()
    private var fillWidth: NSLayoutConstraint?
    private let highlightView = UIView()
    private let dimView = UIView()
    private let check = SelectionCheck()
    private var item: CoverGridItem?
    private(set) var editing = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.clipsToBounds = true
        contentView.layer.cornerRadius = 5
        contentView.layer.cornerCurve = .continuous
        contentView.layer.borderWidth = 1
        updateBorder()
        // The border's colour is a CGColor, which does not follow light and dark by itself.
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: CoverCell, _: UITraitCollection) in cell.updateBorder() }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (cell: CoverCell, _: UITraitCollection) in cell.fitText() }

        shade.gradient.colors = [UIColor(white: 0, alpha: 0).cgColor, UIColor(white: 0, alpha: 0.7).cgColor]
        shade.isUserInteractionEnabled = false

        // Grows with the text size, as far as a word still fits over a cover.
        titleLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .medium), maximumPointSize: 28)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .white

        // Finished: a filled check on the cover, white ring so it reads on any art.
        finishedMark.image = UIImage(systemName: "checkmark.circle.fill",
                                     withConfiguration: UIImage.SymbolConfiguration(paletteColors: [.white, .systemGreen]))
        fitText()
        // On this device: small, as in Apple's lists, in the corner that is free of the others.
        offlineMark.image = UIImage(systemName: "arrow.down.circle.fill",
                                    withConfiguration: UIImage.SymbolConfiguration(paletteColors: [.white, UIColor(white: 0, alpha: 0.55)]))
        finishedMark.layer.shadowColor = UIColor.black.cgColor
        finishedMark.layer.shadowOpacity = 0.3
        finishedMark.layer.shadowRadius = 2
        finishedMark.layer.shadowOffset = .zero

        progressTrack.backgroundColor = UIColor.white.withAlphaComponent(0.25)
        progressFill.backgroundColor = .tintColor
        progressTrack.addSubview(progressFill)

        // Touch down darkens the cover; selecting dims the covers not chosen.
        highlightView.backgroundColor = UIColor(white: 0, alpha: 0.4)
        highlightView.alpha = 0
        dimView.backgroundColor = UIColor(white: 0, alpha: 0.5)
        dimView.alpha = 0
        check.isHidden = true

        for v in [art, shade, titleLabel, progressTrack, progressFill, badge, offlineMark, finishedMark, highlightView, dimView, check] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        for v in [art, shade, titleLabel, progressTrack, badge, offlineMark, finishedMark, highlightView, dimView, check] as [UIView] {
            contentView.addSubview(v)
        }
        func fill(_ v: UIView) -> [NSLayoutConstraint] {
            [v.topAnchor.constraint(equalTo: contentView.topAnchor), v.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
             v.leadingAnchor.constraint(equalTo: contentView.leadingAnchor), v.trailingAnchor.constraint(equalTo: contentView.trailingAnchor)]
        }
        NSLayoutConstraint.activate(fill(art) + fill(shade) + fill(highlightView) + fill(dimView) + [
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8),
            titleLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -9),
            progressTrack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            progressTrack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            progressTrack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            progressTrack.heightAnchor.constraint(equalToConstant: 3),
            progressFill.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            progressFill.topAnchor.constraint(equalTo: progressTrack.topAnchor),
            progressFill.bottomAnchor.constraint(equalTo: progressTrack.bottomAnchor),
            badge.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 5),
            badge.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -5),
            offlineMark.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 5),
            offlineMark.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 5),
            finishedMark.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 5),
            finishedMark.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -5),
            check.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8),
            check.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),
        ])
        isAccessibilityElement = true
        contentView.addInteraction(UIPointerInteraction(delegate: CoverPointer.shared))
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateBorder() {
        contentView.layer.borderColor = UIColor.quaternarySystemFill.resolvedColor(with: traitCollection).cgColor
    }

    private func fitText() {
        let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        titleLabel.numberOfLines = CoverRules.titleLines(large: large)
        shade.gradient.locations = large ? [0.25, 1] : [0.55, 1]
        finishedMark.preferredSymbolConfiguration = .init(pointSize: CountBadge.scaled(20, in: traitCollection), weight: .semibold)
        offlineMark.preferredSymbolConfiguration = .init(pointSize: CountBadge.scaled(17, in: traitCollection), weight: .medium)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        art.reset()
        highlightView.alpha = 0
    }

    func configure(_ item: CoverGridItem, api: APIClient, titleColor: UIColor?) {
        self.item = item
        titleLabel.text = item.title
        titleLabel.textColor = titleColor ?? .white
        art.show(item, api: api)
        badge.count = item.badge
        offlineMark.isHidden = !item.offline
        finishedMark.isHidden = !item.finished
        progressTrack.isHidden = item.finished || item.progress == nil
        // A width constraint, so the fill sizes with the cover whenever that is laid out.
        fillWidth?.isActive = false
        fillWidth = progressFill.widthAnchor.constraint(equalTo: progressTrack.widthAnchor,
                                                         multiplier: max(0.03, min(1, item.progress ?? 0)))
        fillWidth?.isActive = true
        accessibilityIdentifier = item.accessibilityId
        updateAccessibility()
    }

    /// The cover the detail page zooms out of.
    var zoomSource: UIView { contentView }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue, !editing else { return }
            if isHighlighted { highlightView.alpha = 1 } else { UIView.animate(withDuration: 0.3) { self.highlightView.alpha = 0 } }
        }
    }

    override var isSelected: Bool {
        didSet { if isSelected != oldValue { updateSelection(animated: true) } }
    }

    func setEditing(_ editing: Bool, animated: Bool) {
        guard editing != self.editing else { return }
        self.editing = editing
        highlightView.alpha = 0
        updateSelection(animated: animated)
    }

    private func updateSelection(animated: Bool) {
        check.selected = isSelected
        if editing { check.isHidden = false }
        let changes = {
            self.dimView.alpha = self.editing && !self.isSelected ? 1 : 0
            self.check.alpha = self.editing ? 1 : 0
            // The finished mark and badge give way to the check, as in Photos.
            self.badge.alpha = self.editing ? 0 : 1
            self.finishedMark.alpha = self.editing ? 0 : 1
        }
        if animated {
            UIView.animate(withDuration: 0.2, animations: changes) { _ in self.check.isHidden = !self.editing }
        } else {
            changes()
            check.isHidden = !editing
        }
        updateAccessibility()
    }

    private func updateAccessibility() {
        guard let item else { return }
        accessibilityLabel = item.accessibilityLabel(selected: editing ? isSelected : nil)
        accessibilityTraits = editing && isSelected ? [.button, .selected] : .button
    }
}

/// A row in the List layout: the cover small, then the title and a line under it, as Aidoku's list.
final class CoverListCell: UICollectionViewCell {
    let art = CoverArtView()
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let badge = CountBadge()
    private let finishedMark = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))
    private let offlineMark = UIImageView(image: UIImage(systemName: "arrow.down.circle.fill"))
    private let detailRow = UIStackView()
    private let check = SelectionCheck()
    private var artLeading: NSLayoutConstraint?
    private var item: CoverGridItem?
    private(set) var editing = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        art.layer.cornerRadius = 5
        art.layer.cornerCurve = .continuous
        art.layer.borderWidth = 1
        updateBorder()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: CoverListCell, _: UITraitCollection) in cell.updateBorder() }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (cell: CoverListCell, _: UITraitCollection) in cell.fitText() }

        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.adjustsFontForContentSizeCategory = true
        detailLabel.font = .preferredFont(forTextStyle: .subheadline)
        detailLabel.adjustsFontForContentSizeCategory = true
        offlineMark.preferredSymbolConfiguration = .init(textStyle: .footnote)
        detailLabel.textColor = .secondaryLabel
        finishedMark.tintColor = .systemGreen
        fitText()
        check.isHidden = true
        // The check sits on the page here, not on art.
        check.layer.shadowOpacity = 0
        check.ring = .tertiaryLabel

        // Before the detail, as in Apple's lists.
        offlineMark.tintColor = .secondaryLabel
        offlineMark.setContentHuggingPriority(.required, for: .horizontal)
        offlineMark.setContentCompressionResistancePriority(.required, for: .horizontal)
        detailRow.addArrangedSubview(offlineMark)
        detailRow.addArrangedSubview(detailLabel)
        detailRow.alignment = .firstBaseline
        detailRow.spacing = 4
        let text = UIStackView(arrangedSubviews: [titleLabel, detailRow])
        text.axis = .vertical
        text.spacing = CoverRules.textGap
        let trailing = UIStackView(arrangedSubviews: [badge, finishedMark])
        trailing.axis = .horizontal
        for v in [art, text, trailing, check] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(v)
        }
        artLeading = art.leadingAnchor.constraint(equalTo: contentView.leadingAnchor)
        // Where a row finds its own height (the largest text): no higher than its text or cover needs. With
        // only least heights it kept the layout's estimate, an empty band around most.
        let snug = contentView.heightAnchor.constraint(equalToConstant: CoverRules.coverHeight)
        snug.priority = .defaultLow
        NSLayoutConstraint.activate([
            snug,
            check.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            check.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            artLeading!,
            art.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            art.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor),
            art.heightAnchor.constraint(equalToConstant: CoverRules.coverHeight),
            art.widthAnchor.constraint(equalTo: art.heightAnchor, multiplier: 2.0 / 3.0),
            text.leadingAnchor.constraint(equalTo: art.trailingAnchor, constant: 12),
            text.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            text.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor, constant: CoverRules.rowInset),
            text.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -10),
            trailing.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            trailing.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
        isAccessibilityElement = true
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateBorder() {
        art.layer.borderColor = UIColor.quaternarySystemFill.resolvedColor(with: traitCollection).cgColor
    }

    private func fitText() {
        let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        titleLabel.numberOfLines = CoverRules.titleLines(large: large)
        detailLabel.numberOfLines = CoverRules.detailLines(large: large)
        detailLabel.text = CoverRules.detail(item?.detail, large: large)
        finishedMark.preferredSymbolConfiguration = .init(pointSize: CountBadge.scaled(18, in: traitCollection), weight: .semibold)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        art.reset()
    }

    func configure(_ item: CoverGridItem, api: APIClient, titleColor: UIColor?) {
        self.item = item
        titleLabel.text = item.title
        titleLabel.textColor = titleColor ?? .label
        detailLabel.text = CoverRules.detail(item.detail, large: traitCollection.preferredContentSizeCategory.isAccessibilityCategory)
        offlineMark.isHidden = !item.offline
        detailLabel.isHidden = (item.detail ?? "").isEmpty
        detailRow.isHidden = detailLabel.isHidden && !item.offline
        art.show(item, api: api)
        badge.count = item.badge
        finishedMark.isHidden = !item.finished
        accessibilityIdentifier = item.accessibilityId
        updateAccessibility()
    }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue, !editing else { return }
            let color: UIColor? = isHighlighted ? .systemFill : nil
            if isHighlighted { contentView.backgroundColor = color } else { UIView.animate(withDuration: 0.3) { self.contentView.backgroundColor = color } }
        }
    }

    override var isSelected: Bool {
        didSet { if isSelected != oldValue { check.selected = isSelected; updateAccessibility() } }
    }

    func setEditing(_ editing: Bool, animated: Bool) {
        guard editing != self.editing else { return }
        self.editing = editing
        contentView.backgroundColor = nil
        check.selected = isSelected
        check.isHidden = false
        // The cover moves aside for the check, as rows do in Mail and Files.
        artLeading?.constant = editing ? 34 : 0
        let changes = {
            self.check.alpha = editing ? 1 : 0
            self.contentView.layoutIfNeeded()
        }
        if animated {
            // Beside the check a title may need another line.
            invalidateIntrinsicContentSize()
            UIView.animate(withDuration: 0.25, animations: changes) { _ in self.check.isHidden = !self.editing }
        } else {
            changes()
            check.isHidden = !editing
        }
        updateAccessibility()
    }

    private func updateAccessibility() {
        guard let item else { return }
        accessibilityLabel = item.accessibilityLabel(selected: editing ? isSelected : nil)
        accessibilityTraits = editing && isSelected ? [.button, .selected] : .button
    }
}

/// A shelf's title (a series or an author) over its covers.
final class ShelfTitleView: UICollectionReusableView {
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = .preferredFont(forTextStyle: .headline)
        label.adjustsFontForContentSizeCategory = true
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ title: String) {
        label.text = title
        isAccessibilityElement = true
        accessibilityLabel = title
        accessibilityTraits = .header
        accessibilityIdentifier = "books.group.\(title)"
    }
}

/// The unread count, in a pill that grows with the text size.
final class CountBadge: UILabel {
    var count: Int? {
        didSet {
            text = CoverRules.badge(count)
            isHidden = text == nil
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .monospacedDigitSystemFont(ofSize: 12, weight: .bold), maximumPointSize: Self.largest)
        adjustsFontForContentSizeCategory = true
        textColor = .white
        backgroundColor = .tintColor
        layer.cornerCurve = .continuous
        clipsToBounds = true
        textAlignment = .center
        for axis in [NSLayoutConstraint.Axis.horizontal, .vertical] {
            setContentHuggingPriority(.required, for: axis)
            setContentCompressionResistancePriority(.required, for: axis)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private static let largest: CGFloat = 24

    /// What stands beside a badge (the finished mark), grown as much as one.
    static func scaled(_ size: CGFloat, in traits: UITraitCollection) -> CGFloat {
        min(UIFontMetrics(forTextStyle: .caption1).scaledValue(for: size, compatibleWith: traits), size * largest / 12)
    }

    override var intrinsicContentSize: CGSize { CoverRules.badgeSize(text: super.intrinsicContentSize) }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }
}
