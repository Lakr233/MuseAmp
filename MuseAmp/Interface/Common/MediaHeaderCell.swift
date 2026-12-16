//
//  MediaHeaderCell.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import SnapKit
import UIKit

/// A button under a media header. `id` is what the tap reports.
nonisolated struct MediaHeaderButton: Hashable {
    enum Style: Hashable {
        /// Filled with the accent colour: the one main action.
        case prominent
        case standard
    }

    let id: String
    let title: String
    let systemImage: String
    var style: Style = .standard
    var isEnabled = true
    /// Buttons on the second line sit under the first line's, full width.
    var isSecondary = false
}

/// A name in the header's subtitle that opens a page, such as an album's
/// artist. `id` is what the tap reports.
nonisolated struct MediaHeaderLink: Hashable {
    let id: String
    let title: String
}

/// What a media header shows. Equal contents leave the cell untouched.
nonisolated struct MediaHeaderContent: Hashable {
    var title: String
    var subtitle: String
    /// When set, the subtitle is a button: one link opens at a tap, several
    /// open a menu with one entry each. Copying stays in its menu.
    var subtitleLinks: [MediaHeaderLink] = []
    /// One line under the subtitle, such as "2003, 11 songs, 46 min".
    var detail: String
    var artworkURL: URL?
    var placeholderSymbol: String
    var isArtworkCircular = false
    var buttons: [MediaHeaderButton]
}

/// The header of the album page, shared with the artist page: cover, title,
/// subtitle, one detail line and the action buttons. Stacked and centred on
/// compact widths and at accessibility text sizes; cover beside the text on
/// regular widths. Every font follows Dynamic Type, and the buttons stack
/// instead of truncating.
@MainActor
final class MediaHeaderCell: TableBaseCell {
    private nonisolated enum Layout {
        static let artworkSize: CGFloat = 220
        static let accessibilityArtworkSize: CGFloat = 160
        static let buttonSpacing: CGFloat = 8
        static let minimumButtonHeight: CGFloat = 44
    }

    let artworkImageView = MuseAmpImageView()
    var onButtonTap: (String) -> Void = { _ in }
    /// Called with a `MediaHeaderLink.id`.
    var onSubtitleLink: (String) -> Void = { _ in }

    private let shadowContainer: UIView = {
        let view = UIView()
        view.layer.shadowColor = UIColor.black.cgColor
        view.layer.shadowOpacity = 0.25
        view.layer.shadowRadius = 8
        view.layer.shadowOffset = .zero
        return view
    }()

