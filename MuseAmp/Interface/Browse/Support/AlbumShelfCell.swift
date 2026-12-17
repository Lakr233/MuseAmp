//
//  AlbumShelfCell.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import SnapKit
import UIKit

/// One album in a shelf: its cover, title and one line under it.
nonisolated struct AlbumShelfItem: Hashable, Sendable, Identifiable {
    var id: String {
        album.id
    }

    let album: ResolvedArtistAlbum
    /// The year for an artist's own albums, the album artist for albums it
    /// appears on.
    let detail: String
    let artworkURL: URL?
}

/// A row of album covers that scrolls sideways, as the Music app shows an
/// artist's albums. The covers keep their size at every text size; only the
/// two lines under them grow, so the row height follows Dynamic Type.
@MainActor
final class AlbumShelfCell: TableBaseCell {
    private nonisolated enum Layout {
        static let compactCoverSide: CGFloat = 150
        static let regularCoverSide: CGFloat = 172
        static let accessibilityCoverSide: CGFloat = 200
        static let itemSpacing: CGFloat = 14
        static let coverToTitle: CGFloat = 8
        static let titleToDetail: CGFloat = 2
        static let verticalInset: CGFloat = 4
    }

    var onSelect: (ResolvedArtistAlbum) -> Void = { _ in }
    /// A cover's long-press menu, from the page's menu host.
    var contextMenuProvider: ((ResolvedArtistAlbum) -> UIContextMenuConfiguration?)?
    /// Gives a cover the same menu as VoiceOver actions, from the page's
    /// menu host. Set it before `configure(items:)`.
    var accessibilityActionsProvider: ((UIView, ResolvedArtistAlbum) -> Void)?
    /// A cover's drag items, from the page's menu host; the session when
    /// the cover is added to a drag under way.
    var dragItemsProvider: ((ResolvedArtistAlbum, UIDragSession?) -> [UIDragItem])?
    /// Dragging the shelf or opening a cover's menu holds the page's
    /// updates, as touching the page itself does (UI 8, rule 3).
    var onHoldChange: (AlbumPageModel.HoldReason, Bool) -> Void = { _, _ in }

