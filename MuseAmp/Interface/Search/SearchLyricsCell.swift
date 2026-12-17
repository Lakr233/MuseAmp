//
//  SearchLyricsCell.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import MuseAmpDatabaseKit
import SnapKit
import Then
import UIKit

nonisolated enum SearchLyricsLayout {
    static let artworkSide: CGFloat = 44
    /// Where titles start, and with them every lyric line.
    static let textInset = InterfaceStyle.Spacing.small + artworkSide + InterfaceStyle.Spacing.small

    /// Lines a lyric line may take: one, or two at the accessibility sizes,
    /// as the details of a song row.
    @MainActor
    static func lineLimit(for traits: UITraitCollection) -> Int {
        traits.preferredContentSizeCategory.isAccessibilityCategory ? 2 : 1
    }

    /// A line too long for `lineLimit` lines of `width` loses words at its
    /// front, so that the match starts within the first third of the line
    /// and is not cut off at the end.
    @MainActor
    static func keepingMatchVisible(
        _ text: HighlightedText,
        font: UIFont,
        width: CGFloat,
        lineLimit: Int,
    ) -> HighlightedText {
        guard width > 0, !text.text.isEmpty else { return text }
        let textWidth = ceil((text.text as NSString).size(withAttributes: [.font: font]).width)
        // Wrapped lines break at words, so they are rarely used up to their end.
        let room = lineLimit > 1 ? width * (CGFloat(lineLimit) - 0.25) : width
        guard textWidth > room else { return text }
        let characterWidth = textWidth / CGFloat(text.text.count)
        let leadingWidth = width * (CGFloat(lineLimit) - 0.7)
        return LyricsSnippetBuilder.truncatingFront(
            text,
            maximumLeadingCharacters: Int(leadingWidth / characterWidth),
        )
    }
}

// MARK: - Rows

/// A song found by its lyrics, drawn as a song row: the title, and under it
/// the matched line where a song row shows the artist.
@MainActor
final class SearchLyricsCell: SearchSongCell {
    /// - Parameter lineWidth: the room for the line, so that a long line can
    ///   be shortened at its front instead of losing the match at its end.
    func configure(hit: LyricsSearchHit, artworkURL: URL?, lineWidth: CGFloat) {
        let line = hit.best.matchedLine
        let detail = if line.text.isEmpty {
            HighlightedText.joinedForDisplay([hit.artist, HighlightedText(text: hit.track.albumTitle)])
        } else {
            SearchLyricsLayout.keepingMatchVisible(
                line,
                font: .rowSubtitle,
                width: lineWidth,
                lineLimit: SearchLyricsLayout.lineLimit(for: traitCollection),
            )
        }
        configure(
            content: SongRowContent(title: hit.title.text, artworkURL: artworkURL),
            title: hit.title,
            subtitle: detail,
        )
        accessibilityLabel = [hit.title.text, line.text, hit.artist.text].joinedForDisplay
    }
}

/// Another matched line of the song above it, in the Lyrics scope.
@MainActor
final class SearchLyricsPassageCell: SearchTintedCell {
    private let lineLabel = UILabel().then {
        $0.adjustsFontForContentSizeCategory = true
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        contentView.addSubview(lineLabel)
        lineLabel.snp.makeConstraints { make in
            make.top.equalToSuperview().inset(6)
            make.leading.equalToSuperview().inset(SearchLyricsLayout.textInset)
            make.trailing.equalToSuperview().inset(InterfaceStyle.Spacing.small)
            make.bottom.equalToSuperview().inset(10)
        }
    }

    func configure(passage: LyricsPassage, lineWidth: CGFloat) {
        let line = passage.matchedLine
        let lineLimit = SearchLyricsLayout.lineLimit(for: traitCollection)
        lineLabel.numberOfLines = lineLimit
        lineLabel.attributedText = NSAttributedString(
            highlighted: SearchLyricsLayout.keepingMatchVisible(line, font: .rowSubtitle, width: lineWidth, lineLimit: lineLimit),
            font: .rowSubtitle,
            color: .secondaryLabel,
        )
        accessibilityLabel = line.text
    }
}

/// "Show 3 More Lines", under the passages of one song.
@MainActor
final class SearchMoreLyricsCell: SearchTintedCell {
    private let label = UILabel().then {
        $0.font = .scaled(15, relativeTo: .subheadline)
        $0.adjustsFontForContentSizeCategory = true
        $0.textColor = .tintColor
        $0.numberOfLines = 0
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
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
}
