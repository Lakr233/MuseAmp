import SnapKit
import UIKit

@MainActor
class AlbumTrackSkeletonCell: TableBaseCell {
    private let numberBar = SkeletonShineBarView()
    private let titleBar = SkeletonShineBarView()
    private let durationBar = SkeletonShineBarView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)

        contentView.addSubview(numberBar)
        contentView.addSubview(titleBar)
        contentView.addSubview(durationBar)

        numberBar.snp.makeConstraints { make in
            make.leading.equalToSuperview().offset(16)
            make.centerY.equalToSuperview()
            make.size.equalTo(CGSize(width: 20, height: 12))
        }
        durationBar.snp.makeConstraints { make in
            make.trailing.equalToSuperview().inset(52)
            make.centerY.equalToSuperview()
            make.size.equalTo(CGSize(width: 36, height: 12))
        }
        titleBar.snp.makeConstraints { make in
            make.leading.equalTo(numberBar.snp.trailing).offset(16)
            make.trailing.lessThanOrEqualTo(durationBar.snp.leading).offset(-16)
            make.centerY.equalToSuperview()
            make.width.equalToSuperview().multipliedBy(0.45)
            make.height.equalTo(14)
            make.top.bottom.equalToSuperview().inset(16)
        }

        accessoryType = .none
    }
}

@MainActor
private final class SkeletonShineBarView: UIView {
    private let gradientLayer = CAGradientLayer()
    private var lastBoundsSize: CGSize = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .tertiarySystemFill
        layer.cornerRadius = 4
        clipsToBounds = true

        gradientLayer.colors = [
            UIColor.clear.cgColor,
            UIColor.white.withAlphaComponent(0.3).cgColor,
            UIColor.clear.cgColor,
        ]
        gradientLayer.startPoint = CGPoint(x: 0, y: 0.5)
        gradientLayer.endPoint = CGPoint(x: 1, y: 0.5)
        gradientLayer.locations = [0, 0.5, 1]
        layer.addSublayer(gradientLayer)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != lastBoundsSize, bounds.width > 0 else { return }
        lastBoundsSize = bounds.size
        gradientLayer.frame = CGRect(
            x: -bounds.width,
            y: 0,
            width: bounds.width * 3,
            height: bounds.height,
        )
        startShimmer()
    }

    private func startShimmer() {
        gradientLayer.removeAnimation(forKey: "shimmer")

        let animation = CABasicAnimation(keyPath: "transform.translation.x")
        animation.fromValue = -bounds.width * 2
        animation.toValue = bounds.width * 2
        animation.duration = 1.5
        animation.repeatCount = .infinity
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        gradientLayer.add(animation, forKey: "shimmer")
    }
}
