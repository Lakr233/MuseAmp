import SnapKit
import UIKit

@MainActor
final class DetailFooterCell: TableBaseCell {
    private let infoLabel = UILabel()
    private let badgeStack = UIStackView()
    private let traitBadges: [(isVisible: (Set<String>) -> Bool, view: UIView)] = [
        ({ $0.contains("lossless") }, makeAudioTraitBadge(text: String(localized: "Lossless"), icon: "waveform")),
        ({ $0.contains("atmos") }, makeAudioTraitBadge(text: String(localized: "Dolby Atmos"), icon: "hifispeaker.2.fill")),
        ({ $0.contains("spatial") && !$0.contains("atmos") }, makeAudioTraitBadge(text: String(localized: "Spatial"), icon: "ear.fill")),
    ]

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)

        infoLabel.font = .preferredFont(forTextStyle: .footnote)
        infoLabel.textColor = .secondaryLabel
        infoLabel.numberOfLines = 0

        badgeStack.axis = .horizontal
        badgeStack.spacing = 6
        badgeStack.alignment = .center
        badgeStack.isHidden = true

        for badge in traitBadges {
            badge.view.isHidden = true
            badgeStack.addArrangedSubview(badge.view)
        }

        contentView.addSubview(infoLabel)
        contentView.addSubview(badgeStack)

        infoLabel.snp.makeConstraints { make in
            make.top.equalToSuperview().offset(InterfaceStyle.Spacing.medium)
            make.leading.trailing.equalToSuperview().inset(20)
        }
        badgeStack.snp.makeConstraints { make in
            make.top.equalTo(infoLabel.snp.bottom).offset(InterfaceStyle.Spacing.small)
            make.leading.equalToSuperview().offset(20)
            make.bottom.equalToSuperview().offset(-InterfaceStyle.Spacing.large)
        }
    }

    func configure(text: String?, audioTraits: [String] = []) {
        infoLabel.text = text
        let traitSet = Set(audioTraits)
        var showAny = false
        for badge in traitBadges {
            let visible = badge.isVisible(traitSet)
            badge.view.isHidden = !visible
            showAny = showAny || visible
        }
        badgeStack.isHidden = !showAny
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        infoLabel.text = nil
        for badge in traitBadges {
            badge.view.isHidden = true
        }
        badgeStack.isHidden = true
    }
}

@MainActor
private func makeAudioTraitBadge(text: String, icon: String) -> UIView {
    let imageView = UIImageView(image: UIImage(systemName: icon))
    imageView.tintColor = .tintColor
    imageView.contentMode = .scaleAspectFit

    let label = UILabel()
    label.text = text
    label.font = .systemFont(ofSize: 11, weight: .semibold)
    label.textColor = .tintColor

    let stack = UIStackView(arrangedSubviews: [imageView, label])
    stack.axis = .horizontal
    stack.spacing = 3
    stack.alignment = .center
    stack.layoutMargins = UIEdgeInsets(top: 3, left: 8, bottom: 3, right: 8)
    stack.isLayoutMarginsRelativeArrangement = true
    stack.backgroundColor = UIColor.tintColor.withAlphaComponent(0.1)
    stack.layer.cornerRadius = 10
    stack.clipsToBounds = true

    imageView.snp.makeConstraints { make in
        make.size.equalTo(12)
    }

    return stack
}
