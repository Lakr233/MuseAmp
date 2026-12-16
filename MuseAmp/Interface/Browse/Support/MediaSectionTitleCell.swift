//
//  MediaSectionTitleCell.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import SnapKit
import UIKit

/// The title over a section of a detail page ("Albums", "Appears On",
/// "More by …"), with Show All at the trailing edge when the section holds
/// more than it shows. A heading for the VoiceOver rotor.
@MainActor
final class MediaSectionTitleCell: TableBaseCell {
    var onShowAll: (() -> Void)?

    private let titleLabel = UILabel()
    private let showAllButton = UIButton(configuration: .plain())
    private var titleTop: Constraint?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        titleLabel.font = UIFontMetrics(forTextStyle: .title3).scaledFont(for: .systemFont(ofSize: 20, weight: .bold))
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 0
        titleLabel.accessibilityTraits = .header

        var configuration = UIButton.Configuration.plain()
        configuration.title = String(localized: "Show All")
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 8, bottom: 10, trailing: 0)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = UIFont.preferredFont(forTextStyle: .subheadline)
            return attributes
        }
        showAllButton.configuration = configuration
        showAllButton.setContentHuggingPriority(.required, for: .horizontal)
        showAllButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        showAllButton.addAction(UIAction { [weak self] _ in self?.onShowAll?() }, for: .primaryActionTriggered)

        contentView.addSubview(titleLabel)
        contentView.addSubview(showAllButton)
        titleLabel.snp.makeConstraints { make in
            make.leading.equalTo(contentView.layoutMarginsGuide)
            titleTop = make.top.equalToSuperview().offset(InterfaceStyle.Spacing.medium).constraint
            make.bottom.equalToSuperview().inset(6)
            make.trailing.lessThanOrEqualTo(showAllButton.snp.leading).offset(-8)
        }
        showAllButton.snp.makeConstraints { make in
            make.trailing.equalTo(contentView.layoutMarginsGuide)
            make.lastBaseline.equalTo(titleLabel.snp.lastBaseline)
            make.height.greaterThanOrEqualTo(44)
        }
    }

    /// `topSpacing`: smaller under a block that ends in its own padding,
    /// such as the album footer.
    func configure(title: String, showsShowAll: Bool, topSpacing: CGFloat = InterfaceStyle.Spacing.medium) {
        titleTop?.update(offset: topSpacing)
        titleLabel.text = title
        showAllButton.isHidden = !showsShowAll
        showAllButton.accessibilityLabel = [String(localized: "Show All"), title].joinedForDisplay
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onShowAll = nil
    }
}
