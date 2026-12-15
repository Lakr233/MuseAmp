//
//  TVNowPlayingContentView.swift
//  MuseAmpTV
//
//  Left-panel composition for the tvOS Now Playing page:
//  album artwork (top), title / subtitle, progress bar, and transport controls.
//

import Kingfisher
import SnapKit
import UIKit

@MainActor
final class TVNowPlayingContentView: UIView {
    let progressView = TVMusicProgressView()
    let transportBar = TVNowPlayingTransportBar()

    private let albumImageView = AlbumArtworkView()
    private let titleLabel = makeLabel(fontSize: 32, color: .white)
    private let subtitleLabel = makeLabel(fontSize: 24, color: UIColor.white.withAlphaComponent(0.5))

    override init(frame: CGRect) {
        super.init(frame: frame)

        let transportContainer = UIView()
        transportContainer.addSubview(transportBar)
        transportBar.snp.makeConstraints { make in
            make.centerX.equalToSuperview()
            make.top.bottom.equalToSuperview()
        }

        let albumContainer = UIView()
        albumContainer.addSubview(albumImageView)
        albumImageView.snp.makeConstraints { make in
            make.center.equalToSuperview().priority(.required)
            make.left.right.equalToSuperview().priority(.low)
            make.top.bottom.equalToSuperview()
        }

        let titleStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        titleStack.axis = .vertical
        titleStack.spacing = 8

        let stack = UIStackView(arrangedSubviews: [albumContainer, titleStack, progressView, transportContainer])
        stack.axis = .vertical
        stack.spacing = 32
        stack.alignment = .fill
        stack.distribution = .equalSpacing
        stack.isLayoutMarginsRelativeArrangement = true
        stack.layoutMargins = UIEdgeInsets(top: 160, left: 0, bottom: 160, right: 0)

        addSubview(stack)
        stack.snp.makeConstraints { make in
            make.centerY.equalToSuperview()
            make.left.right.equalToSuperview()
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    func configure(title: String, subtitle: String, artworkURL: URL?) {
        titleLabel.text = title
        subtitleLabel.text = subtitle
        albumImageView.configure(artworkURL: artworkURL)
    }

    private static func makeLabel(fontSize: CGFloat, color: UIColor) -> UILabel {
        let label = UILabel()
        label.font = .systemFont(ofSize: fontSize, weight: .bold)
        label.textColor = color
        label.textAlignment = .center
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        return label
    }
}

private final class AlbumArtworkView: UIImageView {
    private let placeholderView: UIImageView = {
        let view = UIImageView()
        view.contentMode = .center
        view.image = UIImage(systemName: "music.note")?.withConfiguration(
            UIImage.SymbolConfiguration(pointSize: 120, weight: .ultraLight),
        )
        view.tintColor = UIColor.white.withAlphaComponent(0.3)
        return view
    }()

    override var intrinsicContentSize: CGSize {
        // Grow up to 512x512 when container width permits.
        CGSize(width: 512, height: 512)
    }

    override init(frame: CGRect = .zero) {
        super.init(frame: frame)
        contentMode = .scaleAspectFill
        clipsToBounds = true
        backgroundColor = UIColor(white: 1, alpha: 0.06)
        layer.cornerRadius = 32
        layer.cornerCurve = .continuous

        addSubview(placeholderView)
        placeholderView.snp.makeConstraints { $0.edges.equalToSuperview() }
        snp.makeConstraints { $0.height.equalTo(snp.width).priority(.required) }

        for axis in [NSLayoutConstraint.Axis.vertical, .horizontal] {
            setContentCompressionResistancePriority(.defaultLow, for: axis)
            setContentHuggingPriority(.defaultLow, for: axis)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    func configure(artworkURL: URL?) {
        if let artworkURL {
            placeholderView.isHidden = true
            kf.setImage(with: artworkURL, options: [.transition(.fade(0.2)), .cacheOriginalImage])
        } else {
            kf.cancelDownloadTask()
            image = nil
            placeholderView.isHidden = false
        }
    }
}
