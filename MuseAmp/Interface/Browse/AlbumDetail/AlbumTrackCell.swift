import SnapKit
import SubsonicClientKit
import UIKit

/// One song of the album page (UI 7.1, 7.3): number, title, explicit badge,
/// the artist when it differs from the album's, duration, and a mark on
/// every song that is not downloaded. Fonts follow Dynamic Type.
@MainActor
class AlbumTrackCell: TableBaseCell {
    struct Content: Equatable {
        var number: Int
        var title: String
        /// Nil when it matches the album artist.
        var artistName: String?
        var durationSeconds: Double?
        var isExplicit: Bool
        var mark: AlbumTrackMark
        var isHighlighted: Bool
        var isPlaying: Bool
    }

    private nonisolated enum Layout {
        static let horizontalInset: CGFloat = 16
        static let rowInset: CGFloat = 11
        static let iconSize: CGFloat = 16
        static let numberPointSize: CGFloat = 15
        static let markSize: CGFloat = 20
        static let titleSpacing: CGFloat = 12
        static let badgeSpacing: CGFloat = 4
        static let durationSpacing: CGFloat = 8
    }

    private static let titleFont = UIFontMetrics(forTextStyle: .body)
        .scaledFont(for: .systemFont(ofSize: 16, weight: .regular))
    private static let emphasizedTitleFont = UIFontMetrics(forTextStyle: .body)
        .scaledFont(for: .systemFont(ofSize: 16, weight: .semibold))
    private static let artistFont = UIFontMetrics(forTextStyle: .subheadline)
        .scaledFont(for: .systemFont(ofSize: 13, weight: .regular))
    private static let durationFont = UIFontMetrics(forTextStyle: .subheadline)
        .scaledFont(for: .monospacedDigitSystemFont(ofSize: 14, weight: .regular))