    private var items: [AlbumShelfItem] = []
    private var heightConstraint: Constraint?
    private let layout = UICollectionViewFlowLayout()
    private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private var dataSource: UICollectionViewDiffableDataSource<Int, String>!

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = Layout.itemSpacing
        collectionView.backgroundColor = .clear
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.alwaysBounceHorizontal = true
        collectionView.decelerationRate = .fast
        // The section inset already follows the margins, which include the
        // safe area (a sidebar over the content on iPad); an automatic
        // content inset would add that width a second time.
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.delegate = self
        collectionView.dragDelegate = self
        collectionView.dragInteractionEnabled = true
        collectionView.applySoftEdgeEffects()
        collectionView.register(AlbumShelfItemCell.self, forCellWithReuseIdentifier: AlbumShelfItemCell.reuseID)
        contentView.addSubview(collectionView)
        collectionView.snp.makeConstraints { make in
            make.top.bottom.equalToSuperview().inset(Layout.verticalInset).priority(.high)
            make.leading.trailing.equalToSuperview()
            heightConstraint = make.height.equalTo(0).priority(.high).constraint
        }
        dataSource = UICollectionViewDiffableDataSource<Int, String>(collectionView: collectionView) {
            [weak self] collectionView, indexPath, id in
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: AlbumShelfItemCell.reuseID, for: indexPath)
            if let self, let cell = cell as? AlbumShelfItemCell, let item = items.first(where: { $0.id == id }) {
                cell.configure(item)
                accessibilityActionsProvider?(cell, item.album)
            }
            return cell
        }
        isAccessibilityElement = false
        updateMetrics()
    }

    func configure(items newItems: [AlbumShelfItem]) {
        // One cover per album: a repeated ID would stop the data source.
        var seen: Set<String> = []
        let items = newItems.filter { seen.insert($0.id).inserted }
        let previousIDs = self.items.map(\.id)
        let previous = Set(self.items)
        let changed = items.filter { !previous.contains($0) && previousIDs.contains($0.id) }.map(\.id)
        self.items = items
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(items.map(\.id), toSection: 0)
        snapshot.reconfigureItems(changed)
        dataSource.apply(snapshot, animatingDifferences: false)
        if previousIDs.isEmpty {
            collectionView.contentOffset.x = -collectionView.adjustedContentInset.left
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onSelect = { _ in }
        contextMenuProvider = nil
        accessibilityActionsProvider = nil
        dragItemsProvider = nil
        onHoldChange = { _, _ in }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The covers line up with the rows above and below, which follow
        // the content view's margins (the sidebar's edge on iPad and an
        // unfolded Duo). The cell's own margins count the safe area twice.
        let margins = contentView.layoutMargins
        let inset = max(margins.left, InterfaceStyle.Spacing.small)
        let trailing = max(margins.right, InterfaceStyle.Spacing.small)
        if layout.sectionInset.left != inset || layout.sectionInset.right != trailing {
            layout.sectionInset = UIEdgeInsets(top: 0, left: inset, bottom: 0, right: trailing)
            layout.invalidateLayout()
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.preferredContentSizeCategory != previousTraitCollection?.preferredContentSizeCategory
            || traitCollection.horizontalSizeClass != previousTraitCollection?.horizontalSizeClass
        {
            updateMetrics()
            var snapshot = dataSource.snapshot()
            snapshot.reconfigureItems(snapshot.itemIdentifiers)
            dataSource.apply(snapshot, animatingDifferences: false)
        }
    }

    private var coverSide: CGFloat {
        if traitCollection.preferredContentSizeCategory.isAccessibilityCategory {
            return Layout.accessibilityCoverSide
        }
        return traitCollection.horizontalSizeClass == .regular ? Layout.regularCoverSide : Layout.compactCoverSide
    }

    private func updateMetrics() {
        let side = coverSide
        let traits = traitCollection
        let titleLines: CGFloat = traits.preferredContentSizeCategory.isAccessibilityCategory ? 2 : 1
        let height = side + Layout.coverToTitle
            + AlbumShelfItemCell.titleFont(compatibleWith: traits).lineHeight * titleLines
            + Layout.titleToDetail
            + AlbumShelfItemCell.detailFont(compatibleWith: traits).lineHeight
            + 2
        layout.itemSize = CGSize(width: side, height: ceil(height))
        heightConstraint?.update(offset: ceil(height))
        layout.invalidateLayout()
    }
}

extension AlbumShelfCell: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let id = dataSource.itemIdentifier(for: indexPath),
              let item = items.first(where: { $0.id == id })
        else { return }
        onSelect(item.album)
    }

    func collectionView(
        _: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point _: CGPoint,
    ) -> UIContextMenuConfiguration? {
        guard indexPaths.count == 1, let indexPath = indexPaths.first,
              let id = dataSource.itemIdentifier(for: indexPath),
              let item = items.first(where: { $0.id == id }),
              let contextMenuProvider
        else { return nil }
        return contextMenuProvider(item.album)
    }

    func scrollViewWillBeginDragging(_: UIScrollView) {
        onHoldChange(.scrolling, true)
    }

    func scrollViewDidEndDragging(_: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            onHoldChange(.scrolling, false)
        }
    }

    func scrollViewDidEndDecelerating(_: UIScrollView) {
        onHoldChange(.scrolling, false)
    }

    func collectionView(
        _: UICollectionView,
        willDisplayContextMenu _: UIContextMenuConfiguration,
        animator _: UIContextMenuInteractionAnimating?,
    ) {
        onHoldChange(.contextMenu, true)
    }

    func collectionView(
        _: UICollectionView,
        willEndContextMenuInteraction _: UIContextMenuConfiguration,
        animator _: UIContextMenuInteractionAnimating?,
    ) {
        onHoldChange(.contextMenu, false)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfiguration _: UIContextMenuConfiguration,
        highlightPreviewForItemAt indexPath: IndexPath,
    ) -> UITargetedPreview? {
        (collectionView.cellForItem(at: indexPath) as? AlbumShelfItemCell)?.coverPreview()
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfiguration _: UIContextMenuConfiguration,
        dismissalPreviewForItemAt indexPath: IndexPath,
    ) -> UITargetedPreview? {
        (collectionView.cellForItem(at: indexPath) as? AlbumShelfItemCell)?.coverPreview()
    }
}

/// A cover drags as its album (plan §7.1), with the shape of its long-press
/// preview.
extension AlbumShelfCell: UICollectionViewDragDelegate {
    func collectionView(_: UICollectionView, itemsForBeginning _: UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        album(at: indexPath).flatMap { dragItemsProvider?($0, nil) } ?? []
    }

