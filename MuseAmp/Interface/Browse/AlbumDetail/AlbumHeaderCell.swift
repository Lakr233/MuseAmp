//
//  AlbumHeaderCell.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import SnapKit
import SubsonicClientKit
import UIKit

final class AlbumHeaderCell: TableBaseCell {
    let artworkImageView = MuseAmpImageView()
    var onPlayTapped: () -> Void = {}
    var onShuffleTapped: () -> Void = {}

    private let shadowContainer: UIView = {
        let view = UIView()
        view.layer.shadowColor = UIColor.black.cgColor
        view.layer.shadowOpacity = 0.25
        view.layer.shadowRadius = 8
        view.layer.shadowOffset = .zero
        return view
    }()

    private let albumNameLabel: CopyableLabel = {
        let label = CopyableLabel()
        label.font = .systemFont(ofSize: 21, weight: .bold)
        label.textAlignment = .center
        label.numberOfLines = 0
        return label
    }()

    private let artistNameLabel: CopyableLabel = {
        let label = CopyableLabel()
        label.font = .systemFont(ofSize: 17, weight: .medium)
        label.textColor = .tintColor
        label.textAlignment = .center
        return label
    }()

    private let metaLabel: CopyableLabel = {
        let label = CopyableLabel()
        label.font = .preferredFont(forTextStyle: .caption1)
        label.textColor = .secondaryLabel
        label.textAlignment = .center
        label.numberOfLines = 0
        return label
    }()

    private lazy var playButton = makeActionButton(systemImage: "play.fill") { [weak self] in
        self?.onPlayTapped()
    }

    private lazy var shuffleButton = makeActionButton(systemImage: "shuffle") { [weak self] in
        self?.onShuffleTapped()
    }

    private let infoStack = UIStackView()
    private let contentStack = UIStackView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)

        artworkImageView.configure(placeholder: "square.stack.fill", cornerRadius: 12)
        artworkImageView.allowsPreviewOnTap = true
        shadowContainer.addSubview(artworkImageView)

        let buttonStack = UIStackView(arrangedSubviews: [playButton, shuffleButton])
        buttonStack.axis = .horizontal
        buttonStack.spacing = 8

        infoStack.axis = .vertical
        infoStack.spacing = 4
        infoStack.alignment = .center
        infoStack.addArrangedSubview(albumNameLabel)
        infoStack.addArrangedSubview(artistNameLabel)
        infoStack.addArrangedSubview(metaLabel)
        infoStack.addArrangedSubview(buttonStack)
        infoStack.setCustomSpacing(InterfaceStyle.Spacing.small, after: metaLabel)

        contentStack.axis = .vertical
        contentStack.spacing = InterfaceStyle.Spacing.medium
        contentStack.alignment = .center
        contentStack.addArrangedSubview(shadowContainer)
        contentStack.addArrangedSubview(infoStack)

        contentView.addSubview(contentStack)

        artworkImageView.snp.makeConstraints { $0.edges.equalToSuperview() }
        shadowContainer.snp.makeConstraints { $0.size.equalTo(220) }
        contentStack.snp.makeConstraints { make in
            make.top.leading.trailing.equalToSuperview().inset(InterfaceStyle.Spacing.medium)
            make.bottom.equalToSuperview().inset(InterfaceStyle.Spacing.small)
        }
        updateLayoutForSizeClass()
    }

    func configure(album: CatalogAlbum, artworkURL: URL?) {
        var meta: [String] = []
        if let firstGenre = album.attributes.genreNames?.first {
            meta.append(firstGenre)
        }
        if let date = album.attributes.releaseDate {
            meta.append(String(date.prefix(4)))
        }
        albumNameLabel.text = album.attributes.name
        artistNameLabel.text = album.attributes.artistName
        metaLabel.text = meta.joinedForDisplay
        playButton.configuration?.title = String(localized: "Play")
        shuffleButton.configuration?.title = String(localized: "Shuffle")
        updateLayoutForSizeClass()
        artworkImageView.loadImage(url: artworkURL)
    }

    func setButtonsEnabled(_ enabled: Bool) {
        playButton.isEnabled = enabled
        shuffleButton.isEnabled = enabled
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        albumNameLabel.text = nil
        artistNameLabel.text = nil
        metaLabel.text = nil
        onPlayTapped = {}
        onShuffleTapped = {}
        artworkImageView.reset()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.horizontalSizeClass != previousTraitCollection?.horizontalSizeClass {
            updateLayoutForSizeClass()
        }
    }

    private func updateLayoutForSizeClass() {
        let isRegular = traitCollection.horizontalSizeClass == .regular
        let alignment: NSTextAlignment = isRegular ? .natural : .center

        contentStack.axis = isRegular ? .horizontal : .vertical
        contentStack.alignment = .center
        contentStack.spacing = isRegular ? InterfaceStyle.Spacing.large : InterfaceStyle.Spacing.medium
        infoStack.alignment = isRegular ? .leading : .center
        albumNameLabel.textAlignment = alignment
        artistNameLabel.textAlignment = alignment
        metaLabel.textAlignment = alignment
        applyButtonStyle(to: playButton, filled: isRegular)
        applyButtonStyle(to: shuffleButton, filled: false)
    }

    private func applyButtonStyle(to button: UIButton, filled: Bool) {
        guard let config = button.configuration else { return }
        button.configuration = Self.makeButtonConfiguration(
            filled: filled,
            title: config.title,
            image: config.image,
        )
    }

    private func makeActionButton(systemImage: String, action: @escaping () -> Void) -> UIButton {
        UIButton(
            configuration: Self.makeButtonConfiguration(filled: false, title: nil, image: UIImage(systemName: systemImage)),
            primaryAction: UIAction { _ in action() },
        )
    }

    private static func makeButtonConfiguration(filled: Bool, title: String?, image: UIImage?) -> UIButton.Configuration {
        var config: UIButton.Configuration = filled ? .filled() : .gray()
        config.title = title
        config.image = image
        config.imagePadding = 4
        config.cornerStyle = .capsule
        config.buttonSize = .medium
        config.baseBackgroundColor = filled ? .tintColor : .systemGray5
        config.baseForegroundColor = filled ? .white : .tintColor
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var attrs = attrs
            attrs.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
            return attrs
        }
        return config
    }
}