    private static let spokenDurationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .full
        return formatter
    }()

    /// Download, offered to VoiceOver on songs that are not downloaded.
    var onDownload: () -> Void = {}

    private let numberImageView: UIImageView = {
        let imageView = UIImageView()
        imageView.tintColor = .tertiaryLabel
        imageView.contentMode = .scaleAspectFit
        return imageView
    }()

    private let titleLabel: UILabel = {
        let label = UILabel()
        label.font = titleFont
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 1
        return label
    }()

    private let artistLabel: UILabel = {
        let label = UILabel()
        label.font = artistFont
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .secondaryLabel
        label.numberOfLines = 1
        label.isHidden = true
        return label
    }()

    private let explicitBadge: UIImageView = {
        let imageView = UIImageView(image: UIImage(systemName: "e.square.fill"))
        imageView.tintColor = .tertiaryLabel
        imageView.contentMode = .scaleAspectFit
        imageView.isHidden = true
        return imageView
    }()

    private let markView = AlbumTrackMarkView()
    private let highlightView = CellTintHighlightView()

    private let durationLabel: UILabel = {
        let label = UILabel()
        label.font = durationFont
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .tertiaryLabel
        label.textAlignment = .right
        return label
    }()

    /// Fixed column the number badge centers in, so titles stay aligned when
    /// a three-digit badge is wider than the column.
    private let numberColumn = UILayoutGuide()

    private var content: Content?
    private var numberLeadingConstraint: Constraint?
    private var numberColumnWidthConstraint: Constraint?
    private var numberWidthConstraint: Constraint?
    private var numberHeightConstraint: Constraint?
    private var markTrailingConstraint: Constraint?
    private var durationTrailingConstraint: Constraint?
    private var durationToMarkConstraint: Constraint?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)

        let titleRow = UIStackView(arrangedSubviews: [titleLabel, explicitBadge])
        titleRow.axis = .horizontal
        titleRow.spacing = Layout.badgeSpacing
        titleRow.alignment = .center

        let textStack = UIStackView(arrangedSubviews: [titleRow, artistLabel])
        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.alignment = .leading

        contentView.addLayoutGuide(numberColumn)
        highlightView.install(in: contentView)
        contentView.addSubview(numberImageView)
        contentView.addSubview(textStack)
        contentView.addSubview(durationLabel)
        contentView.addSubview(markView)

        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        artistLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        durationLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        durationLabel.setContentHuggingPriority(.required, for: .horizontal)

        numberColumn.snp.makeConstraints { make in
            numberLeadingConstraint = make.leading.equalToSuperview().offset(Layout.horizontalInset).constraint
            numberColumnWidthConstraint = make.width.equalTo(Layout.iconSize).constraint
            make.top.bottom.equalToSuperview()
        }
        numberImageView.snp.makeConstraints { make in
            make.centerX.equalTo(numberColumn.snp.centerX)
            make.centerY.equalTo(titleLabel.snp.centerY)
            numberHeightConstraint = make.height.equalTo(Layout.iconSize).constraint
            numberWidthConstraint = make.width.equalTo(Layout.iconSize).constraint
        }
        textStack.snp.makeConstraints { make in
            make.leading.equalTo(numberColumn.snp.trailing).offset(Layout.titleSpacing)
            make.top.equalToSuperview().offset(Layout.rowInset)
            make.bottom.equalToSuperview().offset(-Layout.rowInset)
        }
        explicitBadge.snp.makeConstraints { make in
            make.size.equalTo(Layout.iconSize)
        }
        markView.snp.makeConstraints { make in
            markTrailingConstraint = make.trailing.equalToSuperview().offset(-Layout.horizontalInset).constraint
            make.centerY.equalTo(titleLabel.snp.centerY)
            make.size.equalTo(Layout.markSize)
        }
        durationLabel.snp.makeConstraints { make in
            make.leading.greaterThanOrEqualTo(textStack.snp.trailing).offset(Layout.durationSpacing)
            make.firstBaseline.equalTo(titleLabel.snp.firstBaseline)
            durationTrailingConstraint = make.trailing.equalTo(contentView.snp.trailing).offset(-Layout.horizontalInset).constraint
        }
        durationLabel.snp.prepareConstraints { make in
            durationToMarkConstraint = make.trailing.equalTo(markView.snp.leading).offset(-Layout.durationSpacing).constraint
        }
        isAccessibilityElement = true
        updateHorizontalInsets()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.horizontalSizeClass != previousTraitCollection?.horizontalSizeClass {
            updateHorizontalInsets()
        }
        if traitCollection.preferredContentSizeCategory != previousTraitCollection?.preferredContentSizeCategory,
           let content
        {
            configure(content)
        }
    }

    private func updateHorizontalInsets() {
        let inset: CGFloat = traitCollection.horizontalSizeClass == .regular
            ? InterfaceStyle.Spacing.medium
            : Layout.horizontalInset
        numberLeadingConstraint?.update(offset: inset)
        markTrailingConstraint?.update(offset: -inset)
        durationTrailingConstraint?.update(offset: -inset)
    }

    func configure(_ content: Content) {
        let previousMark = self.content?.mark
        self.content = content
        let metrics = UIFontMetrics(forTextStyle: .body)
        let iconSize = metrics.scaledValue(for: Layout.iconSize, compatibleWith: traitCollection)
        let pointSize = metrics.scaledValue(for: Layout.numberPointSize, compatibleWith: traitCollection)
        numberColumnWidthConstraint?.update(offset: iconSize)
        numberHeightConstraint?.update(offset: iconSize)
        if content.isPlaying {
            let configuration = UIImage.SymbolConfiguration(font: .systemFont(ofSize: pointSize, weight: .bold))
            numberImageView.image = UIImage(systemName: "play.fill", withConfiguration: configuration)
            numberWidthConstraint?.update(offset: iconSize)
        } else {
            let badge = TrackNumberBadge.rendering(for: content.number, pointSize: pointSize)
            numberImageView.image = badge?.image
            numberWidthConstraint?.update(offset: iconSize * (badge?.widthRatio ?? 1))
        }

        let isAccessibilitySize = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        titleLabel.numberOfLines = isAccessibilitySize ? 2 : 1
        artistLabel.numberOfLines = isAccessibilitySize ? 2 : 1
        titleLabel.text = content.title
        artistLabel.text = content.artistName
        artistLabel.isHidden = content.artistName == nil
        explicitBadge.isHidden = !content.isExplicit
        durationLabel.text = content.durationSeconds.map { formattedDuration(seconds: Int($0.rounded())) }

        let isDimmed = content.mark == .notDownloaded(isDimmed: true)
        if content.isHighlighted || content.isPlaying {
            titleLabel.font = Self.emphasizedTitleFont
            titleLabel.textColor = .tintColor
            numberImageView.tintColor = .tintColor
            durationLabel.textColor = .tintColor
        } else {
            titleLabel.font = Self.titleFont
            titleLabel.textColor = isDimmed ? .secondaryLabel : .label
            numberImageView.tintColor = .tertiaryLabel
            durationLabel.textColor = .tertiaryLabel
        }
        setMark(content.mark, animated: previousMark != nil && previousMark != content.mark)
        updateAccessibility(content)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        content = nil
        onDownload = {}
        highlightView.reset()
        numberImageView.image = nil
        numberImageView.tintColor = .tertiaryLabel
        titleLabel.text = nil
        titleLabel.font = Self.titleFont
        titleLabel.textColor = .label
        artistLabel.text = nil
        artistLabel.isHidden = true
        explicitBadge.isHidden = true
        setMark(.none, animated: false)
        durationLabel.text = nil
        durationLabel.textColor = .tertiaryLabel
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        highlightView.setHighlighted(highlighted)
    }

    private func setMark(_ mark: AlbumTrackMark, animated: Bool) {
        let hasMark = mark != .none
        if hasMark {
            durationTrailingConstraint?.deactivate()
            durationToMarkConstraint?.activate()
        } else {
            durationToMarkConstraint?.deactivate()
            durationTrailingConstraint?.activate()
        }
        let apply = { [markView] in
            markView.isHidden = !hasMark
            markView.show(mark)
        }
        if animated, !UIAccessibility.isReduceMotionEnabled {
            Interface.transition(with: markView, duration: 0.2, animations: apply)
        } else {
            apply()
        }
    }

    private func updateAccessibility(_ content: Content) {
        var label = [String(content.number), content.title]
        if let artistName = content.artistName {
            label.append(artistName)
        }
        if let seconds = content.durationSeconds,
           let spoken = Self.spokenDurationFormatter.string(from: seconds.rounded())
        {
            label.append(spoken)
        }
        accessibilityLabel = label.joined(separator: ", ")

        switch content.mark {
        case .none:
            accessibilityValue = nil
        case .notDownloaded:
            accessibilityValue = String(localized: "Not downloaded")
        case let .downloading(progress):
            accessibilityValue = progress.map {
                NumberFormatter.localizedString(from: NSNumber(value: $0), number: .percent)
            } ?? String(localized: "Waiting…")
        case .failed:
            accessibilityValue = String(localized: "Failed")
        }
        accessibilityTraits = content.isPlaying ? [.button, .selected] : .button

        if case .notDownloaded = content.mark {
            accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: String(localized: "Download")) { [weak self] _ in
                    self?.onDownload()
                    return true
                },
            ]
        } else {
            accessibilityCustomActions = nil
        }
    }
}

