//
//  LibraryLetterIndex.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import MuseAmpDatabaseKit
import SnapKit
import UIKit

/// When a library list groups its rows under letters and shows the index
/// beside them. Below these sizes a list is faster to scroll than to index,
/// and the letters would only add headers.
nonisolated enum LibraryLetterIndex {
    static let minimumRowCount = 40
    static let minimumLetterCount = 3

    /// The letter sections to show: the kit's, or none when the list is too
    /// short, the order has no letters, or the sections do not cover the
    /// rows exactly once in order (a read and its rows out of step).
    static func visibleSections(_ sections: [LibraryIndexSection], rowCount: Int) -> [LibraryIndexSection] {
        guard rowCount >= minimumRowCount, sections.count >= minimumLetterCount else {
            return []
        }
        var next = 0
        var letters: Set<String> = []
        for section in sections {
            guard section.range.lowerBound == next, !section.range.isEmpty,
                  letters.insert(section.letter).inserted
            else {
                return []
            }
            next = section.range.upperBound
        }
        return next == rowCount ? sections : []
    }
}

/// The header above the rows of one letter. It is a heading, so the
/// VoiceOver rotor can jump from letter to letter.
@MainActor
final class LibraryLetterHeaderView: UITableViewHeaderFooterView {
    static let reuseID = "LibraryLetterHeaderView"

    private let letterLabel = UILabel()

    override init(reuseIdentifier: String?) {
        super.init(reuseIdentifier: reuseIdentifier)
        // The pinned header sits above the section index; only the content
        // view, which UIKit narrows by the index width, is opaque, so the
        // index letters stay visible over it.
        backgroundConfiguration = .clear()
        contentView.backgroundColor = .systemBackground

        letterLabel.font = .preferredFont(forTextStyle: .headline)
        letterLabel.adjustsFontForContentSizeCategory = true
        letterLabel.textColor = .label
        letterLabel.isAccessibilityElement = true
        letterLabel.accessibilityTraits = .header
        contentView.addSubview(letterLabel)
        letterLabel.snp.makeConstraints { make in
            make.leading.trailing.equalToSuperview().inset(InterfaceStyle.Spacing.small)
            make.top.bottom.equalToSuperview().inset(4).priority(.high)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    func configure(letter: String) {
        letterLabel.text = letter
    }
}
