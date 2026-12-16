//
//  SearchResultCells.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import SnapKit
import Then
import UIKit

/// A song row that answers a touch and shows highlighted matches.
@MainActor
final class SearchSongCell: AmSongCell {
    private let highlightView = CellTintHighlightView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        highlightView.install(in: contentView)
    }

    func configure(content: SongRowContent, title: HighlightedText, subtitle: HighlightedText) {
        configure(content: content)
        setAttributedTitle(NSAttributedString(highlighted: title, font: .rowTitle, color: .label))
        setAttributedSubtitle(NSAttributedString(highlighted: subtitle, font: .rowSubtitle, color: .secondaryLabel))
        accessibilityLabel = [title.text, subtitle.text, content.trailingText ?? ""].joinedForDisplay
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

/// An album or artist row, as `SearchSongCell`.
@MainActor
final class SearchMediaCell: AmMediaCell {
    private let highlightView = CellTintHighlightView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        highlightView.install(in: contentView)
    }

    func configure(content: MediaRowContent, title: HighlightedText, subtitle: HighlightedText, artworkURL: URL?) {
        configure(content: content)
        loadArtwork(url: artworkURL)
        applyHighlights(title: title, subtitle: subtitle)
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

extension AmMediaCell {
    func applyHighlights(title: HighlightedText, subtitle: HighlightedText) {
        setAttributedTitle(NSAttributedString(highlighted: title, font: .rowTitle, color: .label))
        setAttributedSubtitle(subtitle.text.isEmpty
            ? nil
            : NSAttributedString(highlighted: subtitle, font: .rowSubtitle, color: .secondaryLabel))
        accessibilityLabel = [title.text, subtitle.text].joinedForDisplay
    }
}

// MARK: - Recent searches

/// A search row that tints while touched.
@MainActor
class SearchTintedCell: TableBaseCell {
    private let highlightView = CellTintHighlightView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        highlightView.install(in: contentView)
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

@MainActor
final class SearchHistoryCell: SearchTintedCell {
    private let iconView = UIImageView(image: UIImage(systemName: "clock.arrow.circlepath")).then {
        $0.tintColor = .secondaryLabel
        $0.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .body)
        $0.contentMode = .center
        $0.setContentHuggingPriority(.required, for: .horizontal)
        $0.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    private let queryLabel = UILabel().then {
        $0.font = .rowTitle
        $0.adjustsFontForContentSizeCategory = true
        $0.textColor = .label
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        let row = UIStackView(arrangedSubviews: [iconView, queryLabel]).then {
            $0.spacing = 12
            $0.alignment = .center
        }
        contentView.addSubview(row)
        row.snp.makeConstraints { make in
            make.leading.trailing.equalToSuperview().inset(InterfaceStyle.Spacing.small)
            make.top.bottom.equalToSuperview().inset(10)
            make.height.greaterThanOrEqualTo(24)
        }
    }

    func configure(query: String) {
        queryLabel.text = query
        accessibilityLabel = query
    }
}
