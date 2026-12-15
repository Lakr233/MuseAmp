import SnapKit
import SubsonicClientKit
import UIKit

@MainActor
class AlbumTrackCell: TableBaseCell {
    private nonisolated enum Layout {
        static let horizontalInset: CGFloat = 16
        static let rowInset: CGFloat = 12
        static let iconSize: CGFloat = 16
        static let numberPointSize: CGFloat = 15
        static let titleSpacing: CGFloat = 12
        static let badgeSpacing: CGFloat = 4
        static let durationSpacing: CGFloat = 8
    }

    private let numberImageView: UIImageView = {
        let imageView = UIImageView()
        imageView.tintColor = .tertiaryLabel
        imageView.contentMode = .scaleAspectFit
        return imageView
    }()

    private let titleLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 16, weight: .regular)
        label.numberOfLines = 1
        return label
    }()

    private let explicitBadge: UIImageView = {
        let imageView = UIImageView(image: UIImage(systemName: "e.square.fill"))
        imageView.tintColor = .tertiaryLabel
        imageView.contentMode = .scaleAspectFit
        imageView.isHidden = true
        return imageView
    }()

    private let downloadedBadge: UIImageView = {
        let imageView = UIImageView(image: UIImage(systemName: "arrow.down.to.line.circle.fill"))
        imageView.tintColor = .tintColor
        imageView.contentMode = .scaleAspectFit
        imageView.isHidden = true
        return imageView
    }()

    private let highlightView = CellTintHighlightView()

    private let durationLabel: UILabel = {
        let label = UILabel()
        label.font = .monospacedDigitSystemFont(ofSize: 14, weight: .regular)
        label.textColor = .tertiaryLabel
        label.textAlignment = .right
        return label
    }()

    /// Fixed column the number badge centers in, so titles stay aligned when
    /// a three-digit badge is wider than the column.
    private let numberColumn = UILayoutGuide()

    private var numberLeadingConstraint: Constraint?
    private var numberWidthConstraint: Constraint?
    private var downloadedTrailingConstraint: Constraint?
    private var durationTrailingConstraint: Constraint?
    private var durationToDownloadedConstraint: Constraint?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)

        let titleStack = UIStackView(arrangedSubviews: [titleLabel, explicitBadge])
        titleStack.axis = .horizontal
        titleStack.spacing = Layout.badgeSpacing
        titleStack.alignment = .center

        contentView.addLayoutGuide(numberColumn)
        highlightView.install(in: contentView)
        contentView.addSubview(numberImageView)
        contentView.addSubview(titleStack)
        contentView.addSubview(durationLabel)
        contentView.addSubview(downloadedBadge)

        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        durationLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        durationLabel.setContentHuggingPriority(.required, for: .horizontal)

        numberColumn.snp.makeConstraints { make in
            numberLeadingConstraint = make.leading.equalToSuperview().offset(Layout.horizontalInset).constraint
            make.width.equalTo(Layout.iconSize)
            make.top.bottom.equalToSuperview()
        }
        numberImageView.snp.makeConstraints { make in
            make.centerX.equalTo(numberColumn.snp.centerX)
            make.centerY.equalTo(titleLabel.snp.centerY)
            make.height.equalTo(Layout.iconSize)
            numberWidthConstraint = make.width.equalTo(Layout.iconSize).constraint
        }
        titleStack.snp.makeConstraints { make in
            make.leading.equalTo(numberColumn.snp.trailing).offset(Layout.titleSpacing)
            make.top.equalToSuperview().offset(Layout.rowInset)
            make.bottom.equalToSuperview().offset(-Layout.rowInset)
        }
        explicitBadge.snp.makeConstraints { make in
            make.size.equalTo(Layout.iconSize)
        }
        downloadedBadge.snp.makeConstraints { make in
            downloadedTrailingConstraint = make.trailing.equalToSuperview().offset(-Layout.horizontalInset).constraint
            make.centerY.equalTo(titleLabel.snp.centerY)
            make.size.equalTo(Layout.iconSize)
        }
        durationLabel.snp.makeConstraints { make in
            make.leading.greaterThanOrEqualTo(titleStack.snp.trailing).offset(Layout.durationSpacing)
            make.width.greaterThanOrEqualTo(36)
            make.firstBaseline.equalTo(titleLabel.snp.firstBaseline)
            durationTrailingConstraint = make.trailing.equalTo(contentView.snp.trailing).offset(-Layout.horizontalInset).constraint
        }
        durationLabel.snp.prepareConstraints { make in
            durationToDownloadedConstraint = make.trailing.equalTo(downloadedBadge.snp.leading).offset(-Layout.durationSpacing).constraint
        }
        updateHorizontalInsets()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.horizontalSizeClass != previousTraitCollection?.horizontalSizeClass else { return }
        updateHorizontalInsets()
    }

    private func updateHorizontalInsets() {
        let inset: CGFloat = traitCollection.horizontalSizeClass == .regular
            ? InterfaceStyle.Spacing.medium
            : Layout.horizontalInset
        numberLeadingConstraint?.update(offset: inset)
        downloadedTrailingConstraint?.update(offset: -inset)
        durationTrailingConstraint?.update(offset: -inset)
    }

    func configure(
        number: Int,
        song: CatalogSong,
        isHighlighted: Bool = false,
        isDownloaded: Bool = false,
        isPlaying: Bool = false,
    ) {
        if isPlaying {
            numberImageView.image = playingImage()
            numberWidthConstraint?.update(offset: Layout.iconSize)
        } else {
            let badge = TrackNumberBadge.rendering(for: number, pointSize: Layout.numberPointSize)
            numberImageView.image = badge?.image
            numberWidthConstraint?.update(offset: Layout.iconSize * (badge?.widthRatio ?? 1))
        }
        titleLabel.text = song.attributes.name
        explicitBadge.isHidden = song.attributes.contentRating != "explicit"
        durationLabel.text = song.attributes.durationInMillis.map { formattedDuration(millis: $0) }
        setDownloadedState(isDownloaded)

        if isHighlighted || isPlaying {
            titleLabel.font = .systemFont(ofSize: 16, weight: .bold)
            titleLabel.textColor = .tintColor
            numberImageView.tintColor = .tintColor
            durationLabel.textColor = .tintColor
        } else {
            titleLabel.font = .systemFont(ofSize: 16, weight: .regular)
            titleLabel.textColor = .label
            numberImageView.tintColor = .tertiaryLabel
            durationLabel.textColor = .tertiaryLabel
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        highlightView.reset()
        numberImageView.image = nil
        numberWidthConstraint?.update(offset: Layout.iconSize)
        numberImageView.tintColor = .tertiaryLabel
        titleLabel.text = nil
        titleLabel.font = .systemFont(ofSize: 16, weight: .regular)
        titleLabel.textColor = .label
        explicitBadge.isHidden = true
        setDownloadedState(false)
        durationLabel.text = nil
        durationLabel.textColor = .tertiaryLabel
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        highlightView.setHighlighted(highlighted)
    }

    private func setDownloadedState(_ downloaded: Bool) {
        downloadedBadge.isHidden = !downloaded
        if downloaded {
            durationTrailingConstraint?.deactivate()
            durationToDownloadedConstraint?.activate()
        } else {
            durationToDownloadedConstraint?.deactivate()
            durationTrailingConstraint?.activate()
        }
    }

    private func playingImage() -> UIImage? {
        let configuration = UIImage.SymbolConfiguration(font: .systemFont(ofSize: Layout.numberPointSize, weight: .bold))
        return UIImage(systemName: "play.fill", withConfiguration: configuration)
    }
}
