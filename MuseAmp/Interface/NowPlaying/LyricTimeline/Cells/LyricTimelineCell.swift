import SnapKit
import UIKit

nonisolated enum LyricTimelineLineStyle {
    static let textFont = UIFontMetrics(forTextStyle: .title2).scaledFont(
        for: .systemFont(ofSize: 28, weight: .bold),
    )
    static let activeAlpha: CGFloat = 1.0
    static let inactiveAlpha: CGFloat = 0.25
    static let estimatedLineHeight = ceil(textFont.lineHeight)
}

@MainActor
final class LyricTimelineCell: TableBaseCell {
    private static let verticalInset: CGFloat = 6

    private let lyricLabel: UILabel = {
        let label = UILabel()
        label.numberOfLines = 0
        label.textAlignment = .natural
        label.lineBreakMode = .byWordWrapping
        label.textColor = .white
        label.font = LyricTimelineLineStyle.textFont
        label.adjustsFontForContentSizeCategory = true
        label.isUserInteractionEnabled = false
        label.alpha = 0
        return label
    }()

    private var isActive: Bool?
    private var leadingConstraint: Constraint?
    private var trailingConstraint: Constraint?

    /// Rows sit over the artwork background. A row the list creates while
    /// it scrolls with a spring would otherwise fade from an opaque box.
    override class var initialBackgroundColor: UIColor {
        .clear
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        contentView.addSubview(lyricLabel)
        lyricLabel.snp.makeConstraints { make in
            make.top.bottom.equalToSuperview().inset(Self.verticalInset)
            leadingConstraint = make.leading.equalToSuperview().offset(16).constraint
            trailingConstraint = make.trailing.equalToSuperview().offset(-16).constraint
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        isActive = nil
        lyricLabel.text = nil
        lyricLabel.alpha = 0
        // The content fade-in animates the cell's own alpha; recycled cells
        // must not inherit a half-finished fade from the previous row.
        alpha = 1
    }

    func configure(text: String, horizontalInset: CGFloat, isActive: Bool) {
        lyricLabel.text = text.isEmpty ? " " : text
        leadingConstraint?.update(offset: horizontalInset)
        trailingConstraint?.update(offset: -horizontalInset)
        applyActive(isActive)
    }

    func applyActive(_ active: Bool) {
        guard isActive != active else { return }
        let shouldAnimate = isActive != nil
        isActive = active

        let targetAlpha: CGFloat = active
            ? LyricTimelineLineStyle.activeAlpha
            : LyricTimelineLineStyle.inactiveAlpha

        if shouldAnimate {
            Interface.smoothSpringAnimate {
                self.lyricLabel.alpha = targetAlpha
            }
        } else {
            lyricLabel.alpha = targetAlpha
        }
    }
}

@MainActor
final class LyricTimelineMessageCell: TableBaseCell {
    private let messageLabel: UILabel = {
        let label = UILabel()
        label.numberOfLines = 0
        label.textAlignment = .center
        label.textColor = UIColor.white.withAlphaComponent(0.76)
        label.font = UIFontMetrics(forTextStyle: .body).scaledFont(
            for: .systemFont(ofSize: 17, weight: .medium),
        )
        label.adjustsFontForContentSizeCategory = true
        return label
    }()

    override class var initialBackgroundColor: UIColor {
        .clear
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        contentView.addSubview(messageLabel)
        messageLabel.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.leading.greaterThanOrEqualToSuperview().offset(32)
            make.trailing.lessThanOrEqualToSuperview().offset(-32)
            make.top.greaterThanOrEqualToSuperview().offset(16)
            make.bottom.lessThanOrEqualToSuperview().offset(-16)
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        messageLabel.text = nil
        alpha = 1
    }

    func configure(text: String) {
        messageLabel.text = text
    }
}

@MainActor
final class LyricTimelineSpacerCell: TableBaseCell {
    private let spacerView = UIView()

    override class var initialBackgroundColor: UIColor {
        .clear
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        contentView.addSubview(spacerView)
    }

    func configure(height: CGFloat) {
        spacerView.snp.remakeConstraints { make in
            make.leading.trailing.equalToSuperview()
            make.top.bottom.equalToSuperview().priority(.high)
            make.height.equalTo(height)
            make.width.greaterThanOrEqualTo(10)
        }
    }
}
