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
/// artist (UI 7.1). `id` is what the tap reports.
nonisolated struct MediaHeaderLink: Hashable {
    let id: String
    let title: String
}

/// What a media header shows. Equal contents leave the cell untouched.
nonisolated struct MediaHeaderContent: Hashable {
    var title: String
    var subtitle: String
    /// When set, the subtitle is a button: one link opens at a tap, several
    /// open a menu with one entry each. Copy moves to its long-press menu.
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

    private static var subtitleFont: UIFont {
        UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 17, weight: .medium))
    }

    private let subtitleLabel: CopyableLabel = {
        let label = CopyableLabel()
        label.font = subtitleFont
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .tintColor
        label.textAlignment = .center
        label.numberOfLines = 0
        return label
    }()

    /// Stands in for the subtitle when it holds links, in the same font.
    private lazy var subtitleButton: UIButton = {
        let button = UIButton(configuration: .plain(), primaryAction: UIAction { [weak self] _ in
            // Several links open the menu instead.
            guard let links = self?.content?.subtitleLinks, links.count == 1 else { return }
            self?.onSubtitleLink(links[0].id)
        })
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
            let links = content.subtitle.isEmpty ? [] : content.subtitleLinks
            subtitleLabel.isHidden = content.subtitle.isEmpty || !links.isEmpty
            subtitleButton.isHidden = links.isEmpty
            if !links.isEmpty {
                applySubtitleLinks(links, title: content.subtitle)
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

    private func applySubtitleLinks(_ links: [MediaHeaderLink], title: String) {
        var configuration = UIButton.Configuration.plain()
        configuration.title = title
        configuration.baseForegroundColor = .tintColor
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0)
        configuration.titleLineBreakMode = .byWordWrapping
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = Self.subtitleFont
            return attributes
        }
        subtitleButton.configuration = configuration
        let copy = UIAction(title: String(localized: "Copy"), image: UIImage(systemName: "square.on.square")) { _ in
            UIPasteboard.general.string = title
        }
        let entries = links.map { link in
            UIAction(title: link.title, image: UIImage(systemName: ArtistMenuProvider.symbol)) { [weak self] _ in
                self?.onSubtitleLink(link.id)
            }
        }
        // One link opens at a tap and keeps Copy for a long press.
        subtitleButton.showsMenuAsPrimaryAction = links.count > 1
        subtitleButton.menu = links.count > 1
            ? UIMenu(children: [UIMenu(options: .displayInline, children: entries), copy])
            : UIMenu(children: [copy])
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

    private func updateLayout() {
        let isAccessibilitySize = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let isSideBySide = traitCollection.horizontalSizeClass == .regular && !isAccessibilitySize
        let alignment: NSTextAlignment = isSideBySide ? .natural : .center

        contentStack.axis = isSideBySide ? .horizontal : .vertical
        contentStack.alignment = .center
        contentStack.spacing = isSideBySide ? InterfaceStyle.Spacing.large : InterfaceStyle.Spacing.medium
        infoStack.alignment = isSideBySide ? .leading : .center
        titleLabel.textAlignment = alignment
        subtitleLabel.textAlignment = alignment
        detailLabel.textAlignment = alignment
        subtitleButton.configuration?.titleAlignment = isSideBySide ? .leading : .center
        // At accessibility sizes the buttons stack instead of truncating.
        primaryButtonRow.axis = isAccessibilitySize ? .vertical : .horizontal
        secondaryButtonRow.axis = isAccessibilitySize ? .vertical : .horizontal
        let artworkSide: CGFloat = isAccessibilitySize ? 160 : Layout.artworkSize
        artworkSizeConstraint?.update(offset: artworkSide)
        // A round image stays round at every size.
        if let content {
            artworkImageView.configure(
                placeholder: content.placeholderSymbol,
                cornerRadius: content.isArtworkCircular ? artworkSide / 2 : 12,
            )
        }
    }
}
