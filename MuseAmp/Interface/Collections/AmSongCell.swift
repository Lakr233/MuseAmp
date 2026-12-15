import Foundation
import MuseAmpDatabaseKit
import SnapKit
import Then
import UIKit

struct SongRowContent: Hashable {
    enum AppearanceStyle: Hashable {
        case standard
        case nowPlaying
    }

    let title: String
    var subtitle: String?
    var trailingText: String?
    var placeholderIcon: String = "music.note"
    var cornerRadius: CGFloat = 6
    var artworkURL: URL?
    var appearanceStyle: AppearanceStyle = .standard
}

@MainActor
class AmSongCell: TableBaseCell {
    private nonisolated enum Layout {
        static let defaultRowInsets = UIEdgeInsets(
            top: 6,
            left: InterfaceStyle.Spacing.small,
            bottom: 6,
            right: InterfaceStyle.Spacing.small,
        )
    }

    private let artworkView = MuseAmpImageView().then {
        $0.configure(placeholder: "music.note", cornerRadius: 6)
    }

    private let titleLabel = UILabel().then {
        $0.font = .systemFont(ofSize: 16)
        $0.textColor = .label
    }

    private let subtitleLabel = UILabel().then {
        $0.font = .systemFont(ofSize: 13)
        $0.textColor = .secondaryLabel
    }

    private let trailingLabel = UILabel().then {
        $0.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        $0.textColor = .tertiaryLabel
        $0.textAlignment = .right
        $0.setContentHuggingPriority(.required, for: .horizontal)
        $0.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    private let downloadedIndicator = UIImageView(
        image: UIImage(systemName: "arrow.down.to.line.circle.fill"),
    ).then {
        $0.tintColor = .tintColor
        $0.contentMode = .scaleAspectFit
        $0.isHidden = true
    }

    private let nowPlayingBackgroundView = UIView().then {
        $0.backgroundColor = UIColor.tintColor.withAlphaComponent(0.1)
        $0.layer.cornerRadius = 4
        $0.isHidden = true
        $0.isUserInteractionEnabled = false
    }

    private var rowInsets = Layout.defaultRowInsets
    private var rowTopConstraint: Constraint?
    private var rowLeftConstraint: Constraint?
    private var rowBottomConstraint: Constraint?
    private var rowRightConstraint: Constraint?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)

        let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel]).then {
            $0.axis = .vertical
            $0.spacing = InterfaceStyle.Spacing.xSmall
        }
        let row = UIStackView(arrangedSubviews: [artworkView, textStack, trailingLabel, downloadedIndicator]).then {
            $0.axis = .horizontal
            $0.spacing = InterfaceStyle.Spacing.small
            $0.alignment = .center
        }

        contentView.addSubview(nowPlayingBackgroundView)
        contentView.addSubview(row)

        nowPlayingBackgroundView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        artworkView.snp.makeConstraints { make in
            make.size.equalTo(44)
        }
        artworkView.setContentCompressionResistancePriority(.required, for: .vertical)
        artworkView.setContentCompressionResistancePriority(.required, for: .horizontal)
        downloadedIndicator.snp.makeConstraints { make in
            make.size.equalTo(18)
        }
        row.snp.makeConstraints { make in
            rowTopConstraint = make.top.equalToSuperview().offset(rowInsets.top).constraint
            rowLeftConstraint = make.leading.equalToSuperview().offset(rowInsets.left).constraint
            rowBottomConstraint = make.bottom.equalToSuperview().inset(rowInsets.bottom).constraint
            rowRightConstraint = make.trailing.equalToSuperview().inset(rowInsets.right).constraint
        }
    }

    func configure(content: SongRowContent) {
        titleLabel.text = content.title
        subtitleLabel.text = content.subtitle
        trailingLabel.text = content.trailingText
        artworkView.configure(
            placeholder: content.placeholderIcon,
            cornerRadius: content.cornerRadius,
        )
        artworkView.loadImage(url: content.artworkURL)
        downloadedIndicator.isHidden = true
        applyAppearanceStyle(content.appearanceStyle)
    }

    func setAttributedTitle(_ attributedTitle: NSAttributedString?) {
        titleLabel.attributedText = attributedTitle
    }

    func setAttributedSubtitle(_ attributedSubtitle: NSAttributedString?) {
        subtitleLabel.attributedText = attributedSubtitle
    }

    func loadArtwork(url: URL?) {
        artworkView.loadImage(url: url)
    }

    func setRowInsets(_ insets: UIEdgeInsets) {
        guard rowInsets != insets else { return }
        rowInsets = insets
        rowTopConstraint?.update(offset: insets.top)
        rowLeftConstraint?.update(offset: insets.left)
        rowBottomConstraint?.update(inset: insets.bottom)
        rowRightConstraint?.update(inset: insets.right)
    }

    func setDownloadedIndicatorVisible(_ visible: Bool) {
        downloadedIndicator.isHidden = !visible
    }

    func setNowPlaying(_ isNowPlaying: Bool) {
        nowPlayingBackgroundView.isHidden = !isNowPlaying
    }

    func applyAppearanceStyle(_ style: SongRowContent.AppearanceStyle) {
        switch style {
        case .standard:
            titleLabel.textColor = .label
            subtitleLabel.textColor = .secondaryLabel
            trailingLabel.textColor = .tertiaryLabel
        case .nowPlaying:
            titleLabel.textColor = .white
            subtitleLabel.textColor = UIColor.white.withAlphaComponent(0.78)
            trailingLabel.textColor = UIColor.white.withAlphaComponent(0.62)
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        artworkView.reset()
        titleLabel.text = nil
        subtitleLabel.text = nil
        trailingLabel.text = nil
        downloadedIndicator.isHidden = true
        nowPlayingBackgroundView.isHidden = true
        setRowInsets(Layout.defaultRowInsets)
        applyAppearanceStyle(.standard)
    }
}

extension SongRowContent {
    init(audioTrack: AudioTrackRecord, artworkURL: URL? = nil) {
        let seconds = Int(audioTrack.durationSeconds)
        self.init(
            title: audioTrack.title.sanitizedTrackTitle,
            subtitle: [audioTrack.artistName, audioTrack.albumTitle].joinedForDisplay,
            trailingText: seconds > 0 ? formattedDuration(seconds: seconds) : nil,
            artworkURL: artworkURL,
        )
    }

    init(playlistEntry: PlaylistEntry, artworkURL: URL? = nil) {
        let subtitle = [playlistEntry.artistName, playlistEntry.albumTitle]
            .compactMap(\.self)
            .joinedForDisplay

        self.init(
            title: playlistEntry.title.sanitizedTrackTitle,
            subtitle: subtitle,
            trailingText: playlistEntry.durationMillis.map { formattedDuration(millis: $0) },
            artworkURL: artworkURL,
        )
    }
}