/// The trailing mark of a track row: a download arrow, a progress ring, or
/// a failure sign.
@MainActor
private final class AlbumTrackMarkView: UIView {
    private let imageView = UIImageView()
    private let trackLayer = CAShapeLayer()
    private let progressLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        imageView.contentMode = .scaleAspectFit
        imageView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .body, scale: .medium)
        addSubview(imageView)
        imageView.snp.makeConstraints { $0.edges.equalToSuperview() }

        for shape in [trackLayer, progressLayer] {
            shape.fillColor = UIColor.clear.cgColor
            shape.lineWidth = 2
            shape.lineCap = .round
            layer.addSublayer(shape)
        }
        progressLayer.strokeEnd = 0
        isHidden = true
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset = trackLayer.lineWidth / 2 + 1
        let rect = bounds.insetBy(dx: inset, dy: inset)
        let path = UIBezierPath(
            arcCenter: CGPoint(x: rect.midX, y: rect.midY),
            radius: min(rect.width, rect.height) / 2,
            startAngle: -.pi / 2,
            endAngle: .pi * 1.5,
            clockwise: true,
        ).cgPath
        trackLayer.frame = bounds
        progressLayer.frame = bounds
        trackLayer.path = path
        progressLayer.path = path
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateColors()
    }

    func show(_ mark: AlbumTrackMark) {
        switch mark {
        case .none:
            showImage(nil, tint: .clear)
        case let .notDownloaded(isDimmed):
            showImage("arrow.down.circle", tint: isDimmed ? .tertiaryLabel : .tintColor)
        case .failed:
            showImage("exclamationmark.circle", tint: .systemRed)
        case let .downloading(progress):
            imageView.isHidden = true
            trackLayer.isHidden = false
            progressLayer.isHidden = false
            trackLayer.lineDashPattern = progress == nil ? [2, 3] : nil
            progressLayer.strokeEnd = CGFloat(progress ?? 0)
        }
        updateColors()
    }

    private func showImage(_ name: String?, tint: UIColor) {
        imageView.isHidden = name == nil
        imageView.image = name.flatMap { UIImage(systemName: $0) }
        imageView.tintColor = tint
        trackLayer.isHidden = true
        progressLayer.isHidden = true
    }

    private func updateColors() {
        trackLayer.strokeColor = UIColor.tertiaryLabel.resolvedColor(with: traitCollection).cgColor
        progressLayer.strokeColor = tintColor.resolvedColor(with: traitCollection).cgColor
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        updateColors()
    }
}