    func collectionView(
        _: UICollectionView,
        itemsForAddingTo session: UIDragSession,
        at indexPath: IndexPath,
        point _: CGPoint,
    ) -> [UIDragItem] {
        album(at: indexPath).flatMap { dragItemsProvider?($0, session) } ?? []
    }

    func collectionView(_ collectionView: UICollectionView, dragPreviewParametersForItemAt indexPath: IndexPath) -> UIDragPreviewParameters? {
        (collectionView.cellForItem(at: indexPath) as? AlbumShelfItemCell)?.coverDragParameters()
    }

    /// Whether a cover of this shelf is being dragged.
    var hasActiveDrag: Bool {
        collectionView.hasActiveDrag
    }

    private func album(at indexPath: IndexPath) -> ResolvedArtistAlbum? {
        guard let id = dataSource.itemIdentifier(for: indexPath) else { return nil }
        return items.first { $0.id == id }?.album
    }
}

/// One cover of a shelf. The cover dims on touch, as the Music app's do.
@MainActor
final class AlbumShelfItemCell: UICollectionViewCell {
    static let reuseID = "AlbumShelfItemCell"

    static func titleFont(compatibleWith traits: UITraitCollection) -> UIFont {
        UIFontMetrics(forTextStyle: .subheadline)
            .scaledFont(for: .systemFont(ofSize: 15, weight: .medium), compatibleWith: traits)
    }

    static func detailFont(compatibleWith traits: UITraitCollection) -> UIFont {
        UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traits)
    }

    private let artworkView = MuseAmpImageView()
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        artworkView.configure(placeholder: "square.stack.fill", cornerRadius: 8)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.textColor = .secondaryLabel
        detailLabel.numberOfLines = 1

        contentView.addSubview(artworkView)
        contentView.addSubview(titleLabel)
        contentView.addSubview(detailLabel)
        artworkView.snp.makeConstraints { make in
            make.top.leading.trailing.equalToSuperview()
            make.height.equalTo(artworkView.snp.width)
        }
        titleLabel.snp.makeConstraints { make in
            make.top.equalTo(artworkView.snp.bottom).offset(8)
            make.leading.trailing.equalToSuperview()
        }
        detailLabel.snp.makeConstraints { make in
            make.top.equalTo(titleLabel.snp.bottom).offset(2)
            make.leading.trailing.equalToSuperview()
        }

        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override var isHighlighted: Bool {
        didSet {
            artworkView.alpha = isHighlighted ? 0.6 : 1
        }
    }

    func configure(_ item: AlbumShelfItem) {
        let traits = traitCollection
        titleLabel.font = Self.titleFont(compatibleWith: traits)
        titleLabel.numberOfLines = traits.preferredContentSizeCategory.isAccessibilityCategory ? 2 : 1
        detailLabel.font = Self.detailFont(compatibleWith: traits)
        titleLabel.text = item.album.displayTitle
        detailLabel.attributedText = Self.detailText(item)
        artworkView.loadImage(url: item.artworkURL)

        var label = [item.album.displayTitle, item.detail].filter { !$0.isEmpty }.joinedForDisplay
        if item.album.isServerOnly {
            label = [label, String(localized: "Not downloaded")].joinedForDisplay
        }
        accessibilityLabel = label
    }

    /// The year or artist; a download mark first for an album with nothing
    /// on the device, so it is never told by colour alone.
    private static func detailText(_ item: AlbumShelfItem) -> NSAttributedString {
        let text = NSMutableAttributedString()
        if item.album.isServerOnly {
            let symbol = UIImage(
                systemName: "arrow.down.circle",
                withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1),
            )?.withTintColor(.tertiaryLabel, renderingMode: .alwaysOriginal)
            if let symbol {
                text.append(NSAttributedString(attachment: NSTextAttachment(image: symbol)))
                text.append(NSAttributedString(string: " "))
            }
        }
        text.append(NSAttributedString(string: item.detail))
        return text
    }

    /// The cover alone lifts, not the titles under it.
    func coverDragParameters() -> UIDragPreviewParameters {
        MenuPreview.dragParameters(forCover: artworkView, in: self, cornerRadius: 8)
    }

    func coverPreview() -> UITargetedPreview? {
        MenuPreview.targetedPreview(for: artworkView, cornerRadius: 8)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        artworkView.reset()
        titleLabel.text = nil
        detailLabel.attributedText = nil
        artworkView.alpha = 1
    }
}
