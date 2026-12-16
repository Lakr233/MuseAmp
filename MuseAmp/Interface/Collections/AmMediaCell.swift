import SnapKit
import Then
import UIKit

struct MediaRowContent: Hashable {
    let title: String
    var subtitle: String?
    var placeholderIcon: String = "music.note"
    var cornerRadius: CGFloat = 6
}

@MainActor
class AmMediaCell: TableBaseCell {
    private let artworkView = MuseAmpImageView()
    private let titleLabel = UILabel().then {
        $0.font = .rowTitle
        $0.adjustsFontForContentSizeCategory = true
    }

    private let subtitleLabel = UILabel().then {
        $0.font = .rowSubtitle
        $0.adjustsFontForContentSizeCategory = true
        $0.textColor = .secondaryLabel
        $0.numberOfLines = 1
    }

    private let disclosureImageView = UIImageView(
        image: UIImage(
            systemName: "chevron.right",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold),
        ),
    ).then {
        $0.tintColor = .tertiaryLabel
        $0.contentMode = .scaleAspectFit
        $0.setContentHuggingPriority(.required, for: .horizontal)
        $0.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)

        let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel]).then {
            $0.axis = .vertical
            $0.spacing = InterfaceStyle.Spacing.xSmall
            $0.alignment = .fill
        }
        let row = UIStackView(arrangedSubviews: [artworkView, textStack]).then {
            $0.axis = .horizontal
            $0.spacing = InterfaceStyle.Spacing.small
            $0.alignment = .top
        }

        contentView.addSubview(row)
        contentView.addSubview(disclosureImageView)

        artworkView.snp.makeConstraints { make in
            make.size.equalTo(44)
        }
        artworkView.setContentCompressionResistancePriority(.required, for: .vertical)
        artworkView.setContentCompressionResistancePriority(.required, for: .horizontal)

        row.snp.makeConstraints { make in
            make.top.bottom.equalToSuperview().inset(InterfaceStyle.Spacing.xSmall)
            make.leading.equalToSuperview().offset(InterfaceStyle.Spacing.small)
            make.trailing.equalTo(disclosureImageView.snp.leading).offset(-8)
        }
        disclosureImageView.snp.makeConstraints { make in
            make.centerY.equalToSuperview()
            make.trailing.equalToSuperview().offset(-InterfaceStyle.Spacing.small)
            make.width.equalTo(10)
        }
        updateForContentSizeCategory()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory
        else { return }
        updateForContentSizeCategory()
    }

    private func updateForContentSizeCategory() {
        let isAccessibilitySize = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        titleLabel.numberOfLines = isAccessibilitySize ? 2 : 1
        subtitleLabel.numberOfLines = isAccessibilitySize ? 2 : 1
    }

    func configure(
        content: MediaRowContent,
        showsDisclosureIndicator: Bool = true,
    ) {
        titleLabel.attributedText = nil
        titleLabel.text = content.title
        subtitleLabel.attributedText = nil
        subtitleLabel.text = content.subtitle
        subtitleLabel.isHidden = content.subtitle == nil
        artworkView.configure(
            placeholder: content.placeholderIcon,
            cornerRadius: content.cornerRadius,
        )
        setShowsDisclosureIndicator(showsDisclosureIndicator)
    }

    func setAttributedTitle(_ attributedTitle: NSAttributedString) {
        titleLabel.attributedText = attributedTitle
    }

    func setAttributedSubtitle(_ attributedSubtitle: NSAttributedString?) {
        subtitleLabel.attributedText = attributedSubtitle
        subtitleLabel.isHidden = attributedSubtitle == nil
    }

    func loadArtwork(url: URL?) {
        artworkView.loadImage(url: url)
    }

    func setArtworkImage(_ image: UIImage) {
        artworkView.setImage(image)
    }

    func resetArtwork() {
        artworkView.reset()
    }

    func setShowsDisclosureIndicator(_ shows: Bool) {
        disclosureImageView.isHidden = !shows
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        artworkView.reset()
        titleLabel.text = nil
        subtitleLabel.text = nil
        subtitleLabel.isHidden = false
        setShowsDisclosureIndicator(true)
    }
}
