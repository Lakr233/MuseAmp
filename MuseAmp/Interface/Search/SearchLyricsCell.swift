//
//  SearchLyricsCell.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import SnapKit
import Then
import UIKit

nonisolated enum SearchLyricsLayout {
    static let artworkSide: CGFloat = 44
    /// Where titles start, and with them every lyric line.
    static let textInset = InterfaceStyle.Spacing.small + artworkSide + InterfaceStyle.Spacing.small
    static let timeSpacing: CGFloat = 12
}

// MARK: - Passage

/// The lines around one match, with the match's time to its right.
@MainActor
final class SearchLyricsPassageView: UIView {
    private nonisolated enum TimePlacement: Equatable {
        case hidden
        case beside(line: Int)
        case below
    }

    private let lineLabels = (0 ..< 3).map { _ in
        UILabel().then { $0.adjustsFontForContentSizeCategory = true }
    }

    private let timeLabel = UILabel().then {
        $0.font = .rowTime
        $0.adjustsFontForContentSizeCategory = true
        $0.textColor = .tertiaryLabel
        $0.setContentHuggingPriority(.required, for: .horizontal)
        $0.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    private let lineStack = UIStackView().then {
        $0.axis = .vertical
        $0.spacing = 2
    }

    private var timePlacement: TimePlacement?

    override init(frame: CGRect) {
        super.init(frame: frame)
        lineLabels.forEach(lineStack.addArrangedSubview)
        addSubview(lineStack)
        addSubview(timeLabel)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    /// - Parameter width: the room for the passage. A long line is shortened
    ///   at its front when the match would otherwise be cut off.
    func configure(passage: LyricsPassage, width: CGFloat) {
        let isAccessibilitySize = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let firstMatch = passage.lines.firstIndex(where: \.isMatch) ?? 0
        if passage.startTime == nil {
            placeTime(.hidden)
        } else {
            placeTime(isAccessibilitySize ? .below : .beside(line: min(firstMatch, lineLabels.count - 1)))
        }
        timeLabel.attributedText = passage.startTime.map(Self.playFromTime)
        var lineWidth = width
        if !isAccessibilitySize, passage.startTime != nil {
            lineWidth -= ceil(timeLabel.intrinsicContentSize.width) + SearchLyricsLayout.timeSpacing
        }

        for (index, label) in lineLabels.enumerated() {
            guard passage.lines.indices.contains(index) else {
                label.isHidden = true
                label.attributedText = nil
                continue
            }
            let line = passage.lines[index]
            label.isHidden = false
            guard line.isMatch else {
                label.numberOfLines = 1
                label.attributedText = NSAttributedString(highlighted: line.text, font: .rowSubtitle, color: .secondaryLabel)
                continue
            }
            let font = UIFont.scaled(15, relativeTo: .subheadline)
            let lineLimit = isAccessibilitySize ? 3 : 2
            label.numberOfLines = lineLimit
            label.attributedText = NSAttributedString(
                highlighted: Self.keepingMatchVisible(line.text, font: font, width: lineWidth, lineLimit: lineLimit),
                font: font,
                color: .label,
            )
        }
    }

    private func placeTime(_ placement: TimePlacement) {
        guard placement != timePlacement else { return }
        timePlacement = placement
        timeLabel.isHidden = placement == .hidden
        lineStack.snp.remakeConstraints { make in
            make.top.leading.equalToSuperview()
            if placement != .below {
                make.bottom.equalToSuperview()
            }
            if case .beside = placement {
                make.trailing.equalTo(timeLabel.snp.leading).offset(-SearchLyricsLayout.timeSpacing)
            } else {
                make.trailing.equalToSuperview()
            }
        }
        timeLabel.snp.remakeConstraints { make in
            switch placement {
            case .hidden:
                make.top.trailing.equalToSuperview()
            case let .beside(line):
                make.firstBaseline.equalTo(lineLabels[line])
                make.trailing.equalToSuperview()
            case .below:
                make.top.equalTo(lineStack.snp.bottom).offset(4)
                make.leading.bottom.equalToSuperview()
                make.trailing.lessThanOrEqualToSuperview()
            }
        }
    }

    private static func playFromTime(_ time: TimeInterval) -> NSAttributedString {
        let symbol = NSTextAttachment()
        symbol.image = UIImage(
            systemName: "play.fill",
            withConfiguration: UIImage.SymbolConfiguration(font: .rowTime, scale: .small),
        )?.withRenderingMode(.alwaysTemplate)
        let text = NSMutableAttributedString(attachment: symbol)
        text.append(NSAttributedString(string: " " + formattedPlaybackTime(time)))
        text.addAttributes(
            [.font: UIFont.rowTime, .foregroundColor: UIColor.tertiaryLabel],
            range: NSRange(location: 0, length: text.length),
        )
        return text
    }

    static func keepingMatchVisible(
        _ text: HighlightedText,
        font: UIFont,
        width: CGFloat,
        lineLimit: Int,
    ) -> HighlightedText {
        guard width > 0, !text.text.isEmpty else { return text }
        let textWidth = ceil((text.text as NSString).size(withAttributes: [.font: font]).width)
        // Lines break at words, so a line is rarely used up to its end.
        guard textWidth > width * (CGFloat(lineLimit) - 0.25) else { return text }
        let characterWidth = textWidth / CGFloat(text.text.count)
        let leadingWidth = width * (CGFloat(lineLimit) - 1) * 0.75
        return LyricsSnippetBuilder.truncatingFront(
            text,
            maximumLeadingCharacters: Int(leadingWidth / characterWidth),
        )
    }
}

// MARK: - Rows

/// A song with its best matching lines.
@MainActor
final class SearchLyricsCell: TableBaseCell {
    private let highlightView = CellTintHighlightView()

    private let artworkView = MuseAmpImageView().then {
        $0.configure(placeholder: "music.note", cornerRadius: 6)
    }

    private let titleLabel = UILabel().then {
        $0.adjustsFontForContentSizeCategory = true
    }

    private let subtitleLabel = UILabel().then {
        $0.adjustsFontForContentSizeCategory = true
    }

    private let passageView = SearchLyricsPassageView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        highlightView.install(in: contentView)

        let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel]).then {
            $0.axis = .vertical
            $0.spacing = InterfaceStyle.Spacing.xSmall
        }
        let songRow = UIStackView(arrangedSubviews: [artworkView, textStack]).then {
            $0.spacing = InterfaceStyle.Spacing.small
            $0.alignment = .center
        }
        contentView.addSubview(songRow)
        contentView.addSubview(passageView)