    private let titleLabel: CopyableLabel = {
        let label = CopyableLabel()
        label.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .systemFont(ofSize: 21, weight: .bold))
        label.adjustsFontForContentSizeCategory = true
        label.textAlignment = .center
        label.numberOfLines = 0
        label.accessibilityTraits = .header
        return label
    }()

    private let subtitleLabel: CopyableLabel = {
        let label = CopyableLabel()
        label.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 17, weight: .medium))
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .tintColor
        label.textAlignment = .center
        label.numberOfLines = 0
        return label
    }()

    /// Takes the subtitle's place when it holds links. Its own fonts, so
    /// the line looks the same either way.
    private let subtitleButton: UIButton = {
        let button = UIButton(configuration: .plain())
        button.isHidden = true
        button.accessibilityIdentifier = "header.subtitle"
        return button
    }()

    private let detailLabel: UILabel = {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .footnote)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .secondaryLabel
        label.textAlignment = .center
        label.numberOfLines = 0
        return label
    }()

    private let primaryButtonRow = UIStackView()
    private let secondaryButtonRow = UIStackView()
    private let buttonStack = UIStackView()
    private let infoStack = UIStackView()
    private let contentStack = UIStackView()
    private var content: MediaHeaderContent?
    private var buttonViews: [String: UIButton] = [:]
    private var artworkSizeConstraint: Constraint?
    private var artworkShape: ArtworkShape?

    private struct ArtworkShape: Equatable {
        let placeholder: String
        let radius: CGFloat
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)

        artworkImageView.configure(placeholder: "square.stack.fill", cornerRadius: 12)
        artworkImageView.allowsPreviewOnTap = true
        shadowContainer.addSubview(artworkImageView)

        for row in [primaryButtonRow, secondaryButtonRow] {
            row.axis = .horizontal
            row.spacing = Layout.buttonSpacing
            row.distribution = .fillEqually
        }
        buttonStack.axis = .vertical
        buttonStack.alignment = .fill
        buttonStack.spacing = Layout.buttonSpacing
        buttonStack.addArrangedSubview(primaryButtonRow)
        buttonStack.addArrangedSubview(secondaryButtonRow)

        infoStack.axis = .vertical
        infoStack.spacing = 4
        infoStack.alignment = .center
        infoStack.addArrangedSubview(titleLabel)
        infoStack.addArrangedSubview(subtitleLabel)
        infoStack.addArrangedSubview(subtitleButton)
        infoStack.addArrangedSubview(detailLabel)
        infoStack.addArrangedSubview(buttonStack)
        infoStack.setCustomSpacing(InterfaceStyle.Spacing.small, after: detailLabel)

        contentStack.axis = .vertical
        contentStack.spacing = InterfaceStyle.Spacing.medium
        contentStack.alignment = .center
        contentStack.addArrangedSubview(shadowContainer)
        contentStack.addArrangedSubview(infoStack)

        contentView.addSubview(contentStack)

        subtitleButton.snp.makeConstraints { make in
            make.height.greaterThanOrEqualTo(Layout.minimumButtonHeight)
            make.width.lessThanOrEqualToSuperview()
        }
        artworkImageView.snp.makeConstraints { $0.edges.equalToSuperview() }
        shadowContainer.snp.makeConstraints { make in
            artworkSizeConstraint = make.size.equalTo(Layout.artworkSize).constraint
        }
        contentStack.snp.makeConstraints { make in
            make.top.leading.trailing.equalToSuperview().inset(InterfaceStyle.Spacing.medium)
            make.bottom.equalToSuperview().inset(InterfaceStyle.Spacing.small)
        }
        updateLayout()
    }

    func configure(_ content: MediaHeaderContent) {
        let previous = self.content
        guard previous != content else {
            return
        }
        self.content = content
        let applyText = { [self] in
            titleLabel.text = content.title
            subtitleLabel.text = content.subtitle
            let hasLinks = !content.subtitleLinks.isEmpty && !content.subtitle.isEmpty
            subtitleLabel.isHidden = content.subtitle.isEmpty || hasLinks
            subtitleButton.isHidden = !hasLinks
            if hasLinks {
                applySubtitleLinks(content)
            }
            detailLabel.text = content.detail
            detailLabel.isHidden = content.detail.isEmpty
            applyButtons(content.buttons)
        }
        // Small changes (counts, buttons) fade; the first fill does not.
        if previous != nil, !UIAccessibility.isReduceMotionEnabled {
            Interface.transition(with: infoStack, duration: 0.2, animations: applyText)
        } else {
            applyText()
        }
        artworkImageView.loadImage(url: content.artworkURL)
        updateLayout()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        content = nil
        titleLabel.text = nil
        subtitleLabel.text = nil
        detailLabel.text = nil
        onButtonTap = { _ in }
        onSubtitleLink = { _ in }
        artworkImageView.reset()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.horizontalSizeClass != previousTraitCollection?.horizontalSizeClass
            || traitCollection.preferredContentSizeCategory != previousTraitCollection?.preferredContentSizeCategory
        {
            updateLayout()
        }
    }

    // MARK: - Subtitle links

    private static let subtitleActionID = UIAction.Identifier("museamp.header.subtitle")

    /// Leading-aligned beside the artwork, the link's text starts on the
    /// title's edge; centered, it keeps even padding.
    static func subtitleInsets(sideBySide: Bool) -> NSDirectionalEdgeInsets {
        NSDirectionalEdgeInsets(top: 6, leading: sideBySide ? 0 : 8, bottom: 6, trailing: 8)
    }

    private func applySubtitleLinks(_ content: MediaHeaderContent) {
        var configuration = UIButton.Configuration.plain()
        configuration.title = content.subtitle
        configuration.baseForegroundColor = .tintColor
        configuration.contentInsets = Self.subtitleInsets(sideBySide: isSideBySide)
        configuration.titleLineBreakMode = .byWordWrapping
        configuration.titleAlignment = isSideBySide ? .leading : .center
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 17, weight: .medium))
            return attributes
        }
        subtitleButton.configuration = configuration
        subtitleButton.accessibilityLabel = content.subtitle

        let copy = CopyMenuProvider.copyAction(
            title: String(localized: "Copy Artist Name"),
            symbol: "square.on.square",
            value: content.subtitle,
        )
        subtitleButton.removeAction(identifiedBy: Self.subtitleActionID, for: .primaryActionTriggered)
        let links = content.subtitleLinks
        if links.count == 1, let link = links.first {
            subtitleButton.menu = UIMenu(children: [copy])
            subtitleButton.showsMenuAsPrimaryAction = false
            subtitleButton.addAction(UIAction(identifier: Self.subtitleActionID) { [weak self] _ in
                self?.onSubtitleLink(link.id)
            }, for: .primaryActionTriggered)
        } else {
            let entries = links.map { link in
                UIAction(title: link.title, image: UIImage(systemName: ArtistMenuProvider.symbol)) { [weak self] _ in
                    self?.onSubtitleLink(link.id)
                }
            }
            subtitleButton.menu = UIMenu(children: [
                UIMenu(options: .displayInline, children: entries),
                UIMenu(options: .displayInline, children: [copy]),
            ])
            subtitleButton.showsMenuAsPrimaryAction = true
        }
    }

    // MARK: - Buttons

    private func applyButtons(_ buttons: [MediaHeaderButton]) {
        let wanted = Set(buttons.map(\.id))
        for (id, button) in buttonViews where !wanted.contains(id) {
            button.removeFromSuperview()
            buttonViews[id] = nil
        }
        let primary = buttons.filter { !$0.isSecondary }
        let secondary = buttons.filter(\.isSecondary)
        place(primary, in: primaryButtonRow)
        place(secondary, in: secondaryButtonRow)
        primaryButtonRow.isHidden = primary.isEmpty
        secondaryButtonRow.isHidden = secondary.isEmpty
        buttonStack.isHidden = buttons.isEmpty
    }

    private func place(_ buttons: [MediaHeaderButton], in row: UIStackView) {
        for (index, model) in buttons.enumerated() {
            let button = buttonViews[model.id] ?? makeButton(id: model.id)
            buttonViews[model.id] = button
            button.configuration = Self.configuration(for: model)
            button.isEnabled = model.isEnabled
            button.accessibilityIdentifier = "header.\(model.id)"
            if row.arrangedSubviews.firstIndex(of: button) != index {
                button.removeFromSuperview()
                row.insertArrangedSubview(button, at: min(index, row.arrangedSubviews.count))
            }
        }
    }

    private func makeButton(id: String) -> UIButton {
        let button = UIButton(configuration: .gray(), primaryAction: UIAction { [weak self] _ in
            self?.onButtonTap(id)
        })
        button.snp.makeConstraints { make in
            make.height.greaterThanOrEqualTo(Layout.minimumButtonHeight)
        }
        return button
    }

    private static func configuration(for model: MediaHeaderButton) -> UIButton.Configuration {
        var configuration: UIButton.Configuration = model.style == .prominent ? .filled() : .gray()
        configuration.title = model.title
        configuration.image = UIImage(systemName: model.systemImage)
        configuration.imagePadding = 4
        configuration.cornerStyle = .capsule
        configuration.buttonSize = .medium
        configuration.baseBackgroundColor = model.style == .prominent ? .tintColor : .systemGray5
        configuration.baseForegroundColor = model.style == .prominent ? .white : .tintColor
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .subheadline, scale: .medium)
        configuration.titleLineBreakMode = .byWordWrapping
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = UIFontMetrics(forTextStyle: .subheadline)
                .scaledFont(for: .systemFont(ofSize: 15, weight: .semibold))
            return attributes
        }
        return configuration
    }

    // MARK: - Layout

    private var isSideBySide: Bool {
        traitCollection.horizontalSizeClass == .regular
            && !traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    }

    private func updateLayout() {
        let isAccessibilitySize = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let isSideBySide = isSideBySide
        let alignment: NSTextAlignment = isSideBySide ? .natural : .center

        contentStack.axis = isSideBySide ? .horizontal : .vertical
        contentStack.alignment = .center
        contentStack.spacing = isSideBySide ? InterfaceStyle.Spacing.large : InterfaceStyle.Spacing.medium
        infoStack.alignment = isSideBySide ? .leading : .center
        titleLabel.textAlignment = alignment
        subtitleLabel.textAlignment = alignment
        detailLabel.textAlignment = alignment
        // At accessibility sizes the buttons stack instead of truncating.
        primaryButtonRow.axis = isAccessibilitySize ? .vertical : .horizontal
        secondaryButtonRow.axis = isAccessibilitySize ? .vertical : .horizontal
        let artworkSide = isAccessibilitySize ? Layout.accessibilityArtworkSize : Layout.artworkSize
        artworkSizeConstraint?.update(offset: artworkSide)
        subtitleButton.configuration?.titleAlignment = isSideBySide ? .leading : .center
        subtitleButton.configuration?.contentInsets = Self.subtitleInsets(sideBySide: isSideBySide)
        // A round image stays round at every size: the radius follows the
        // side it is laid out at.
        if let content {
            let shape = ArtworkShape(
                placeholder: content.placeholderSymbol,
                radius: content.isArtworkCircular ? artworkSide / 2 : 12,
            )
            if artworkShape != shape {
                artworkShape = shape
                artworkImageView.configure(placeholder: shape.placeholder, cornerRadius: shape.radius)
            }
        }
    }
}