        artworkView.snp.makeConstraints { $0.size.equalTo(SearchLyricsLayout.artworkSide) }
        artworkView.setContentCompressionResistancePriority(.required, for: .vertical)
        artworkView.setContentCompressionResistancePriority(.required, for: .horizontal)
        songRow.snp.makeConstraints { make in
            make.top.equalToSuperview().inset(6)
            make.leading.trailing.equalToSuperview().inset(InterfaceStyle.Spacing.small)
        }
        passageView.snp.makeConstraints { make in
            make.top.equalTo(songRow.snp.bottom).offset(10)
            make.leading.equalToSuperview().inset(SearchLyricsLayout.textInset)
            make.trailing.equalToSuperview().inset(InterfaceStyle.Spacing.small)
            make.bottom.equalToSuperview().inset(10)
        }
    }

    func configure(hit: LyricsSearchHit, artworkURL: URL?, passageWidth: CGFloat) {
        titleLabel.numberOfLines = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 2 : 1
        titleLabel.attributedText = NSAttributedString(highlighted: hit.title, font: .rowTitle, color: .label)
        subtitleLabel.attributedText = NSAttributedString(
            highlighted: hit.artist, font: .rowSubtitle, color: .secondaryLabel,
        )
        artworkView.loadImage(url: artworkURL)
        passageView.configure(passage: hit.best, width: passageWidth)
        accessibilityLabel = [hit.title.text, hit.artist.text, hit.best.accessibilityText].joinedForDisplay
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        highlightView.setHighlighted(highlighted)
    }

    override func prepareForReuse() {
        highlightView.reset()
        artworkView.reset()
        super.prepareForReuse()
    }
}

/// Another passage of the song above it.
@MainActor
final class SearchLyricsPassageCell: TableBaseCell {
    private let highlightView = CellTintHighlightView()
    private let passageView = SearchLyricsPassageView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        highlightView.install(in: contentView)
        contentView.addSubview(passageView)
        passageView.snp.makeConstraints { make in
            make.top.equalToSuperview().inset(6)
            make.leading.equalToSuperview().inset(SearchLyricsLayout.textInset)
            make.trailing.equalToSuperview().inset(InterfaceStyle.Spacing.small)
            make.bottom.equalToSuperview().inset(10)
        }
    }

    func configure(passage: LyricsPassage, passageWidth: CGFloat) {
        passageView.configure(passage: passage, width: passageWidth)
        accessibilityLabel = passage.accessibilityText
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        highlightView.setHighlighted(highlighted)
    }

    override func prepareForReuse() {
        highlightView.reset()
        super.prepareForReuse()
    }
}

/// "Show 3 More Lines", under the passages of one song.
@MainActor
final class SearchMoreLyricsCell: TableBaseCell {
    private let highlightView = CellTintHighlightView()

    private let label = UILabel().then {
        $0.font = .scaled(15, relativeTo: .subheadline)
        $0.adjustsFontForContentSizeCategory = true
        $0.textColor = .tintColor
        $0.numberOfLines = 0
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        highlightView.install(in: contentView)
        contentView.addSubview(label)
        label.snp.makeConstraints { make in
            make.leading.equalToSuperview().inset(SearchLyricsLayout.textInset)
            make.trailing.equalToSuperview().inset(InterfaceStyle.Spacing.small)
            make.top.bottom.equalToSuperview().inset(12)
        }
        accessibilityTraits = .button
    }

    func configure(count: Int) {
        label.text = count == 1
            ? String(localized: "Show 1 More Line")
            : String(localized: "Show \(count) More Lines")
        accessibilityLabel = label.text
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        highlightView.setHighlighted(highlighted)
    }

    override func prepareForReuse() {
        highlightView.reset()
        super.prepareForReuse()
    }
}

private extension LyricsPassage {
    var accessibilityText: String {
        (lines.filter(\.isMatch).map(\.text.text) + [startTime.map(formattedPlaybackTime) ?? ""]).joinedForDisplay
    }
}
